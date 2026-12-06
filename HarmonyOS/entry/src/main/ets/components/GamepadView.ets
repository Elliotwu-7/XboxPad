import { vibrator } from '@kit.SensorServiceKit';
import { XboxTheme } from '../common/Theme';
import { AppSettings, KeyboardMouseMode } from '../model/XboxModels';
import {
  BluetoothGamepadCandidate,
  GamepadTelemetryListener,
  PhysicalGamepadDevice,
  PhysicalGamepadTelemetry
} from '../services/PhysicalGamepadService';
import { AppStore } from '../store/AppStore';

interface StringOption {
  label: string;
  value: string;
}

const KM_MODE_OPTIONS: Array<StringOption> = [
  { label: '模拟手柄', value: KeyboardMouseMode.GAMEPAD_EMULATION },
  { label: '原生键鼠', value: KeyboardMouseMode.NATIVE_KM },
  { label: '关闭', value: KeyboardMouseMode.OFF }
];

const MONITOR_BUTTON_LABELS: Array<string> = [
  'A', 'B', 'X', 'Y', 'LB', 'RB', 'L3', 'R3', 'View', 'Menu', 'Xbox', '↑', '↓', '←', '→'
];

@Component
export struct GamepadView {
  @StorageProp('isLandscape') isLandscape: boolean = false;
  @StorageProp('windowHeightVp') windowHeightVp: number = 844;

  @Prop breakpoint: string = 'sm';
  @Prop settings: AppSettings = new AppSettings();
  @Prop topSafePadding: number = 0;
  @Prop bottomSafePadding: number = 0;

  @State connected: boolean = false;
  @State controllers: Array<PhysicalGamepadDevice> = [];
  @State selectedSlotIndex: number = 0;
  @State leftStickX: number = 0;
  @State leftStickY: number = 0;
  @State rightStickX: number = 0;
  @State rightStickY: number = 0;
  @State leftTrigger: number = 0;
  @State rightTrigger: number = 0;
  @State activeButtons: Array<string> = [];
  @State engineLabel: string = 'GameControllerKit 原生驱动';
  @State bluetoothEnabled: boolean = false;
  @State isScanningBluetooth: boolean = false;
  @State bluetoothCandidates: Array<BluetoothGamepadCandidate> = [];
  @State bluetoothHint: string = '';
  @State isRefreshing: boolean = false;
  @State isVibrating: boolean = false;

  private store: AppStore = AppStore.getInstance();
  private telemetryListener: GamepadTelemetryListener | null = null;

  aboutToAppear(): void {
    this.store.physicalGamepadService.start();
    this.telemetryListener = (t: PhysicalGamepadTelemetry) => {
      this.applyTelemetry(t);
    };
    this.store.physicalGamepadService.subscribe(this.telemetryListener);
    this.store.physicalGamepadService.refreshHardwareDevices();
  }

  aboutToDisappear(): void {
    this.store.physicalGamepadService.stopBluetoothScan();
    if (this.telemetryListener) {
      this.store.physicalGamepadService.unsubscribe(this.telemetryListener);
      this.telemetryListener = null;
    }
  }

  private applyTelemetry(t: PhysicalGamepadTelemetry): void {
    this.connected = t.connected;
    this.controllers = t.controllers;
    this.selectedSlotIndex = t.selectedSlotIndex;
    this.leftStickX = t.leftStickX;
    this.leftStickY = t.leftStickY;
    this.rightStickX = t.rightStickX;
    this.rightStickY = t.rightStickY;
    this.leftTrigger = t.leftTrigger;
    this.rightTrigger = t.rightTrigger;
    this.activeButtons = t.activeButtons;
    this.engineLabel = t.engineLabel;
    this.bluetoothEnabled = t.bluetoothEnabled;
    this.isScanningBluetooth = t.isScanningBluetooth;
    this.bluetoothCandidates = t.bluetoothCandidates;
    this.bluetoothHint = t.bluetoothHint;
  }

