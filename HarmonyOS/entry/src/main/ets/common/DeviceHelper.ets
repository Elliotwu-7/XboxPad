import { deviceInfo, BusinessError } from '@kit.BasicServicesKit';
import { window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const LOG_DOMAIN: number = 0x3213;
const LOG_TAG: string = 'DeviceHelper';

export enum DeviceFormFactor {
  PHONE = 'phone',
  TABLET = 'tablet',
  PC_2IN1 = '2in1'
}

export enum LayoutBreakpoint {
  SM = 'sm', // < 600vp (Phone portrait / narrow split)
  MD = 'md', // 600..840vp (Tablet portrait / Phone landscape)
  LG = 'lg'  // >= 840vp (PC 2in1 / Tablet landscape)
}

export class DeviceHelper {
  static getFormFactor(): DeviceFormFactor {
    const raw: string = (deviceInfo.deviceType || '').toLowerCase();
    if (raw === '2in1' || raw === 'pc') {
      return DeviceFormFactor.PC_2IN1;
    }
    if (raw === 'tablet') {
      return DeviceFormFactor.TABLET;
    }
    return DeviceFormFactor.PHONE;
  }

  static isPc(): boolean {
    return DeviceHelper.getFormFactor() === DeviceFormFactor.PC_2IN1;
  }

  static isTablet(): boolean {
    return DeviceHelper.getFormFactor() === DeviceFormFactor.TABLET;
  }

  static isPhone(): boolean {
    return DeviceHelper.getFormFactor() === DeviceFormFactor.PHONE;
  }

  static getFormFactorLabel(): string {
    const form = DeviceHelper.getFormFactor();
    if (form === DeviceFormFactor.PC_2IN1) {
      return '鸿蒙 PC (2in1)';
    }
    if (form === DeviceFormFactor.TABLET) {
      return '鸿蒙平板';
    }
    return '鸿蒙手机';
  }

  static computeBreakpoint(widthVp: number): LayoutBreakpoint {
    if (widthVp >= 840) {
      return LayoutBreakpoint.LG;
    }
    if (widthVp >= 600) {
      return LayoutBreakpoint.MD;
    }
    return LayoutBreakpoint.SM;
  }

  static async enterImmersiveStreamWindow(context: common.UIAbilityContext): Promise<void> {
    try {
      const win: window.Window = await window.getLastWindow(context);
      await win.setWindowKeepScreenOn(true);
      await win.setWindowLayoutFullScreen(true);
      if (!DeviceHelper.isPc()) {
        const hideBars: Array<'status' | 'navigation'> = [];
        await win.setWindowSystemBarEnable(hideBars);
        await win.setPreferredOrientation(window.Orientation.AUTO_ROTATION_LANDSCAPE);
      }
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'enterImmersiveStreamWindow warn: %{public}d %{public}s',
        err.code ?? -1, err.message ?? '');
    }
  }

  static async exitImmersiveStreamWindow(context: common.UIAbilityContext): Promise<void> {
    try {
      const win: window.Window = await window.getLastWindow(context);
      await win.setWindowKeepScreenOn(false);
      if (!DeviceHelper.isPc()) {
        // Keep edge-to-edge full-screen layout on Phone/Tablet while restoring translucent system bars
        await win.setWindowLayoutFullScreen(true);
        const showBars: Array<'status' | 'navigation'> = ['status', 'navigation'];
        await win.setWindowSystemBarEnable(showBars);
        await win.setPreferredOrientation(window.Orientation.AUTO_ROTATION_UNSPECIFIED);
      }
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'exitImmersiveStreamWindow warn: %{public}d %{public}s',
        err.code ?? -1, err.message ?? '');
    }
  }
}
