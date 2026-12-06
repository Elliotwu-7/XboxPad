import { common } from '@kit.AbilityKit';
import { loginComponentManager } from '@kit.AccountKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  AppSettings,
  AuthSessionSnapshot,
  CloudGame,
  DeviceCodeInfo,
  HardwareCapabilitiesInfo,
  HuaweiAccountProfile,
  RelayNodeProbe,
  StreamTarget,
  XboxConsole,
  resolveStreamingBaseUri
} from '../model/XboxModels';
import { SecureSyncStore } from '../services/SecureSyncStore';
import { HuaweiAccountService } from '../services/HuaweiAccountService';
import { XboxAuthService } from '../services/XboxAuthService';
import { XboxHomeApi } from '../services/XboxHomeApi';
import { XboxCloudApi } from '../services/XboxCloudApi';
import { InputController } from '../services/InputController';
import { PhysicalGamepadService } from '../services/PhysicalGamepadService';
import { StreamSessionManager } from '../services/StreamSessionManager';

const LOG_DOMAIN: number = 0x3218;
const LOG_TAG: string = 'AppStore';

export type StoreListener = () => void;

/**
 * Central application state & coordinator shared across PC (2in1), Tablet, and Phone views.
 * Manages:
 * - HUAWEI ID Account Kit authentication & cross-device Asset Store sync
 * - Microsoft Xbox OAuth2 Device Code authentication
 * - Xbox Home consoles & Remote Wake/Power
 * - xCloud cloud games catalog & cross-region acceleration
 * - Active streaming session handoff
 */
export class AppStore {
  private static instance: AppStore | null = null;

  readonly store: SecureSyncStore = new SecureSyncStore();
  readonly huaweiAccountService: HuaweiAccountService = new HuaweiAccountService();
  readonly xboxAuthService: XboxAuthService;
  readonly physicalGamepadService: PhysicalGamepadService = new PhysicalGamepadService();
  readonly inputController: InputController = new InputController();
  readonly streamManager: StreamSessionManager;

  huaweiProfile: HuaweiAccountProfile | null = null;
  isHuaweiSigningIn: boolean = false;
  isSyncingCloud: boolean = false;
  lastSyncAtMs: number = 0;
  syncStatusMessage: string = '';

  isXboxSignedIn: boolean = false;
  isLoadingData: boolean = false;
  isRequestingDeviceCode: boolean = false;
  deviceCodeInfo: DeviceCodeInfo | null = null;
  gamertag: string = '';

  consoles: Array<XboxConsole> = [];
  cloudGames: Array<CloudGame> = [];
  cloudAuthWarning: string = '';
  errorMessage: string = '';
  toastMessage: string = '';

  settings: AppSettings = new AppSettings();
  hardwareCaps: HardwareCapabilitiesInfo = {
    hwDecoderAvailable: false,
    hwLowLatencySupported: false,
    hwDecoderName: '',
    gpuVendor: '',
    gpuRenderer: '',
    gpuVersion: '',
    gles3Available: true,
    floatFlowSupported: false,
    xengineSpatialAvailable: false,
    hmsFrameGenAvailable: false,
    vpeDetailEnhancerAvailable: false,
    nativeVSyncAvailable: true,
    displayRefreshHz: 60
  };
  relayNodes: Array<RelayNodeProbe> = [];
  isProbingRelays: boolean = false;
  activeStreamTarget: StreamTarget | null = null;

  private abilityContext: common.UIAbilityContext | null = null;
  private initialized: boolean = false;
  private listeners: Set<StoreListener> = new Set<StoreListener>();

  setAbilityContext(context: common.UIAbilityContext): void {
    this.abilityContext = context;
  }

  getAbilityContext(): common.UIAbilityContext | null {
    return this.abilityContext;
  }

  private constructor() {
    this.xboxAuthService = new XboxAuthService(this.store);
    this.inputController.bindPhysicalGamepadService(this.physicalGamepadService);
    this.streamManager = new StreamSessionManager(this.xboxAuthService, this.inputController);
  }

  static getInstance(): AppStore {
    if (AppStore.instance === null) {
      AppStore.instance = new AppStore();
    }
    return AppStore.instance;
  }

  subscribe(listener: StoreListener): void {
    this.listeners.add(listener);
  }

  unsubscribe(listener: StoreListener): void {
    this.listeners.delete(listener);
  }

  private emit(): void {
    this.listeners.forEach((cb: StoreListener) => {
      cb();
    });
  }

  showToast(message: string): void {
    this.toastMessage = message;
    this.emit();
  }

