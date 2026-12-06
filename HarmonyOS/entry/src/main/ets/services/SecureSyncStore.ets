import { asset } from '@kit.AssetStoreKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  AppSettings,
  AuthSessionSnapshot,
  HuaweiAccountProfile,
  OAuthUserToken,
  SyncedCredentialPayload
} from '../model/XboxModels';
import { DeviceHelper } from '../common/DeviceHelper';
import { JsonHelper, JsonObject } from '../common/JsonHelper';

const LOG_DOMAIN: number = 0x3214;
const LOG_TAG: string = 'SecureSyncStore';

const PREF_NAME: string = 'xboxpad_prefs_v1';
const KEY_SETTINGS: string = 'app_settings_json';
const KEY_HUAWEI_PROFILE: string = 'huawei_account_profile_json';
const KEY_GAMERTAG: string = 'xbox_gamertag';
const KEY_LOCAL_TOKEN_BACKUP: string = 'xbox_oauth_token_local_backup';
const KEY_SNAPSHOT: string = 'xbox_auth_snapshot_json';
const KEY_LAST_SYNC_MS: string = 'last_cloud_sync_ms';
const KEY_SYNC_BUNDLE_BACKUP: string = 'trusted_sync_bundle_local_backup';

const ASSET_ALIAS_TRUSTED_BUNDLE: string = 'com.xbox.pad.trusted.sync.bundle.v1';
const ASSET_ALIAS_LOCAL_TOKEN: string = 'com.xbox.pad.local.oauth.token.v1';
// HarmonyOS AssetStoreKit enforces a strict 1024-byte max length per asset.Tag.SECRET entry.
const ASSET_CHUNK_CHARS: number = 760;

export interface AssetSyncResult {
  ok: boolean;
  trustedCloudSynced: boolean;
  errorCode: number;
}

/**
 * Cross-device encrypted credential store backed by HarmonyOS Asset Store Kit
 * (`SyncType.THIS_DEVICE | SyncType.TRUSTED_ACCOUNT`) + local Preferences cache.
 *
 * When the user signs into their HUAWEI ID on HarmonyOS PC (2in1), Tablet, and Phone,
 * HarmonyOS Asset Store Kit automatically syncs `TRUSTED_ACCOUNT` assets end-to-end
 * across all trusted devices under the same Huawei Account.
 */
