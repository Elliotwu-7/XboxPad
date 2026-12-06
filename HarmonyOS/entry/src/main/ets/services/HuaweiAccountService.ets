import { authentication, loginComponentManager } from '@kit.AccountKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { HuaweiAccountProfile } from '../model/XboxModels';
import { JsonHelper } from '../common/JsonHelper';

const LOG_DOMAIN: number = 0x3215;
const LOG_TAG: string = 'HuaweiAccountSvc';

export class HuaweiAccountService {
  private textDecoder: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });

  /**
   * Sign in with HUAWEI ID via @kit.AccountKit.
   * - `forceLogin = false`: silent sign-in on app startup (no UI popup if not signed into OS HUAWEI ID)
   * - `forceLogin = true`: interactive HUAWEI ID login sheet
   */
  async signIn(context: common.UIAbilityContext, forceLogin: boolean): Promise<HuaweiAccountProfile> {
    const provider = new authentication.HuaweiIDProvider();
    const loginRequest = provider.createLoginWithHuaweiIDRequest();
    loginRequest.forceLogin = forceLogin;
    loginRequest.idTokenSignAlgorithm = authentication.IdTokenSignAlgorithm.PS256;
    const expectedState = util.generateRandomUUID();
    loginRequest.state = expectedState;

    try {
      // Silent sign-in uses parameterless AuthenticationController();
      // interactive sign-in requires the raw UIAbilityContext (never an AppStorage Proxy).
      const controller = forceLogin
        ? new authentication.AuthenticationController(context)
        : new authentication.AuthenticationController();
      const rawResponse = await controller.executeRequest(loginRequest);
      const response = rawResponse as authentication.LoginWithHuaweiIDResponse;

      const respState: string = response.state ?? '';
      if (respState.length > 0 && respState !== expectedState) {
        throw new Error('华为账号安全校验失败（state 不匹配）');
      }

      const credential = response.data;
      if (!credential) {
        throw new Error('华为账号未返回有效凭证');
      }

      return this.buildProfileFromCredential(
        credential.unionID ?? '',
        credential.openID ?? '',
        credential.idToken ?? ''
      );
    } catch (error) {
      const err = error as BusinessError;
      const code = err.code ?? -1;
      const msg = err.message ?? '华为账号登录失败';
      hilog.error(LOG_DOMAIN, LOG_TAG, 'HUAWEI ID login error code=%{public}d msg=%{public}s', code, msg);
      throw new Error(this.formatAccountError(code, msg));
    }
  }

  /**
   * Builds a HuaweiAccountProfile from an official LoginWithHuaweiIDButton callback credential.
   */
  profileFromButtonCredential(credential: loginComponentManager.HuaweiIDCredential): HuaweiAccountProfile {
    return this.buildProfileFromCredential(
      credential.unionID ?? '',
      credential.openID ?? '',
      credential.idToken ?? ''
    );
  }

  formatError(error: BusinessError): string {
    const code = error.code ?? -1;
    const msg = error.message ?? '华为账号登录失败';
    hilog.error(LOG_DOMAIN, LOG_TAG, 'HUAWEI ID button error code=%{public}d msg=%{public}s', code, msg);
    return this.formatAccountError(code, msg);
  }

  private buildProfileFromCredential(unionId: string, openId: string, idToken: string): HuaweiAccountProfile {
    if (unionId.length === 0 && openId.length === 0) {
      throw new Error('华为账号返回空的 UnionID / OpenID');
    }

    let displayName = '华为账号用户';
    let avatarUri = '';

    const claims = this.decodeJwtPayload(idToken);
    if (claims) {
      const nameFromToken = JsonHelper.getString(claims, 'display_name') ||
        JsonHelper.getString(claims, 'nickname') ||
        JsonHelper.getString(claims, 'name');
      if (nameFromToken.length > 0) {
        displayName = nameFromToken;
      }
      avatarUri = JsonHelper.getString(claims, 'picture');
    }

    const profile: HuaweiAccountProfile = {
      unionId: unionId.length > 0 ? unionId : openId,
      openId: openId,
      displayName: displayName,
      avatarUri: avatarUri,
      signedInAtMs: Date.now()
    };

    hilog.info(LOG_DOMAIN, LOG_TAG, 'HUAWEI ID login succeeded unionIdLen=%{public}d', profile.unionId.length);
    return profile;
  }

  private decodeJwtPayload(jwt: string): Record<string, Object> | null {
    if (jwt.length === 0) {
      return null;
    }
    const parts = jwt.split('.');
    if (parts.length < 2) {
      return null;
    }
    try {
      let b64 = parts[1].replace(/-/g, '+').replace(/_/g, '/');
      const pad = b64.length % 4;
      if (pad === 2) {
        b64 += '==';
      } else if (pad === 3) {
        b64 += '=';
      }
      const helper = new util.Base64Helper();
      const bytes = helper.decodeSync(b64);
      const jsonStr = this.textDecoder.decodeToString(bytes);
      return JsonHelper.parseObject(jsonStr);
    } catch (_) {
      return null;
    }
  }

  private formatAccountError(code: number, fallback: string): string {
    // Common HarmonyOS Account Kit error codes
    if (code === 1001502001) {
      return '当前设备未登录华为账号，请先在系统设置中登录华为账号。';
    }
    if (code === 1001502012) {
      return '已取消华为账号授权登录。';
    }
    if (code === 1001502005) {
      return '网络连接异常，请检查网络后重试华为账号登录。';
    }
    if (code === 1001500001 || code === 1001502009) {
      return '应用签名证书或 AGC Client ID 尚未配置完成，请在 DevEco Studio 中配置与 AGC 一致的签名后重试。';
    }
    return `华为账号登录失败 (${code})：${fallback}`;
  }
}
