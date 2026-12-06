export interface NativeStreamConfig {
  sessionId: string;
  streamType: string;
  baseUri: string;
  gsToken: string;
  connectUserToken: string;
  resolution: number;
  preferredLanguage: string;
  iceServerUrl: string;
  iceServerUsername: string;
  iceServerCredential: string;
  stereoAudioEnabled: boolean;
  coop: boolean;
  networkMode: number;
  maxVideoDelayMs: number;
  forceRegionIp: string;
  maxVideoBitrateKbps: number;
}

export interface NativeVideoEnhancementConfig {
  hardwareDecodePreferred: boolean;
  frameInterpolationEnabled: boolean;
  targetFrameRate: number;
  sharpeningLevel: number;
  hdrToneMode: number;
  xengineUpscalingEnabled: boolean;
  debandingEnabled: boolean;
  aspectMode: number;
}

export interface NativeHardwareCapabilities {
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
  detectedDisplayHz: number;
}

export interface NativeHardwareSelfTestReport {
  allPassed: boolean;
  eglGles3Ok: boolean;
  shadersOk: boolean;
  nativeImageOk: boolean;
  videoDecoderOk: boolean;
  opticalFlowOk: boolean;
  hudLockOk: boolean;
  nativeVSyncOk: boolean;
  audioEngineOk: boolean;
  hwDecoderUsed: boolean;
  floatFlowUsed: boolean;
  decoderName: string;
  gpuRenderer: string;
  decodedFrames: number;
  decodeMs: number;
  gpuFlowMs: number;
  frame0BarCenterX: number;
  frame1BarCenterX: number;
  interpBarCenterX: number;
  interpMidpointLuma: number;
  interpGhostEdgeLuma: number;
  staticHudLuma: number;
  measuredVSyncHz: number;
  detail: string;
}

export interface NativeStreamStats {
  rttMs: number;
  jitterMs: number;
  fps: number;
  bitrateMbps: number;
  packetLossPct: number;
  framesDropped: number;
  framesReceived: number;
  packetsReceived: number;
  packetsLost: number;
  decodeMs: number;
  audioBufferMs: number;
  routeKind: number;
  renderedFrames: number;
  displayFps: number;
  displayHz: number;
  interpolationActive: boolean;
  xengineActive: boolean;
  hwDecoderActive: boolean;
  interpolatedFrames: number;
  hwDecoderName: string;
  accelBackend: string;
}

export interface NativeRumbleEvent {
  gamepadIndex: number;
  durationMs: number;
  strongMagnitude: number;
  weakMagnitude: number;
  leftTrigger: number;
  rightTrigger: number;
}

export interface NativeStreamCallbacks {
  onStatus?: (stage: string, message: string, terminal: boolean) => void;
  onStats?: (stats: NativeStreamStats) => void;
  onRumble?: (rumble: NativeRumbleEvent) => void;
  onFirstFrame?: () => void;
}

export interface NativeInputFrame {
  gamepadIndex: number;
  nexus: number;
  menu: number;
  view: number;
  a: number;
  b: number;
  x: number;
  y: number;
  dpadUp: number;
  dpadDown: number;
  dpadLeft: number;
  dpadRight: number;
  leftShoulder: number;
  rightShoulder: number;
  leftThumb: number;
  rightThumb: number;
  leftThumbX: number;
  leftThumbY: number;
  rightThumbX: number;
  rightThumbY: number;
  leftTrigger: number;
  rightTrigger: number;
}

export interface NativePhysicalGamepadInfo {
  slotIndex: number;
  deviceId: string;
  name: string;
  vendor: number;
  product: number;
  version: number;
  physicalAddress: string;
  deviceType: number;
}

export interface NativePhysicalGamepadCallbacks {
  onDevicesChanged?: (devices: Array<NativePhysicalGamepadInfo>) => void;
  onStateChanged?: (slotIndex: number, frame: NativeInputFrame) => void;
}

export interface NativePhysicalGamepadInitResult {
  nativeKitAvailable: boolean;
  devices: Array<NativePhysicalGamepadInfo>;
}

export const hasBuiltInRelay: () => boolean;
export const probeRelayNodesJson: (customIceUrl?: string) => Promise<string>;
export const getHardwareCapabilities: () => NativeHardwareCapabilities;
export const updateVideoEnhancement: (config: NativeVideoEnhancementConfig) => void;
export const runHardwareSelfTest: () => NativeHardwareSelfTestReport;
export const initPhysicalGamepads: (callbacks: NativePhysicalGamepadCallbacks) => NativePhysicalGamepadInitResult;
export const refreshPhysicalGamepads: () => Array<NativePhysicalGamepadInfo>;
export const getPhysicalGamepadState: (slotIndex: number) => NativeInputFrame;
export const attachSurface: (surfaceId: string, width: number, height: number) => number;
export const detachSurface: () => void;
export const startStream: (config: NativeStreamConfig, callbacks: NativeStreamCallbacks) => number;
export const stopStream: () => void;
export const sendInputFrame: (frame: NativeInputFrame) => number;
export const requestKeyframe: () => number;
export const setGamepadConnected: (index: number, connected: boolean) => number;
export const sendMouse: (
  x: number,
  y: number,
  wheelX: number,
  wheelY: number,
  buttons: number,
  relative: number
) => number;
export const sendKeyboard: (keyCode: number, pressed: boolean) => number;
export const setMuted: (muted: boolean) => void;
export const wakeConsoleLan: (liveId: string) => number;