export class SecureSyncStore {
  private pref: preferences.Preferences | null = null;
  private textEncoder: util.TextEncoder = new util.TextEncoder();
  private textDecoder: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });

  init(context: common.Context): void {
    try {
      const options: preferences.Options = { name: PREF_NAME };
      this.pref = preferences.getPreferencesSync(context, options);
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'init preferences failed: %{public}d %{public}s',
        err.code ?? -1, err.message ?? '');
    }
  }

  private encodeStr(value: string): Uint8Array {
    return this.textEncoder.encodeInto(value);
  }

  private decodeBytes(bytes: Uint8Array): string {
    return this.textDecoder.decodeToString(bytes);
  }

  // --- Preferences (Settings / Huawei Profile / Snapshot Cache) ---

  loadSettings(): AppSettings {
    const defaults = new AppSettings();
    if (!this.pref) {
      return defaults;
    }
    try {
      const raw = this.pref.getSync(KEY_SETTINGS, '') as string;
      if (raw.length === 0) {
        // Default virtual gamepad off on PC (2in1), on for phone/tablet
        defaults.showVirtualGamepad = !DeviceHelper.isPc();
        return defaults;
      }
      const obj = JsonHelper.parseObject(raw);
      if (!obj) {
        return defaults;
      }
      defaults.resolution = JsonHelper.getNumber(obj, 'resolution', defaults.resolution);
      defaults.latencyProfileMs = JsonHelper.getNumber(obj, 'latencyProfileMs', defaults.latencyProfileMs);
      defaults.customMaxBitrateMbps = JsonHelper.getNumber(obj, 'customMaxBitrateMbps', defaults.customMaxBitrateMbps);
      defaults.networkMode = JsonHelper.getNumber(obj, 'networkMode', defaults.networkMode);
      defaults.stereoAudio = JsonHelper.getBoolean(obj, 'stereoAudio', defaults.stereoAudio);
      defaults.preferredLanguage = JsonHelper.getString(obj, 'preferredLanguage', defaults.preferredLanguage);
      defaults.forceRegionIP = JsonHelper.getString(obj, 'forceRegionIP', defaults.forceRegionIP);
      defaults.selectedHomeRegion = JsonHelper.getString(obj, 'selectedHomeRegion', defaults.selectedHomeRegion);
      defaults.selectedCloudRegion = JsonHelper.getString(obj, 'selectedCloudRegion', defaults.selectedCloudRegion);
      defaults.useBuiltInRelay = JsonHelper.getBoolean(obj, 'useBuiltInRelay', defaults.useBuiltInRelay);
      defaults.customIceUrl = JsonHelper.getString(obj, 'customIceUrl', defaults.customIceUrl);
      defaults.customIceUser = JsonHelper.getString(obj, 'customIceUser', defaults.customIceUser);
      defaults.customIcePass = JsonHelper.getString(obj, 'customIcePass', defaults.customIcePass);
      defaults.aspectMode = JsonHelper.getString(obj, 'aspectMode', defaults.aspectMode);
      defaults.hardwareDecodePreferred = JsonHelper.getBoolean(obj, 'hardwareDecodePreferred', defaults.hardwareDecodePreferred);
      defaults.frameInterpolationEnabled = JsonHelper.getBoolean(obj, 'frameInterpolationEnabled', defaults.frameInterpolationEnabled);
      defaults.targetFrameRate = JsonHelper.getNumber(obj, 'targetFrameRate', defaults.targetFrameRate);
      defaults.sharpeningLevel = JsonHelper.getNumber(obj, 'sharpeningLevel', defaults.sharpeningLevel);
      defaults.hdrToneMode = JsonHelper.getNumber(obj, 'hdrToneMode', defaults.hdrToneMode);
      defaults.xengineUpscalingEnabled = JsonHelper.getBoolean(obj, 'xengineUpscalingEnabled', defaults.xengineUpscalingEnabled);
      defaults.debandingEnabled = JsonHelper.getBoolean(obj, 'debandingEnabled', defaults.debandingEnabled);
      defaults.showStatsOverlay = JsonHelper.getBoolean(obj, 'showStatsOverlay', defaults.showStatsOverlay);
      defaults.showVirtualGamepad = JsonHelper.getBoolean(obj, 'showVirtualGamepad', !DeviceHelper.isPc());
      defaults.virtualGamepadOpacity = JsonHelper.getNumber(obj, 'virtualGamepadOpacity', defaults.virtualGamepadOpacity);
      defaults.keyboardMouseMode = JsonHelper.getString(obj, 'keyboardMouseMode', defaults.keyboardMouseMode);
      defaults.mouseSensitivity = JsonHelper.getNumber(obj, 'mouseSensitivity', defaults.mouseSensitivity);
      defaults.stickDeadzone = JsonHelper.getNumber(obj, 'stickDeadzone', defaults.stickDeadzone);
      defaults.swapNintendoButtons = JsonHelper.getBoolean(obj, 'swapNintendoButtons', defaults.swapNintendoButtons);
      defaults.hapticsEnabled = JsonHelper.getBoolean(obj, 'hapticsEnabled', defaults.hapticsEnabled);
      defaults.huaweiCloudSyncEnabled = JsonHelper.getBoolean(obj, 'huaweiCloudSyncEnabled', defaults.huaweiCloudSyncEnabled);

      const favsRaw = JsonHelper.getArray(obj, 'favoriteGameIds');
      const favs: Array<string> = [];
      for (let i = 0; i < favsRaw.length; i++) {
        if (typeof favsRaw[i] === 'string') {
          favs.push(favsRaw[i] as string);
        }
      }
      defaults.favoriteGameIds = favs;
      return defaults;
    } catch (_) {
      return defaults;
    }
  }

  saveSettings(settings: AppSettings): void {
    if (!this.pref) {
      return;
    }
    try {
      this.pref.putSync(KEY_SETTINGS, JSON.stringify(settings));
      this.pref.flush();
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'saveSettings failed: %{public}d', err.code ?? -1);
    }
  }

  loadHuaweiProfile(): HuaweiAccountProfile | null {
    if (!this.pref) {
      return null;
    }
    try {
      const raw = this.pref.getSync(KEY_HUAWEI_PROFILE, '') as string;
      if (raw.length === 0) {
        return null;
      }
      const obj = JsonHelper.parseObject(raw);
      if (!obj) {
        return null;
      }
      const unionId = JsonHelper.getString(obj, 'unionId');
      if (unionId.length === 0) {
        return null;
      }
      const profile: HuaweiAccountProfile = {
        unionId: unionId,
        openId: JsonHelper.getString(obj, 'openId'),
        displayName: JsonHelper.getString(obj, 'displayName', '华为账号用户'),
        avatarUri: JsonHelper.getString(obj, 'avatarUri'),
        signedInAtMs: JsonHelper.getNumber(obj, 'signedInAtMs', Date.now())
      };
      return profile;
    } catch (_) {
      return null;
    }
  }

  saveHuaweiProfile(profile: HuaweiAccountProfile | null): void {
    if (!this.pref) {
      return;
    }
    try {
      if (profile === null) {
        this.pref.deleteSync(KEY_HUAWEI_PROFILE);
      } else {
        this.pref.putSync(KEY_HUAWEI_PROFILE, JSON.stringify(profile));
      }
      this.pref.flush();
    } catch (_) {
      // Ignore storage error
    }
  }

  loadGamertag(): string {
    if (!this.pref) {
      return '';
    }
    try {
      return this.pref.getSync(KEY_GAMERTAG, '') as string;
    } catch (_) {
      return '';
    }
  }

  saveGamertag(gamertag: string): void {
    if (!this.pref) {
      return;
    }
    try {
      this.pref.putSync(KEY_GAMERTAG, gamertag);
      this.pref.flush();
    } catch (_) {
      // Ignore
    }
  }

  loadLastSyncMs(): number {
    if (!this.pref) {
      return 0;
    }
    try {
      return this.pref.getSync(KEY_LAST_SYNC_MS, 0) as number;
    } catch (_) {
      return 0;
    }
  }

  saveLastSyncMs(ms: number): void {
    if (!this.pref) {
      return;
    }
    try {
      this.pref.putSync(KEY_LAST_SYNC_MS, ms);
      this.pref.flush();
    } catch (_) {
      // Ignore
    }
  }

  loadSessionSnapshot(): AuthSessionSnapshot | null {
    if (!this.pref) {
      return null;
    }
    try {
      const raw = this.pref.getSync(KEY_SNAPSHOT, '') as string;
      if (raw.length === 0) {
        return null;
      }
      return JSON.parse(raw) as AuthSessionSnapshot;
    } catch (_) {
      return null;
    }
  }

  saveSessionSnapshot(snapshot: AuthSessionSnapshot | null): void {
    if (!this.pref) {
      return;
    }
    try {
      if (snapshot === null) {
        this.pref.deleteSync(KEY_SNAPSHOT);
      } else {
        this.pref.putSync(KEY_SNAPSHOT, JSON.stringify(snapshot));
      }
      this.pref.flush();
    } catch (_) {
      // Ignore
    }
  }

  // --- Asset Store Kit Encrypted Token & Cross-Device Huawei Account Sync ---

  private buildAssetAlias(baseAlias: string, unionId: string): string {
    if (unionId.length === 0) {
      return baseAlias;
    }
    const cleanId = unionId.substring(0, Math.min(unionId.length, 32));
    return `${baseAlias}.${cleanId}`;
  }

  private async upsertSingleAsset(
    alias: string,
    secretText: string,
    enableTrustedAccountSync: boolean
  ): Promise<AssetSyncResult> {
    const secretBytes = this.encodeStr(secretText);
    const aliasBytes = this.encodeStr(alias);
    try {
      const attr: asset.AssetMap = new Map();
      attr.set(asset.Tag.ALIAS, aliasBytes);
      attr.set(asset.Tag.SECRET, secretBytes);
      attr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      attr.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
      if (enableTrustedAccountSync) {
        attr.set(asset.Tag.SYNC_TYPE, asset.SyncType.THIS_DEVICE | asset.SyncType.TRUSTED_ACCOUNT);
      } else {
        attr.set(asset.Tag.SYNC_TYPE, asset.SyncType.THIS_DEVICE);
      }
      await asset.add(attr);
      return { ok: true, trustedCloudSynced: enableTrustedAccountSync, errorCode: 0 };
    } catch (error) {
      const err = error as BusinessError;
      const code = err.code ?? -1;
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'asset.add alias=%{public}s len=%{public}d sync=%{public}s err=%{public}d %{public}s',
        alias, secretBytes.byteLength, String(enableTrustedAccountSync), code, err.message ?? '');
      // Fallback to THIS_DEVICE if TRUSTED_ACCOUNT sync is unavailable on emulator / unpaired device
      if (enableTrustedAccountSync) {
        try {
          const fallbackAttr: asset.AssetMap = new Map();
          fallbackAttr.set(asset.Tag.ALIAS, aliasBytes);
          fallbackAttr.set(asset.Tag.SECRET, secretBytes);
          fallbackAttr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
          fallbackAttr.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
          fallbackAttr.set(asset.Tag.SYNC_TYPE, asset.SyncType.THIS_DEVICE);
          await asset.add(fallbackAttr);
          return { ok: true, trustedCloudSynced: false, errorCode: code };
        } catch (err2) {
          const b2 = err2 as BusinessError;
          hilog.warn(LOG_DOMAIN, LOG_TAG, 'asset.add fallback alias=%{public}s err=%{public}d %{public}s',
            alias, b2.code ?? -1, b2.message ?? '');
          return { ok: false, trustedCloudSynced: false, errorCode: b2.code ?? code };
        }
      }
      return { ok: false, trustedCloudSynced: false, errorCode: code };
    }
  }

  private async upsertAsset(
    alias: string,
    secretJson: string,
    enableTrustedAccountSync: boolean
  ): Promise<AssetSyncResult> {
    const rawBytes = this.encodeStr(secretJson);
    if (rawBytes.byteLength <= 900) {
      return await this.upsertSingleAsset(alias, secretJson, enableTrustedAccountSync);
    }
    // Chunk Base64 payload into <= 760-byte ASCII segments to never hit AssetStoreKit's 1024-byte SECRET limit
    const b64 = new util.Base64Helper().encodeToStringSync(rawBytes);
    const totalChunks = Math.ceil(b64.length / ASSET_CHUNK_CHARS);
    let allTrusted = enableTrustedAccountSync;
    let lastCode = 0;
    for (let i = 0; i < totalChunks; i++) {
      const part = b64.substring(i * ASSET_CHUNK_CHARS, Math.min((i + 1) * ASSET_CHUNK_CHARS, b64.length));
      const res = await this.upsertSingleAsset(`${alias}.c${i}`, part, enableTrustedAccountSync);
      if (!res.ok) {
        return res;
      }
      if (!res.trustedCloudSynced) {
        allTrusted = false;
      }
      if (res.errorCode !== 0) {
        lastCode = res.errorCode;
      }
    }
    const metaRes = await this.upsertSingleAsset(alias, `XBPAD_CHUNKED:${totalChunks}`, enableTrustedAccountSync);
    if (!metaRes.ok) {
      return metaRes;
    }
    return {
      ok: true,
      trustedCloudSynced: allTrusted && metaRes.trustedCloudSynced,
      errorCode: metaRes.errorCode !== 0 ? metaRes.errorCode : lastCode
    };
  }

  private async readRawAsset(alias: string): Promise<string | null> {
    try {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, this.encodeStr(alias));
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const results: Array<asset.AssetMap> = await asset.query(query);
      if (!results || results.length === 0) {
        return null;
      }
      const secretVal = results[0].get(asset.Tag.SECRET);
      if (secretVal instanceof Uint8Array) {
        return this.decodeBytes(secretVal);
      }
      return null;
    } catch (error) {
      const err = error as BusinessError;
      // 24000002 = Asset Not Found (normal when first launch)
      if (err.code !== 24000002) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'asset.query alias=%{public}s err=%{public}d', alias, err.code ?? -1);
      }
      return null;
    }
  }

  private async readAsset(alias: string): Promise<string | null> {
    const val = await this.readRawAsset(alias);
    if (!val) {
      return null;
    }
    if (val.startsWith('XBPAD_CHUNKED:')) {
      const count = parseInt(val.substring(14), 10);
      if (isNaN(count) || count <= 0 || count > 32) {
        return null;
      }
      let joined = '';
      for (let i = 0; i < count; i++) {
        const part = await this.readRawAsset(`${alias}.c${i}`);
        if (part === null) {
          return null;
        }
        joined += part;
      }
      try {
        const bytes = new util.Base64Helper().decodeSync(joined);
        return this.decodeBytes(bytes);
      } catch (_) {
        return null;
      }
    }
    return val;
  }

  private async removeAsset(alias: string): Promise<void> {
    try {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, this.encodeStr(alias));
      await asset.remove(query);
    } catch (_) {
      // Ignore if not found
    }
  }

  private stripTransientAccessToken(token: OAuthUserToken | null): OAuthUserToken | null {
    if (!token || token.refreshToken.length === 0) {
      return null;
    }
    // Only persist refreshToken in AssetStore (short-lived accessToken is >1.2KB and auto-refreshes)
    return {
      accessToken: '',
      refreshToken: token.refreshToken,
      scope: token.scope,
      expiresAtMs: 0
    };
  }

  async saveOAuthToken(token: OAuthUserToken, syncToHuaweiAccount: boolean, unionId: string): Promise<void> {
    const compactToken = this.stripTransientAccessToken(token) || token;
    const compactJson = JSON.stringify(compactToken);
    await this.upsertAsset(ASSET_ALIAS_LOCAL_TOKEN, compactJson, syncToHuaweiAccount);
    if (syncToHuaweiAccount && unionId.length > 0) {
      const scopedAlias = this.buildAssetAlias(ASSET_ALIAS_LOCAL_TOKEN, unionId);
      await this.upsertAsset(scopedAlias, compactJson, true);
    }
    if (this.pref) {
      try {
        this.pref.putSync(KEY_LOCAL_TOKEN_BACKUP, JSON.stringify(token));
        this.pref.flush();
      } catch (_) {
        // Ignore
      }
    }
  }

  async loadOAuthToken(unionId: string): Promise<OAuthUserToken | null> {
    // 1. Prefer Huawei Account trusted-synced asset when signed in
    if (unionId.length > 0) {
      const scopedRaw = await this.readAsset(this.buildAssetAlias(ASSET_ALIAS_LOCAL_TOKEN, unionId));
      const parsedScoped = this.parseOAuthToken(scopedRaw);
      if (parsedScoped) {
        return parsedScoped;
      }
    }
    // 2. Check default Asset Store slot
    const defaultRaw = await this.readAsset(ASSET_ALIAS_LOCAL_TOKEN);
    const parsedDefault = this.parseOAuthToken(defaultRaw);
    if (parsedDefault) {
      return parsedDefault;
    }
    // 3. Fallback to Preferences backup (useful in previewer / simulator)
    if (this.pref) {
      try {
        const backup = this.pref.getSync(KEY_LOCAL_TOKEN_BACKUP, '') as string;
        return this.parseOAuthToken(backup);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  async clearXboxCredentials(unionId: string): Promise<void> {
    await this.removeAsset(ASSET_ALIAS_LOCAL_TOKEN);
    if (unionId.length > 0) {
      await this.removeAsset(this.buildAssetAlias(ASSET_ALIAS_LOCAL_TOKEN, unionId));
    }
    if (this.pref) {
      try {
        this.pref.deleteSync(KEY_LOCAL_TOKEN_BACKUP);
        this.pref.deleteSync(KEY_SNAPSHOT);
        this.pref.deleteSync(KEY_GAMERTAG);
        this.pref.flush();
      } catch (_) {
        // Ignore
      }
    }
  }

  /**
   * Push full Xbox login token + relay/acceleration settings into HarmonyOS Trusted Account Asset Store
   * so other HarmonyOS PC / Tablet / Phone devices on the same Huawei ID stay automatically logged in.
   */
  async pushTrustedSyncBundle(
    unionId: string,
    token: OAuthUserToken | null,
    gamertag: string,
    settings: AppSettings
  ): Promise<AssetSyncResult> {
    const payload: SyncedCredentialPayload = {
      version: 1,
      updatedAtMs: Date.now(),
      sourceDevice: DeviceHelper.getFormFactorLabel(),
      huaweiUnionId: unionId,
      gamertag: gamertag,
      oauthToken: this.stripTransientAccessToken(token),
      customIceUrl: settings.customIceUrl,
      customIceUser: settings.customIceUser,
      customIcePass: settings.customIcePass,
      forceRegionIP: settings.forceRegionIP,
      resolution: settings.resolution,
      latencyProfileMs: settings.latencyProfileMs,
      customMaxBitrateMbps: settings.customMaxBitrateMbps,
      favoriteGameIds: settings.favoriteGameIds.slice()
    };

    const json = JSON.stringify(payload);
    const resGlobal = await this.upsertAsset(ASSET_ALIAS_TRUSTED_BUNDLE, json, true);
    let resScoped: AssetSyncResult = { ok: false, trustedCloudSynced: false, errorCode: 0 };
    if (unionId.length > 0) {
      resScoped = await this.upsertAsset(this.buildAssetAlias(ASSET_ALIAS_TRUSTED_BUNDLE, unionId), json, true);
    }
    if (this.pref) {
      try {
        this.pref.putSync(KEY_SYNC_BUNDLE_BACKUP, json);
        this.pref.flush();
      } catch (_) {
        // Ignore
      }
    }
    const ok = resGlobal.ok || resScoped.ok;
    const cloudOk = resGlobal.trustedCloudSynced || resScoped.trustedCloudSynced;
    if (ok) {
      this.saveLastSyncMs(payload.updatedAtMs);
    }
    return {
      ok: ok,
      trustedCloudSynced: cloudOk,
      errorCode: resScoped.errorCode !== 0 ? resScoped.errorCode : resGlobal.errorCode
    };
  }

  async pullTrustedSyncBundle(unionId: string): Promise<SyncedCredentialPayload | null> {
    if (unionId.length > 0) {
      const scoped = await this.readAsset(this.buildAssetAlias(ASSET_ALIAS_TRUSTED_BUNDLE, unionId));
      const parsedScoped = this.parseSyncPayload(scoped);
      if (parsedScoped) {
        return parsedScoped;
      }
    }
    const globalRaw = await this.readAsset(ASSET_ALIAS_TRUSTED_BUNDLE);
    const parsedGlobal = this.parseSyncPayload(globalRaw);
    if (parsedGlobal) {
      return parsedGlobal;
    }
    if (this.pref) {
      try {
        const localBackup = this.pref.getSync(KEY_SYNC_BUNDLE_BACKUP, '') as string;
        return this.parseSyncPayload(localBackup);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  /**
   * Encode portable Base64 sync code (works for cross-device backup & iOS/macOS <-> HarmonyOS handoff).
   */
  exportPortableSyncCode(
    unionId: string,
    token: OAuthUserToken | null,
    gamertag: string,
    settings: AppSettings
  ): string {
    const payload: SyncedCredentialPayload = {
      version: 1,
      updatedAtMs: Date.now(),
      sourceDevice: DeviceHelper.getFormFactorLabel(),
      huaweiUnionId: unionId,
      gamertag: gamertag,
      oauthToken: token,
      customIceUrl: settings.customIceUrl,
      customIceUser: settings.customIceUser,
      customIcePass: settings.customIcePass,
      forceRegionIP: settings.forceRegionIP,
      resolution: settings.resolution,
      latencyProfileMs: settings.latencyProfileMs,
      customMaxBitrateMbps: settings.customMaxBitrateMbps,
      favoriteGameIds: settings.favoriteGameIds.slice()
    };
    const bytes = this.encodeStr(JSON.stringify(payload));
    const base64 = new util.Base64Helper();
    return 'XBPAD1:' + base64.encodeToStringSync(bytes);
  }

  importPortableSyncCode(code: string): SyncedCredentialPayload | null {
    const trimmed = code.trim();
    if (trimmed.length === 0) {
      return null;
    }
    // Support both XBPAD1:<base64> and raw JSON
    if (trimmed.startsWith('XBPAD1:')) {
      try {
        const b64 = trimmed.substring(7);
        const base64 = new util.Base64Helper();
        const bytes = base64.decodeSync(b64);
        const json = this.decodeBytes(bytes);
        return this.parseSyncPayload(json);
      } catch (_) {
        return null;
      }
    }
    return this.parseSyncPayload(trimmed);
  }

  private parseOAuthToken(raw: string | null): OAuthUserToken | null {
    if (!raw || raw.length === 0) {
      return null;
    }
    const obj = JsonHelper.parseObject(raw);
    if (!obj) {
      return null;
    }
    const accessToken = JsonHelper.getString(obj, 'accessToken');
    const refreshToken = JsonHelper.getString(obj, 'refreshToken');
    if (refreshToken.length === 0) {
      return null;
    }
    const token: OAuthUserToken = {
      accessToken: accessToken,
      refreshToken: refreshToken,
      scope: JsonHelper.getString(obj, 'scope', 'xboxlive.signin openid profile offline_access'),
      expiresAtMs: JsonHelper.getNumber(obj, 'expiresAtMs', 0)
    };
    return token;
  }

  private parseSyncPayload(raw: string | null): SyncedCredentialPayload | null {
    if (!raw || raw.length === 0) {
      return null;
    }
    const obj = JsonHelper.parseObject(raw);
    if (!obj) {
      return null;
    }
    const tokenObj: JsonObject | null = JsonHelper.getObject(obj, 'oauthToken');
    let parsedToken: OAuthUserToken | null = null;
    if (tokenObj) {
      const rt = JsonHelper.getString(tokenObj, 'refreshToken');
      if (rt.length > 0) {
        parsedToken = {
          accessToken: JsonHelper.getString(tokenObj, 'accessToken'),
          refreshToken: rt,
          scope: JsonHelper.getString(tokenObj, 'scope', 'xboxlive.signin openid profile offline_access'),
          expiresAtMs: JsonHelper.getNumber(tokenObj, 'expiresAtMs', 0)
        };
      }
    }
    const favRaw = JsonHelper.getArray(obj, 'favoriteGameIds');
    const favIds: Array<string> = [];
    for (let i = 0; i < favRaw.length; i++) {
      if (typeof favRaw[i] === 'string') {
        favIds.push(favRaw[i] as string);
      }
    }
    const result: SyncedCredentialPayload = {
      version: JsonHelper.getNumber(obj, 'version', 1),
      updatedAtMs: JsonHelper.getNumber(obj, 'updatedAtMs', 0),
      sourceDevice: JsonHelper.getString(obj, 'sourceDevice', 'HarmonyOS'),
      huaweiUnionId: JsonHelper.getString(obj, 'huaweiUnionId'),
      gamertag: JsonHelper.getString(obj, 'gamertag'),
      oauthToken: parsedToken,
      customIceUrl: JsonHelper.getString(obj, 'customIceUrl'),
      customIceUser: JsonHelper.getString(obj, 'customIceUser'),
      customIcePass: JsonHelper.getString(obj, 'customIcePass'),
      forceRegionIP: JsonHelper.getString(obj, 'forceRegionIP'),
      resolution: JsonHelper.getNumber(obj, 'resolution', 1081),
      latencyProfileMs: JsonHelper.getNumber(obj, 'latencyProfileMs', 80),
      customMaxBitrateMbps: JsonHelper.getNumber(obj, 'customMaxBitrateMbps', 0),
      favoriteGameIds: favIds
    };
    return result;
  }
}
