import { common, Want } from '@kit.AbilityKit';
import { LoginWithHuaweiIDButton, loginComponentManager } from '@kit.AccountKit';
import { pasteboard, BusinessError } from '@kit.BasicServicesKit';
import { DeviceHelper } from '../common/DeviceHelper';
import { XboxTheme } from '../common/Theme';
import {
  AppSettings,
  DeviceCodeInfo,
  HardwareCapabilitiesInfo,
  HuaweiAccountProfile
} from '../model/XboxModels';
import { AppStore } from '../store/AppStore';

@Component
export struct LoginView {
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 40;
  @StorageProp('navIndicatorHeightVp') navIndicatorHeightVp: number = 24;

  @Prop breakpoint: string = 'sm';
  @Prop huaweiProfile: HuaweiAccountProfile | null = null;
  @Prop isHuaweiSigningIn: boolean = false;
  @Prop isSyncingCloud: boolean = false;
  @Prop syncStatusMessage: string = '';
  @Prop isRequestingDeviceCode: boolean = false;
  @Prop deviceCodeInfo: DeviceCodeInfo | null = null;
  @Prop errorMessage: string = '';
  @Prop settings: AppSettings = new AppSettings();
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

  @State showSyncCodeImport: boolean = false;
  @State syncCodeInput: string = '';
  @State copiedHint: string = '';

  private store: AppStore = AppStore.getInstance();
  private huaweiButtonController: loginComponentManager.LoginWithHuaweiIDButtonController =
    new loginComponentManager.LoginWithHuaweiIDButtonController()
      .setAgreementStatus(loginComponentManager.AgreementStatus.ACCEPTED)
      .onClickLoginWithHuaweiIDButton(
        (err: BusinessError | undefined, credential: loginComponentManager.HuaweiIDCredential | undefined) => {
          this.store.completeHuaweiIdButtonLogin(err, credential);
        }
      );

  private getAbilityContext(): common.UIAbilityContext | null {
    try {
      const host = this.getUIContext().getHostContext();
      if (host) {
        return host as common.UIAbilityContext;
      }
    } catch (_) {
      // Fallback to raw context stored on AppStore
    }
    return this.store.getAbilityContext();
  }

