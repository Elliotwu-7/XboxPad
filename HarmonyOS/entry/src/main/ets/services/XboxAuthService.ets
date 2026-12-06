import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  AuthSessionSnapshot,
  DeviceCodeInfo,
  OAuthUserToken,
  StreamingRegion,
  StreamingTokenBundle,
  XstsTokenData,
  isOAuthTokenValid,
  isStreamingBundleValid,
  isXstsTokenValid
} from '../model/XboxModels';
import { JsonHelper, JsonObject } from '../common/JsonHelper';
import { SecureSyncStore } from './SecureSyncStore';

const LOG_DOMAIN: number = 0x3216;
const LOG_TAG: string = 'XboxAuthSvc';

const XBOX_CLIENT_ID: string = '1f907974-e22b-4810-a9de-d9647380c97e';
const XBOX_SCOPE: string = 'xboxlive.signin openid profile offline_access';
const TRANSFER_SCOPE: string = 'service::http://Passport.NET/purpose::PURPOSE_XBOX_CLOUD_CONSOLE_TRANSFER_TOKEN';

interface HttpResult {
  status: number;
  body: string;
}

interface XblAuthProperties {
  AuthMethod: string;
  RpsTicket: string;
  SiteName: string;
}

interface XblAuthBody {
  Properties: XblAuthProperties;
  RelyingParty: string;
  TokenType: string;
}

interface XstsAuthProperties {
  SandboxId: string;
  UserTokens: Array<string>;
}

interface XstsAuthBody {
  Properties: XstsAuthProperties;
  RelyingParty: string;
  TokenType: string;
}

interface StreamingLoginBody {
  token: string;
  offeringId: string;
}

export class XboxAuthService {
  private store: SecureSyncStore;
  private cachedUserToken: OAuthUserToken | null = null;
  private cachedXblUserToken: XstsTokenData | null = null;
  private cachedSnapshot: AuthSessionSnapshot | null = null;
  private activeUnionId: string = '';
  private cloudSyncEnabled: boolean = true;
  private lastCloudAuthError: string = '';
  private pollingCancelled: boolean = false;

  constructor(store: SecureSyncStore) {
    this.store = store;
    this.cachedSnapshot = store.loadSessionSnapshot();
  }

  getLastCloudAuthError(): string {
    return this.lastCloudAuthError;
  }

  setSyncContext(unionId: string, cloudSyncEnabled: boolean): void {
    this.activeUnionId = unionId;
    this.cloudSyncEnabled = cloudSyncEnabled;
  }

  cancelDeviceCodePolling(): void {
    this.pollingCancelled = true;
  }

  async loadStoredToken(unionId: string = this.activeUnionId): Promise<OAuthUserToken | null> {
    this.activeUnionId = unionId;
    const loaded = await this.store.loadOAuthToken(unionId);
    if (loaded) {
      this.cachedUserToken = loaded;
    }
    return this.cachedUserToken;
  }

  hasCachedLogin(): boolean {
    return this.cachedUserToken !== null && this.cachedUserToken.refreshToken.length > 0;
  }

  exportUserToken(): OAuthUserToken | null {
    return this.cachedUserToken;
  }

  async importUserToken(token: OAuthUserToken, syncToHuawei: boolean = this.cloudSyncEnabled): Promise<void> {
    this.cachedUserToken = token;
    this.cachedXblUserToken = null;
    this.cachedSnapshot = null;
    this.store.saveSessionSnapshot(null);
    await this.store.saveOAuthToken(token, syncToHuawei, this.activeUnionId);
  }

  async logout(): Promise<void> {
    this.cachedUserToken = null;
    this.cachedXblUserToken = null;
    this.cachedSnapshot = null;
    this.lastCloudAuthError = '';
    await this.store.clearXboxCredentials(this.activeUnionId);
  }

  // --- Step 1: Microsoft OAuth2 Device Code Login ---