  clearError(): void {
    this.errorMessage = '';
    this.emit();
  }

  async initialize(context: common.UIAbilityContext): Promise<void> {
    this.abilityContext = context;
    if (this.initialized) {
      return;
    }
    this.initialized = true;
    this.store.init(context);
    this.settings = this.store.loadSettings();
    this.inputController.updateSettings(this.settings);
    this.physicalGamepadService.start();
    this.hardwareCaps = StreamSessionManager.getHardwareCapabilities();
    this.streamManager.applyVideoEnhancement(this.settings);
    this.refreshRelayNodes(false);
    this.huaweiProfile = this.store.loadHuaweiProfile();
    this.gamertag = this.store.loadGamertag();
    this.lastSyncAtMs = this.store.loadLastSyncMs();

    const unionId = this.huaweiProfile ? this.huaweiProfile.unionId : '';
    this.xboxAuthService.setSyncContext(unionId, this.settings.huaweiCloudSyncEnabled);

    // Try silent HUAWEI ID login on launch to keep multi-device identity fresh
    if (this.settings.huaweiCloudSyncEnabled) {
      try {
        const silentProfile = await this.huaweiAccountService.signIn(context, false);
        this.huaweiProfile = silentProfile;
        this.store.saveHuaweiProfile(silentProfile);
        this.xboxAuthService.setSyncContext(silentProfile.unionId, this.settings.huaweiCloudSyncEnabled);
      } catch (_) {
        // Normal when device has not signed in or user hasn't authorized yet
      }
    }

    // Load locally stored or Huawei Trusted-Account synced Xbox token
    const activeUnion = this.huaweiProfile ? this.huaweiProfile.unionId : '';
    const token = await this.xboxAuthService.loadStoredToken(activeUnion);
    if (token) {
      this.isXboxSignedIn = true;
      this.emit();
      await this.refreshAll(false);
    } else if (this.huaweiProfile && this.settings.huaweiCloudSyncEnabled) {
      // Auto-pull synced Xbox login bundle from Huawei Account Trusted Asset Store
      await this.pullFromHuaweiSync(true);
    } else {
      this.emit();
    }
  }

  // --- HUAWEI ID Sign-In & Multi-Device Sync ---

  async signInWithHuaweiId(context: common.UIAbilityContext): Promise<void> {
    if (this.isHuaweiSigningIn) {
      return;
    }
    this.isHuaweiSigningIn = true;
    this.errorMessage = '';
    this.emit();

    try {
      const profile = await this.huaweiAccountService.signIn(context, true);
      await this.applyHuaweiProfileSignedIn(profile);
    } catch (error) {
      this.errorMessage = error instanceof Error ? error.message : '华为账号登录失败';
    } finally {
      this.isHuaweiSigningIn = false;
      this.emit();
    }
  }

  async completeHuaweiIdButtonLogin(
    err: BusinessError | undefined,
    credential: loginComponentManager.HuaweiIDCredential | undefined
  ): Promise<void> {
    if (err) {
      // User cancellation (1001502012) should not show an alarming red error banner
      if (err.code === 1001502012) {
        this.showToast('已取消华为账号登录');
      } else {
        this.errorMessage = this.huaweiAccountService.formatError(err);
        this.emit();
      }
      return;
    }
    if (!credential) {
      this.errorMessage = '华为账号未返回有效凭证';
      this.emit();
      return;
    }
    this.isHuaweiSigningIn = true;
    this.errorMessage = '';
    this.emit();
    try {
      const profile = this.huaweiAccountService.profileFromButtonCredential(credential);
      await this.applyHuaweiProfileSignedIn(profile);
    } catch (error) {
      this.errorMessage = error instanceof Error ? error.message : '华为账号登录失败';
    } finally {
      this.isHuaweiSigningIn = false;
      this.emit();
    }
  }

  private async applyHuaweiProfileSignedIn(profile: HuaweiAccountProfile): Promise<void> {
    this.huaweiProfile = profile;
    this.store.saveHuaweiProfile(profile);
    this.xboxAuthService.setSyncContext(profile.unionId, this.settings.huaweiCloudSyncEnabled);
    this.syncStatusMessage = `已登录：${profile.displayName}`;
    this.emit();

    // Synchronize bidirectional login state automatically
    if (this.isXboxSignedIn) {
      await this.pushToHuaweiSync();
    } else {
      const restored = await this.pullFromHuaweiSync(false);
      if (!restored) {
        this.showToast('华为账号已绑定，完成微软登录后将自动跨端同步');
      }
    }
  }

