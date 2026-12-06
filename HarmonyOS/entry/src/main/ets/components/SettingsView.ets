import { LoginWithHuaweiIDButton, loginComponentManager } from '@kit.AccountKit';
import { pasteboard, BusinessError } from '@kit.BasicServicesKit';
import { XboxTheme } from '../common/Theme';
import {
  AppSettings,
  HardwareCapabilitiesInfo,
  HuaweiAccountProfile,
  LatencyProfile,
  NetworkStackMode,
  RelayNodeProbe,
  StreamResolution,
  VideoAspectMode,
  VideoHdrToneMode,
  VideoSharpeningLevel
} from '../model/XboxModels';
import { StreamSessionManager } from '../services/StreamSessionManager';
import { AppStore } from '../store/AppStore';

interface NumberOption {
  label: string;
  value: number;
}

interface StringOption {
  label: string;
  value: string;
}

const RESOLUTION_OPTIONS: Array<NumberOption> = [
  { label: '720p', value: StreamResolution.P720 },
  { label: '1080p', value: StreamResolution.P1080 },
  { label: '2K 1440p HQ', value: StreamResolution.P1080_HQ }
];

const LATENCY_OPTIONS: Array<NumberOption> = [
  { label: '50ms 极限', value: LatencyProfile.ULTRA_LOW },
  { label: '80ms 局域网', value: LatencyProfile.LOW },
  { label: '130ms 均衡', value: LatencyProfile.BALANCED },
  { label: '200ms 抗抖', value: LatencyProfile.STABLE }
];

const BITRATE_OPTIONS: Array<NumberOption> = [
  { label: '自动', value: 0 },
  { label: '10 Mbps', value: 10 },
  { label: '20 Mbps', value: 20 },
  { label: '30 Mbps', value: 30 },
  { label: '40 Mbps', value: 40 },
  { label: '60 Mbps', value: 60 }
];

const NETWORK_STACK_OPTIONS: Array<NumberOption> = [
  { label: '自动 (v4+v6)', value: NetworkStackMode.AUTO },
  { label: '仅 IPv4', value: NetworkStackMode.IPV4_ONLY },
  { label: '仅 IPv6', value: NetworkStackMode.IPV6_ONLY }
];

const ASPECT_OPTIONS: Array<StringOption> = [
  { label: '16:9 原始', value: VideoAspectMode.FIT },
  { label: '全屏拉伸', value: VideoAspectMode.STRETCH },
  { label: '等比铺满', value: VideoAspectMode.FILL }
];

const TARGET_FPS_OPTIONS: Array<NumberOption> = [
  { label: '60Hz', value: 60 },
  { label: '90Hz', value: 90 },
  { label: '120Hz', value: 120 },
  { label: '144Hz', value: 144 }
];

const SHARPEN_OPTIONS: Array<NumberOption> = [
  { label: '关闭', value: VideoSharpeningLevel.OFF },
  { label: '轻度 CAS', value: VideoSharpeningLevel.LIGHT },
  { label: '中度 CAS', value: VideoSharpeningLevel.MEDIUM },
  { label: '强效 CAS', value: VideoSharpeningLevel.STRONG }
];

const HDR_TONE_OPTIONS: Array<NumberOption> = [
  { label: '关闭', value: VideoHdrToneMode.OFF },
  { label: '自然 HDR', value: VideoHdrToneMode.NATURAL },
  { label: '鲜艳 HDR', value: VideoHdrToneMode.VIVID },
  { label: '影院 HDR', value: VideoHdrToneMode.CINEMA }
];

@Component
export struct SettingsView {
  @StorageProp('isLandscape') isLandscape: boolean = false;
  @StorageProp('windowHeightVp') windowHeightVp: number = 844;