  async requestDeviceCode(forceRegionIP: string = ''): Promise<DeviceCodeInfo> {
    const formPairs: Array<Array<string>> = [
      ['client_id', XBOX_CLIENT_ID],
      ['scope', XBOX_SCOPE]
    ];
    const resp = await this.sendFormPost(
      'https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode',
      this.encodeForm(formPairs),
      forceRegionIP
    );
    const json = JsonHelper.parseObject(resp.body);
    if (!json) {
      throw new Error('认证返回数据格式异常（devicecode）');
    }
    const deviceCode = JsonHelper.getString(json, 'device_code');
    const userCode = JsonHelper.getString(json, 'user_code');
    const verificationUri = JsonHelper.getString(json, 'verification_uri', 'https://www.microsoft.com/link');
    if (deviceCode.length === 0 || userCode.length === 0) {
      throw new Error('未获取到设备登录码，请检查网络后重试。');
    }
    const info: DeviceCodeInfo = {
      deviceCode: deviceCode,
      userCode: userCode,
      verificationUri: verificationUri,
      expiresIn: JsonHelper.getNumber(json, 'expires_in', 900),
      interval: Math.max(JsonHelper.getNumber(json, 'interval', 5), 2),
      message: JsonHelper.getString(json, 'message')
    };
    return info;
  }

  async pollForDeviceCodeToken(info: DeviceCodeInfo, forceRegionIP: string = ''): Promise<OAuthUserToken> {
    this.pollingCancelled = false;
    const deadlineMs = Date.now() + info.expiresIn * 1000;
    let pollIntervalMs = Math.max(info.interval, 2) * 1000;

    while (Date.now() < deadlineMs) {
      if (this.pollingCancelled) {
        throw new Error('已取消登录。');
      }

      const formPairs: Array<Array<string>> = [
        ['grant_type', 'urn:ietf:params:oauth:grant-type:device_code'],
        ['client_id', XBOX_CLIENT_ID],
        ['device_code', info.deviceCode]
      ];
      const emptyHeaders: Record<string, string> = {};
      const resp = await this.rawPost(
        'https://login.microsoftonline.com/consumers/oauth2/v2.0/token',
        'application/x-www-form-urlencoded',
        this.encodeForm(formPairs),
        emptyHeaders,
        forceRegionIP
      );

      const json = JsonHelper.parseObject(resp.body);
      if (resp.status >= 200 && resp.status < 300 && json) {
        const accessToken = JsonHelper.getString(json, 'access_token');
        const refreshToken = JsonHelper.getString(json, 'refresh_token');
        if (accessToken.length > 0 && refreshToken.length > 0) {
          const expiresIn = JsonHelper.getNumber(json, 'expires_in', 3600);
          const token: OAuthUserToken = {
            accessToken: accessToken,
            refreshToken: refreshToken,
            scope: JsonHelper.getString(json, 'scope', XBOX_SCOPE),
            expiresAtMs: Date.now() + expiresIn * 1000
          };
          await this.importUserToken(token, this.cloudSyncEnabled);
          return token;
        }
      }

      const errCode = JsonHelper.getString(json, 'error');
      if (errCode === 'authorization_pending') {
        // Keep polling
      } else if (errCode === 'slow_down') {
        pollIntervalMs += 2000;
      } else if (errCode === 'expired_token') {
        throw new Error('设备登录码已过期，请重新获取。');
      } else if (errCode === 'access_denied') {
        throw new Error('登录授权已被取消。');
      } else if (errCode.length > 0) {
        const desc = JsonHelper.getString(json, 'error_description', errCode);
        throw new Error(`认证请求失败 (HTTP ${resp.status})：${desc}`);
      }

      await this.sleepMs(pollIntervalMs);
    }

    throw new Error('设备登录码已过期，请重新获取。');
  }

  // --- Step 2: Token Refresh & Xbox Streaming Credentials ---

