import { common } from '@kit.AbilityKit';
import { displaySync } from '@kit.ArkGraphics2D';
import { DeviceHelper } from '../common/DeviceHelper';
import { XboxTheme } from '../common/Theme';
import {
  LiveStreamStats,
  StreamTarget,
  VideoAspectMode,
  VideoHdrToneMode,
  VideoSharpeningLevel
} from '../model/XboxModels';
import { StreamPhase, StreamUiListener } from '../services/StreamSessionManager';
import { GamepadTelemetryListener, PhysicalGamepadTelemetry } from '../services/PhysicalGamepadService';
import { AppStore } from '../store/AppStore';
import { VirtualGamepadOverlay } from '../components/VirtualGamepadOverlay';

@Entry
@Component
struct StreamPlayerPage {
  private store: AppStore = AppStore.getInstance();
  private xComponentController: XComponentController = new XComponentController();

  @State phase: StreamPhase = 'connecting';
  @State statusMessage: string = '正在初始化原生硬件解码管线...';
  @State stats: LiveStreamStats = new LiveStreamStats();
  @State showToolbar: boolean = false;
  @State showStats: boolean = true;
  @State showVirtualPad: boolean = false;
  @State physicalGamepadCount: number = 0;
  @State isMuted: boolean = false;
  @State isMouseCaptured: boolean = false;
  @State toastText: string = '';
  @State interpEnabled: boolean = true;
  @State sharpeningLevel: number = VideoSharpeningLevel.LIGHT;
  @State hdrToneMode: number = VideoHdrToneMode.OFF;

  private target: StreamTarget | null = null;
  private surfaceAttached: boolean = false;
  private toastTimerId: number = -1;
  private highRefreshSync: displaySync.DisplaySync | null = null;
  private gamepadListener: GamepadTelemetryListener | null = null;

  aboutToAppear(): void {
    this.target = this.store.activeStreamTarget;
    this.showStats = this.store.settings.showStatsOverlay;
    this.physicalGamepadCount = this.store.physicalGamepadService.getConnectedControllers().length;
    this.showVirtualPad = this.store.settings.showVirtualGamepad &&
      !DeviceHelper.isPc() &&
      this.physicalGamepadCount === 0;
    this.interpEnabled = this.store.settings.frameInterpolationEnabled;
    this.sharpeningLevel = this.store.settings.sharpeningLevel;
    this.hdrToneMode = this.store.settings.hdrToneMode;
    this.showToolbar = false;
    this.updateHighRefreshDisplaySync();

    this.gamepadListener = (telemetry: PhysicalGamepadTelemetry) => {
      const nextCount = telemetry.controllers.length;
      if (nextCount !== this.physicalGamepadCount) {
        const prevCount = this.physicalGamepadCount;
        this.physicalGamepadCount = nextCount;
        if (nextCount > prevCount && telemetry.controllers.length > 0) {
          const newest = telemetry.controllers[telemetry.controllers.length - 1];
          this.showVirtualPad = false;
          this.showLocalToast(`已连接实体手柄 P${newest.slotIndex + 1} · ${newest.name}`);
        } else if (nextCount === 0 && prevCount > 0) {
          if (this.store.settings.showVirtualGamepad && !DeviceHelper.isPc()) {
            this.showVirtualPad = true;
            this.showLocalToast('实体手柄已断开，已自动切换触控虚拟手柄');
          } else {
            this.showLocalToast('实体手柄已断开');
          }
        }
      }
    };
    this.store.physicalGamepadService.subscribe(this.gamepadListener);

    const ctx = this.store.getAbilityContext();
    if (ctx) {
      DeviceHelper.enterImmersiveStreamWindow(ctx);
    }

    this.store.inputController.setUiCallbacks(
      (captured: boolean) => {
        this.isMouseCaptured = captured;
      },
      () => {
        this.showToolbar = !this.showToolbar;
      }
    );

    const listener: StreamUiListener = {
      onPhaseChanged: (newPhase: StreamPhase, msg: string) => {
        this.phase = newPhase;
        this.statusMessage = msg;
        if (newPhase === 'streaming') {
          // Auto-hide top capsule during gameplay (matches macOS v1.0.52 UX)
          this.showToolbar = false;
        }
      },
      onStatsChanged: (newStats: LiveStreamStats) => {
        this.stats = newStats;
      },
      onToast: (msg: string) => {
        this.showLocalToast(msg);
      }
    };
    this.store.streamManager.setListener(listener);
  }

  aboutToDisappear(): void {
    this.cleanupStream();
  }