  @Prop breakpoint: string = 'sm';
  @Prop settings: AppSettings = new AppSettings();
  @Prop huaweiProfile: HuaweiAccountProfile | null = null;
  @Prop isHuaweiSigningIn: boolean = false;
  @Prop isSyncingCloud: boolean = false;
  @Prop lastSyncAtMs: number = 0;
  @Prop syncStatusMessage: string = '';
  @Prop gamertag: string = '';
  @Prop topSafePadding: number = 0;
  @Prop bottomSafePadding: number = 0;
  @Prop hardwareCaps: HardwareCapabilitiesInfo = {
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
  @Prop relayNodes: Array<RelayNodeProbe> = [];
  @Prop isProbingRelays: boolean = false;

  @State iceUrlDraft: string = '';
  @State iceUserDraft: string = '';
  @State icePassDraft: string = '';
  @State customRelayEnabled: boolean = false;
  @State importCodeDraft: string = '';

  // Progressive disclosure toggles (keeps main Settings clean like HarmonyOS System Settings)
  @State expandSyncTools: boolean = false;
  @State showImportBox: boolean = false;
  @State expandVideoAdvanced: boolean = false;

  private store: AppStore = AppStore.getInstance();
  private huaweiButtonController: loginComponentManager.LoginWithHuaweiIDButtonController =
    new loginComponentManager.LoginWithHuaweiIDButtonController()
      .setAgreementStatus(loginComponentManager.AgreementStatus.ACCEPTED)
      .onClickLoginWithHuaweiIDButton(
        (err: BusinessError | undefined, credential: loginComponentManager.HuaweiIDCredential | undefined) => {
          this.store.completeHuaweiIdButtonLogin(err, credential);
        }
      );

  aboutToAppear(): void {
    this.iceUrlDraft = this.settings.customIceUrl;
    this.iceUserDraft = this.settings.customIceUser;
    this.icePassDraft = this.settings.customIcePass;
    this.customRelayEnabled = this.settings.customIceUrl.trim().length > 0;
    if (this.relayNodes.length === 0) {
      this.store.refreshRelayNodes(false);
    }
  }

  private latencyDotColor(node: RelayNodeProbe): string {
    if (!node.reachable || node.rttMs <= 0) {
      return XboxTheme.TEXT_MUTED;
    }
    if (node.rttMs <= 50) {
      return XboxTheme.EMERALD_BRIGHT;
    }
    if (node.rttMs <= 120) {
      return XboxTheme.WARNING;
    }
    return XboxTheme.DANGER;
  }

  private latencyText(node: RelayNodeProbe): string {
    if (!node.reachable || node.rttMs <= 0) {
      return '超时';
    }
    return `${node.rttMs} ms`;
  }

  @Builder
  RelayNodesStatusBlock() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(this.settings.customIceUrl.trim().length > 0 ? '当前自建节点' : '加速节点状态')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(XboxTheme.TEXT_SECONDARY)
          .layoutWeight(1)

        Row({ space: 5 }) {
          if (this.isProbingRelays) {
            LoadingProgress()
              .width(13)
              .height(13)
              .color(XboxTheme.EMERALD_BRIGHT)
            Text('测速中')
              .fontSize(12)
              .fontColor(XboxTheme.EMERALD_BRIGHT)
          } else {
            SymbolGlyph($r('sys.symbol.arrow_clockwise'))
              .fontSize(13)
              .fontColor([XboxTheme.TEXT_SECONDARY])
            Text('测速')
              .fontSize(12)
              .fontColor(XboxTheme.TEXT_SECONDARY)
          }
        }
        .padding({ left: 10, right: 10, top: 4, bottom: 4 })
        .backgroundColor(XboxTheme.SURFACE_ELEVATED)
        .borderRadius(12)
        .onClick(() => {
          if (!this.isProbingRelays) {
            this.store.refreshRelayNodes(true);
          }
        })
      }
      .width('100%')