  async getValidSessionSnapshot(
    forceRefresh: boolean = false,
    forceRegionIP: string = '',
    requireCloud: boolean = false
  ): Promise<AuthSessionSnapshot> {
    if (
      !forceRefresh &&
      this.cachedSnapshot !== null &&
      isStreamingBundleValid(this.cachedSnapshot.xHomeToken) &&
      isXstsTokenValid(this.cachedSnapshot.webToken) &&
      (!requireCloud || isStreamingBundleValid(this.cachedSnapshot.xCloudToken))
    ) {
      return this.cachedSnapshot;
    }

    const xblUser = await this.authenticateXboxUser(forceRegionIP);
    const webToken = await this.authorizeXsts(xblUser.token, 'http://xboxlive.com', forceRegionIP);
    const gssvToken = await this.authorizeXsts(xblUser.token, 'http://gssv.xboxlive.com/', forceRegionIP);

    const xHomeToken = await this.fetchStreamingToken(gssvToken.token, 'xhome', forceRegionIP);
    const xCloudToken = await this.fetchCloudTokenWithFallback(gssvToken.token, forceRegionIP);

    const snapshot: AuthSessionSnapshot = {
      xHomeToken: xHomeToken,
      xCloudToken: xCloudToken,
      webToken: webToken
    };
    this.cachedSnapshot = snapshot;
    this.store.saveSessionSnapshot(snapshot);
    return snapshot;
  }

  async fetchConnectTransferToken(forceRegionIP: string = ''): Promise<string> {
    await this.getOrRefreshUserToken(forceRegionIP);
    if (!this.cachedUserToken || this.cachedUserToken.refreshToken.length === 0) {
      throw new Error('未找到微软登录凭证，请重新登录。');
    }
    const formPairs: Array<Array<string>> = [
      ['client_id', XBOX_CLIENT_ID],
      ['scope', TRANSFER_SCOPE],
      ['grant_type', 'refresh_token'],
      ['refresh_token', this.cachedUserToken.refreshToken]
    ];
    const resp = await this.sendFormPost(
      'https://login.live.com/oauth20_token.srf',
      this.encodeForm(formPairs),
      forceRegionIP
    );
    const json = JsonHelper.parseObject(resp.body);
    const lpt = JsonHelper.getString(json, 'access_token');
    if (lpt.length === 0) {
      throw new Error('获取 Xbox 串流连接授权令牌 (LPT) 失败。');
    }
    return lpt;
  }

  private async fetchCloudTokenWithFallback(
    gssvToken: string,
    preferredRegionIP: string
  ): Promise<StreamingTokenBundle | null> {
    this.lastCloudAuthError = '';
    const candidateIPs: Array<string> = preferredRegionIP.length === 0
      ? ['', '133.130.100.1', '211.233.10.1', '4.2.2.2']
      : [preferredRegionIP];
    const offerings: Array<string> = ['xgpuweb', 'xgpuwebf2p'];

    let lastErr = '';
    for (let oi = 0; oi < offerings.length; oi++) {
      for (let ii = 0; ii < candidateIPs.length; ii++) {
        try {
          const bundle = await this.fetchStreamingToken(gssvToken, offerings[oi], candidateIPs[ii]);
          if (bundle.regions.length > 0 || bundle.gsToken.length > 0) {
            this.lastCloudAuthError = '';
            return bundle;
          }
        } catch (error) {
          lastErr = error instanceof Error ? error.message : String(error);
        }
      }
    }
    this.lastCloudAuthError = lastErr;
    return null;
  }

  private async getOrRefreshUserToken(forceRegionIP: string): Promise<string> {
    if (this.cachedUserToken === null) {
      await this.loadStoredToken(this.activeUnionId);
    }
    if (this.cachedUserToken !== null && isOAuthTokenValid(this.cachedUserToken)) {
      return this.cachedUserToken.accessToken;
    }
    const refreshed = await this.refreshUserToken(forceRegionIP);
    return refreshed.accessToken;
  }

  private async refreshUserToken(forceRegionIP: string): Promise<OAuthUserToken> {
    if (!this.cachedUserToken || this.cachedUserToken.refreshToken.length === 0) {
      throw new Error('未找到微软登录凭证，请重新登录。');
    }
    const formPairs: Array<Array<string>> = [
      ['client_id', XBOX_CLIENT_ID],
      ['grant_type', 'refresh_token'],
      ['refresh_token', this.cachedUserToken.refreshToken],
      ['scope', XBOX_SCOPE]
    ];
    const resp = await this.sendFormPost(
      'https://login.microsoftonline.com/consumers/oauth2/v2.0/token',
      this.encodeForm(formPairs),
      forceRegionIP
    );
    const json = JsonHelper.parseObject(resp.body);
    const accessToken = JsonHelper.getString(json, 'access_token');
    if (accessToken.length === 0) {
      throw new Error('刷新微软令牌失败：响应缺少 access_token');
    }
    const nextRefresh = JsonHelper.getString(json, 'refresh_token', this.cachedUserToken.refreshToken);
    const expiresIn = JsonHelper.getNumber(json, 'expires_in', 3600);
    const refreshed: OAuthUserToken = {
      accessToken: accessToken,
      refreshToken: nextRefresh,
      scope: JsonHelper.getString(json, 'scope', XBOX_SCOPE),
      expiresAtMs: Date.now() + expiresIn * 1000
    };
    this.cachedUserToken = refreshed;
    await this.store.saveOAuthToken(refreshed, this.cloudSyncEnabled, this.activeUnionId);
    return refreshed;
  }

