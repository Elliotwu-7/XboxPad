export interface HuaweiAccountProfile {
  unionId: string;
  openId: string;
  displayName: string;
  avatarUri: string;
  signedInAtMs: number;
}

export interface OAuthUserToken {
  accessToken: string;
  refreshToken: string;
  scope: string;
  expiresAtMs: number;
}

export interface XstsTokenData {
  token: string;
  uhs: string;
  xid: string;
  notAfterMs: number;
}

export interface StreamingRegion {
  name: string;
  baseUri: string;
  isDefault: boolean;
}

export interface StreamingTokenBundle {
  gsToken: string;
  market: string;
  durationInSeconds: number;
  createdAtMs: number;
  regions: Array<StreamingRegion>;
  offering: string;
  resolvedRegionIP: string;
}

export interface DeviceCodeInfo {
  deviceCode: string;
  userCode: string;
  verificationUri: string;
  expiresIn: number;
  interval: number;
  message: string;
}

export interface AuthSessionSnapshot {
  xHomeToken: StreamingTokenBundle;
  xCloudToken: StreamingTokenBundle | null;
  webToken: XstsTokenData;
}

export class XboxConsole {
  serverId: string = '';
  deviceName: string = 'Xbox';
  consoleType: string = '';
  powerState: string = 'Unknown';
  outOfHomeWarning: boolean = false;

  constructor(
    serverId: string = '',
    deviceName: string = 'Xbox',
    consoleType: string = '',
    powerState: string = 'Unknown',
    outOfHomeWarning: boolean = false
  ) {
    this.serverId = serverId;
    this.deviceName = deviceName;
    this.consoleType = consoleType;
    this.powerState = powerState;
    this.outOfHomeWarning = outOfHomeWarning;
  }

  isOnline(): boolean {
    return this.powerState.toLowerCase() === 'on';
  }

  isStandby(): boolean {
    return this.powerState.toLowerCase() === 'connectedstandby';
  }

  powerDisplayText(): string {
    if (this.isOnline()) {
      return '已开机';
    }
    if (this.isStandby()) {
      return '待机可唤醒';
    }
    const lower = this.powerState.toLowerCase();
    if (lower === 'off') {
      return '已关机';
    }
    if (lower === 'systemupdate') {
      return '系统更新中';
    }
    return this.powerState.length === 0 || lower === 'unknown' ? '离线' : this.powerState;
  }

  friendlyConsoleType(): string {
    if (this.consoleType === 'XboxSeriesX') {
      return 'Xbox Series X';
    }
    if (this.consoleType === 'XboxSeriesS') {
      return 'Xbox Series S';
    }
    if (this.consoleType === 'XboxOneX') {
      return 'Xbox One X';
    }
    if (this.consoleType === 'XboxOneS') {
      return 'Xbox One S';
    }
    if (this.consoleType === 'XboxOne') {
      return 'Xbox One';
    }
    return this.consoleType.length > 0 ? this.consoleType : 'Xbox 主机';
  }
}

export class CloudGame {
  productId: string = '';
  titleId: string = '';
  title: string = '';
  publisher: string = '';
  tileImageUrl: string = '';
  posterImageUrl: string = '';
  isRecent: boolean = false;

  constructor(
    productId: string = '',
    titleId: string = '',
    title: string = '',
    publisher: string = '',
    tileImageUrl: string = '',
    posterImageUrl: string = '',
    isRecent: boolean = false
  ) {
    this.productId = productId;
    this.titleId = titleId;
    this.title = title;
    this.publisher = publisher;
    this.tileImageUrl = tileImageUrl;
    this.posterImageUrl = posterImageUrl;
    this.isRecent = isRecent;
  }
}

export interface StreamTarget {
  streamType: 'home' | 'cloud';
  sessionId: string;
  displayTitle: string;
  subtitle: string;
}

export interface CloudRegionPreset {
  id: string;
  name: string;
  ip: string;
}

export const CLOUD_REGION_PRESETS: Array<CloudRegionPreset> = [
  { id: 'auto', name: '自动优选（智能跨区）', ip: '' },
  { id: 'jp', name: '日本（东京低延迟）', ip: '133.130.100.1' },
  { id: 'kr', name: '韩国（首尔低延迟）', ip: '211.233.10.1' },
  { id: 'us-west', name: '美国西部', ip: '4.2.2.2' },
  { id: 'uk', name: '英国', ip: '185.15.58.1' },
  { id: 'au', name: '澳大利亚', ip: '1.1.1.1' }
];

