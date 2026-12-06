import { DeviceHelper } from '../common/DeviceHelper';
import { XboxTheme } from '../common/Theme';
import {
  AppSettings,
  CloudGame,
  DeviceCodeInfo,
  HardwareCapabilitiesInfo,
  HuaweiAccountProfile,
  RelayNodeProbe,
  StreamTarget,
  XboxConsole
} from '../model/XboxModels';
import { AppStore, StoreListener } from '../store/AppStore';
import { LoginView } from '../components/LoginView';
import { HomeConsolesView } from '../components/HomeConsolesView';
import { CloudGamesView } from '../components/CloudGamesView';
import { GamepadView } from '../components/GamepadView';
import { SettingsView } from '../components/SettingsView';

interface NavTabItem {
  index: number;
  label: string;
  compactLabel: string;
  icon: Resource;
  activeIcon: Resource;
}

const NAV_TABS: Array<NavTabItem> = [
  {
    index: 0,
    label: '我的主机',
    compactLabel: '主机',
    icon: $r('sys.symbol.house'),
    activeIcon: $r('sys.symbol.house_fill')
  },
  {
    index: 1,
    label: '云游戏',
    compactLabel: '云游戏',
    icon: $r('sys.symbol.cloud'),
    activeIcon: $r('sys.symbol.cloud_fill')
  },
  {
    index: 2,
    label: '手柄与操控',
    compactLabel: '手柄',
    icon: $r('sys.symbol.gamecontroller'),
    activeIcon: $r('sys.symbol.gamecontroller_fill')
  },
  {
    index: 3,
    label: '设置',
    compactLabel: '设置',
    icon: $r('sys.symbol.gearshape'),
    activeIcon: $r('sys.symbol.gearshape_fill')
  }
];

@Entry
@Component
struct Index {
  @StorageProp('breakpoint') breakpoint: string = 'sm';
  @StorageProp('isLandscape') isLandscape: boolean = false;
  @StorageProp('windowHeightVp') windowHeightVp: number = 844;
  @StorageProp('statusBarHeightVp') statusBarHeightVp: number = 40;
  @StorageProp('navIndicatorHeightVp') navIndicatorHeightVp: number = 24;
  @StorageProp('cutoutLeftVp') cutoutLeftVp: number = 0;
  @StorageProp('cutoutRightVp') cutoutRightVp: number = 0;

  @State selectedTab: number = 0;
  @State huaweiProfile: HuaweiAccountProfile | null = null;
  @State isHuaweiSigningIn: boolean = false;
  @State isSyncingCloud: boolean = false;
  @State lastSyncAtMs: number = 0;
  @State syncStatusMessage: string = '';