  signOutHuaweiId(): void {
    this.huaweiProfile = null;
    this.store.saveHuaweiProfile(null);
    this.xboxAuthService.setSyncContext('', false);
    this.syncStatusMessage = '已退出华为账号绑定（本地微软登录保留）';
    this.emit();
  }

  async pushToHuaweiSync(): Promise<boolean> {
    if (!this.huaweiProfile) {
      this.showToast('请先登录华为账号再同步登录信息');
      return false;
    }
    this.isSyncingCloud = true;
    this.emit();
    try {
      const token = this.xboxAuthService.exportUserToken();
      const res = await this.store.pushTrustedSyncBundle(
        this.huaweiProfile.unionId,
        token,
        this.gamertag,
        this.settings
      );
      if (res.ok) {
        this.lastSyncAtMs = Date.now();
        if (res.trustedCloudSynced) {
          this.syncStatusMessage = '已通过华为可信资产加密同步至同账号设备';
          this.showToast('登录信息与加速配置已同步至华为云端');
        } else {
          this.syncStatusMessage = '已加密写入本机资产库（真机登录华为云空间后自动跨端同步）';
          this.showToast('已保存至系统加密资产库');
        }
      } else {
        this.syncStatusMessage = `同步失败 (错误码 ${res.errorCode})，请确认系统设置已登录华为账号`;
        this.showToast(`同步失败 (${res.errorCode})`);
      }
      return res.ok;
    } finally {
      this.isSyncingCloud = false;
      this.emit();
    }
  }

  async pullFromHuaweiSync(silent: boolean): Promise<boolean> {
    const unionId = this.huaweiProfile ? this.huaweiProfile.unionId : '';
    if (unionId.length === 0) {
      if (!silent) {
        this.showToast('请先登录华为账号');
      }
      return false;
    }
    this.isSyncingCloud = true;
    this.emit();
    try {
      const bundle = await this.store.pullTrustedSyncBundle(unionId);
      if (!bundle) {
        if (!silent) {
          this.syncStatusMessage = '云端暂无可同步的 Xbox 登录信息';
          this.showToast('云端暂无已同步的 Xbox 登录记录');
        }
        return false;
      }

      if (bundle.gamertag.length > 0) {
        this.gamertag = bundle.gamertag;
        this.store.saveGamertag(bundle.gamertag);
      }

      // Apply synced acceleration & quality preferences
      const updated = this.settings.clone();
      if (bundle.customIceUrl.length > 0) {
        updated.customIceUrl = bundle.customIceUrl;
        updated.customIceUser = bundle.customIceUser;
        updated.customIcePass = bundle.customIcePass;
      }
      if (bundle.forceRegionIP.length > 0) {
        updated.forceRegionIP = bundle.forceRegionIP;
      }
      if (bundle.resolution > 0) {
        updated.resolution = bundle.resolution;
      }
      if (bundle.latencyProfileMs > 0) {
        updated.latencyProfileMs = bundle.latencyProfileMs;
      }
      updated.customMaxBitrateMbps = bundle.customMaxBitrateMbps;
      if (bundle.favoriteGameIds.length > 0) {
        updated.favoriteGameIds = bundle.favoriteGameIds.slice();
      }
      this.settings = updated;
      this.store.saveSettings(updated);

      if (bundle.oauthToken && bundle.oauthToken.refreshToken.length > 0) {
        await this.xboxAuthService.importUserToken(bundle.oauthToken, true);
        this.isXboxSignedIn = true;
        this.lastSyncAtMs = Date.now();
        this.store.saveLastSyncMs(this.lastSyncAtMs);
        this.syncStatusMessage = `已从「${bundle.sourceDevice}」恢复 Xbox 登录与加速配置`;
        if (!silent) {
          this.showToast(`已从 ${bundle.sourceDevice} 同步 Xbox 登录信息`);
        }
        this.emit();
        await this.refreshAll(true);
        return true;
      }

      this.syncStatusMessage = `已同步加速配置（来源：${bundle.sourceDevice}）`;
      return false;
    } finally {
      this.isSyncingCloud = false;
      this.emit();
    }
  }

  exportSyncCode(): string {
    const unionId = this.huaweiProfile ? this.huaweiProfile.unionId : '';
    return this.store.exportPortableSyncCode(
      unionId,
      this.xboxAuthService.exportUserToken(),
      this.gamertag,
      this.settings
    );
  }