  onBackPress(): boolean {
    if (this.phase === 'streaming' && !this.showToolbar) {
      this.showToolbar = true;
      return true;
    }
    this.exitStream();
    return true;
  }

  private showLocalToast(msg: string): void {
    this.toastText = msg;
    if (this.toastTimerId >= 0) {
      clearTimeout(this.toastTimerId);
    }
    this.toastTimerId = setTimeout(() => {
      this.toastText = '';
      this.toastTimerId = -1;
    }, 2600);
  }

  private startStreamIfReady(): void {
    if (!this.target) {
      this.phase = 'failed';
      this.statusMessage = '未选择有效的串流目标';
      return;
    }
    this.store.streamManager.start(this.target, this.store.settings);
  }

  private updateHighRefreshDisplaySync(): void {
    this.stopHighRefreshDisplaySync();
    if (!this.interpEnabled) {
      return;
    }
    try {
      const targetFps = Math.max(60, Math.min(this.store.settings.targetFrameRate, 144));
      const sync = displaySync.create();
      const range: ExpectedFrameRateRange = {
        expected: targetFps,
        min: 60,
        max: targetFps
      };
      sync.setExpectedFrameRateRange(range);
      sync.on('frame', () => {
        // Keeps HarmonyOS LTPO display refresh rate locked to high refresh rate while GPU VSync interpolates
      });
      sync.start();
      this.highRefreshSync = sync;
    } catch (_) {
      this.highRefreshSync = null;
    }
  }

  private stopHighRefreshDisplaySync(): void {
    if (this.highRefreshSync) {
      try {
        this.highRefreshSync.stop();
      } catch (_) {
        // Ignore
      }
      this.highRefreshSync = null;
    }
  }

  private toggleInterpolationLive(): void {
    const next = this.store.settings.clone();
    next.frameInterpolationEnabled = !this.interpEnabled;
    this.interpEnabled = next.frameInterpolationEnabled;
    this.store.updateSettings(next);
    this.updateHighRefreshDisplaySync();
    const hz = Math.round(this.store.hardwareCaps.displayRefreshHz || 60);
    if (this.interpEnabled) {
      this.showLocalToast(hz < 72
        ? `已开启 GPU 光流插帧（当前 ${hz}Hz 屏：30fps 自动倍帧至 60fps；高刷真机支持 120Hz）`
        : `已开启 GPU 双向光流硬件插帧（目标 ${this.store.settings.targetFrameRate}Hz）`);
    } else {
      this.showLocalToast('已关闭插帧（原生帧直出）');
    }
  }

  private cycleSharpeningLive(): void {
    const next = this.store.settings.clone();
    next.sharpeningLevel = (this.sharpeningLevel + 1) % 4;
    this.sharpeningLevel = next.sharpeningLevel;
    this.store.updateSettings(next);
    const labels: Array<string> = ['关闭', '轻度 CAS', '中度 CAS', '强效 CAS'];
    this.showLocalToast(`画质锐化：${labels[this.sharpeningLevel]}`);
  }

  private cycleHdrLive(): void {
    const next = this.store.settings.clone();
    next.hdrToneMode = (this.hdrToneMode + 1) % 4;
    this.hdrToneMode = next.hdrToneMode;
    this.store.updateSettings(next);
    const labels: Array<string> = ['关闭', '自然 HDR', '鲜艳 HDR', '影院 HDR'];
    this.showLocalToast(`Auto-HDR 调色：${labels[this.hdrToneMode]}`);
  }

  private sharpenLabel(): string {
    const labels: Array<string> = ['锐化:关', '锐化:轻', '锐化:中', '锐化:强'];
    return labels[this.sharpeningLevel] || '锐化:轻';
  }

  private hdrLabel(): string {
    const labels: Array<string> = ['HDR:关', 'HDR:自然', 'HDR:鲜艳', 'HDR:影院'];
    return labels[this.hdrToneMode] || 'HDR:关';
  }

  private cleanupStream(): void {
    this.stopHighRefreshDisplaySync();
    if (this.gamepadListener) {
      this.store.physicalGamepadService.unsubscribe(this.gamepadListener);
      this.gamepadListener = null;
    }
    if (this.toastTimerId >= 0) {
      clearTimeout(this.toastTimerId);
      this.toastTimerId = -1;
    }
    this.store.inputController.setUiCallbacks(null, null);
    this.store.streamManager.setListener(null);
    this.store.streamManager.stop();
    if (this.surfaceAttached) {
      this.store.streamManager.detachSurface();
      this.surfaceAttached = false;
    }
    const ctx = this.store.getAbilityContext();
    if (ctx) {
      DeviceHelper.exitImmersiveStreamWindow(ctx);
    }
  }