  private isCompactLandscape(): boolean {
    return this.isLandscape && this.windowHeightVp < 520;
  }

  private async handleRefresh(): Promise<void> {
    this.isRefreshing = true;
    await this.store.physicalGamepadService.refreshHardwareDevices();
    this.isRefreshing = false;
  }

  private async handleScanOrStopBluetooth(): Promise<void> {
    if (this.isScanningBluetooth) {
      this.store.physicalGamepadService.stopBluetoothScan();
      this.isScanningBluetooth = false;
      return;
    }
    const hint = await this.store.physicalGamepadService.startBluetoothGamepadScan(this.store.getAbilityContext());
    if (hint.length > 0 && !this.isScanningBluetooth) {
      this.store.showToast(hint);
    }
  }

  private async handleOpenSystemBluetooth(): Promise<void> {
    const ok = await this.store.physicalGamepadService.openSystemBluetoothSettings(this.store.getAbilityContext());
    if (!ok) {
      this.store.showToast('请在系统「设置 → 蓝牙」中配对手柄');
    }
  }

  private async handlePairCandidate(cand: BluetoothGamepadCandidate): Promise<void> {
    if (cand.paired || cand.pairing) {
      await this.handleOpenSystemBluetooth();
      return;
    }
    const ok = await this.store.physicalGamepadService.pairBluetoothCandidate(cand.mac);
    if (!ok) {
      this.store.showToast('直接配对失败，请通过「系统蓝牙」完成首次配对');
    }
  }

  private triggerRumbleTest(): void {
    this.isVibrating = true;
    try {
      vibrator.startVibration(
        { type: 'time', duration: 150 },
        { id: 0, usage: 'physicalFeedback' }
      ).then(() => {
        this.store.showToast('已触发马达震动反馈');
      }).catch(() => {
        this.store.showToast('当前设备不支持震动马达');
      });
    } catch (_) {
      this.store.showToast('当前设备不支持震动马达');
    }
    setTimeout(() => {
      this.isVibrating = false;
    }, 240);
  }

  private primaryController(): PhysicalGamepadDevice | null {
    for (let i = 0; i < this.controllers.length; i++) {
      if (this.controllers[i].slotIndex === this.selectedSlotIndex) {
        return this.controllers[i];
      }
    }
    return this.controllers.length > 0 ? this.controllers[0] : null;
  }

  private primaryHeroTitle(): string {
    const primary = this.primaryController();
    if (primary) {
      return primary.name;
    }
    return '连接实体手柄';
  }

  private primaryHeroSubtitle(): string {
    const primary = this.primaryController();
    if (primary) {
      const parts: Array<string> = [
        `P${primary.slotIndex + 1}`,
        primary.brandLabel,
        primary.transportLabel
      ];
      if (primary.batteryPercent >= 0) {
        parts.push(`电量 ${primary.batteryPercent}%`);
      }
      if (this.controllers.length > 1) {
        parts.push(`共 ${this.controllers.length} 只在线`);
      }
      return parts.join(' · ');
    }
    return '蓝牙配对或 USB-C 有线直连';
  }

  private formatVidPid(vendor: number, product: number): string {
    if (vendor <= 0 && product <= 0) {
      return '';
    }
    const vHex = vendor.toString(16).toUpperCase().padStart(4, '0');
    const pHex = product.toString(16).toUpperCase().padStart(4, '0');
    return `${vHex}:${pHex}`;
  }

  private isButtonPressed(label: string): boolean {
    return this.activeButtons.indexOf(label) >= 0;
  }

  private kmModeLabel(): string {
    for (let i = 0; i < KM_MODE_OPTIONS.length; i++) {
      if (KM_MODE_OPTIONS[i].value === this.settings.keyboardMouseMode) {
        return KM_MODE_OPTIONS[i].label;
      }
    }
    return '模拟手柄';
  }