export enum StreamResolution {
  P720 = 720,
  P1080 = 1080,
  P1080_HQ = 1081
}

export enum LatencyProfile {
  ULTRA_LOW = 50,
  LOW = 80,
  BALANCED = 130,
  STABLE = 200
}

export enum NetworkStackMode {
  AUTO = 0,
  IPV4_ONLY = 1,
  IPV6_ONLY = 2
}

export enum VideoAspectMode {
  FIT = 'fit',
  STRETCH = 'stretch',
  FILL = 'fill'
}

export enum KeyboardMouseMode {
  OFF = 'off',
  GAMEPAD_EMULATION = 'gamepadEmulation',
  NATIVE_KM = 'nativeKM'
}

export enum VideoSharpeningLevel {
  OFF = 0,
  LIGHT = 1,
  MEDIUM = 2,
  STRONG = 3
}

export enum VideoHdrToneMode {
  OFF = 0,
  NATURAL = 1,
  VIVID = 2,
  CINEMA = 3
}

export interface HardwareCapabilitiesInfo {
  hwDecoderAvailable: boolean;
  hwLowLatencySupported: boolean;
  hwDecoderName: string;
  gpuVendor: string;
  gpuRenderer: string;
  gpuVersion: string;
  gles3Available: boolean;
  floatFlowSupported: boolean;
  xengineSpatialAvailable: boolean;
  hmsFrameGenAvailable: boolean;
  vpeDetailEnhancerAvailable: boolean;
  nativeVSyncAvailable: boolean;
  displayRefreshHz: number;
}

export interface RelayNodeProbe {
  index: number;
  location: string;
  rttMs: number;
  reachable: boolean;
  isBuiltIn: boolean;
  transport: string;
}

export class AppSettings {
  resolution: number = StreamResolution.P1080_HQ;
  latencyProfileMs: number = LatencyProfile.LOW;
  customMaxBitrateMbps: number = 0; // 0 = auto (up to 40Mbps)
  networkMode: number = NetworkStackMode.AUTO;
  stereoAudio: boolean = true;
  preferredLanguage: string = 'zh-CN';
  forceRegionIP: string = '';
  selectedHomeRegion: string = '';
  selectedCloudRegion: string = '';
  useBuiltInRelay: boolean = true;
  customIceUrl: string = '';
  customIceUser: string = '';
  customIcePass: string = '';
  aspectMode: string = VideoAspectMode.FIT;
  hardwareDecodePreferred: boolean = true;
  frameInterpolationEnabled: boolean = true;
  targetFrameRate: number = 120;
  sharpeningLevel: number = VideoSharpeningLevel.LIGHT;
  hdrToneMode: number = VideoHdrToneMode.OFF;
  xengineUpscalingEnabled: boolean = true;
  debandingEnabled: boolean = true;
  showStatsOverlay: boolean = true;
  showVirtualGamepad: boolean = true;
  virtualGamepadOpacity: number = 0.72;
  keyboardMouseMode: string = KeyboardMouseMode.GAMEPAD_EMULATION;
  mouseSensitivity: number = 1.5;
  stickDeadzone: number = 0.06;
  swapNintendoButtons: boolean = false;
  hapticsEnabled: boolean = true;
  huaweiCloudSyncEnabled: boolean = true;
  favoriteGameIds: Array<string> = [];