      if (this.relayNodes.length === 0) {
        Text(this.isProbingRelays ? '正在检测节点位置与延迟...' : '点击右侧测速查看节点位置与延迟')
          .fontSize(12)
          .fontColor(XboxTheme.TEXT_MUTED)
          .width('100%')
          .padding({ top: 2, bottom: 2 })
      } else {
        ForEach(this.relayNodes, (node: RelayNodeProbe) => {
          Row({ space: 10 }) {
            Column()
              .width(8)
              .height(8)
              .borderRadius(4)
              .backgroundColor(this.latencyDotColor(node))

            Text(node.location)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(XboxTheme.TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)

            if (node.transport.length > 0) {
              Text(node.transport)
                .fontSize(10)
                .fontWeight(FontWeight.Medium)
                .fontColor(XboxTheme.TEXT_SECONDARY)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .backgroundColor('#14FFFFFF')
                .borderRadius(6)
            }

            Text(this.latencyText(node))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.latencyDotColor(node))
              .constraintSize({ minWidth: 52 })
              .textAlign(TextAlign.End)
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 9, bottom: 9 })
          .backgroundColor(XboxTheme.SURFACE_MUTED)
          .borderRadius(12)
        }, (node: RelayNodeProbe) => `${node.index}_${node.location}_${node.rttMs}`)
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 4, bottom: 14 })
  }

  private isCompactLandscape(): boolean {
    return this.isLandscape && this.windowHeightVp < 520;
  }

  private labelForNumber(options: Array<NumberOption>, val: number): string {
    for (let i = 0; i < options.length; i++) {
      if (options[i].value === val) {
        return options[i].label;
      }
    }
    return options.length > 0 ? options[0].label : '';
  }

  private labelForString(options: Array<StringOption>, val: string): string {
    for (let i = 0; i < options.length; i++) {
      if (options[i].value === val) {
        return options[i].label;
      }
    }
    return options.length > 0 ? options[0].label : '';
  }

  private buildNumberMenu(
    options: Array<NumberOption>,
    current: number,
    onSelect: (v: number) => void
  ): Array<MenuElement> {
    const items: Array<MenuElement> = [];
    for (let i = 0; i < options.length; i++) {
      const opt = options[i];
      items.push({
        value: opt.value === current ? `✓  ${opt.label}` : `    ${opt.label}`,
        action: () => {
          onSelect(opt.value);
        }
      });
    }
    return items;
  }

  private buildStringMenu(
    options: Array<StringOption>,
    current: string,
    onSelect: (v: string) => void
  ): Array<MenuElement> {
    const items: Array<MenuElement> = [];
    for (let i = 0; i < options.length; i++) {
      const opt = options[i];
      items.push({
        value: opt.value === current ? `✓  ${opt.label}` : `    ${opt.label}`,
        action: () => {
          onSelect(opt.value);
        }
      });
    }
    return items;
  }

  private formatAccountSubtitle(): string {
    if (this.gamertag.length > 0) {
      return `Xbox · ${this.gamertag}`;
    }
    return '已登录';
  }

  private formatSyncSummary(): string {
    if (this.lastSyncAtMs > 0) {
      const d = new Date(this.lastSyncAtMs);
      const pad = (n: number): string => n < 10 ? `0${n}` : `${n}`;
      return `${pad(d.getHours())}:${pad(d.getMinutes())} 已同步`;
    }
    return '同步码';
  }

  private isSyncErrorMessage(): boolean {
    return this.syncStatusMessage.startsWith('同步失败') || this.syncStatusMessage.startsWith('云端暂无');
  }

  private hardwareSummaryText(): string {
    const parts: Array<string> = [];
    parts.push(this.hardwareCaps.hwDecoderAvailable ? '硬解' : 'H.264');
    if (this.hardwareCaps.gpuRenderer.length > 0) {
      parts.push(this.hardwareCaps.gpuRenderer);
    }
    parts.push(`${Math.round(this.hardwareCaps.displayRefreshHz)}Hz`);
    return parts.join(' · ');
  }

  private copySyncCode(): void {
    const code = this.store.exportSyncCode();
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, code);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        this.store.showToast('已复制跨设备同步码');
      }).catch(() => {});
    } catch (_) {
      // Ignore
    }
  }

  private saveRelayConfig(): void {
    const next = this.settings.clone();
    next.customIceUrl = this.iceUrlDraft.trim();
    next.customIceUser = this.iceUserDraft.trim();
    next.customIcePass = this.icePassDraft.trim();
    this.store.updateSettings(next);
    this.store.showToast('中继节点已保存');
    if (this.huaweiProfile && next.huaweiCloudSyncEnabled) {
      this.store.pushToHuaweiSync();
    }
  }

  @Builder
  GroupLabel(title: string) {
    Text(title)
      .fontSize(13)
      .fontWeight(FontWeight.Medium)
      .fontColor(XboxTheme.TEXT_SECONDARY)
      .width('100%')
      .padding({ left: 14, top: 8, bottom: 2 })
  }

  @Builder
  InsetDivider() {
    Divider()
      .strokeWidth(0.5)
      .color(XboxTheme.DIVIDER)
      .margin({ left: 16, right: 16 })
  }

  @Builder
  SwitchSettingRow(title: string, subtitle: string, isOn: boolean, onChange: (val: boolean) => void) {
    Row({ space: 12 }) {
      Column({ space: 2 }) {
        Text(title)
          .fontSize(15)
          .fontColor(XboxTheme.TEXT_PRIMARY)
        if (subtitle.length > 0) {
          Text(subtitle)
            .fontSize(12)
            .fontColor(XboxTheme.TEXT_SECONDARY)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: isOn })
        .selectedColor(XboxTheme.EMERALD)
        .onChange((val: boolean) => {
          onChange(val);
        })
    }
    .width('100%')
    .constraintSize({ minHeight: 54 })
    .padding({ left: 16, right: 16, top: 10, bottom: 10 })
  }

  @Builder
  NumberPickerRow(
    title: string,
    options: Array<NumberOption>,
    current: number,
    onSelect: (v: number) => void
  ) {
    Row({ space: 8 }) {
      Text(title)
        .fontSize(15)
        .fontColor(XboxTheme.TEXT_PRIMARY)
        .layoutWeight(1)

      Text(this.labelForNumber(options, current))
        .fontSize(14)
        .fontColor(XboxTheme.TEXT_SECONDARY)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(15)
        .fontColor([XboxTheme.TEXT_MUTED])
    }
    .width('100%')
    .height(54)
    .padding({ left: 16, right: 16 })
    .bindMenu(this.buildNumberMenu(options, current, onSelect))
  }

  @Builder
  StringPickerRow(
    title: string,
    options: Array<StringOption>,
    current: string,
    onSelect: (v: string) => void
  ) {
    Row({ space: 8 }) {
      Text(title)
        .fontSize(15)
        .fontColor(XboxTheme.TEXT_PRIMARY)
        .layoutWeight(1)

      Text(this.labelForString(options, current))
        .fontSize(14)
        .fontColor(XboxTheme.TEXT_SECONDARY)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(15)
        .fontColor([XboxTheme.TEXT_MUTED])
    }
    .width('100%')
    .height(54)
    .padding({ left: 16, right: 16 })
    .bindMenu(this.buildStringMenu(options, current, onSelect))
  }

  @Builder
  ExpandToggleRow(title: string, summary: string, expanded: boolean, onToggle: () => void) {
    Row({ space: 8 }) {
      Text(title)
        .fontSize(15)
        .fontColor(XboxTheme.TEXT_PRIMARY)
        .layoutWeight(1)

      if (summary.length > 0) {
        Text(summary)
          .fontSize(13)
          .fontColor(XboxTheme.TEXT_MUTED)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }

      SymbolGlyph(expanded ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
        .fontSize(15)
        .fontColor([XboxTheme.TEXT_MUTED])
    }
    .width('100%')
    .height(52)
    .padding({ left: 16, right: 16 })
    .onClick(() => {
      onToggle();
    })
  }

  @Builder
  InfoValueRow(title: string, value: string) {
    Row({ space: 10 }) {
      Text(title)
        .fontSize(15)
        .fontColor(XboxTheme.TEXT_PRIMARY)
      Text(value)
        .fontSize(13)
        .fontColor(XboxTheme.TEXT_SECONDARY)
        .textAlign(TextAlign.End)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(52)
    .padding({ left: 16, right: 16 })
  }

  build() {
    Scroll() {
      Column({ space: 10 }) {
        if (!this.isCompactLandscape()) {
          Text('设置')
            .fontSize(28)
            .fontWeight(FontWeight.Bold)
            .fontColor(XboxTheme.TEXT_PRIMARY)
            .width('100%')
            .padding({ left: 4, top: 4, bottom: 6 })
        }

        // 1. HarmonyOS System-Settings Style Top Account Card
        Column() {
          if (this.huaweiProfile !== null) {
            Row({ space: 14 }) {
              Row() {
                SymbolGlyph($r('sys.symbol.Huawei_logo'))
                  .fontSize(24)
                  .fontColor(['#FFFFFF'])
              }
              .width(46)
              .height(46)
              .borderRadius(23)
              .backgroundColor(XboxTheme.HUAWEI_RED)
              .justifyContent(FlexAlign.Center)
              .alignItems(VerticalAlign.Center)

              Column({ space: 3 }) {
                Text(this.huaweiProfile.displayName)
                  .fontSize(17)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(XboxTheme.TEXT_PRIMARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(this.formatAccountSubtitle())
                  .fontSize(12)
                  .fontColor(XboxTheme.TEXT_SECONDARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Button() {
                if (this.isSyncingCloud) {
                  LoadingProgress()
                    .width(16)
                    .height(16)
                    .color('#FFFFFF')
                } else {
                  Text('同步')
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#FFFFFF')
                }
              }
              .height(32)
              .padding({ left: 14, right: 14 })
              .backgroundColor(XboxTheme.EMERALD_DEEP)
              .borderRadius(16)
              .enabled(!this.isSyncingCloud)
              .onClick(() => {
                this.store.pushToHuaweiSync();
              })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 16, bottom: 16 })

            this.InsetDivider()

            this.SwitchSettingRow(
              '自动云同步',
              '',
              this.settings.huaweiCloudSyncEnabled,
              (val: boolean) => {
                const next = this.settings.clone();
                next.huaweiCloudSyncEnabled = val;
                this.store.updateSettings(next);
              }
            )
          } else {
            Column({ space: 12 }) {
              Row({ space: 12 }) {
                Row() {
                  SymbolGlyph($r('sys.symbol.Huawei_logo'))
                    .fontSize(22)
                    .fontColor(['#FFFFFF'])
                }
                .width(42)
                .height(42)
                .borderRadius(21)
                .backgroundColor(XboxTheme.HUAWEI_RED)
                .justifyContent(FlexAlign.Center)
                .alignItems(VerticalAlign.Center)

                Column({ space: 2 }) {
                  Text('华为账号')
                    .fontSize(16)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(XboxTheme.TEXT_PRIMARY)
                  Text(this.gamertag.length > 0 ? `Xbox · ${this.gamertag}` : '登录同步多端配置')
                    .fontSize(12)
                    .fontColor(XboxTheme.TEXT_SECONDARY)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
              }
              .width('100%')

              LoginWithHuaweiIDButton({
                params: {
                  style: loginComponentManager.Style.BUTTON_RED,
                  loginType: loginComponentManager.LoginType.ID,
                  textAndIconStyle: true,
                  borderRadius: 21,
                  supportDarkMode: true
                },
                controller: this.huaweiButtonController
              })
                .width('100%')
                .height(42)
            }
            .width('100%')
            .padding(16)
          }

          this.InsetDivider()

          this.ExpandToggleRow(
            '同步与备份',
            this.formatSyncSummary(),
            this.expandSyncTools,
            () => {
              this.expandSyncTools = !this.expandSyncTools;
            }
          )

          if (this.expandSyncTools) {
            Column({ space: 10 }) {
              if (this.isSyncErrorMessage()) {
                Text(this.syncStatusMessage)
                  .fontSize(12)
                  .fontColor(XboxTheme.WARNING)
                  .width('100%')
              }

              if (this.huaweiProfile !== null) {
                Button('从云端拉取')
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(XboxTheme.TEXT_PRIMARY)
                  .backgroundColor(XboxTheme.SURFACE_ELEVATED)
                  .borderRadius(19)
                  .height(38)
                  .width('100%')
                  .enabled(!this.isSyncingCloud)
                  .onClick(() => {
                    this.store.pullFromHuaweiSync(false);
                  })
              }

              Row({ space: 10 }) {
                Button('复制同步码')
                  .fontSize(13)
                  .fontColor(XboxTheme.TEXT_PRIMARY)
                  .backgroundColor(XboxTheme.SURFACE_ELEVATED)
                  .borderRadius(19)
                  .height(38)
                  .padding({ left: 10, right: 10 })
                  .layoutWeight(1)
                  .onClick(() => {
                    this.copySyncCode();
                  })

                Button(this.showImportBox ? '收起导入' : '导入同步码')
                  .fontSize(13)
                  .fontColor(XboxTheme.TEXT_PRIMARY)
                  .backgroundColor(XboxTheme.SURFACE_ELEVATED)
                  .borderRadius(19)
                  .height(38)
                  .padding({ left: 10, right: 10 })
                  .layoutWeight(1)
                  .onClick(() => {
                    this.showImportBox = !this.showImportBox;
                  })
              }
              .width('100%')

              if (this.showImportBox) {
                TextArea({ placeholder: '粘贴 XBPAD1:... 同步码', text: this.importCodeDraft })
                  .fontSize(13)
                  .fontColor(XboxTheme.TEXT_PRIMARY)
                  .placeholderColor(XboxTheme.TEXT_MUTED)
                  .backgroundColor(XboxTheme.SURFACE_MUTED)
                  .borderRadius(12)
                  .height(68)
                  .width('100%')
                  .onChange((val: string) => {
                    this.importCodeDraft = val;
                  })
                Button('确认导入')
                  .width('100%')
                  .height(38)
                  .fontSize(14)
                  .fontColor('#FFFFFF')
                  .backgroundColor(XboxTheme.EMERALD_DEEP)
                  .borderRadius(19)
                  .onClick(() => {
                    this.store.importSyncCode(this.importCodeDraft);
                  })
              }
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 4, bottom: 16 })
          }
        }
        .width('100%')
        .backgroundColor(XboxTheme.SURFACE)
        .borderRadius(20)

        // 2. Video & Streaming Group
        this.GroupLabel('画面与串流')
        Column() {
          this.NumberPickerRow('分辨率', RESOLUTION_OPTIONS, this.settings.resolution, (v: number) => {
            const next = this.settings.clone();
            next.resolution = v;
            this.store.updateSettings(next);
          })

          this.InsetDivider()

          this.NumberPickerRow('码率上限', BITRATE_OPTIONS, this.settings.customMaxBitrateMbps, (v: number) => {
            const next = this.settings.clone();
            next.customMaxBitrateMbps = v;
            this.store.updateSettings(next);
          })

          this.InsetDivider()

          this.StringPickerRow('画面比例', ASPECT_OPTIONS, this.settings.aspectMode, (v: string) => {
            const next = this.settings.clone();
            next.aspectMode = v;
            this.store.updateSettings(next);
          })

          this.InsetDivider()

          this.SwitchSettingRow(
            'GPU 光流插帧',
            this.hardwareCaps.displayRefreshHz < 72 ? '30fps 倍帧至 60fps' : '高刷屏倍帧至 120/144Hz',
            this.settings.frameInterpolationEnabled,
            (val: boolean) => {
              const next = this.settings.clone();
              next.frameInterpolationEnabled = val;
              this.store.updateSettings(next);
            }
          )

          if (this.settings.frameInterpolationEnabled) {
            this.InsetDivider()
            this.NumberPickerRow('目标刷新率', TARGET_FPS_OPTIONS, this.settings.targetFrameRate, (v: number) => {
              const next = this.settings.clone();
              next.targetFrameRate = v;
              this.store.updateSettings(next);
            })
          }

          this.InsetDivider()

          this.ExpandToggleRow(
            '画质增强',
            `${this.labelForNumber(SHARPEN_OPTIONS, this.settings.sharpeningLevel)} · ${this.labelForNumber(HDR_TONE_OPTIONS, this.settings.hdrToneMode)}`,
            this.expandVideoAdvanced,
            () => {
              this.expandVideoAdvanced = !this.expandVideoAdvanced;
            }
          )

          if (this.expandVideoAdvanced) {
            this.InsetDivider()
            this.NumberPickerRow('CAS 锐化', SHARPEN_OPTIONS, this.settings.sharpeningLevel, (v: number) => {
              const next = this.settings.clone();
              next.sharpeningLevel = v;
              this.store.updateSettings(next);
            })

            this.InsetDivider()
            this.NumberPickerRow('Auto-HDR 调色', HDR_TONE_OPTIONS, this.settings.hdrToneMode, (v: number) => {
              const next = this.settings.clone();
              next.hdrToneMode = v;
              this.store.updateSettings(next);
            })

            this.InsetDivider()
            this.SwitchSettingRow('优先硬件解码', '', this.settings.hardwareDecodePreferred, (val: boolean) => {
              const next = this.settings.clone();
              next.hardwareDecodePreferred = val;
              this.store.updateSettings(next);
            })

            this.InsetDivider()
            this.SwitchSettingRow('暗场去色带', '', this.settings.debandingEnabled, (val: boolean) => {
              const next = this.settings.clone();
              next.debandingEnabled = val;
              this.store.updateSettings(next);
            })

            this.InsetDivider()
            this.SwitchSettingRow(
              '华为 XEngine 超分',
              this.hardwareCaps.xengineSpatialAvailable ? '当前设备可用' : '麒麟高刷设备自动启用',
              this.settings.xengineUpscalingEnabled,
              (val: boolean) => {
                const next = this.settings.clone();
                next.xengineUpscalingEnabled = val;
                this.store.updateSettings(next);
              }
            )
          }
        }
        .width('100%')
        .backgroundColor(XboxTheme.SURFACE)
        .borderRadius(20)

        // 3. Network Acceleration Group
        this.GroupLabel('网络加速')
        Column() {
          if (StreamSessionManager.hasBuiltInRelay()) {
            this.SwitchSettingRow(
              '内置加速中继',
              '跨网自动回退中继',
              this.settings.useBuiltInRelay,
              (val: boolean) => {
                const next = this.settings.clone();
                next.useBuiltInRelay = val;
                this.store.updateSettings(next);
              }
            )

            if (this.settings.useBuiltInRelay && this.settings.customIceUrl.trim().length === 0) {
              this.RelayNodesStatusBlock()
            }

            this.InsetDivider()
          } else if (this.settings.customIceUrl.trim().length > 0) {
            this.RelayNodesStatusBlock()
            this.InsetDivider()
          }

          this.SwitchSettingRow(
            '自建中继节点',
            '',
            this.customRelayEnabled,
            (val: boolean) => {
              this.customRelayEnabled = val;
              if (!val && this.settings.customIceUrl.trim().length > 0) {
                const next = this.settings.clone();
                next.customIceUrl = '';
                next.customIceUser = '';
                next.customIcePass = '';
                this.iceUrlDraft = '';
                this.iceUserDraft = '';
                this.icePassDraft = '';
                this.store.updateSettings(next);
                this.store.showToast('已关闭自建中继节点');
              }
            }
          )

          if (this.customRelayEnabled) {
            Column({ space: 10 }) {
              TextInput({ placeholder: 'STUN/TURN 地址，如 turn:host:3478', text: this.iceUrlDraft })
                .width('100%')
                .height(42)
                .fontSize(14)
                .fontColor(XboxTheme.TEXT_PRIMARY)
                .placeholderColor(XboxTheme.TEXT_MUTED)
                .backgroundColor(XboxTheme.SURFACE_MUTED)
                .borderRadius(12)
                .onChange((val: string) => {
                  this.iceUrlDraft = val;
                })

              Row({ space: 10 }) {
                TextInput({ placeholder: '用户名（可选）', text: this.iceUserDraft })
                  .layoutWeight(1)
                  .height(40)
                  .fontSize(14)
                  .fontColor(XboxTheme.TEXT_PRIMARY)
                  .placeholderColor(XboxTheme.TEXT_MUTED)
                  .backgroundColor(XboxTheme.SURFACE_MUTED)
                  .borderRadius(12)
                  .onChange((val: string) => {
                    this.iceUserDraft = val;
                  })

                TextInput({ placeholder: '密码（可选）', text: this.icePassDraft })
                  .type(InputType.Password)
                  .layoutWeight(1)
                  .height(40)
                  .fontSize(14)
                  .fontColor(XboxTheme.TEXT_PRIMARY)
                  .placeholderColor(XboxTheme.TEXT_MUTED)
                  .backgroundColor(XboxTheme.SURFACE_MUTED)
                  .borderRadius(12)
                  .onChange((val: string) => {
                    this.icePassDraft = val;
                  })
              }
              .width('100%')

              Button('保存节点配置')
                .width('100%')
                .height(40)
                .fontSize(14)
                .fontColor('#FFFFFF')
                .backgroundColor(XboxTheme.EMERALD_DEEP)
                .borderRadius(20)
                .onClick(() => {
                  this.saveRelayConfig();
                })

              if (this.settings.customIceUrl.trim().length > 0 && StreamSessionManager.hasBuiltInRelay()) {
                this.RelayNodesStatusBlock()
              }
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 2, bottom: 14 })
          }

          this.InsetDivider()

          this.NumberPickerRow('网络协议栈', NETWORK_STACK_OPTIONS, this.settings.networkMode, (v: number) => {
            const next = this.settings.clone();
            next.networkMode = v;
            this.store.updateSettings(next);
          })

          this.InsetDivider()

          this.NumberPickerRow('抗抖动缓冲', LATENCY_OPTIONS, this.settings.latencyProfileMs, (v: number) => {
            const next = this.settings.clone();
            next.latencyProfileMs = v;
            this.store.updateSettings(next);
          })
        }
        .width('100%')
        .backgroundColor(XboxTheme.SURFACE)
        .borderRadius(20)

        // 4. Audio & HUD Group (gamepad & K&M controls live in the dedicated Gamepad tab)
        this.GroupLabel('音频与浮层')
        Column() {
          this.SwitchSettingRow('立体声低延迟音频', '', this.settings.stereoAudio, (val: boolean) => {
            const next = this.settings.clone();
            next.stereoAudio = val;
            this.store.updateSettings(next);
          })

          this.InsetDivider()

          this.SwitchSettingRow('实时性能浮层', '', this.settings.showStatsOverlay, (val: boolean) => {
            const next = this.settings.clone();
            next.showStatsOverlay = val;
            this.store.updateSettings(next);
          })
        }
        .width('100%')
        .backgroundColor(XboxTheme.SURFACE)
        .borderRadius(20)

        // 5. Device & About Group
        this.GroupLabel('关于')
        Column() {
          this.InfoValueRow('硬件引擎', this.hardwareSummaryText())
          this.InsetDivider()
          this.InfoValueRow('版本', XboxTheme.APP_VERSION)
        }
        .width('100%')
        .backgroundColor(XboxTheme.SURFACE)
        .borderRadius(20)

        // 6. Clean HarmonyOS Destructive Actions Card
        Column() {
          Text('退出 Xbox 账号')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(XboxTheme.DANGER)
            .width('100%')
            .height(52)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.store.logoutXbox();
            })

          if (this.huaweiProfile !== null) {
            this.InsetDivider()
            Text('退出华为账号')
              .fontSize(15)
              .fontColor(XboxTheme.TEXT_SECONDARY)
              .width('100%')
              .height(50)
              .textAlign(TextAlign.Center)
              .onClick(() => {
                this.store.signOutHuaweiId();
              })
          }
        }
        .width('100%')
        .margin({ top: 6 })
        .backgroundColor(XboxTheme.SURFACE)
        .borderRadius(20)
      }
      .width('100%')
      .constraintSize({ maxWidth: 760 })
      .padding({
        left: 16,
        right: 16,
        top: this.topSafePadding + (this.isCompactLandscape() ? 8 : 8),
        bottom: this.bottomSafePadding + 20
      })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }
}