  async importSyncCode(code: string): Promise<boolean> {
    const bundle = this.store.importPortableSyncCode(code);
    if (!bundle) {
      this.errorMessage = '同步码格式无效，请确认完整复制了 XBPAD1:... 同步码。';
      this.emit();
      return false;
    }
    if (bundle.gamertag.length > 0) {
      this.gamertag = bundle.gamertag;
      this.store.saveGamertag(bundle.gamertag);
    }
    const updated = this.settings.clone();
    updated.customIceUrl = bundle.customIceUrl;
    updated.customIceUser = bundle.customIceUser;
    updated.customIcePass = bundle.customIcePass;
    updated.forceRegionIP = bundle.forceRegionIP;
    updated.resolution = bundle.resolution;
    updated.latencyProfileMs = bundle.latencyProfileMs;
    updated.customMaxBitrateMbps = bundle.customMaxBitrateMbps;
    if (bundle.favoriteGameIds.length > 0) {
      updated.favoriteGameIds = bundle.favoriteGameIds.slice();
    }
    this.settings = updated;
    this.store.saveSettings(updated);

    if (bundle.oauthToken && bundle.oauthToken.refreshToken.length > 0) {
      await this.xboxAuthService.importUserToken(bundle.oauthToken, this.settings.huaweiCloudSyncEnabled);
      this.isXboxSignedIn = true;
      if (this.huaweiProfile && this.settings.huaweiCloudSyncEnabled) {
        await this.pushToHuaweiSync();
      }
      this.showToast('同步码导入成功，正在加载 Xbox 主机与云游戏...');
      this.emit();
      await this.refreshAll(true);
      return true;
    }
    this.showToast('已导入加速节点与画质配置');
    this.emit();
    return true;
  }

  // --- Microsoft Xbox Device Code Login ---

  async startXboxDeviceCodeLogin(): Promise<void> {
    if (this.isRequestingDeviceCode) {
      return;
    }
    this.isRequestingDeviceCode = true;
    this.errorMessage = '';
    this.deviceCodeInfo = null;
    this.emit();

    try {
      const info = await this.xboxAuthService.requestDeviceCode(this.settings.forceRegionIP);
      this.deviceCodeInfo = info;
      this.isRequestingDeviceCode = false;
      this.emit();

      await this.xboxAuthService.pollForDeviceCodeToken(info, this.settings.forceRegionIP);
      this.deviceCodeInfo = null;
      this.isXboxSignedIn = true;
      this.emit();

      await this.refreshAll(true);

      // Automatically sync Xbox login to Huawei Trusted Account if Huawei ID is signed in
      if (this.huaweiProfile && this.settings.huaweiCloudSyncEnabled) {
        await this.pushToHuaweiSync();
      }
    } catch (error) {
      this.deviceCodeInfo = null;
      this.errorMessage = error instanceof Error ? error.message : '微软登录失败';
    } finally {
      this.isRequestingDeviceCode = false;
      this.emit();
    }
  }

  cancelXboxDeviceCodeLogin(): void {
    this.xboxAuthService.cancelDeviceCodePolling();
    this.deviceCodeInfo = null;
    this.isRequestingDeviceCode = false;
    this.emit();
  }

  async logoutXbox(): Promise<void> {
    await this.xboxAuthService.logout();
    this.isXboxSignedIn = false;
    this.gamertag = '';
    this.consoles = [];
    this.cloudGames = [];
    this.cloudAuthWarning = '';
    this.deviceCodeInfo = null;
    this.emit();
  }

  // --- Data Refresh (Consoles + xCloud Games + Gamertag) ---