  private buildKmMenu(): Array<MenuElement> {
    const items: Array<MenuElement> = [];
    for (let i = 0; i < KM_MODE_OPTIONS.length; i++) {
      const opt = KM_MODE_OPTIONS[i];
      items.push({
        value: opt.value === this.settings.keyboardMouseMode ? `✓  ${opt.label}` : `    ${opt.label}`,
        action: () => {
          const next = this.settings.clone();
          next.keyboardMouseMode = opt.value;
          this.store.updateSettings(next);
        }
      });
    }
    return items;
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
  SwitchRow(title: string, subtitle: string, isOn: boolean, onChange: (val: boolean) => void) {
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
  ControllerProductStage(stageWidth: number | string, stageHeight: number, imgHeight: number) {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .radialGradient({
          center: ['50%', '50%'],
          radius: imgHeight * 0.88,
          colors: this.connected
            ? [['#381FD670', 0.0], ['#161FD670', 0.45], ['#001FD670', 1.0]]
            : [['#243A4B63', 0.0], ['#0F3A4B63', 0.48], ['#003A4B63', 1.0]]
        })

      Image($r('app.media.controller_xbox'))
        .height(imgHeight)
        .width('88%')
        .objectFit(ImageFit.Contain)
        .interpolation(ImageInterpolation.High)
    }
    .width(stageWidth)
    .height(stageHeight)
  }

  @Builder
  HeroActionButtons(compact: boolean) {
    Row({ space: 10 }) {
      Button() {
        Row({ space: 6 }) {
          if (this.isScanningBluetooth) {
            LoadingProgress()
              .width(15)
              .height(15)
              .color('#FFFFFF')
          } else {
            SymbolGlyph($r('sys.symbol.dot_radiowaves_left_and_right'))
              .fontSize(15)
              .fontColor(['#FFFFFF'])
          }
          Text(this.isScanningBluetooth ? '停止扫描' : '扫描蓝牙手柄')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
        }
      }
      .height(compact ? 40 : 44)
      .layoutWeight(compact ? 0 : 1)
      .padding({ left: 18, right: 20 })
      .backgroundColor(this.isScanningBluetooth ? '#FF2A3B33' : XboxTheme.EMERALD_DEEP)
      .borderRadius(compact ? 20 : 22)
      .onClick(() => {
        this.handleScanOrStopBluetooth();
      })

      Button() {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.bluetooth'))
            .fontSize(15)
            .fontColor([XboxTheme.TEXT_PRIMARY])
          Text('系统蓝牙')
            .fontSize(14)
            .fontColor(XboxTheme.TEXT_PRIMARY)
        }
      }
      .height(compact ? 40 : 44)
      .padding({ left: 16, right: 18 })
      .backgroundColor(XboxTheme.SURFACE_ELEVATED)
      .borderRadius(compact ? 20 : 22)
      .onClick(() => {
        this.handleOpenSystemBluetooth();
      })
    }
    .width(compact ? 'auto' : '100%')
  }