  @State isXboxSignedIn: boolean = false;
  @State isLoadingData: boolean = false;
  @State isRequestingDeviceCode: boolean = false;
  @State deviceCodeInfo: DeviceCodeInfo | null = null;
  @State gamertag: string = '';
  @State consoles: Array<XboxConsole> = [];
  @State cloudGames: Array<CloudGame> = [];
  @State cloudAuthWarning: string = '';
  @State errorMessage: string = '';
  @State settings: AppSettings = new AppSettings();
  @State hardwareCaps: HardwareCapabilitiesInfo = {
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
  @State relayNodes: Array<RelayNodeProbe> = [];
  @State isProbingRelays: boolean = false;

  private store: AppStore = AppStore.getInstance();
  private lastToast: string = '';
  private storeListener: StoreListener = () => {
    this.syncFromStore();
  };

  aboutToAppear(): void {
    this.store.subscribe(this.storeListener);
    const ctx = this.store.getAbilityContext();
    if (ctx) {
      this.store.initialize(ctx);
    }
    this.syncFromStore();
  }

  aboutToDisappear(): void {
    this.store.unsubscribe(this.storeListener);
  }

  private syncFromStore(): void {
    this.huaweiProfile = this.store.huaweiProfile;
    this.isHuaweiSigningIn = this.store.isHuaweiSigningIn;
    this.isSyncingCloud = this.store.isSyncingCloud;
    this.lastSyncAtMs = this.store.lastSyncAtMs;
    this.syncStatusMessage = this.store.syncStatusMessage;
    this.isXboxSignedIn = this.store.isXboxSignedIn;
    this.isLoadingData = this.store.isLoadingData;
    this.isRequestingDeviceCode = this.store.isRequestingDeviceCode;
    this.deviceCodeInfo = this.store.deviceCodeInfo;
    this.gamertag = this.store.gamertag;
    this.consoles = this.store.consoles.slice();
    this.cloudGames = this.store.cloudGames.slice();
    this.cloudAuthWarning = this.store.cloudAuthWarning;
    this.errorMessage = this.store.errorMessage;
    this.settings = this.store.settings.clone();
    this.hardwareCaps = this.store.hardwareCaps;
    this.relayNodes = this.store.relayNodes.slice();
    this.isProbingRelays = this.store.isProbingRelays;

    if (this.store.toastMessage.length > 0 && this.store.toastMessage !== this.lastToast) {
      this.lastToast = this.store.toastMessage;
      try {
        this.getUIContext().getPromptAction().showToast({ message: this.store.toastMessage, duration: 2400 });
      } catch (_) {
        // Ignore
      }
      this.store.toastMessage = '';
      this.lastToast = '';
    }
  }

  private launchStream(target: StreamTarget): void {
    this.store.prepareStreamTarget(target);
    try {
      this.getUIContext().getRouter().pushUrl({ url: 'pages/StreamPlayerPage' });
    } catch (_) {
      this.store.showToast('无法打开串流播放页');
    }
  }

  private useLandscapeTopBar(): boolean {
    return this.isLandscape && this.windowHeightVp < 520;
  }

  private useSideRailLayout(): boolean {
    return !this.useLandscapeTopBar() && (this.breakpoint === 'lg' || this.breakpoint === 'md');
  }

  private useExpandedSidebar(): boolean {
    return this.breakpoint === 'lg' && this.windowHeightVp >= 520;
  }

  private landscapeLeftInset(): number {
    if (!this.isLandscape) {
      return 0;
    }
    if (this.cutoutLeftVp > 0) {
      return this.cutoutLeftVp + 10;
    }
    return DeviceHelper.isPhone() ? 44 : 16;
  }

  private landscapeRightInset(): number {
    if (!this.isLandscape) {
      return 0;
    }
    if (this.cutoutRightVp > 0) {
      return this.cutoutRightVp + 10;
    }
    return DeviceHelper.isPhone() ? 24 : 16;
  }

  private portraitBottomBarTotalHeight(): number {
    // 52vp native HarmonyOS tab bar content + home indicator safe area
    return 56 + Math.max(this.navIndicatorHeightVp, 10);
  }

  private landscapeTopBarTotalHeight(): number {
    return Math.max(this.statusBarHeightVp, 8) + 46;
  }

  private activeTopInset(): number {
    if (this.useLandscapeTopBar()) {
      return this.landscapeTopBarTotalHeight();
    }
    return this.statusBarHeightVp;
  }

  private activeBottomInset(): number {
    if (this.useLandscapeTopBar()) {
      return Math.max(this.navIndicatorHeightVp, 12);
    }
    if (this.useSideRailLayout()) {
      return Math.max(this.navIndicatorHeightVp, 16);
    }
    return this.portraitBottomBarTotalHeight();
  }

  @Builder
  AccountSyncPill() {
    Row({ space: 5 }) {
      SymbolGlyph(this.huaweiProfile !== null
        ? $r('sys.symbol.icloud_badge_arrow_2_circlepath_fill')
        : $r('sys.symbol.person_crop_circle_fill'))
        .fontSize(14)
        .fontColor([this.huaweiProfile !== null ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_SECONDARY])
      Text(this.huaweiProfile !== null ? '已同步' : (this.gamertag.length > 0 ? this.gamertag : '账号'))
        .fontSize(11)
        .fontColor(this.huaweiProfile !== null ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_SECONDARY)
        .maxLines(1)
        .constraintSize({ maxWidth: 100 })
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .height(30)
    .padding({ left: 10, right: 11 })
    .backgroundColor(this.huaweiProfile !== null ? '#1F1FD670' : '#1AFFFFFF')
    .borderRadius(15)
    .onClick(() => {
      this.selectedTab = 3;
    })
  }

  @Builder
  PhoneLandscapeTopNav() {
    Row({ space: 12 }) {
      Row({ space: 7 }) {
        Image($r('app.media.brand_icon'))
          .width(22)
          .height(22)
          .borderRadius(6)
        Text('Xboxpad')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(XboxTheme.TEXT_PRIMARY)
      }

      Blank()

      // HarmonyOS SegmentButton-style translucent capsule switcher
      Row({ space: 2 }) {
        ForEach(NAV_TABS, (tab: NavTabItem) => {
          Row({ space: 5 }) {
            SymbolGlyph(this.selectedTab === tab.index ? tab.activeIcon : tab.icon)
              .fontSize(15)
              .fontColor([this.selectedTab === tab.index ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_SECONDARY])
            Text(tab.compactLabel)
              .fontSize(12)
              .fontWeight(this.selectedTab === tab.index ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.selectedTab === tab.index ? XboxTheme.TEXT_PRIMARY : XboxTheme.TEXT_SECONDARY)
          }
          .height(32)
          .padding({ left: 15, right: 15 })
          .borderRadius(16)
          .backgroundColor(this.selectedTab === tab.index ? '#26FFFFFF' : Color.Transparent)
          .onClick(() => {
            this.selectedTab = tab.index;
          })
        }, (tab: NavTabItem) => `land_${tab.index}`)
      }
      .padding(3)
      .backgroundColor('#14FFFFFF')
      .borderRadius(19)

      Blank()

      this.AccountSyncPill()
    }
    .width('100%')
    .padding({
      top: Math.max(this.statusBarHeightVp, 6),
      bottom: 6,
      left: this.landscapeLeftInset(),
      right: this.landscapeRightInset()
    })
    .backgroundColor('#BA090B0E')
    .backgroundBlurStyle(BlurStyle.COMPONENT_THICK, {
      colorMode: ThemeColorMode.DARK,
      adaptiveColor: AdaptiveColor.DEFAULT
    })
    .border({ width: { bottom: 0.5 }, color: XboxTheme.DIVIDER })
  }

  @Builder
  SideNavigationRail() {
    Column({ space: this.useExpandedSidebar() ? 8 : 6 }) {
      Row({ space: 10 }) {
        Image($r('app.media.brand_icon'))
          .width(this.useExpandedSidebar() ? 32 : 28)
          .height(this.useExpandedSidebar() ? 32 : 28)
          .borderRadius(8)
        if (this.useExpandedSidebar()) {
          Column({ space: 1 }) {
            Text('Xboxpad')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(XboxTheme.TEXT_PRIMARY)
            Text(DeviceHelper.getFormFactorLabel())
              .fontSize(11)
              .fontColor(XboxTheme.TEXT_SECONDARY)
          }
          .alignItems(HorizontalAlign.Start)
        }
      }
      .width('100%')
      .justifyContent(this.useExpandedSidebar() ? FlexAlign.Start : FlexAlign.Center)
      .padding({ top: 10, bottom: 12, left: 6, right: 6 })

      ForEach(NAV_TABS, (tab: NavTabItem) => {
        if (this.useExpandedSidebar()) {
          Row({ space: 12 }) {
            SymbolGlyph(this.selectedTab === tab.index ? tab.activeIcon : tab.icon)
              .fontSize(20)
              .fontColor([this.selectedTab === tab.index ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_SECONDARY])

            Text(tab.label)
              .fontSize(14)
              .fontWeight(this.selectedTab === tab.index ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.selectedTab === tab.index ? XboxTheme.TEXT_PRIMARY : XboxTheme.TEXT_SECONDARY)
              .layoutWeight(1)
          }
          .width('100%')
          .height(44)
          .padding({ left: 14, right: 12 })
          .backgroundColor(this.selectedTab === tab.index ? '#1AFFFFFF' : Color.Transparent)
          .borderRadius(12)
          .onClick(() => {
            this.selectedTab = tab.index;
          })
        } else {
          Column({ space: 4 }) {
            SymbolGlyph(this.selectedTab === tab.index ? tab.activeIcon : tab.icon)
              .fontSize(22)
              .fontColor([this.selectedTab === tab.index ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_SECONDARY])
            Text(tab.compactLabel)
              .fontSize(10)
              .fontWeight(this.selectedTab === tab.index ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.selectedTab === tab.index ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_MUTED)
          }
          .width('100%')
          .padding({ top: 10, bottom: 10 })
          .borderRadius(12)
          .backgroundColor(this.selectedTab === tab.index ? '#16FFFFFF' : Color.Transparent)
          .alignItems(HorizontalAlign.Center)
          .onClick(() => {
            this.selectedTab = tab.index;
          })
        }
      }, (tab: NavTabItem) => `side_${tab.index}`)

      Blank()

      if (this.useExpandedSidebar()) {
        Row({ space: 10 }) {
          Row() {
            SymbolGlyph(this.huaweiProfile !== null
              ? $r('sys.symbol.Huawei_logo')
              : $r('sys.symbol.person_crop_circle_fill'))
              .fontSize(16)
              .fontColor(['#FFFFFF'])
          }
          .width(34)
          .height(34)
          .borderRadius(17)
          .backgroundColor(this.huaweiProfile !== null ? XboxTheme.HUAWEI_RED : XboxTheme.SURFACE_ELEVATED)
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)

          Column({ space: 2 }) {
            Text(this.huaweiProfile !== null ? this.huaweiProfile.displayName : (this.gamertag || 'Xbox 玩家'))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(XboxTheme.TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.huaweiProfile !== null ? '华为云同步已开启' : '点击设置跨端同步')
              .fontSize(11)
              .fontColor(this.huaweiProfile !== null ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_MUTED)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .padding(10)
        .backgroundColor(XboxTheme.SURFACE)
        .borderRadius(14)
        .onClick(() => {
          this.selectedTab = 3;
        })
      } else {
        Row() {
          SymbolGlyph(this.huaweiProfile !== null
            ? $r('sys.symbol.icloud_badge_arrow_2_circlepath_fill')
            : $r('sys.symbol.person_crop_circle_fill'))
            .fontSize(20)
            .fontColor([this.huaweiProfile !== null ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_SECONDARY])
        }
        .width(40)
        .height(40)
        .borderRadius(20)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .backgroundColor(this.huaweiProfile !== null ? '#1F1FD670' : XboxTheme.SURFACE)
        .onClick(() => {
          this.selectedTab = 3;
        })
      }
    }
    .width(this.useExpandedSidebar() ? 228 : 74)
    .height('100%')
    .padding({
      left: this.useExpandedSidebar() ? 14 : 8,
      right: this.useExpandedSidebar() ? 14 : 8,
      top: Math.max(this.statusBarHeightVp, 12),
      bottom: Math.max(this.navIndicatorHeightVp, 14)
    })
    .backgroundColor(XboxTheme.BG_BASE)
    .border({ width: { right: 0.5 }, color: XboxTheme.DIVIDER })
  }

  @Builder
  ActiveTabContent() {
    Column() {
      if (this.selectedTab === 0) {
        HomeConsolesView({
          breakpoint: this.breakpoint,
          consoles: this.consoles,
          isLoading: this.isLoadingData,
          gamertag: this.gamertag,
          customIceUrl: this.settings.customIceUrl,
          useBuiltInRelay: this.settings.useBuiltInRelay,
          relayNodes: this.relayNodes,
          isSynced: this.huaweiProfile !== null,
          topSafePadding: this.activeTopInset(),
          bottomSafePadding: this.activeBottomInset(),
          onOpenSettings: () => {
            this.selectedTab = 3;
          },
          onStartStream: (target: StreamTarget) => {
            this.launchStream(target);
          }
        })
          .layoutWeight(1)
      } else if (this.selectedTab === 1) {
        CloudGamesView({
          breakpoint: this.breakpoint,
          games: this.cloudGames,
          isLoading: this.isLoadingData,
          warningMessage: this.cloudAuthWarning,
          forceRegionIP: this.settings.forceRegionIP,
          favoriteIds: this.settings.favoriteGameIds,
          topSafePadding: this.activeTopInset(),
          bottomSafePadding: this.activeBottomInset(),
          onStartStream: (target: StreamTarget) => {
            this.launchStream(target);
          }
        })
          .layoutWeight(1)
      } else if (this.selectedTab === 2) {
        GamepadView({
          breakpoint: this.breakpoint,
          settings: this.settings,
          topSafePadding: this.activeTopInset(),
          bottomSafePadding: this.activeBottomInset()
        })
          .layoutWeight(1)
      } else {
        SettingsView({
          breakpoint: this.breakpoint,
          settings: this.settings,
          huaweiProfile: this.huaweiProfile,
          isHuaweiSigningIn: this.isHuaweiSigningIn,
          isSyncingCloud: this.isSyncingCloud,
          lastSyncAtMs: this.lastSyncAtMs,
          syncStatusMessage: this.syncStatusMessage,
          gamertag: this.gamertag,
          hardwareCaps: this.hardwareCaps,
          relayNodes: this.relayNodes,
          isProbingRelays: this.isProbingRelays,
          topSafePadding: this.activeTopInset(),
          bottomSafePadding: this.activeBottomInset()
        })
          .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .padding(this.useLandscapeTopBar()
      ? { left: Math.max(this.landscapeLeftInset() - 12, 0), right: Math.max(this.landscapeRightInset() - 12, 0) }
      : { left: 0, right: 0 })
  }

  @Builder
  PhoneBottomBar() {
    // True HarmonyOS NEXT native translucent frosted-glass bottom tab bar (extends edge-to-edge behind gesture bar)
    Row() {
      ForEach(NAV_TABS, (tab: NavTabItem) => {
        Column({ space: 3 }) {
          SymbolGlyph(this.selectedTab === tab.index ? tab.activeIcon : tab.icon)
            .fontSize(24)
            .fontColor([this.selectedTab === tab.index ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_SECONDARY])

          Text(tab.compactLabel)
            .fontSize(10)
            .fontWeight(this.selectedTab === tab.index ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.selectedTab === tab.index ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_SECONDARY)
        }
        .layoutWeight(1)
        .height(48)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .onClick(() => {
          this.selectedTab = tab.index;
        })
      }, (tab: NavTabItem) => `phone_${tab.index}`)
    }
    .width('100%')
    .padding({
      top: 4,
      bottom: Math.max(this.navIndicatorHeightVp, 10),
      left: 12,
      right: 12
    })
    .backgroundColor('#B8090B0E')
    .backgroundBlurStyle(BlurStyle.COMPONENT_THICK, {
      colorMode: ThemeColorMode.DARK,
      adaptiveColor: AdaptiveColor.DEFAULT
    })
    .border({ width: { top: 0.5 }, color: XboxTheme.DIVIDER })
  }

  build() {
    Column() {
      if (!this.isXboxSignedIn) {
        LoginView({
          breakpoint: this.breakpoint,
          huaweiProfile: this.huaweiProfile,
          isHuaweiSigningIn: this.isHuaweiSigningIn,
          isSyncingCloud: this.isSyncingCloud,
          syncStatusMessage: this.syncStatusMessage,
          isRequestingDeviceCode: this.isRequestingDeviceCode,
          deviceCodeInfo: this.deviceCodeInfo,
          errorMessage: this.errorMessage,
          settings: this.settings,
          hardwareCaps: this.hardwareCaps
        })
      } else if (this.useLandscapeTopBar()) {
        // Phone Landscape: Edge-to-edge scrolling content beneath translucent HarmonyOS top capsule bar
        Stack({ alignContent: Alignment.Top }) {
          this.ActiveTabContent()
          this.PhoneLandscapeTopNav()
        }
        .width('100%')
        .height('100%')
      } else if (this.useSideRailLayout()) {
        // Tablet & PC (2in1): Adaptive split sidebar shell
        Row() {
          this.SideNavigationRail()
          Column() {
            this.ActiveTabContent()
          }
          .layoutWeight(1)
          .height('100%')
        }
        .width('100%')
        .height('100%')
      } else {
        // Phone Portrait: Seamless edge-to-edge content scrolling underneath translucent HarmonyOS bars
        Stack({ alignContent: Alignment.Bottom }) {
          this.ActiveTabContent()

          // Subtle top status-bar scrim so scrolled content dissolves cleanly behind the system clock
          if (this.statusBarHeightVp > 0) {
            Column()
              .width('100%')
              .height(this.statusBarHeightVp + 10)
              .position({ x: 0, y: 0 })
              .linearGradient({
                angle: 180,
                colors: [['#FA000000', 0.0], ['#CC000000', 0.68], ['#00000000', 1.0]]
              })
              .hitTestBehavior(HitTestMode.None)
          }

          this.PhoneBottomBar()
        }
        .width('100%')
        .height('100%')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(XboxTheme.BG_DEEP)
  }
}