  private async authenticateXboxUser(forceRegionIP: string): Promise<XstsTokenData> {
    if (this.cachedXblUserToken !== null && isXstsTokenValid(this.cachedXblUserToken)) {
      return this.cachedXblUserToken;
    }
    const accessToken = await this.getOrRefreshUserToken(forceRegionIP);
    const bodyObj: XblAuthBody = {
      Properties: {
        AuthMethod: 'RPS',
        RpsTicket: `d=${accessToken}`,
        SiteName: 'user.auth.xboxlive.com'
      },
      RelyingParty: 'http://auth.xboxlive.com',
      TokenType: 'JWT'
    };
    const payload = JSON.stringify(bodyObj);
    const extraHeaders: Record<string, string> = {
      'x-xbl-contract-version': '1',
      'Cache-Control': 'no-cache',
      'Origin': 'https://www.xbox.com',
      'Referer': 'https://www.xbox.com/'
    };
    const resp = await this.sendJsonPost(
      'https://user.auth.xboxlive.com/user/authenticate',
      payload,
      extraHeaders,
      forceRegionIP
    );
    const token = this.parseXstsToken(resp.body);
    this.cachedXblUserToken = token;
    return token;
  }

  private async authorizeXsts(
    xblUserToken: string,
    relyingParty: string,
    forceRegionIP: string
  ): Promise<XstsTokenData> {
    const bodyObj: XstsAuthBody = {
      Properties: {
        SandboxId: 'RETAIL',
        UserTokens: [xblUserToken]
      },
      RelyingParty: relyingParty,
      TokenType: 'JWT'
    };
    const payload = JSON.stringify(bodyObj);
    const extraHeaders: Record<string, string> = {
      'x-xbl-contract-version': '1',
      'Cache-Control': 'no-cache',
      'Origin': 'https://www.xbox.com',
      'Referer': 'https://www.xbox.com/',
      'Accept': '*/*',
      'ms-cv': '0',
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'
    };
    const resp = await this.sendJsonPost(
      'https://xsts.auth.xboxlive.com/xsts/authorize',
      payload,
      extraHeaders,
      forceRegionIP
    );
    return this.parseXstsToken(resp.body);
  }

  private async fetchStreamingToken(
    gssvToken: string,
    offering: string,
    forceRegionIP: string
  ): Promise<StreamingTokenBundle> {
    const bodyObj: StreamingLoginBody = {
      token: gssvToken,
      offeringId: offering
    };
    const payload = JSON.stringify(bodyObj);
    const extraHeaders: Record<string, string> = {
      'Cache-Control': 'no-store, must-revalidate, no-cache',
      'x-gssv-client': 'XboxComBrowser'
    };
    const resp = await this.sendJsonPost(
      `https://${offering}.gssv-play-prod.xboxlive.com/v2/login/user`,
      payload,
      extraHeaders,
      forceRegionIP
    );
    const json = JsonHelper.parseObject(resp.body);
    const gsToken = JsonHelper.getString(json, 'gsToken');
    if (gsToken.length === 0) {
      throw new Error(`未获取到 ${offering} 串流凭证`);
    }

    const market = JsonHelper.getString(json, 'market', 'US');
    const duration = JsonHelper.getNumber(json, 'durationInSeconds', 14400);
    const regions: Array<StreamingRegion> = [];
    const settingsObj = JsonHelper.getObject(json, 'offeringSettings');
    const rawRegions = JsonHelper.getObjectArray(settingsObj, 'regions');
    for (let i = 0; i < rawRegions.length; i++) {
      const item: JsonObject = rawRegions[i];
      const name = JsonHelper.getString(item, 'name');
      const baseUri = JsonHelper.getString(item, 'baseUri');
      if (name.length > 0 && baseUri.length > 0) {
        const reg: StreamingRegion = {
          name: name,
          baseUri: baseUri,
          isDefault: JsonHelper.getBoolean(item, 'isDefault', false)
        };
        regions.push(reg);
      }
    }

    const bundle: StreamingTokenBundle = {
      gsToken: gsToken,
      market: market,
      durationInSeconds: duration,
      createdAtMs: Date.now(),
      regions: regions,
      offering: offering,
      resolvedRegionIP: forceRegionIP
    };
    return bundle;
  }

