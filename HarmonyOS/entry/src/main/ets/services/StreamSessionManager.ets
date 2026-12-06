import { display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import xboxpadNative, {
  NativeHardwareCapabilities,
  NativeRumbleEvent,
  NativeStreamCallbacks,
  NativeStreamConfig,
  NativeStreamStats,
  NativeVideoEnhancementConfig
} from 'libxboxpad_ohos.so';
import {
  AppSettings,
  HardwareCapabilitiesInfo,
  LiveStreamStats,
  NetworkStackMode,
  RelayNodeProbe,
  StreamTarget,
  StreamingTokenBundle,
  VideoAspectMode,
  resolveStreamingBaseUri
} from '../model/XboxModels';
import { XboxAuthService } from './XboxAuthService';
import { InputController } from './InputController';

const LOG_DOMAIN: number = 0x3217;
const LOG_TAG: string = 'StreamSession';

export type StreamPhase = 'idle' | 'connecting' | 'streaming' | 'reconnecting' | 'failed';

export interface StreamUiListener {
  onPhaseChanged: (phase: StreamPhase, message: string) => void;
  onStatsChanged: (stats: LiveStreamStats) => void;
  onToast: (message: string) => void;
}

/**
 * Coordinates Xbox streaming credentials, native RustCore WebRTC engine,
 * HarmonyOS AVCodec hardware H.264 surface decoding, OHAudio Opus playback,
 * auto-reconnect with IPv4 fallback, and live telemetry.
 */
export class StreamSessionManager {
  private authService: XboxAuthService;
  private inputController: InputController;
  private listener: StreamUiListener | null = null;
  private target: StreamTarget | null = null;
  private settings: AppSettings = new AppSettings();

  private stoppedByUser: boolean = false;
  private muted: boolean = false;
  private reconnectAttempt: number = 0;
  private readonly maxReconnectAttempts: number = 5;
  private forceIPv4RetryOnce: boolean = false;
  private reconnectTimerId: number = -1;
  private iceWatchdogTimerId: number = -1;
  private lastStatsFrames: number = 0;

  constructor(authService: XboxAuthService, inputController: InputController) {
    this.authService = authService;
    this.inputController = inputController;
  }

  static hasBuiltInRelay(): boolean {
    try {
      return xboxpadNative.hasBuiltInRelay();
    } catch (_) {
      return false;
    }
  }

  static async probeRelayNodes(customIceUrl: string = ''): Promise<Array<RelayNodeProbe>> {
    try {
      const rawJson: string = await xboxpadNative.probeRelayNodesJson(customIceUrl);
      const parsed: Object = JSON.parse(rawJson) as Object;
      if (!Array.isArray(parsed)) {
        return [];
      }
      const out: Array<RelayNodeProbe> = [];
      for (let i = 0; i < parsed.length; i++) {
        const item = parsed[i] as Record<string, Object>;
        if (!item) {
          continue;
        }
        const idxVal = typeof item['index'] === 'number' ? item['index'] as number : (i + 1);
        const locVal = typeof item['location'] === 'string' ? item['location'] as string : `加速节点 #${idxVal}`;
        const rttVal = typeof item['rttMs'] === 'number' ? item['rttMs'] as number : -1;
        const reachVal = item['reachable'] === true;
        const builtInVal = item['isBuiltIn'] !== false;
        const transVal = typeof item['transport'] === 'string' ? item['transport'] as string : '';
        out.push({
          index: idxVal,
          location: locVal,
          rttMs: rttVal,
          reachable: reachVal,
          isBuiltIn: builtInVal,
          transport: transVal
        });
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  static getHardwareCapabilities(): HardwareCapabilitiesInfo {
    let displayHz = 60;
    try {
      const disp = display.getDefaultDisplaySync();
      if (disp && disp.refreshRate > 0) {
        displayHz = disp.refreshRate;
      }
    } catch (_) {
      // Fallback to 60Hz
    }

    try {
      const raw: NativeHardwareCapabilities = xboxpadNative.getHardwareCapabilities();
      return {
        hwDecoderAvailable: raw.hwDecoderAvailable,
        hwLowLatencySupported: raw.hwLowLatencySupported,
        hwDecoderName: raw.hwDecoderName,
        gpuVendor: raw.gpuVendor,
        gpuRenderer: raw.gpuRenderer,
        gpuVersion: raw.gpuVersion,
        gles3Available: raw.gles3Available,
        floatFlowSupported: raw.floatFlowSupported,
        xengineSpatialAvailable: raw.xengineSpatialAvailable,
        hmsFrameGenAvailable: raw.hmsFrameGenAvailable,
        vpeDetailEnhancerAvailable: raw.vpeDetailEnhancerAvailable,
        nativeVSyncAvailable: raw.nativeVSyncAvailable,
        displayRefreshHz: displayHz > 0 ? displayHz : (raw.detectedDisplayHz > 0 ? raw.detectedDisplayHz : 60)
      };
    } catch (_) {
      return {
        hwDecoderAvailable: false,
        hwLowLatencySupported: false,
        hwDecoderName: 'video/avc',
        gpuVendor: '',
        gpuRenderer: 'GLES 3.0 GPU',
        gpuVersion: '',
        gles3Available: true,
        floatFlowSupported: false,
        xengineSpatialAvailable: false,
        hmsFrameGenAvailable: false,
        vpeDetailEnhancerAvailable: false,
        nativeVSyncAvailable: true,
        displayRefreshHz: displayHz
      };
    }
  }

  applyVideoEnhancement(settings: AppSettings): void {
    this.settings = settings.clone();
    let aspectInt = 0;
    if (settings.aspectMode === VideoAspectMode.STRETCH) {
      aspectInt = 1;
    } else if (settings.aspectMode === VideoAspectMode.FILL) {
      aspectInt = 2;
    }
    const cfg: NativeVideoEnhancementConfig = {
      hardwareDecodePreferred: settings.hardwareDecodePreferred,
      frameInterpolationEnabled: settings.frameInterpolationEnabled,
      targetFrameRate: settings.targetFrameRate,
      sharpeningLevel: settings.sharpeningLevel,
      hdrToneMode: settings.hdrToneMode,
      xengineUpscalingEnabled: settings.xengineUpscalingEnabled,
      debandingEnabled: settings.debandingEnabled,
      aspectMode: aspectInt
    };
    try {
      xboxpadNative.updateVideoEnhancement(cfg);
    } catch (_) {
      // Ignore if native engine not loaded
    }
  }

  setListener(listener: StreamUiListener | null): void {
    this.listener = listener;
  }

  attachSurface(surfaceId: string, width: number, height: number): void {
    try {
      const rc = xboxpadNative.attachSurface(surfaceId, width, height);
      hilog.info(LOG_DOMAIN, LOG_TAG, 'attachSurface rc=%{public}d %{public}dx%{public}d', rc, width, height);
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'attachSurface exception');
    }
  }

  detachSurface(): void {
    try {
      xboxpadNative.detachSurface();
    } catch (_) {
      // Ignore
    }
  }

  async start(target: StreamTarget, settings: AppSettings): Promise<void> {
    this.clearTimers();
    this.target = target;
    this.settings = settings.clone();
    this.stoppedByUser = false;
    this.reconnectAttempt = 0;
    this.forceIPv4RetryOnce = false;
    this.lastStatsFrames = 0;

    this.inputController.updateSettings(this.settings);
    this.inputController.start();
    this.applyVideoEnhancement(this.settings);
    await this.connectOnce(false);
  }

  stop(): void {
    this.stoppedByUser = true;
    this.clearTimers();
    this.inputController.stop();
    try {
      xboxpadNative.stopStream();
    } catch (_) {
      // Ignore
    }
    this.notifyPhase('idle', '');
  }

  async reconnectManually(): Promise<void> {
    if (!this.target) {
      return;
    }
    this.stoppedByUser = false;
    this.reconnectAttempt = 0;
    this.forceIPv4RetryOnce = false;
    this.clearTimers();
    try {
      xboxpadNative.stopStream();
    } catch (_) {
      // Ignore
    }
    await this.connectOnce(true);
  }

  toggleMute(): boolean {
    this.muted = !this.muted;
    try {
      xboxpadNative.setMuted(this.muted);
    } catch (_) {
      // Ignore
    }
    return this.muted;
  }

  isMuted(): boolean {
    return this.muted;
  }

  requestKeyframe(): void {
    try {
      xboxpadNative.requestKeyframe();
    } catch (_) {
      // Ignore
    }
  }

  private async connectOnce(forceTokenRefresh: boolean): Promise<void> {
    if (this.stoppedByUser || !this.target) {
      return;
    }
    const target = this.target;
    const isHome = target.streamType === 'home';

    this.notifyPhase(
      this.reconnectAttempt === 0 ? 'connecting' : 'reconnecting',
      this.reconnectAttempt === 0
        ? '正在获取 Xbox 串流授权...'
        : `正在重新连接 (${this.reconnectAttempt}/${this.maxReconnectAttempts})...`
    );

    try {
      const snapshot = await this.authService.getValidSessionSnapshot(
        forceTokenRefresh,
        this.settings.forceRegionIP,
        !isHome
      );
      const transferToken = await this.authService.fetchConnectTransferToken(this.settings.forceRegionIP);
      if (this.stoppedByUser) {
        return;
      }

      let bundle: StreamingTokenBundle | null = null;
      let preferredRegion = '';
      if (isHome) {
        bundle = snapshot.xHomeToken;
        preferredRegion = this.settings.selectedHomeRegion;
      } else {
        bundle = snapshot.xCloudToken;
        preferredRegion = this.settings.selectedCloudRegion;
      }

      if (!bundle) {
        this.notifyPhase('failed', '当前账号或地区未获取到 xCloud 云游戏凭证，请切换日本/韩国/美国节点后重试。');
        return;
      }

      const baseUri = resolveStreamingBaseUri(bundle, preferredRegion);
      if (baseUri.length === 0) {
        this.notifyPhase('failed', '未找到可用的 Xbox 串流区域服务器地址。');
        return;
      }

      const effectiveCloudIP = isHome ? '' : (bundle.resolvedRegionIP || this.settings.forceRegionIP);
      this.launchNativeEngine(target, baseUri, bundle.gsToken, transferToken, effectiveCloudIP);
    } catch (error) {
      if (this.stoppedByUser) {
        return;
      }
      const msg = error instanceof Error ? error.message : '串流连接失败';
      this.handleTerminalFailure(msg);
    }
  }

  private launchNativeEngine(
    target: StreamTarget,
    baseUri: string,
    gsToken: string,
    connectUserToken: string,
    forceRegionIP: string
  ): void {
    const trimmedCustomIce = this.settings.customIceUrl.trim();
    let iceUrl = 'off';
    let iceUser = '';
    let icePass = '';
    if (trimmedCustomIce.length > 0) {
      iceUrl = trimmedCustomIce;
      iceUser = this.settings.customIceUser;
      icePass = this.settings.customIcePass;
    } else if (this.settings.useBuiltInRelay && StreamSessionManager.hasBuiltInRelay()) {
      iceUrl = 'builtin';
    }

    const effectiveNetworkMode = (this.forceIPv4RetryOnce && this.settings.networkMode === NetworkStackMode.AUTO)
      ? NetworkStackMode.IPV4_ONLY
      : this.settings.networkMode;

    const cfg: NativeStreamConfig = {
      sessionId: target.sessionId,
      streamType: target.streamType,
      baseUri: baseUri,
      gsToken: gsToken,
      connectUserToken: connectUserToken,
      resolution: this.settings.resolution,
      preferredLanguage: this.settings.preferredLanguage,
      iceServerUrl: iceUrl,
      iceServerUsername: iceUser,
      iceServerCredential: icePass,
      stereoAudioEnabled: this.settings.stereoAudio,
      coop: false,
      networkMode: effectiveNetworkMode,
      maxVideoDelayMs: this.settings.latencyProfileMs,
      forceRegionIp: forceRegionIP,
      maxVideoBitrateKbps: Math.max(this.settings.customMaxBitrateMbps, 0) * 1000
    };

    const callbacks: NativeStreamCallbacks = {
      onStatus: (stage: string, message: string, terminal: boolean) => {
        this.handleNativeStatus(stage, message, terminal);
      },
      onStats: (raw: NativeStreamStats) => {
        const stats = new LiveStreamStats();
        stats.rttMs = raw.rttMs;
        stats.jitterMs = raw.jitterMs;
        stats.fps = raw.fps;
        stats.displayFps = raw.displayFps ?? 0;
        stats.displayHz = raw.displayHz ?? 60;
        stats.interpolationActive = raw.interpolationActive ?? false;
        stats.xengineActive = raw.xengineActive ?? false;
        stats.hwDecoderActive = raw.hwDecoderActive ?? false;
        stats.hwDecoderName = raw.hwDecoderName ?? '';
        stats.accelBackend = raw.accelBackend ?? '';
        stats.bitrateMbps = raw.bitrateMbps;
        stats.packetLossPct = raw.packetLossPct;
        stats.framesDropped = raw.framesDropped;
        stats.framesReceived = raw.framesReceived;
        stats.decodeMs = raw.decodeMs;
        stats.audioBufferMs = raw.audioBufferMs;
        stats.routeKind = raw.routeKind;
        if (raw.framesReceived > this.lastStatsFrames) {
          this.lastStatsFrames = raw.framesReceived;
        }
        if (this.listener) {
          this.listener.onStatsChanged(stats);
        }
      },
      onRumble: (rumble: NativeRumbleEvent) => {
        this.inputController.handleRumble(rumble);
      },
      onFirstFrame: () => {
        this.clearTimers();
        this.reconnectAttempt = 0;
        this.forceIPv4RetryOnce = false;
        this.notifyPhase('streaming', '');
      }
    };

    try {
      const rc = xboxpadNative.startStream(cfg, callbacks);
      if (rc !== 0) {
        this.handleTerminalFailure(`启动原生串流引擎失败 (错误码 ${rc})`);
        return;
      }
      // ICE connect watchdog: if no first frame within 18s on Auto stack, retry with IPv4-only
      this.startIceWatchdog();
    } catch (error) {
      this.handleTerminalFailure(error instanceof Error ? error.message : '原生串流引擎未就绪');
    }
  }

  private handleNativeStatus(stage: string, message: string, terminal: boolean): void {
    if (this.stoppedByUser) {
      return;
    }
    const lower = stage.toLowerCase();
    hilog.info(LOG_DOMAIN, LOG_TAG, 'status stage=%{public}s terminal=%{public}s msg=%{public}s',
      stage, String(terminal), message);

    if (terminal || lower === 'failed' || lower === 'closed' || lower === 'disconnected') {
      this.handleTerminalFailure(message.length > 0 ? message : `连接中断 (${stage})`);
      return;
    }

    if (lower === 'streaming' || lower === 'connected') {
      this.notifyPhase('connecting', '已建立 WebRTC 加速通道，等待首帧渲染...');
      return;
    }

    if (message.length > 0) {
      this.notifyPhase('connecting', message);
    }
  }

  private startIceWatchdog(): void {
    if (this.iceWatchdogTimerId >= 0) {
      clearTimeout(this.iceWatchdogTimerId);
    }
    this.iceWatchdogTimerId = setTimeout(() => {
      this.iceWatchdogTimerId = -1;
      if (this.stoppedByUser) {
        return;
      }
      if (!this.forceIPv4RetryOnce && this.settings.networkMode === NetworkStackMode.AUTO) {
        this.forceIPv4RetryOnce = true;
        if (this.listener) {
          this.listener.onToast('双栈打洞超时，自动切换 IPv4 中继加速重试...');
        }
        this.handleTerminalFailure('ICE 连接超时，切换 IPv4 重试');
      }
    }, 18000);
  }

  private handleTerminalFailure(message: string): void {
    if (this.stoppedByUser) {
      return;
    }
    this.clearTimers();
    try {
      xboxpadNative.stopStream();
    } catch (_) {
      // Ignore
    }

    if (this.reconnectAttempt < this.maxReconnectAttempts) {
      this.reconnectAttempt += 1;
      const delayMs = Math.min(1500 * this.reconnectAttempt, 6000);
      this.notifyPhase('reconnecting', `${message} · ${Math.round(delayMs / 1000)}秒后自动重连 (${this.reconnectAttempt}/${this.maxReconnectAttempts})`);
      this.reconnectTimerId = setTimeout(() => {
        this.reconnectTimerId = -1;
        // Alternate back to Auto dual-stack after a single IPv4-only fallback retry
        if (this.reconnectAttempt >= 2) {
          this.forceIPv4RetryOnce = false;
        }
        this.connectOnce(this.reconnectAttempt >= 2);
      }, delayMs);
    } else {
      this.notifyPhase('failed', message);
    }
  }

  private clearTimers(): void {
    if (this.reconnectTimerId >= 0) {
      clearTimeout(this.reconnectTimerId);
      this.reconnectTimerId = -1;
    }
    if (this.iceWatchdogTimerId >= 0) {
      clearTimeout(this.iceWatchdogTimerId);
      this.iceWatchdogTimerId = -1;
    }
  }

  private notifyPhase(phase: StreamPhase, message: string): void {
    if (this.listener) {
      this.listener.onPhaseChanged(phase, message);
    }
  }
}