  private exitStream(): void {
    this.cleanupStream();
    try {
      this.getUIContext().getRouter().back();
    } catch (_) {
      // Ignore
    }
  }

  private routeColor(): string {
    if (this.stats.routeKind === 1) {
      return XboxTheme.EMERALD_BRIGHT;
    }
    if (this.stats.routeKind === 2) {
      return XboxTheme.INFO;
    }
    if (this.stats.routeKind === 3) {
      return XboxTheme.WARNING;
    }
    return XboxTheme.TEXT_SECONDARY;
  }

  private formatMetric(val: number, unit: string, decimals: number = 0): string {
    if (val < 0) {
      return `--${unit}`;
    }
    return `${val.toFixed(decimals)}${unit}`;
  }

  private isAspectFit(): boolean {
    return this.store.settings.aspectMode === VideoAspectMode.FIT;
  }

  @Builder
  VideoSurfaceCanvas() {
    if (this.isAspectFit()) {
      XComponent({
        id: 'xboxpad_video_surface',
        type: XComponentType.SURFACE,
        controller: this.xComponentController
      })
        .aspectRatio(16 / 9)
        .constraintSize({ maxWidth: '100%', maxHeight: '100%' })
        .onLoad(() => {
          const surfaceId = this.xComponentController.getXComponentSurfaceId();
          const res = this.store.settings.resolution;
          const w = res === 720 ? 1280 : 1920;
          const h = res === 720 ? 720 : 1080;
          this.store.streamManager.attachSurface(surfaceId, w, h);
          this.surfaceAttached = true;
          this.startStreamIfReady();
        })
        .onDestroy(() => {
          this.store.streamManager.detachSurface();
          this.surfaceAttached = false;
        })
    } else {
      XComponent({
        id: 'xboxpad_video_surface',
        type: XComponentType.SURFACE,
        controller: this.xComponentController
      })
        .width('100%')
        .height('100%')
        .onLoad(() => {
          const surfaceId = this.xComponentController.getXComponentSurfaceId();
          const res = this.store.settings.resolution;
          const w = res === 720 ? 1280 : 1920;
          const h = res === 720 ? 720 : 1080;
          this.store.streamManager.attachSurface(surfaceId, w, h);
          this.surfaceAttached = true;
          this.startStreamIfReady();
        })
        .onDestroy(() => {
          this.store.streamManager.detachSurface();
          this.surfaceAttached = false;
        })
    }
  }