  private parseXstsToken(body: string): XstsTokenData {
    const json = JsonHelper.parseObject(body);
    const token = JsonHelper.getString(json, 'Token');
    if (token.length === 0) {
      throw new Error('XSTS 授权返回缺少 Token');
    }
    let uhs = '';
    let xid = '';
    const claims = JsonHelper.getObject(json, 'DisplayClaims');
    const xui = JsonHelper.getObjectArray(claims, 'xui');
    if (xui.length > 0) {
      uhs = JsonHelper.getString(xui[0], 'uhs');
      xid = JsonHelper.getString(xui[0], 'xid');
    }
    let notAfterMs = 0;
    const notAfterStr = JsonHelper.getString(json, 'NotAfter');
    if (notAfterStr.length > 0) {
      const parsed = Date.parse(notAfterStr);
      if (!Number.isNaN(parsed)) {
        notAfterMs = parsed;
      }
    }
    const result: XstsTokenData = {
      token: token,
      uhs: uhs,
      xid: xid,
      notAfterMs: notAfterMs
    };
    return result;
  }

  private encodeForm(pairs: Array<Array<string>>): string {
    const parts: Array<string> = [];
    for (let i = 0; i < pairs.length; i++) {
      const k = encodeURIComponent(pairs[i][0]);
      const v = encodeURIComponent(pairs[i][1]);
      parts.push(`${k}=${v}`);
    }
    return parts.join('&');
  }

  private async sendFormPost(url: string, body: string, forceRegionIP: string): Promise<HttpResult> {
    const res = await this.rawPost(url, 'application/x-www-form-urlencoded', body, {
      'Cache-Control': 'no-store, must-revalidate, no-cache'
    }, forceRegionIP);
    if (res.status < 200 || res.status >= 300) {
      throw new Error(`认证请求失败 (HTTP ${res.status})：${res.body.substring(0, 200)}`);
    }
    return res;
  }

  private async sendJsonPost(
    url: string,
    jsonBody: string,
    extraHeaders: Record<string, string>,
    forceRegionIP: string
  ): Promise<HttpResult> {
    const res = await this.rawPost(url, 'application/json', jsonBody, extraHeaders, forceRegionIP);
    if (res.status < 200 || res.status >= 300) {
      throw new Error(`认证请求失败 (HTTP ${res.status})：${res.body.substring(0, 200)}`);
    }
    return res;
  }

  private async rawPost(
    url: string,
    contentType: string,
    body: string,
    extraHeaders: Record<string, string>,
    forceRegionIP: string
  ): Promise<HttpResult> {
    const headers: Record<string, string> = {};
    headers['Content-Type'] = contentType;
    const keys = Object.keys(extraHeaders);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      headers[k] = extraHeaders[k];
    }
    if (forceRegionIP.length > 0) {
      headers['X-Forwarded-For'] = forceRegionIP;
    }

    const req = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: body,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 18000,
        readTimeout: 25000
      };
      const resp = await req.request(url, options);
      const bodyStr = typeof resp.result === 'string' ? resp.result : JSON.stringify(resp.result);
      const result: HttpResult = {
        status: resp.responseCode,
        body: bodyStr
      };
      return result;
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'HTTP POST %{public}s error', url);
      throw new Error(error instanceof Error ? error.message : '网络请求异常');
    } finally {
      req.destroy();
    }
  }

  private sleepMs(ms: number): Promise<void> {
    return new Promise<void>((resolve) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }
}