  async refreshAll(forceTokenRefresh: boolean = false): Promise<void> {
    if (!this.isXboxSignedIn) {
      return;
    }
    this.isLoadingData = true;
    this.errorMessage = '';
    this.emit();

    try {
      const snapshot: AuthSessionSnapshot = await this.xboxAuthService.getValidSessionSnapshot(
        forceTokenRefresh,
        this.settings.forceRegionIP,
        false
      );

      // Fetch gamertag in parallel / sequentially
      const tag = await XboxHomeApi.fetchGamertag(snapshot.webToken);
      if (tag.length > 0) {
        this.gamertag = tag;
        this.store.saveGamertag(tag);
      }

      // Fetch Home Consoles (emit immediately so Home console card renders in <1s without waiting for xCloud catalog)
      const homeBaseUri = resolveStreamingBaseUri(snapshot.xHomeToken, this.settings.selectedHomeRegion);
      if (homeBaseUri.length > 0) {
        try {
          this.consoles = await XboxHomeApi.fetchConsoles(homeBaseUri, snapshot.xHomeToken.gsToken);
          this.emit();
        } catch (err) {
          hilog.warn(LOG_DOMAIN, LOG_TAG, 'fetchConsoles failed');
          this.errorMessage = err instanceof Error ? err.message : '获取主机列表失败';
        }
      }

      // Fetch xCloud Games
      if (snapshot.xCloudToken) {
        const cloudBaseUri = resolveStreamingBaseUri(snapshot.xCloudToken, this.settings.selectedCloudRegion);
        if (cloudBaseUri.length > 0) {
          try {
            const effectiveIP = snapshot.xCloudToken.resolvedRegionIP || this.settings.forceRegionIP;
            this.cloudGames = await XboxCloudApi.fetchCloudGames(
              cloudBaseUri,
              snapshot.xCloudToken.gsToken,
              this.settings.preferredLanguage,
              snapshot.xCloudToken.market,
              effectiveIP
            );
            this.cloudAuthWarning = '';
          } catch (err) {
            this.cloudAuthWarning = err instanceof Error ? err.message : '获取云游戏列表失败';
          }
        }
      } else {
        this.cloudGames = [];
        this.cloudAuthWarning = this.xboxAuthService.getLastCloudAuthError() ||
          '当前地区未开通 xCloud，请在上方切换「日本 / 韩国 / 美国」跨区加速节点后刷新。';
      }
    } catch (error) {
      this.errorMessage = error instanceof Error ? error.message : '加载 Xbox 数据失败';
    } finally {
      this.isLoadingData = false;
      this.emit();
    }
  }

  async sendConsolePower(consoleItem: XboxConsole, wakeUp: boolean): Promise<void> {
    try {
      const snapshot = await this.xboxAuthService.getValidSessionSnapshot(false, this.settings.forceRegionIP, false);
      await XboxHomeApi.sendPowerCommand(consoleItem.serverId, wakeUp, snapshot.webToken);
      this.showToast(wakeUp
        ? `已向 ${consoleItem.deviceName} 发送云端 + 局域网 SmartGlass 双重唤醒信号`
        : `已向 ${consoleItem.deviceName} 发送关机指令`);
    } catch (error) {
      if (wakeUp) {
        // LAN SmartGlass packet was already sent
        this.showToast(`已发送局域网唤醒包（云端唤醒返回异常：${error instanceof Error ? error.message : ''}）`);
      } else {
        this.errorMessage = error instanceof Error ? error.message : '电源指令发送失败';
        this.emit();
      }
    }
  }

  async refreshRelayNodes(force: boolean = true): Promise<void> {
    const customUrl = this.settings.customIceUrl.trim();
    const shouldProbe = customUrl.length > 0 || (this.settings.useBuiltInRelay && StreamSessionManager.hasBuiltInRelay());
    if (!shouldProbe) {
      if (this.relayNodes.length > 0) {
        this.relayNodes = [];
        this.emit();
      }
      return;
    }
    if (this.isProbingRelays) {
      return;
    }
    if (!force && this.relayNodes.length > 0) {
      return;
    }
    this.isProbingRelays = true;
    this.emit();
    try {
      const targetArg = customUrl.length > 0 ? customUrl : '';
      this.relayNodes = await StreamSessionManager.probeRelayNodes(targetArg);
    } finally {
      this.isProbingRelays = false;
      this.emit();
    }
  }

  // --- Settings & Favorites ---

  updateSettings(newSettings: AppSettings): void {
    const prevCustom = this.settings.customIceUrl.trim();
    const prevBuiltIn = this.settings.useBuiltInRelay;
    this.settings = newSettings.clone();
    this.store.saveSettings(this.settings);
    const unionId = this.huaweiProfile ? this.huaweiProfile.unionId : '';
    this.xboxAuthService.setSyncContext(unionId, this.settings.huaweiCloudSyncEnabled);
    this.inputController.updateSettings(this.settings);
    this.streamManager.applyVideoEnhancement(this.settings);
    this.emit();
    if (prevCustom !== this.settings.customIceUrl.trim() || prevBuiltIn !== this.settings.useBuiltInRelay) {
      this.refreshRelayNodes(true);
    }
  }

  toggleFavoriteGame(productId: string): void {
    const next = this.settings.clone();
    const idx = next.favoriteGameIds.indexOf(productId);
    if (idx >= 0) {
      next.favoriteGameIds.splice(idx, 1);
    } else {
      next.favoriteGameIds.push(productId);
    }
    this.updateSettings(next);
  }

  isFavoriteGame(productId: string): boolean {
    return this.settings.favoriteGameIds.indexOf(productId) >= 0;
  }

  prepareStreamTarget(target: StreamTarget): void {
    this.activeStreamTarget = target;
    this.emit();
  }
}