  private copyText(text: string, hint: string): void {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        this.copiedHint = hint;
        this.store.showToast(hint);
      }).catch(() => {});
    } catch (_) {
      // Ignore
    }
  }

  private openBrowser(url: string): void {
    const ctx = this.getAbilityContext();
    if (!ctx) {
      return;
    }
    const want: Want = {
      action: 'ohos.want.action.viewData',
      uri: url
    };
    ctx.startAbility(want).catch((err: BusinessError) => {
      this.store.showToast(`无法打开浏览器 (${err.code})，请手动访问 ${url}`);
    });
  }

  @Builder
  HuaweiSyncCard() {
    Column({ space: 12 }) {
      Row({ space: 12 }) {
        // Official Huawei Brand Logo
        Row() {
          SymbolGlyph($r('sys.symbol.Huawei_logo'))
            .fontSize(22)
            .fontColor(['#FFFFFF'])
        }
        .width(40)
        .height(40)
        .borderRadius(20)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .backgroundColor(XboxTheme.HUAWEI_RED)

        Column({ space: 2 }) {
          Text('华为账号')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(XboxTheme.TEXT_PRIMARY)
          Text(this.huaweiProfile !== null ? this.huaweiProfile.displayName : '跨端加密同步登录与节点')
            .fontSize(12)
            .fontColor(XboxTheme.TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.huaweiProfile !== null) {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
              .fontSize(13)
              .fontColor([XboxTheme.EMERALD_BRIGHT])
            Text('已绑定')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(XboxTheme.EMERALD_BRIGHT)
          }
          .padding({ left: 8, right: 10, top: 4, bottom: 4 })
          .backgroundColor(XboxTheme.EMERALD_TINT)
          .borderRadius(12)
        }
      }
      .width('100%')

      if (this.huaweiProfile !== null) {
        Row({ space: 10 }) {
          Button(this.isSyncingCloud ? '同步中...' : '从云端恢复')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(XboxTheme.EMERALD_BRIGHT)
            .backgroundColor(XboxTheme.EMERALD_TINT)
            .border({ width: 1, color: XboxTheme.BORDER_EMERALD })
            .borderRadius(12)
            .height(38)
            .layoutWeight(1)
            .enabled(!this.isSyncingCloud)
            .onClick(() => {
              this.store.pullFromHuaweiSync(false);
            })

          Button('退出')
            .fontSize(13)
            .fontColor(XboxTheme.TEXT_SECONDARY)
            .backgroundColor(XboxTheme.SURFACE_ELEVATED)
            .borderRadius(12)
            .height(38)
            .padding({ left: 18, right: 18 })
            .onClick(() => {
              this.store.signOutHuaweiId();
            })
        }
        .width('100%')
      } else {
        // Official HarmonyOS Account Kit HUAWEI ID Sign-In Button
        LoginWithHuaweiIDButton({
          params: {
            style: loginComponentManager.Style.BUTTON_RED,
            loginType: loginComponentManager.LoginType.ID,
            textAndIconStyle: true,
            borderRadius: 12,
            supportDarkMode: true
          },
          controller: this.huaweiButtonController
        })
          .width('100%')
          .height(44)
      }
    }
    .width('100%')
    .padding(16)
    .backgroundColor(XboxTheme.SURFACE)
    .borderRadius(18)
    .border({ width: 1, color: XboxTheme.BORDER_SUBTLE })
  }

  @Builder
  MicrosoftXboxCard() {
    Column({ space: 12 }) {
      Row({ space: 12 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.gamecontroller_fill'))
            .fontSize(20)
            .fontColor([XboxTheme.EMERALD_BRIGHT])
        }
        .width(40)
        .height(40)
        .borderRadius(20)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .backgroundColor(XboxTheme.EMERALD_TINT)
        .border({ width: 1, color: XboxTheme.BORDER_EMERALD })

        Column({ space: 2 }) {
          Text('微软 Xbox 账号')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(XboxTheme.TEXT_PRIMARY)
          Text('Remote Play · xCloud')
            .fontSize(12)
            .fontColor(XboxTheme.TEXT_SECONDARY)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')

      if (this.deviceCodeInfo !== null) {
        Column({ space: 10 }) {
          Column({ space: 4 }) {
            Text(this.deviceCodeInfo.userCode)
              .fontSize(28)
              .fontWeight(FontWeight.Bold)
              .letterSpacing(4)
              .fontColor(XboxTheme.EMERALD_BRIGHT)
            Text(this.deviceCodeInfo.verificationUri)
              .fontSize(12)
              .fontColor(XboxTheme.INFO)
          }
          .width('100%')
          .padding(14)
          .backgroundColor(XboxTheme.BG_DEEP)
          .borderRadius(14)
          .border({ width: 1, color: XboxTheme.BORDER_EMERALD })

          Row({ space: 10 }) {
            Button('复制并打开授权页')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor('#FFFFFF')
              .backgroundColor(XboxTheme.EMERALD_DEEP)
              .borderRadius(12)
              .height(40)
              .layoutWeight(1)
              .onClick(() => {
                if (this.deviceCodeInfo) {
                  this.copyText(this.deviceCodeInfo.userCode, '已复制设备码，正在打开浏览器...');
                  this.openBrowser(this.deviceCodeInfo.verificationUri);
                }
              })

            Button('取消')
              .fontSize(14)
              .fontColor(XboxTheme.TEXT_SECONDARY)
              .backgroundColor(XboxTheme.SURFACE_ELEVATED)
              .borderRadius(12)
              .height(40)
              .onClick(() => {
                this.store.cancelXboxDeviceCodeLogin();
              })
          }
          .width('100%')

          Row({ space: 8 }) {
            LoadingProgress()
              .width(16)
              .height(16)
              .color(XboxTheme.EMERALD)
            Text(this.copiedHint.length > 0 ? this.copiedHint : '等待浏览器确认授权...')
              .fontSize(12)
              .fontColor(XboxTheme.TEXT_SECONDARY)
          }
          .width('100%')
        }
        .width('100%')
      } else {
        Button(this.isRequestingDeviceCode ? '获取登录码中...' : '微软账号登录')
          .width('100%')
          .height(44)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .backgroundColor(XboxTheme.EMERALD_DEEP)
          .borderRadius(12)
          .enabled(!this.isRequestingDeviceCode)
          .onClick(() => {
            this.copiedHint = '';
            this.store.startXboxDeviceCodeLogin();
          })
      }

      // Portable Sync Code Import Toggle
      Column({ space: 8 }) {
        Row({ space: 4 }) {
          Text(this.showSyncCodeImport ? '收起同步码导入' : '同步码导入')
            .fontSize(12)
            .fontColor(XboxTheme.INFO)
          SymbolGlyph(this.showSyncCodeImport ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
            .fontSize(13)
            .fontColor([XboxTheme.INFO])
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 2, bottom: 2 })
        .onClick(() => {
          this.showSyncCodeImport = !this.showSyncCodeImport;
        })

        if (this.showSyncCodeImport) {
          TextArea({ placeholder: '粘贴 XBPAD1:... 同步码', text: this.syncCodeInput })
            .fontSize(12)
            .fontColor(XboxTheme.TEXT_PRIMARY)
            .placeholderColor(XboxTheme.TEXT_MUTED)
            .backgroundColor(XboxTheme.BG_DEEP)
            .borderRadius(10)
            .height(72)
            .width('100%')
            .onChange((val: string) => {
              this.syncCodeInput = val;
            })

          Button('导入并登录')
            .width('100%')
            .height(38)
            .fontSize(13)
            .fontColor('#FFFFFF')
            .backgroundColor(XboxTheme.SURFACE_ELEVATED)
            .borderRadius(10)
            .onClick(() => {
              this.store.importSyncCode(this.syncCodeInput);
            })
        }
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .backgroundColor(XboxTheme.SURFACE)
    .borderRadius(18)
    .border({ width: 1, color: XboxTheme.BORDER_EMERALD })
  }

  @Builder
  HardwareAccelStatusCard() {
    Column({ space: 12 }) {
      Row({ space: 12 }) {
        Row() {
          SymbolGlyph($r('sys.symbol.play_circle_badge_bolt'))
            .fontSize(20)
            .fontColor([XboxTheme.INFO])
        }
        .width(38)
        .height(38)
        .borderRadius(19)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .backgroundColor(XboxTheme.INFO_TINT)
        .border({ width: 1, color: '#403898FF' })

        Column({ space: 2 }) {
          Text('硬件加速')
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(XboxTheme.TEXT_PRIMARY)
          Text(`${DeviceHelper.getFormFactorLabel()} · ${Math.round(this.hardwareCaps.displayRefreshHz)}Hz · ${this.hardwareCaps.hwDecoderAvailable ? 'H.264 硬解' : 'H.264 解码'}`)
            .fontSize(12)
            .fontColor(XboxTheme.TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')

      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
        Row({ space: 8 }) {
          Text('硬件解码')
            .fontSize(13)
            .fontColor(XboxTheme.TEXT_PRIMARY)
          Toggle({ type: ToggleType.Switch, isOn: this.settings.hardwareDecodePreferred })
            .selectedColor(XboxTheme.EMERALD)
            .onChange((val: boolean) => {
              const next = this.settings.clone();
              next.hardwareDecodePreferred = val;
              this.store.updateSettings(next);
            })
        }
        .margin({ right: 20, bottom: 2 })

        Row({ space: 8 }) {
          Text('光流插帧')
            .fontSize(13)
            .fontColor(XboxTheme.TEXT_PRIMARY)
          Toggle({ type: ToggleType.Switch, isOn: this.settings.frameInterpolationEnabled })
            .selectedColor(XboxTheme.EMERALD)
            .onChange((val: boolean) => {
              const next = this.settings.clone();
              next.frameInterpolationEnabled = val;
              this.store.updateSettings(next);
            })
        }
        .margin({ bottom: 2 })
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .backgroundColor(XboxTheme.SURFACE)
    .borderRadius(18)
    .border({ width: 1, color: XboxTheme.BORDER_SUBTLE })
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        // Minimal Brand Hero
        Column({ space: 8 }) {
          Image($r('app.media.brand_icon'))
            .width(64)
            .height(64)
            .borderRadius(16)
            .border({ width: 1.5, color: XboxTheme.BORDER_EMERALD })

          Text('Xboxpad')
            .fontSize(this.breakpoint === 'lg' ? 30 : 24)
            .fontWeight(FontWeight.Bold)
            .fontColor(XboxTheme.TEXT_PRIMARY)

          Text('Xbox 串流 · 鸿蒙多端畅玩')
            .fontSize(13)
            .fontColor(XboxTheme.TEXT_SECONDARY)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .padding({ top: 14, bottom: 4 })

        if (this.errorMessage.length > 0) {
          Row({ space: 10 }) {
            Text(this.errorMessage)
              .fontSize(12)
              .fontColor(XboxTheme.DANGER)
              .layoutWeight(1)
            Text('关闭')
              .fontSize(12)
              .fontColor(XboxTheme.TEXT_SECONDARY)
              .onClick(() => {
                this.store.clearError();
              })
          }
          .width('100%')
          .padding(12)
          .backgroundColor(XboxTheme.DANGER_TINT)
          .borderRadius(12)
          .border({ width: 1, color: XboxTheme.DANGER })
        }

        // Responsive 2-column layout on PC / Tablet, stacked on Phone
        if (this.breakpoint === 'lg') {
          Row({ space: 16 }) {
            Column() {
              this.MicrosoftXboxCard()
            }
            .layoutWeight(1)

            Column() {
              this.HuaweiSyncCard()
            }
            .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
        } else {
          this.MicrosoftXboxCard()
          this.HuaweiSyncCard()
        }

        this.HardwareAccelStatusCard()
      }
      .width('100%')
      .constraintSize({ maxWidth: 920 })
      .padding({
        left: 18,
        right: 18,
        top: this.statusBarHeightVp + 10,
        bottom: Math.max(this.navIndicatorHeightVp, 24) + 12
      })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }
}
