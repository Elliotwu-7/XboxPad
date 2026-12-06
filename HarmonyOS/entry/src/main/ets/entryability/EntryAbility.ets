import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { DeviceHelper } from '../common/DeviceHelper';
import { XboxTheme } from '../common/Theme';
import { AutoTestRunner } from '../services/AutoTestRunner';
import { AppStore } from '../store/AppStore';

const LOG_DOMAIN: number = 0x3210;
const LOG_TAG: string = 'EntryAbility';

export default class EntryAbility extends UIAbility {
  private pendingAutoTest: boolean = false;

  private checkAutoTestParam(want: Want): boolean {
    if (want && want.parameters) {
      const flag = want.parameters['autotest'];
      if (flag === true || flag === 'true' || flag === 1) {
        return true;
      }
    }
    return false;
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'Xboxpad EntryAbility onCreate form=%{public}s',
      DeviceHelper.getFormFactorLabel());
    this.pendingAutoTest = this.checkAutoTestParam(want);
    AppStore.getInstance().setAbilityContext(this.context);
    AppStorage.setOrCreate('deviceFormFactor', DeviceHelper.getFormFactor());
    AppStorage.setOrCreate('breakpoint', DeviceHelper.isPc() ? 'lg' : (DeviceHelper.isTablet() ? 'md' : 'sm'));
    AppStorage.setOrCreate('isLandscape', DeviceHelper.isPc() || DeviceHelper.isTablet());
    AppStorage.setOrCreate('windowWidthVp', DeviceHelper.isPc() ? 1200 : (DeviceHelper.isTablet() ? 960 : 390));
    AppStorage.setOrCreate('windowHeightVp', DeviceHelper.isPc() ? 800 : (DeviceHelper.isTablet() ? 640 : 844));
    AppStorage.setOrCreate('statusBarHeightVp', DeviceHelper.isPc() ? 0 : 40);
    AppStorage.setOrCreate('navIndicatorHeightVp', DeviceHelper.isPc() ? 0 : 24);
    AppStorage.setOrCreate('cutoutLeftVp', 0);
    AppStorage.setOrCreate('cutoutRightVp', 0);
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (this.checkAutoTestParam(want)) {
      AutoTestRunner.runAll().catch(() => {});
    }
  }

  onDestroy(): void {
    AppStore.getInstance().streamManager.stop();
    hilog.info(LOG_DOMAIN, LOG_TAG, 'Xboxpad EntryAbility onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'Xboxpad onWindowStageCreate');

    // Initialize store & silent HUAWEI ID sync early
    AppStore.getInstance().initialize(this.context).then(() => {
      if (this.pendingAutoTest) {
        this.pendingAutoTest = false;
        setTimeout(() => {
          AutoTestRunner.runAll().catch(() => {});
        }, 800);
      }
    }).catch(() => {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'AppStore initialize warning');
    });

    windowStage.loadContent('pages/Index', (err: BusinessError) => {
      if (err.code) {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to load pages/Index: %{public}d %{public}s',
          err.code, err.message);
        return;
      }
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Succeeded in loading pages/Index');
      windowStage.getMainWindow((winErr: BusinessError, mainWindow: window.Window) => {
        if (!winErr.code && mainWindow) {
          try {
            mainWindow.setWindowBackgroundColor(XboxTheme.BG_DEEP);
            if (!DeviceHelper.isPc()) {
              mainWindow.setWindowLayoutFullScreen(true).then(() => {
                const refreshed = mainWindow.getWindowProperties();
                this.updateWindowMetrics(mainWindow, refreshed.windowRect.width, refreshed.windowRect.height);
              }).catch(() => {});
              const barProps: window.SystemBarProperties = {
                statusBarColor: '#00000000',
                statusBarContentColor: '#FFFFFF',
                navigationBarColor: '#00000000',
                navigationBarContentColor: '#FFFFFF'
              };
              mainWindow.setWindowSystemBarProperties(barProps).catch(() => {});
            }

            const props = mainWindow.getWindowProperties();
            this.updateWindowMetrics(mainWindow, props.windowRect.width, props.windowRect.height);

            mainWindow.on('windowSizeChange', (size: window.Size) => {
              this.updateWindowMetrics(mainWindow, size.width, size.height);
            });
            mainWindow.on('avoidAreaChange', () => {
              const p = mainWindow.getWindowProperties();
              this.updateWindowMetrics(mainWindow, p.windowRect.width, p.windowRect.height);
            });
          } catch (ex) {
            hilog.warn(LOG_DOMAIN, LOG_TAG, 'configure mainWindow failed');
          }
        }
      });
    });
  }

  private updateWindowMetrics(win: window.Window, widthPx: number, heightPx: number): void {
    try {
      const uiCtx = win.getUIContext();
      const widthVp = uiCtx ? uiCtx.px2vp(widthPx) : widthPx / 2.0;
      const heightVp = uiCtx ? uiCtx.px2vp(heightPx) : heightPx / 2.0;
      const bp = DeviceHelper.computeBreakpoint(widthVp);
      const isLandscape = widthVp > heightVp * 1.05;
      AppStorage.setOrCreate('windowWidthVp', widthVp);
      AppStorage.setOrCreate('windowHeightVp', heightVp);
      AppStorage.setOrCreate('isLandscape', isLandscape);
      AppStorage.setOrCreate('breakpoint', bp);

      let statusBarHeightVp = 0;
      let navIndicatorHeightVp = 0;
      let cutoutLeftVp = 0;
      let cutoutRightVp = 0;
      if (!DeviceHelper.isPc()) {
        try {
          const sysArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
          if (sysArea.topRect.height > 0) {
            statusBarHeightVp = uiCtx ? uiCtx.px2vp(sysArea.topRect.height) : sysArea.topRect.height / 3.0;
          }
          if (sysArea.bottomRect.height > 0) {
            navIndicatorHeightVp = uiCtx ? uiCtx.px2vp(sysArea.bottomRect.height) : sysArea.bottomRect.height / 3.0;
          }
        } catch (_) {
          // Ignore
        }
        try {
          const indicatorArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
          if (indicatorArea.bottomRect.height > 0) {
            const indVp = uiCtx ? uiCtx.px2vp(indicatorArea.bottomRect.height) : indicatorArea.bottomRect.height / 3.0;
            navIndicatorHeightVp = Math.max(navIndicatorHeightVp, indVp);
          }
        } catch (_) {
          // Ignore
        }
        try {
          const cutout = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
          if (cutout.topRect.height > 0) {
            const topEdgePx = cutout.topRect.top + cutout.topRect.height;
            const topCutoutVp = uiCtx ? uiCtx.px2vp(topEdgePx) : topEdgePx / 3.0;
            statusBarHeightVp = Math.max(statusBarHeightVp, topCutoutVp);
          }
          if (cutout.leftRect.width > 0) {
            const leftEdgePx = cutout.leftRect.left + cutout.leftRect.width;
            cutoutLeftVp = uiCtx ? uiCtx.px2vp(leftEdgePx) : leftEdgePx / 3.0;
          }
          if (cutout.rightRect.width > 0) {
            const rightEdgePx = Math.max(cutout.rightRect.width, widthPx - cutout.rightRect.left);
            cutoutRightVp = uiCtx ? uiCtx.px2vp(rightEdgePx) : rightEdgePx / 3.0;
          }
        } catch (_) {
          // Ignore if cutout API unavailable on PC
        }
      }
      AppStorage.setOrCreate('statusBarHeightVp', Math.min(Math.max(statusBarHeightVp, 0), 72));
      AppStorage.setOrCreate('navIndicatorHeightVp', Math.min(Math.max(navIndicatorHeightVp, 0), 56));
      AppStorage.setOrCreate('cutoutLeftVp', Math.min(Math.max(cutoutLeftVp, 0), 64));
      AppStorage.setOrCreate('cutoutRightVp', Math.min(Math.max(cutoutRightVp, 0), 64));
    } catch (_) {
      const bp = DeviceHelper.computeBreakpoint(widthPx / 2.0);
      AppStorage.setOrCreate('breakpoint', bp);
      AppStorage.setOrCreate('isLandscape', widthPx > heightPx);
    }
  }
}
