import { XboxTheme } from '../common/Theme';
import { RelayNodeProbe, StreamTarget, XboxConsole } from '../model/XboxModels';
import { StreamSessionManager } from '../services/StreamSessionManager';
import { AppStore } from '../store/AppStore';

@Component
export struct HomeConsolesView {
  @StorageProp('isLandscape') isLandscape: boolean = false;
  @StorageProp('windowHeightVp') windowHeightVp: number = 844;

  @Prop breakpoint: string = 'sm';
  @Prop consoles: Array<XboxConsole> = [];
  @Prop isLoading: boolean = false;
  @Prop gamertag: string = '';
  @Prop customIceUrl: string = '';
  @Prop useBuiltInRelay: boolean = true;
  @Prop relayNodes: Array<RelayNodeProbe> = [];
  @Prop isSynced: boolean = false;
  @Prop topSafePadding: number = 0;
  @Prop bottomSafePadding: number = 0;
  onOpenSettings: () => void = () => {};
  onStartStream: (target: StreamTarget) => void = () => {};

  private store: AppStore = AppStore.getInstance();

  private isCompactLandscape(): boolean {
    return this.isLandscape && this.windowHeightVp < 520;
  }

  private gridTemplate(): string {
    if (this.consoles.length <= 1) {
      return '1fr';
    }
    if (this.breakpoint === 'lg') {
      return '1fr 1fr 1fr';
    }
    if (this.breakpoint === 'md' || this.isLandscape) {
      return '1fr 1fr';
    }
    return '1fr';
  }

  private accelModeBadge(): string {
    if (this.relayNodes.length > 0 && (this.customIceUrl.trim().length > 0 || this.useBuiltInRelay)) {
      const best = this.relayNodes[0];
      if (best.reachable && best.rttMs > 0) {
        return `${best.location} ${best.rttMs}ms`;
      }
      if (best.location.length > 0) {
        return best.location;
      }
    }
    if (this.customIceUrl.trim().length > 0) {
      return '自建中继加速';
    }
    if (this.useBuiltInRelay && StreamSessionManager.hasBuiltInRelay()) {
      return '内置中继加速';
    }
    return '局域网直连';
  }

  private consoleProductImage(item: XboxConsole): Resource {
    const raw = (item.consoleType || '').toLowerCase();
    if (raw.includes('seriess') || raw.includes('lockhart')) {
      return $r('app.media.console_series_s');
    }
    if (raw.includes('xboxone') || raw.includes('durango') || raw.includes('scorpio')) {
      return $r('app.media.console_xbox_one');
    }
    return $r('app.media.console_series_x');
  }

  private powerDotColor(item: XboxConsole): string {
    if (item.isOnline()) {
      return XboxTheme.EMERALD_BRIGHT;
    }
    if (item.isStandby()) {
      return XboxTheme.WARNING;
    }
    return XboxTheme.TEXT_MUTED;
  }

  private powerBadgeBg(item: XboxConsole): string {
    if (item.isOnline()) {
      return '#1F1FD670';
    }
    if (item.isStandby()) {
      return '#22FA9F29';
    }
    return '#18FFFFFF';
  }

  private startConsoleStream(item: XboxConsole): void {
    const target: StreamTarget = {
      streamType: 'home',
      sessionId: item.serverId,
      displayTitle: item.deviceName,
      subtitle: item.friendlyConsoleType()
    };
    this.onStartStream(target);
  }