  @Builder
  ConnectionHeroCard() {
    if (this.isCompactLandscape()) {
      Row({ space: 20 }) {
        this.ControllerProductStage(200, 148, 128)

        Column({ space: 10 }) {
          Row({ space: 10 }) {
            Column({ space: 3 }) {
              Text(this.primaryHeroTitle())
                .fontSize(20)
                .fontWeight(FontWeight.Bold)
                .fontColor(XboxTheme.TEXT_PRIMARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(this.primaryHeroSubtitle())
                .fontSize(12)
                .fontColor(XboxTheme.TEXT_SECONDARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Row({ space: 6 }) {
              Column()
                .width(7)
                .height(7)
                .borderRadius(4)
                .backgroundColor(this.connected ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_MUTED)
              Text(this.connected ? '已连接' : '未连接')
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.connected ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_SECONDARY)
            }
            .padding({ left: 10, right: 11, top: 5, bottom: 5 })
            .backgroundColor(this.connected ? '#1F1FD670' : '#1FFFFFFF')
            .borderRadius(14)
          }
          .width('100%')

          this.HeroActionButtons(true)

          if (this.bluetoothHint.length > 0) {
            Text(this.bluetoothHint)
              .fontSize(11)
              .fontColor(XboxTheme.TEXT_SECONDARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .padding(18)
      .linearGradient({
        angle: 145,
        colors: this.connected
          ? [['#FF17241F', 0.0], ['#FF15181E', 0.6], ['#FF13151A', 1.0]]
          : [['#FF181C24', 0.0], ['#FF15181E', 0.6], ['#FF13151A', 1.0]]
      })
      .borderRadius(24)
      .border({ width: 0.5, color: this.connected ? '#331FD670' : XboxTheme.DIVIDER })
    } else {
      Column({ space: 12 }) {
        Row({ space: 10 }) {
          Column({ space: 3 }) {
            Text(this.primaryHeroTitle())
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor(XboxTheme.TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.primaryHeroSubtitle())
              .fontSize(12)
              .fontColor(XboxTheme.TEXT_SECONDARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Row({ space: 6 }) {
            Column()
              .width(7)
              .height(7)
              .borderRadius(4)
              .backgroundColor(this.connected ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_MUTED)
            Text(this.connected ? '已连接' : '未连接')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.connected ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_SECONDARY)
          }
          .padding({ left: 10, right: 11, top: 5, bottom: 5 })
          .backgroundColor(this.connected ? '#1F1FD670' : '#1FFFFFFF')
          .borderRadius(14)
        }
        .width('100%')

        this.ControllerProductStage('100%', 162, 142)

        this.HeroActionButtons(false)

        if (!this.connected) {
          Text('长按手柄配对键至指示灯快闪后点击扫描')
            .fontSize(11)
            .fontColor(XboxTheme.TEXT_MUTED)
            .width('100%')
            .textAlign(TextAlign.Center)
        }

        if (this.bluetoothHint.length > 0) {
          Text(this.bluetoothHint)
            .fontSize(12)
            .fontColor(this.isScanningBluetooth ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_SECONDARY)
            .width('100%')
            .textAlign(TextAlign.Center)
            .lineHeight(17)
        }
      }
      .width('100%')
      .padding(20)
      .linearGradient({
        angle: 165,
        colors: this.connected
          ? [['#FF17241F', 0.0], ['#FF15181E', 0.55], ['#FF13151A', 1.0]]
          : [['#FF181C24', 0.0], ['#FF15181E', 0.55], ['#FF13151A', 1.0]]
      })
      .borderRadius(24)
      .border({ width: 0.5, color: this.connected ? '#331FD670' : XboxTheme.DIVIDER })
    }
  }

  @Builder
  ConnectedControllersCard() {
    Column({ space: 0 }) {
      ForEach(this.controllers, (dev: PhysicalGamepadDevice, idx: number) => {
        if (idx > 0) {
          this.InsetDivider()
        }
        Row({ space: 12 }) {
          Text(`P${dev.slotIndex + 1}`)
            .fontSize(12)
            .fontWeight(FontWeight.Bold)
            .fontColor(dev.slotIndex === this.selectedSlotIndex ? '#052212' : XboxTheme.TEXT_PRIMARY)
            .padding({ left: 9, right: 9, top: 4, bottom: 4 })
            .backgroundColor(dev.slotIndex === this.selectedSlotIndex
              ? XboxTheme.EMERALD_BRIGHT
              : XboxTheme.SURFACE_ELEVATED)
            .borderRadius(10)

          Column({ space: 3 }) {
            Text(dev.name)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(XboxTheme.TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Row({ space: 8 }) {
              Text(`${dev.brandLabel} · ${dev.transportLabel}`)
                .fontSize(12)
                .fontColor(XboxTheme.TEXT_SECONDARY)
              if (this.formatVidPid(dev.vendor, dev.product).length > 0) {
                Text(this.formatVidPid(dev.vendor, dev.product))
                  .fontSize(11)
                  .fontColor(XboxTheme.TEXT_MUTED)
              }
              if (dev.batteryPercent >= 0) {
                Text(`电量 ${dev.batteryPercent}%`)
                  .fontSize(11)
                  .fontColor(dev.batteryPercent <= 20 ? XboxTheme.WARNING : XboxTheme.EMERALD_BRIGHT)
              }
            }
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          if (dev.slotIndex === this.selectedSlotIndex) {
            Text('监测中')
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor(XboxTheme.EMERALD_BRIGHT)
              .padding({ left: 9, right: 9, top: 4, bottom: 4 })
              .backgroundColor('#1F1FD670')
              .borderRadius(10)
          } else {
            Text('切换')
              .fontSize(12)
              .fontColor(XboxTheme.TEXT_SECONDARY)
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 13, bottom: 13 })
        .onClick(() => {
          this.store.physicalGamepadService.selectSlot(dev.slotIndex);
        })
      }, (dev: PhysicalGamepadDevice) => `${dev.slotIndex}_${dev.id}`)
    }
    .width('100%')
    .backgroundColor(XboxTheme.SURFACE)
    .borderRadius(20)
    .border({ width: 0.5, color: XboxTheme.DIVIDER })
  }

  @Builder
  BluetoothCandidatesCard() {
    Column({ space: 0 }) {
      if (this.bluetoothCandidates.length === 0) {
        Row({ space: 10 }) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(XboxTheme.EMERALD_BRIGHT)
          Text('正在搜索附近进入配对模式的蓝牙手柄...')
            .fontSize(13)
            .fontColor(XboxTheme.TEXT_SECONDARY)
            .layoutWeight(1)
        }
        .width('100%')
        .padding(16)
      } else {
        ForEach(this.bluetoothCandidates, (cand: BluetoothGamepadCandidate, idx: number) => {
          if (idx > 0) {
            this.InsetDivider()
          }
          Row({ space: 12 }) {
            Row() {
              SymbolGlyph($r('sys.symbol.bluetooth'))
                .fontSize(17)
                .fontColor([cand.connected ? XboxTheme.EMERALD_BRIGHT : XboxTheme.INFO])
            }
            .width(34)
            .height(34)
            .borderRadius(17)
            .backgroundColor(cand.connected ? '#1F1FD670' : '#1F3DBDFA')
            .justifyContent(FlexAlign.Center)

            Column({ space: 2 }) {
              Text(cand.name)
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(XboxTheme.TEXT_PRIMARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(cand.connected
                ? `${cand.brandLabel} · 已连接${cand.batteryPercent >= 0 ? ` · 电量 ${cand.batteryPercent}%` : ''}`
                : (cand.paired ? `${cand.brandLabel} · 已配对（按手柄开机键回连）` : `${cand.brandLabel} · 附近可配对`))
                .fontSize(12)
                .fontColor(XboxTheme.TEXT_SECONDARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            if (cand.connected) {
              Text('已连接')
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(XboxTheme.EMERALD_BRIGHT)
            } else {
              Button(cand.pairing ? '配对中...' : (cand.paired ? '连接' : '配对'))
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(cand.paired ? XboxTheme.TEXT_PRIMARY : '#052212')
                .backgroundColor(cand.paired ? XboxTheme.SURFACE_ELEVATED : XboxTheme.EMERALD_BRIGHT)
                .height(30)
                .padding({ left: 14, right: 14 })
                .borderRadius(15)
                .onClick(() => {
                  this.handlePairCandidate(cand);
                })
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 12, bottom: 12 })
        }, (cand: BluetoothGamepadCandidate) => `${cand.mac}_${cand.paired}_${cand.connected}_${cand.pairing}`)
      }
    }
    .width('100%')
    .backgroundColor(XboxTheme.SURFACE)
    .borderRadius(20)
    .border({ width: 0.5, color: XboxTheme.DIVIDER })
  }

  @Builder
  StickRadar(label: string, axisX: number, axisY: number) {
    Column({ space: 6 }) {
      Stack({ alignContent: Alignment.Center }) {
        // Outer circular boundary
        Column()
          .width(84)
          .height(84)
          .borderRadius(42)
          .backgroundColor('#FF0F1217')
          .border({ width: 1, color: '#28FFFFFF' })

        // Horizontal crosshair
        Column()
          .width(84)
          .height(0.8)
          .backgroundColor('#1EFFFFFF')

        // Vertical crosshair
        Column()
          .width(0.8)
          .height(84)
          .backgroundColor('#1EFFFFFF')

        // Dynamic deadzone ring reflecting settings.stickDeadzone
        Column()
          .width(Math.max(10, Math.round(84 * this.settings.stickDeadzone)))
          .height(Math.max(10, Math.round(84 * this.settings.stickDeadzone)))
          .borderRadius(Math.max(5, Math.round(42 * this.settings.stickDeadzone)))
          .backgroundColor('#141FD670')
          .border({ width: 0.8, color: '#441FD670' })

        // Live stick position puck
        Column()
          .width(14)
          .height(14)
          .borderRadius(7)
          .backgroundColor((Math.abs(axisX) > this.settings.stickDeadzone || Math.abs(axisY) > this.settings.stickDeadzone)
            ? XboxTheme.EMERALD_BRIGHT
            : '#A6FFFFFF')
          .translate({
            x: Math.max(-34, Math.min(34, axisX * 34)),
            y: Math.max(-34, Math.min(34, axisY * 34))
          })
      }
      .width(84)
      .height(84)

      Text(label)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(XboxTheme.TEXT_PRIMARY)

      Text(`${axisX.toFixed(2)}, ${axisY.toFixed(2)}`)
        .fontSize(10)
        .fontColor(XboxTheme.TEXT_MUTED)
    }
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  TriggerMeter(label: string, value: number, fillColor: string) {
    Column({ space: 5 }) {
      Row() {
        Text(label)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(XboxTheme.TEXT_PRIMARY)
          .layoutWeight(1)
        Text(`${Math.round(Math.max(0, Math.min(1, value)) * 100)}%`)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(value > 0.05 ? fillColor : XboxTheme.TEXT_SECONDARY)
      }
      .width('100%')

      Stack({ alignContent: Alignment.Start }) {
        Column()
          .width('100%')
          .height(8)
          .borderRadius(4)
          .backgroundColor('#FF0F1217')
        Column()
          .width(`${Math.round(Math.max(0, Math.min(1, value)) * 100)}%`)
          .height(8)
          .borderRadius(4)
          .backgroundColor(fillColor)
      }
      .width('100%')
      .height(8)
    }
    .width('100%')
  }

  @Builder
  HardwareTelemetryCard() {
    Column({ space: 14 }) {
      Row() {
        Text(this.connected ? `实时输入 · P${this.selectedSlotIndex + 1}` : '摇杆、扳机与按键监测')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(XboxTheme.TEXT_PRIMARY)
          .layoutWeight(1)
        Text(this.engineLabel)
          .fontSize(11)
          .fontColor(XboxTheme.TEXT_MUTED)
      }
      .width('100%')

      // Dual 2D Analog Stick Radars + Analog LT/RT Pressure Meters
      Row({ space: 14 }) {
        this.StickRadar('左摇杆 LS', this.leftStickX, this.leftStickY)
        this.StickRadar('右摇杆 RS', this.rightStickX, this.rightStickY)

        Column({ space: 14 }) {
          this.TriggerMeter('左扳机 LT', this.leftTrigger, XboxTheme.EMERALD_BRIGHT)
          this.TriggerMeter('右扳机 RT', this.rightTrigger, XboxTheme.INFO)
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Divider()
        .strokeWidth(0.5)
        .color(XboxTheme.DIVIDER)

      // 15-Button Hardware Indicator Grid (reacts strictly to real controller inputs)
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
        ForEach(MONITOR_BUTTON_LABELS, (lbl: string) => {
          Text(lbl)
            .fontSize(12)
            .fontWeight(this.isButtonPressed(lbl) ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(this.isButtonPressed(lbl) ? '#041F10' : XboxTheme.TEXT_SECONDARY)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .margin({ right: 6, bottom: 6 })
            .backgroundColor(this.isButtonPressed(lbl) ? XboxTheme.EMERALD_BRIGHT : '#FF0F1217')
            .borderRadius(10)
            .border({ width: 0.5, color: this.isButtonPressed(lbl) ? XboxTheme.EMERALD_BRIGHT : '#1FFFFFFF' })
        }, (lbl: string) => lbl)
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .backgroundColor(XboxTheme.SURFACE)
    .borderRadius(20)
    .border({ width: 0.5, color: XboxTheme.DIVIDER })
  }

  build() {
    Scroll() {
      Column({ space: 10 }) {
        if (!this.isCompactLandscape()) {
          Row({ space: 10 }) {
            Text('手柄')
              .fontSize(28)
              .fontWeight(FontWeight.Bold)
              .fontColor(XboxTheme.TEXT_PRIMARY)
              .layoutWeight(1)

            Row() {
              if (this.isRefreshing) {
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
              this.handleRefresh();
            })
          }
          .width('100%')
          .padding({ left: 4, top: 4, bottom: 4 })
        }

        // 1. Real Physical Controller Connection Hero Card
        this.ConnectionHeroCard()

        // 2. Connected Physical Controllers (P1 - P4)
        if (this.controllers.length > 0) {
          this.GroupLabel(`已连接实体手柄 (${this.controllers.length}/4)`)
          this.ConnectedControllersCard()
        }

        // 3. Bluetooth Discovered / Paired Gamepads (shown while scanning or when found)
        if (this.isScanningBluetooth || this.bluetoothCandidates.length > 0) {
          this.GroupLabel('蓝牙手柄配对')
          this.BluetoothCandidatesCard()
        }

        // 4. Real-Time Analog Stick, Trigger & Button Diagnostics
        this.GroupLabel('实时硬件监控')
        this.HardwareTelemetryCard()

        // 5. Physical Controller Calibration & Layout
        this.GroupLabel('实体手柄调校')
        Column({ space: 0 }) {
          Column({ space: 4 }) {
            Row() {
              Text('摇杆死区')
                .fontSize(15)
                .fontColor(XboxTheme.TEXT_PRIMARY)
                .layoutWeight(1)
              Text(`${Math.round(this.settings.stickDeadzone * 100)}%`)
                .fontSize(14)
                .fontColor(XboxTheme.TEXT_SECONDARY)
            }
            .width('100%')

            Slider({
              value: Math.round(this.settings.stickDeadzone * 100),
              min: 0,
              max: 25,
              step: 1
            })
              .selectedColor(XboxTheme.EMERALD)
              .trackColor(XboxTheme.SURFACE_ELEVATED)
              .onChange((val: number) => {
                const next = this.settings.clone();
                next.stickDeadzone = Math.max(0, Math.min(0.25, val / 100));
                this.store.updateSettings(next);
              })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 12, bottom: 8 })

          this.InsetDivider()

          this.SwitchRow('Switch 键位互换', '将 A/B 与 X/Y 按 Xbox 物理键位映射', this.settings.swapNintendoButtons,
            (val: boolean) => {
              const next = this.settings.clone();
              next.swapNintendoButtons = val;
              this.store.updateSettings(next);
            })

          this.InsetDivider()

          Row({ space: 12 }) {
            Column({ space: 2 }) {
              Text('震动反馈')
                .fontSize(15)
                .fontColor(XboxTheme.TEXT_PRIMARY)
              Text('串流中响应 Xbox 游戏震动信号')
                .fontSize(12)
                .fontColor(XboxTheme.TEXT_SECONDARY)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Button(this.isVibrating ? '震动中' : '测试')
              .fontSize(12)
              .fontColor(XboxTheme.TEXT_PRIMARY)
              .backgroundColor(XboxTheme.SURFACE_ELEVATED)
              .height(28)
              .padding({ left: 12, right: 12 })
              .borderRadius(14)
              .onClick(() => {
                this.triggerRumbleTest();
              })

            Toggle({ type: ToggleType.Switch, isOn: this.settings.hapticsEnabled })
              .selectedColor(XboxTheme.EMERALD)
              .onChange((val: boolean) => {
                const next = this.settings.clone();
                next.hapticsEnabled = val;
                this.store.updateSettings(next);
              })
          }
          .width('100%')
          .constraintSize({ minHeight: 54 })
          .padding({ left: 16, right: 16, top: 10, bottom: 10 })
        }
        .width('100%')
        .backgroundColor(XboxTheme.SURFACE)
        .borderRadius(20)
        .border({ width: 0.5, color: XboxTheme.DIVIDER })

        // 6. Stream Control Fallback & External Keyboard/Mouse
        this.GroupLabel('辅助操控')
        Column({ space: 0 }) {
          this.SwitchRow(
            '无实体手柄时显示虚拟手柄',
            '接入实体手柄后自动隐藏屏幕虚拟按键',
            this.settings.showVirtualGamepad,
            (val: boolean) => {
              const next = this.settings.clone();
              next.showVirtualGamepad = val;
              this.store.updateSettings(next);
            }
          )

          if (this.settings.showVirtualGamepad) {
            this.InsetDivider()
            Column({ space: 4 }) {
              Row() {
                Text('虚拟手柄透明度')
                  .fontSize(15)
                  .fontColor(XboxTheme.TEXT_PRIMARY)
                  .layoutWeight(1)
                Text(`${Math.round(this.settings.virtualGamepadOpacity * 100)}%`)
                  .fontSize(14)
                  .fontColor(XboxTheme.TEXT_SECONDARY)
              }
              .width('100%')

              Slider({
                value: Math.round(this.settings.virtualGamepadOpacity * 100),
                min: 20,
                max: 100,
                step: 5
              })
                .selectedColor(XboxTheme.EMERALD)
                .trackColor(XboxTheme.SURFACE_ELEVATED)
                .onChange((val: number) => {
                  const next = this.settings.clone();
                  next.virtualGamepadOpacity = Math.max(0.2, Math.min(1.0, val / 100));
                  this.store.updateSettings(next);
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 12, bottom: 8 })
          }

          this.InsetDivider()

          Row({ space: 12 }) {
            Text('外接键鼠模式')
              .fontSize(15)
              .fontColor(XboxTheme.TEXT_PRIMARY)
              .layoutWeight(1)

            Row({ space: 4 }) {
              Text(this.kmModeLabel())
                .fontSize(14)
                .fontColor(XboxTheme.TEXT_SECONDARY)
              SymbolGlyph($r('sys.symbol.chevron_right'))
                .fontSize(14)
                .fontColor([XboxTheme.TEXT_MUTED])
            }
          }
          .width('100%')
          .constraintSize({ minHeight: 54 })
          .padding({ left: 16, right: 16, top: 12, bottom: 12 })
          .bindMenu(this.buildKmMenu())
        }
        .width('100%')
        .backgroundColor(XboxTheme.SURFACE)
        .borderRadius(20)
        .border({ width: 0.5, color: XboxTheme.DIVIDER })
      }
      .width('100%')
      .constraintSize({ maxWidth: this.breakpoint === 'sm' ? 680 : 760 })
      .padding({
        left: this.breakpoint === 'sm' ? 16 : 24,
        right: this.breakpoint === 'sm' ? 16 : 24,
        top: this.topSafePadding + 8,
        bottom: this.bottomSafePadding + 24
      })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .align(Alignment.Top)
    .focusable(true)
    .onKeyEvent((event: KeyEvent) => {
      this.store.inputController.handleDiagnosticsKeyEvent(event);
    })
    .onFocusAxisEvent((event: FocusAxisEvent) => {
      this.store.inputController.handleFocusAxisEvent(event, true);
    })
  }
}