  clone(): AppSettings {
    const copy = new AppSettings();
    copy.resolution = this.resolution;
    copy.latencyProfileMs = this.latencyProfileMs;
    copy.customMaxBitrateMbps = this.customMaxBitrateMbps;
    copy.networkMode = this.networkMode;
    copy.stereoAudio = this.stereoAudio;
    copy.preferredLanguage = this.preferredLanguage;
    copy.forceRegionIP = this.forceRegionIP;
    copy.selectedHomeRegion = this.selectedHomeRegion;
    copy.selectedCloudRegion = this.selectedCloudRegion;
    copy.useBuiltInRelay = this.useBuiltInRelay;
    copy.customIceUrl = this.customIceUrl;
    copy.customIceUser = this.customIceUser;
    copy.customIcePass = this.customIcePass;
    copy.aspectMode = this.aspectMode;
    copy.hardwareDecodePreferred = this.hardwareDecodePreferred;
    copy.frameInterpolationEnabled = this.frameInterpolationEnabled;
    copy.targetFrameRate = this.targetFrameRate;
    copy.sharpeningLevel = this.sharpeningLevel;
    copy.hdrToneMode = this.hdrToneMode;
    copy.xengineUpscalingEnabled = this.xengineUpscalingEnabled;
    copy.debandingEnabled = this.debandingEnabled;
    copy.showStatsOverlay = this.showStatsOverlay;
    copy.showVirtualGamepad = this.showVirtualGamepad;
    copy.virtualGamepadOpacity = this.virtualGamepadOpacity;
    copy.keyboardMouseMode = this.keyboardMouseMode;
    copy.mouseSensitivity = this.mouseSensitivity;
    copy.stickDeadzone = this.stickDeadzone;
    copy.swapNintendoButtons = this.swapNintendoButtons;
    copy.hapticsEnabled = this.hapticsEnabled;
    copy.huaweiCloudSyncEnabled = this.huaweiCloudSyncEnabled;
    copy.favoriteGameIds = this.favoriteGameIds.slice();
    return copy;
  }
}

export class LiveStreamStats {
  rttMs: number = -1;
  jitterMs: number = -1;
  fps: number = -1;
  displayFps: number = 0;
  displayHz: number = 60;
  interpolationActive: boolean = false;
  xengineActive: boolean = false;
  hwDecoderActive: boolean = false;
  hwDecoderName: string = '';
  accelBackend: string = '';
  bitrateMbps: number = -1;
  packetLossPct: number = -1;
  framesDropped: number = 0;
  framesReceived: number = 0;
  decodeMs: number = -1;
  audioBufferMs: number = 0;
  routeKind: number = 0; // 0=unknown, 1=LAN, 2=P2P, 3=TURN relay

  routeBadgeText(): string {
    if (this.routeKind === 1) {
      return '局域网直连';
    }
    if (this.routeKind === 2) {
      return 'P2P 跨网直连';
    }
    if (this.routeKind === 3) {
      return '中继加速';
    }
    return '探测中';
  }
}

export interface SyncedCredentialPayload {
  version: number;
  updatedAtMs: number;
  sourceDevice: string;
  huaweiUnionId: string;
  gamertag: string;
  oauthToken: OAuthUserToken | null;
  customIceUrl: string;
  customIceUser: string;
  customIcePass: string;
  forceRegionIP: string;
  resolution: number;
  latencyProfileMs: number;
  customMaxBitrateMbps: number;
  favoriteGameIds: Array<string>;
}

export function isOAuthTokenValid(token: OAuthUserToken | null): boolean {
  if (!token || token.accessToken.length === 0) {
    return false;
  }
  return token.expiresAtMs - Date.now() > 60_000;
}

export function isXstsTokenValid(token: XstsTokenData | null): boolean {
  if (!token || token.token.length === 0) {
    return false;
  }
  if (token.notAfterMs <= 0) {
    return true;
  }
  return token.notAfterMs - Date.now() > 60_000;
}

export function formatXblAuthHeader(token: XstsTokenData): string {
  return `XBL3.0 x=${token.uhs};${token.token}`;
}

export function isStreamingBundleValid(bundle: StreamingTokenBundle | null): boolean {
  if (!bundle || bundle.gsToken.length === 0) {
    return false;
  }
  const expiresAt = bundle.createdAtMs + bundle.durationInSeconds * 1000;
  return expiresAt - Date.now() > 90_000;
}

export function resolveStreamingBaseUri(bundle: StreamingTokenBundle, preferredRegionName: string): string {
  if (preferredRegionName.length > 0) {
    for (let i = 0; i < bundle.regions.length; i++) {
      if (bundle.regions[i].name === preferredRegionName) {
        return bundle.regions[i].baseUri;
      }
    }
  }
  for (let i = 0; i < bundle.regions.length; i++) {
    if (bundle.regions[i].isDefault) {
      return bundle.regions[i].baseUri;
    }
  }
  return bundle.regions.length > 0 ? bundle.regions[0].baseUri : '';
}