  @Builder
  StatsHudOverlay() {
    Row({ space: 10 }) {
      Text(this.stats.routeBadgeText())
        .fontSize(11)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.routeColor())
      if (this.physicalGamepadCount > 0) {
        Text(this.physicalGamepadCount > 1 ? `实体手柄 ×${this.physicalGamepadCount}` : '实体手柄 P1')
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor('#062413')
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .backgroundColor(XboxTheme.EMERALD_BRIGHT)
          .borderRadius(6)
      }
      Text(this.stats.interpolationActive && this.stats.displayFps > this.stats.fps + 3
        ? `FPS ${this.formatMetric(this.stats.fps, '', 0)}→${Math.round(this.stats.displayFps)}`
        : `FPS ${this.formatMetric(this.stats.fps, '', 0)}`)
        .fontSize(11)
        .fontWeight(this.stats.interpolationActive && this.stats.displayFps > this.stats.fps + 3
          ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.stats.interpolationActive && this.stats.displayFps > this.stats.fps + 3
          ? XboxTheme.EMERALD_BRIGHT : '#FFFFFF')
      if (this.stats.interpolationActive && this.stats.displayFps > this.stats.fps + 3) {
        Text('光流插帧')
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor('#062413')
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .backgroundColor(XboxTheme.EMERALD_BRIGHT)
          .borderRadius(6)
      } else if (this.interpEnabled) {
        Text(`插帧待命 ${Math.round(this.store.hardwareCaps.displayRefreshHz || 60)}Hz`)
          .fontSize(10)
          .fontWeight(FontWeight.Medium)
          .fontColor('#B8D8C8')
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .backgroundColor('#2B1FD670')
          .borderRadius(6)
      }
      if (this.stats.xengineActive) {
        Text('XEngine')
          .fontSize(10)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .backgroundColor(XboxTheme.INFO)
          .borderRadius(6)
      }
      Text(`RTT ${this.formatMetric(this.stats.rttMs, 'ms', 0)}`)
        .fontSize(11)
        .fontColor('#FFFFFF')
      Text(this.formatMetric(this.stats.bitrateMbps, 'Mbps', 1))
        .fontSize(11)
        .fontColor(XboxTheme.EMERALD_BRIGHT)
      Text(`丢包 ${this.formatMetric(this.stats.packetLossPct, '%', 1)}`)
        .fontSize(11)
        .fontColor(this.stats.packetLossPct > 1.5 ? XboxTheme.WARNING : '#D0D8E2')
      Text(`${this.stats.hwDecoderActive ? '硬解' : '解码'} ${this.formatMetric(this.stats.decodeMs, 'ms', 1)}`)
        .fontSize(11)
        .fontColor('#D0D8E2')
    }
    .padding({ left: 12, right: 12, top: 6, bottom: 6 })
    .backgroundColor('#AA0A0E12')
    .borderRadius(14)
    .border({ width: 0.8, color: '#33FFFFFF' })
    .margin({ top: 10, left: 14 })
    .onClick(() => {
      this.showToolbar = !this.showToolbar;
    })
  }

  @Builder
  TopQuickToolbar() {
    Row({ space: 8 }) {
      Button('退出')
        .fontSize(12)
        .fontColor('#FFFFFF')
        .backgroundColor(XboxTheme.DANGER)
        .borderRadius(10)
        .height(32)
        .onClick(() => {
          this.exitStream();
        })

      Text(this.target ? this.target.displayTitle : 'Xboxpad')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: 180 })

      Button('西瓜键')
        .fontSize(12)
        .fontColor('#062413')
        .backgroundColor(XboxTheme.EMERALD)
        .borderRadius(10)
        .height(32)
        .onClick(() => {
          this.store.inputController.pulseNexusButton();
        })

      Button(this.interpEnabled ? '插帧:开' : '插帧:关')
        .fontSize(12)
        .fontColor(this.interpEnabled ? '#062413' : '#FFFFFF')
        .backgroundColor(this.interpEnabled ? XboxTheme.EMERALD_BRIGHT : XboxTheme.SURFACE_ELEVATED)
        .borderRadius(10)
        .height(32)
        .onClick(() => {
          this.toggleInterpolationLive();
        })

      Button(this.sharpenLabel())
        .fontSize(12)
        .fontColor('#FFFFFF')
        .backgroundColor(XboxTheme.SURFACE_ELEVATED)
        .borderRadius(10)
        .height(32)
        .onClick(() => {
          this.cycleSharpeningLive();
        })

      Button(this.hdrLabel())
        .fontSize(12)
        .fontColor('#FFFFFF')
        .backgroundColor(XboxTheme.SURFACE_ELEVATED)
        .borderRadius(10)
        .height(32)
        .onClick(() => {
          this.cycleHdrLive();
        })

      Button(this.isMuted ? '取消静音' : '静音')
        .fontSize(12)
        .fontColor('#FFFFFF')
        .backgroundColor(XboxTheme.SURFACE_ELEVATED)
        .borderRadius(10)
        .height(32)
        .onClick(() => {
          this.isMuted = this.store.streamManager.toggleMute();
        })

      Button(this.showVirtualPad ? '隐藏手柄' : '虚拟手柄')
        .fontSize(12)
        .fontColor('#FFFFFF')
        .backgroundColor(XboxTheme.SURFACE_ELEVATED)
        .borderRadius(10)
        .height(32)
        .onClick(() => {
          this.showVirtualPad = !this.showVirtualPad;
        })

      Button(this.showStats ? '隐藏统计' : '性能浮层')
        .fontSize(12)
        .fontColor('#FFFFFF')
        .backgroundColor(XboxTheme.SURFACE_ELEVATED)
        .borderRadius(10)
        .height(32)
        .onClick(() => {
          this.showStats = !this.showStats;
        })

      Button('刷新关键帧')
        .fontSize(12)
        .fontColor('#FFFFFF')
        .backgroundColor(XboxTheme.SURFACE_ELEVATED)
        .borderRadius(10)
        .height(32)
        .onClick(() => {
          this.store.streamManager.requestKeyframe();
          this.showLocalToast('已请求 Xbox 立即发送关键帧 (IDR)');
        })

      Button('重连')
        .fontSize(12)
        .fontColor('#FFFFFF')
        .backgroundColor(XboxTheme.SURFACE_ELEVATED)
        .borderRadius(10)
        .height(32)
        .onClick(() => {
          this.store.streamManager.reconnectManually();
        })

      Button('收起')
        .fontSize(12)
        .fontColor(XboxTheme.TEXT_SECONDARY)
        .backgroundColor('#33FFFFFF')
        .borderRadius(10)
        .height(32)
        .onClick(() => {
          this.showToolbar = false;
        })
    }
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .backgroundColor('#D90E1217')
    .borderRadius(16)
    .border({ width: 1, color: '#33FFFFFF' })
    .margin({ top: 10 })
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // 1. Hardware Video Surface
      this.VideoSurfaceCanvas()

      // 2. Virtual Gamepad Overlay (Phone / Tablet / toggled on)
      if (this.showVirtualPad && this.phase === 'streaming') {
        VirtualGamepadOverlay({
          opacityValue: this.store.settings.virtualGamepadOpacity,
          inputController: this.store.inputController
        })
      }

      // 3. Top-Left Live Telemetry HUD (visible when enabled & not hidden behind full toolbar)
      if (this.showStats && !this.showToolbar && this.phase === 'streaming') {
        Column() {
          this.StatsHudOverlay()
        }
        .width('100%')
        .height('100%')
        .alignItems(HorizontalAlign.Start)
        .justifyContent(FlexAlign.Start)
        .hitTestBehavior(HitTestMode.None)
      }

      // 4. Invisible Top-Center Reveal Zone (auto-hidden capsule during gameplay; tap top edge or press Esc to reveal)
      if (!this.showToolbar && this.phase === 'streaming') {
        Column() {
          Row() {
            Text(this.isMouseCaptured ? '已锁鼠 · 按 Esc 释放并呼出菜单' : '')
              .fontSize(11)
              .fontColor('#99FFFFFF')
          }
          .width(240)
          .height(26)
          .justifyContent(FlexAlign.Center)
          .onClick(() => {
            this.showToolbar = true;
          })
        }
        .width('100%')
        .height('100%')
        .alignItems(HorizontalAlign.Center)
        .justifyContent(FlexAlign.Start)
        .hitTestBehavior(HitTestMode.None)
      }

      // 5. Expanded Floating Quick Toolbar
      if (this.showToolbar) {
        Column() {
          Scroll() {
            this.TopQuickToolbar()
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
        }
        .width('100%')
        .height('100%')
        .alignItems(HorizontalAlign.Center)
        .justifyContent(FlexAlign.Start)
        .hitTestBehavior(HitTestMode.None)
      }

      // 6. Connecting / Reconnecting / Failure Overlay
      if (this.phase !== 'streaming') {
        Column({ space: 14 }) {
          if (this.phase === 'connecting' || this.phase === 'reconnecting') {
            LoadingProgress()
              .width(42)
              .height(42)
              .color(XboxTheme.EMERALD)
          }
          Text(this.target ? this.target.displayTitle : 'Xboxpad 串流')
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Text(this.statusMessage.length > 0 ? this.statusMessage : '正在建立低延迟加速通道...')
            .fontSize(13)
            .fontColor(this.phase === 'failed' ? XboxTheme.DANGER : XboxTheme.TEXT_SECONDARY)
            .textAlign(TextAlign.Center)
            .constraintSize({ maxWidth: 420 })

          Row({ space: 12 }) {
            if (this.phase === 'failed') {
              Button('立即重试')
                .fontSize(14)
                .fontColor('#FFFFFF')
                .backgroundColor(XboxTheme.EMERALD_DEEP)
                .borderRadius(12)
                .height(40)
                .onClick(() => {
                  this.store.streamManager.reconnectManually();
                })
            }
            Button('返回主页')
              .fontSize(14)
              .fontColor('#FFFFFF')
              .backgroundColor(XboxTheme.SURFACE_ELEVATED)
              .borderRadius(12)
              .height(40)
              .onClick(() => {
                this.exitStream();
              })
          }
        }
        .padding(28)
        .backgroundColor('#E60E1217')
        .borderRadius(20)
        .border({ width: 1, color: XboxTheme.BORDER_EMERALD })
        .alignItems(HorizontalAlign.Center)
      }

      // 7. Transient Toast
      if (this.toastText.length > 0) {
        Column() {
          Text(this.toastText)
            .fontSize(12)
            .fontColor('#FFFFFF')
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            .backgroundColor('#CC0E1217')
            .borderRadius(16)
            .border({ width: 1, color: XboxTheme.BORDER_EMERALD })
            .margin({ bottom: 26 })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.End)
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
    .focusable(true)
    .defaultFocus(true)
    .onKeyEvent((event: KeyEvent) => {
      this.store.inputController.handleKeyEvent(event);
    })
    .onFocusAxisEvent((event: FocusAxisEvent) => {
      this.store.inputController.handleFocusAxisEvent(event);
    })
    .onMouse((event: MouseEvent) => {
      this.store.inputController.handleMouseEvent(event);
    })
  }
}
