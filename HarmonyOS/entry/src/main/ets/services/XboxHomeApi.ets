import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import xboxpadNative from 'libxboxpad_ohos.so';
import { XboxConsole, XstsTokenData, formatXblAuthHeader } from '../model/XboxModels';
import { JsonHelper, JsonObject } from '../common/JsonHelper';

interface PowerCommandBody {
  destination: string;
  type: string;
  command: string;
  sessionId: string;
  sourceId: string;
  parameters: Array<string>;
  linkedXboxId: string;
}

const DEVICE_INFO_HEADER: string =
  '{"appInfo":{"env":{"clientAppId":"www.xbox.com","clientAppType":"browser","clientAppVersion":"26.1.97","clientSdkVersion":"10.3.7","httpEnvironment":"prod","sdkInstallId":""}},"dev":{"hw":{"make":"Microsoft","model":"unknown","sdktype":"web"},"os":{"name":"windows","ver":"22631.2715","platform":"desktop"},"displayInfo":{"dimensions":{"widthInPixels":1920,"heightInPixels":1080},"pixelDensity":{"dpiX":1,"dpiY":1}},"browser":{"browserName":"chrome","browserVersion":"130.0"}}}';

export class XboxHomeApi {
  static async fetchConsoles(baseUri: string, gsToken: string): Promise<Array<XboxConsole>> {
    const trimmed = baseUri.endsWith('/') ? baseUri.substring(0, baseUri.length - 1) : baseUri;
    const url = `${trimmed}/v6/servers/home?mr=50`;
    const req = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'Content-Type': 'application/json',
        'X-MS-Device-Info': DEVICE_INFO_HEADER,
        'Authorization': `Bearer ${gsToken}`
      };
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 20000
      };
      const resp = await req.request(url, options);
      const bodyStr = typeof resp.result === 'string' ? resp.result : JSON.stringify(resp.result);
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        throw new Error(`获取主机列表失败 (HTTP ${resp.responseCode})：${bodyStr.substring(0, 160)}`);
      }
      const json = JsonHelper.parseObject(bodyStr);
      const results = JsonHelper.getObjectArray(json, 'results');
      const consoles: Array<XboxConsole> = [];
      for (let i = 0; i < results.length; i++) {
        const item: JsonObject = results[i];
        const serverId = JsonHelper.getString(item, 'serverId');
        if (serverId.length === 0) {
          continue;
        }
        consoles.push(new XboxConsole(
          serverId,
          JsonHelper.getString(item, 'deviceName', 'Xbox'),
          JsonHelper.getString(item, 'consoleType'),
          JsonHelper.getString(item, 'powerState', 'Unknown'),
          JsonHelper.getBoolean(item, 'outOfHomeWarning', false)
        ));
      }
      return consoles;
    } catch (error) {
      throw new Error(error instanceof Error ? error.message : '获取主机列表失败');
    } finally {
      req.destroy();
    }
  }

  /**
   * Sends local LAN SmartGlass Power-On (0xDD02) UDP 5050 burst via RustCore native sockets.
   */
  static sendLocalSmartGlassWakeUp(liveId: string): void {
    try {
      xboxpadNative.wakeConsoleLan(liveId);
    } catch (_) {
      // Non-fatal if native library is unavailable in previewer
    }
  }

  static async sendPowerCommand(
    consoleId: string,
    wakeUp: boolean,
    webToken: XstsTokenData
  ): Promise<void> {
    if (wakeUp) {
      XboxHomeApi.sendLocalSmartGlassWakeUp(consoleId);
    }
    const req = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'Content-Type': 'application/json',
        'Authorization': formatXblAuthHeader(webToken),
        'Accept-Language': 'en-US',
        'skillplatform': 'RemoteManagement',
        'x-xbl-contract-version': '4',
        'x-xbl-client-name': 'XboxApp',
        'x-xbl-client-type': 'UWA',
        'x-xbl-client-version': '39.39.22001.0'
      };
      const bodyObj: PowerCommandBody = {
        destination: 'Xbox',
        type: 'Power',
        command: wakeUp ? 'WakeUp' : 'TurnOff',
        sessionId: util.generateRandomUUID(),
        sourceId: 'com.microsoft.smartglass',
        parameters: [],
        linkedXboxId: consoleId
      };
      const payload = JSON.stringify(bodyObj);
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: payload,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 20000
      };
      const resp = await req.request('https://xccs.xboxlive.com/commands', options);
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        const bodyStr = typeof resp.result === 'string' ? resp.result : '';
        throw new Error(`远程电源指令失败 (HTTP ${resp.responseCode})：${bodyStr.substring(0, 140)}`);
      }
    } catch (error) {
      throw new Error(error instanceof Error ? error.message : '远程电源指令发送失败');
    } finally {
      req.destroy();
    }
  }

  static async fetchGamertag(webToken: XstsTokenData): Promise<string> {
    if (webToken.xid.length === 0) {
      return '';
    }
    const url = `https://profile.xboxlive.com/users/xuid(${webToken.xid})/profile/settings?settings=Gamertag`;
    const req = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'Authorization': formatXblAuthHeader(webToken),
        'x-xbl-contract-version': '2'
      };
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 15000
      };
      const resp = await req.request(url, options);
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        return '';
      }
      const bodyStr = typeof resp.result === 'string' ? resp.result : '';
      const json = JsonHelper.parseObject(bodyStr);
      const users = JsonHelper.getObjectArray(json, 'profileUsers');
      if (users.length === 0) {
        return '';
      }
      const settings = JsonHelper.getObjectArray(users[0], 'settings');
      for (let i = 0; i < settings.length; i++) {
        if (JsonHelper.getString(settings[i], 'id') === 'Gamertag') {
          return JsonHelper.getString(settings[i], 'value');
        }
      }
      return '';
    } catch (_) {
      return '';
    } finally {
      req.destroy();
    }
  }
}