  @Builder
  PowerStatusBadge(item: XboxConsole) {
    Row({ space: 6 }) {
      Column()
        .width(7)
        .height(7)
        .borderRadius(4)
        .backgroundColor(this.powerDotColor(item))
      Text(item.powerDisplayText())
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.powerDotColor(item))
    }
    .padding({ left: 10, right: 11, top: 5, bottom: 5 })
    .backgroundColor(this.powerBadgeBg(item))
    .borderRadius(14)
  }

  @Builder
  RefreshCircleButton() {
    Row() {
      if (this.isLoading) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color(XboxTheme.EMERALD_BRIGHT)
      } else {
        SymbolGlyph($r('sys.symbol.arrow_clockwise'))
          .fontSize(18)
          .fontColor([XboxTheme.TEXT_PRIMARY])
      }
    }
    .width(36)
    .height(36)
    .borderRadius(18)
    .backgroundColor(XboxTheme.SURFACE_ELEVATED)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      if (!this.isLoading) {
        this.store.refreshAll(true);
      }
    })
  }

  @Builder
  ConsoleProductStage(item: XboxConsole, stageWidth: number | string, stageHeight: number, imgHeight: number) {
    Stack({ alignContent: Alignment.Center }) {
      // Feathered studio radial spotlight glow beneath real hardware cutout (no hard blur clip)
      Column()
        .width('100%')
        .height('100%')
        .radialGradient({
          center: ['50%', '52%'],
          radius: imgHeight * 0.72,
          colors: item.isOnline()
            ? [['#381FD670', 0.0], ['#161FD670', 0.45], ['#001FD670', 1.0]]
            : [['#226E7B8C', 0.0], ['#0C6E7B8C', 0.45], ['#006E7B8C', 1.0]]
        })

      Image(this.consoleProductImage(item))
        .height(imgHeight)
        .width('92%')
        .objectFit(ImageFit.Contain)
        .interpolation(ImageInterpolation.High)
    }
    .width(stageWidth)
    .height(stageHeight)
  }

  @Builder
  ConsoleCard(item: XboxConsole) {
    if (this.isCompactLandscape() && this.consoles.length === 1) {
      // Wide horizontal real-photo Hero Card for phone landscape
      Row({ space: 22 }) {
        this.ConsoleProductStage(item, 210, 174, 162)

        Column({ space: 14 }) {
          Row({ space: 10 }) {
            Column({ space: 4 }) {
              Row({ space: 10 }) {
                Text(item.deviceName)
                  .fontSize(22)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(XboxTheme.TEXT_PRIMARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                this.PowerStatusBadge(item)
              }

              Row({ space: 6 }) {
                Text(item.friendlyConsoleType())
                  .fontSize(13)
                  .fontColor(XboxTheme.TEXT_SECONDARY)
                Text('·')
                  .fontSize(13)
                  .fontColor(XboxTheme.TEXT_MUTED)
                Text(this.accelModeBadge())
                  .fontSize(13)
                  .fontColor(XboxTheme.EMERALD_BRIGHT)
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            this.RefreshCircleButton()
          }
          .width('100%')

          Row({ space: 10 }) {
            Button() {
              Row({ space: 7 }) {
                SymbolGlyph($r('sys.symbol.play_fill'))
                  .fontSize(14)
                  .fontColor(['#FFFFFF'])
                Text('开始串流')
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#FFFFFF')
              }
            }
            .height(44)
            .layoutWeight(1)
            .backgroundColor(XboxTheme.EMERALD_DEEP)
            .borderRadius(22)
            .onClick(() => {
              this.startConsoleStream(item);
            })

            Button() {
              Row({ space: 6 }) {
                SymbolGlyph(item.isOnline() ? $r('sys.symbol.power') : $r('sys.symbol.bolt_1'))
                  .fontSize(15)
                  .fontColor([item.isOnline() ? XboxTheme.TEXT_PRIMARY : XboxTheme.EMERALD_BRIGHT])
                Text(item.isOnline() ? '关机' : '唤醒')
                  .fontSize(14)
                  .fontColor(item.isOnline() ? XboxTheme.TEXT_PRIMARY : XboxTheme.EMERALD_BRIGHT)
              }
            }
            .height(44)
            .padding({ left: 18, right: 20 })
            .backgroundColor(item.isOnline() ? XboxTheme.SURFACE_ELEVATED : '#221FD670')
            .borderRadius(22)
            .onClick(() => {
              this.store.sendConsolePower(item, !item.isOnline());
            })
          }
          .width('100%')
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      }
      .width('100%')
      .padding({ left: 20, right: 22, top: 18, bottom: 18 })
      .linearGradient({
        angle: 145,
        colors: item.isOnline()
          ? [['#FF17221E', 0.0], ['#FF15181E', 0.55], ['#FF14161B', 1.0]]
          : [['#FF17191F', 0.0], ['#FF14161B', 1.0]]
      })
      .borderRadius(24)
      .border({ width: 0.5, color: item.isOnline() ? '#331FD670' : XboxTheme.DIVIDER })
    } else {
      // Flagship HarmonyOS Smart-Device Real-Photo Showcase Card (Portrait / Tablet / PC)
      Column({ space: 14 }) {
        // Card top info bar
        Row({ space: 10 }) {
          Column({ space: 3 }) {
            Text(item.deviceName)
              .fontSize(21)
              .fontWeight(FontWeight.Bold)
              .fontColor(XboxTheme.TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Row({ space: 6 }) {
              Text(item.friendlyConsoleType())
                .fontSize(13)
                .fontColor(XboxTheme.TEXT_SECONDARY)
              Text('·')
                .fontSize(13)
                .fontColor(XboxTheme.TEXT_MUTED)
              Text(this.accelModeBadge())
                .fontSize(13)
                .fontColor(XboxTheme.EMERALD_BRIGHT)
            }
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          this.PowerStatusBadge(item)
        }
        .width('100%')

        // Real Xbox Studio Photography Product Stage
        this.ConsoleProductStage(item, '100%', 204, 186)

        // HarmonyOS Native Pill Action Bar
        Row({ space: 10 }) {
          Button() {
            Row({ space: 7 }) {
              SymbolGlyph($r('sys.symbol.play_fill'))
                .fontSize(15)
                .fontColor(['#FFFFFF'])
              Text('开始串流')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor('#FFFFFF')
            }
          }
          .height(46)
          .layoutWeight(1)
          .backgroundColor(XboxTheme.EMERALD_DEEP)
          .borderRadius(23)
          .onClick(() => {
            this.startConsoleStream(item);
          })

          Button() {
            Row({ space: 5 }) {
              SymbolGlyph(item.isOnline() ? $r('sys.symbol.power') : $r('sys.symbol.bolt_1'))
                .fontSize(16)
                .fontColor([item.isOnline() ? XboxTheme.TEXT_PRIMARY : XboxTheme.EMERALD_BRIGHT])
              Text(item.isOnline() ? '关机' : '唤醒')
                .fontSize(14)
                .fontColor(item.isOnline() ? XboxTheme.TEXT_PRIMARY : XboxTheme.EMERALD_BRIGHT)
            }
          }
          .height(46)
          .padding({ left: 18, right: 20 })
          .backgroundColor(item.isOnline() ? XboxTheme.SURFACE_ELEVATED : '#221FD670')
          .borderRadius(23)
          .onClick(() => {
            this.store.sendConsolePower(item, !item.isOnline());
          })
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 20, bottom: 20 })
      .linearGradient({
        angle: 165,
        colors: item.isOnline()
          ? [['#FF17241F', 0.0], ['#FF15181E', 0.55], ['#FF13151A', 1.0]]
          : [['#FF181A20', 0.0], ['#FF14161B', 1.0]]
      })
      .borderRadius(24)
      .border({ width: 0.5, color: item.isOnline() ? '#331FD670' : XboxTheme.DIVIDER })
    }
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        // Single clean HarmonyOS native page title bar (omitted when single-console landscape card is shown)
        if (!(this.isCompactLandscape() && this.consoles.length === 1)) {
          Row({ space: 10 }) {
            Column({ space: 2 }) {
              Text('我的主机')
                .fontSize(28)
                .fontWeight(FontWeight.Bold)
                .fontColor(XboxTheme.TEXT_PRIMARY)
              if (this.gamertag.length > 0) {
                Text(this.gamertag)
                  .fontSize(12)
                  .fontColor(XboxTheme.TEXT_SECONDARY)
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            if (this.isSynced && !this.isCompactLandscape()) {
              Row({ space: 5 }) {
                SymbolGlyph($r('sys.symbol.icloud_badge_arrow_2_circlepath_fill'))
                  .fontSize(14)
                  .fontColor([XboxTheme.EMERALD_BRIGHT])
                Text('已同步')
                  .fontSize(11)
                  .fontColor(XboxTheme.EMERALD_BRIGHT)
              }
              .height(32)
              .padding({ left: 10, right: 11 })
              .backgroundColor('#1F1FD670')
              .borderRadius(16)
              .onClick(() => {
                this.onOpenSettings();
              })
            }

            this.RefreshCircleButton()
          }
          .width('100%')
          .padding({ top: 4, bottom: 2 })
        }

        if (this.consoles.length === 0) {
          Column({ space: 14 }) {
            Image($r('app.media.console_series_x'))
              .height(136)
              .objectFit(ImageFit.Contain)
              .opacity(0.65)
            Text(this.isLoading ? '正在发现你的 Xbox 主机...' : '未发现已开启远程功能的主机')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(XboxTheme.TEXT_PRIMARY)
            Text('请在主机设置开启「远程功能」后刷新')
              .fontSize(12)
              .fontColor(XboxTheme.TEXT_SECONDARY)
            Button(this.isLoading ? '刷新中...' : '重新扫描')
              .fontSize(14)
              .fontColor('#FFFFFF')
              .backgroundColor(XboxTheme.EMERALD_DEEP)
              .borderRadius(20)
              .height(40)
              .padding({ left: 24, right: 24 })
              .enabled(!this.isLoading)
              .onClick(() => {
                this.store.refreshAll(true);
              })
          }
          .width('100%')
          .padding({ top: 36, bottom: 36, left: 20, right: 20 })
          .backgroundColor(XboxTheme.SURFACE)
          .borderRadius(24)
          .alignItems(HorizontalAlign.Center)
        } else if (this.consoles.length === 1) {
          this.ConsoleCard(this.consoles[0])
        } else {
          Grid() {
            ForEach(this.consoles, (item: XboxConsole) => {
              GridItem() {
                this.ConsoleCard(item)
              }
            }, (item: XboxConsole) => `${item.serverId}_${item.powerState}`)
          }
          .columnsTemplate(this.gridTemplate())
          .columnsGap(14)
          .rowsGap(14)
          .width('100%')
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: 960 })
      .padding({
        left: 16,
        right: 16,
        top: this.topSafePadding + (this.isCompactLandscape() ? 10 : 8),
        bottom: this.bottomSafePadding + 16
      })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }
}
