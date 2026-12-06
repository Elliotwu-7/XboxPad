import { abilityAccessCtrl, common, Permissions, Want } from '@kit.AbilityKit';
import { access, connection, constant, hid } from '@kit.ConnectivityKit';
import { inputDevice } from '@kit.InputKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import xboxpadNative, {
  NativeInputFrame,
  NativePhysicalGamepadInfo
} from 'libxboxpad_ohos.so';

const LOG_DOMAIN: number = 0x321A;
const LOG_TAG: string = 'PhysicalGamepad';

export type ControllerBrand = 'xbox' | 'playstation' | 'nintendo' | 'generic';
export type ControllerTransport = 'bluetooth' | 'usb' | 'hid';

export interface PhysicalGamepadDevice {
  slotIndex: number; // 0..3 (P1..P4)
  id: string;
  name: string;
  brand: ControllerBrand;
  brandLabel: string;
  transport: ControllerTransport;
  transportLabel: string;
  vendor: number;
  product: number;
  physicalAddress: string;
  batteryPercent: number; // -1 when unknown
  source: 'gamecontrollerkit' | 'inputdevice';
}

export interface BluetoothGamepadCandidate {
  mac: string;
  name: string;
  brand: ControllerBrand;
  brandLabel: string;
  paired: boolean;
  connected: boolean;
  pairing: boolean;
  batteryPercent: number; // -1 when unknown
}

export interface PhysicalGamepadTelemetry {
  connected: boolean;
  controllers: Array<PhysicalGamepadDevice>;
  selectedSlotIndex: number;
  leftStickX: number;
  leftStickY: number;
  rightStickX: number;
  rightStickY: number;
  leftTrigger: number;
  rightTrigger: number;
  activeButtons: Array<string>;
  nativeKitAvailable: boolean;
  engineLabel: string;
  bluetoothEnabled: boolean;
  bluetoothPermissionGranted: boolean;
  isScanningBluetooth: boolean;
  bluetoothCandidates: Array<BluetoothGamepadCandidate>;
  bluetoothHint: string;
}

export type GamepadFrameSink = (slotIndex: number, frame: NativeInputFrame, fromNativeKit: boolean) => void;
export type GamepadSlotsChangedSink = (controllers: Array<PhysicalGamepadDevice>) => void;
export type GamepadTelemetryListener = (telemetry: PhysicalGamepadTelemetry) => void;

function createZeroFrame(slot: number): NativeInputFrame {
  return {
    gamepadIndex: slot,
    nexus: 0,
    menu: 0,
    view: 0,
    a: 0,
    b: 0,
    x: 0,
    y: 0,
    dpadUp: 0,
    dpadDown: 0,
    dpadLeft: 0,
    dpadRight: 0,
    leftShoulder: 0,
    rightShoulder: 0,
    leftThumb: 0,
    rightThumb: 0,
    leftThumbX: 0,
    leftThumbY: 0,
    rightThumbX: 0,
    rightThumbY: 0,
    leftTrigger: 0,
    rightTrigger: 0
  };
}

function detectBrand(name: string, vendor: number): ControllerBrand {
  const lower = name.toLowerCase();
  if (vendor === 0x045e || lower.includes('xbox') || lower.includes('microsoft')) {
    return 'xbox';
  }
  if (
    vendor === 0x054c ||
    lower.includes('dualsense') ||
    lower.includes('dualshock') ||
    lower.includes('playstation') ||
    lower.includes('ps5') ||
    lower.includes('ps4') ||
    lower.includes('wireless controller')
  ) {
    return 'playstation';
  }
  if (
    vendor === 0x057e ||
    lower.includes('nintendo') ||
    lower.includes('pro controller') ||
    lower.includes('joy-con') ||
    lower.includes('switch')
  ) {
    return 'nintendo';
  }
  return 'generic';
}

function brandDisplayLabel(brand: ControllerBrand): string {
  if (brand === 'xbox') {
    return 'Xbox';
  }
  if (brand === 'playstation') {
    return 'PlayStation';
  }
  if (brand === 'nintendo') {
    return 'Switch';
  }
  return '标准手柄';
}

function detectTransport(phys: string, name: string): ControllerTransport {
  const lowerPhys = phys.toLowerCase();
  const lowerName = name.toLowerCase();
  if (lowerPhys.includes('usb') || lowerName.includes('usb') || lowerName.includes('wired')) {
    return 'usb';
  }
  if (
    lowerPhys.includes(':') ||
    lowerPhys.includes('bt') ||
    lowerPhys.includes('blue') ||
    lowerName.includes('wireless') ||
    lowerName.includes('bluetooth') ||
    lowerName.includes('dualsense') ||
    lowerName.includes('dualshock') ||
    lowerName.includes('pro controller')
  ) {
    return 'bluetooth';
  }
  return 'hid';
}

function transportDisplayLabel(transport: ControllerTransport): string {
  if (transport === 'bluetooth') {
    return '蓝牙';
  }
  if (transport === 'usb') {
    return 'USB 有线';
  }
  return 'HID 直连';
}

function looksLikeGamepadName(name: string): boolean {
  const lower = name.toLowerCase();
  return lower.includes('xbox') ||
    lower.includes('controller') ||
    lower.includes('gamepad') ||
    lower.includes('joystick') ||
    lower.includes('dualsense') ||
    lower.includes('dualshock') ||
    lower.includes('pro controller') ||
    lower.includes('joy-con') ||
    lower.includes('8bitdo') ||
    lower.includes('gamesir') ||
    lower.includes('flydigi') ||
    lower.includes('betop') ||
    lower.includes('guli') ||
    lower.includes('razer kishi') ||
    lower.includes('backbone') ||
    lower.includes('mfi') ||
    lower.includes('手柄');
}

function extractActiveButtonLabels(frame: NativeInputFrame, swapNintendo: boolean): Array<string> {
  const out: Array<string> = [];
  if (frame.a) out.push(swapNintendo ? 'B' : 'A');
  if (frame.b) out.push(swapNintendo ? 'A' : 'B');
  if (frame.x) out.push(swapNintendo ? 'Y' : 'X');
  if (frame.y) out.push(swapNintendo ? 'X' : 'Y');
  if (frame.leftShoulder) out.push('LB');
  if (frame.rightShoulder) out.push('RB');
  if (frame.leftTrigger > 0.15) out.push('LT');
  if (frame.rightTrigger > 0.15) out.push('RT');
  if (frame.leftThumb) out.push('L3');
  if (frame.rightThumb) out.push('R3');
  if (frame.view) out.push('View');
  if (frame.menu) out.push('Menu');
  if (frame.nexus) out.push('Xbox');
  if (frame.dpadUp) out.push('↑');
  if (frame.dpadDown) out.push('↓');
  if (frame.dpadLeft) out.push('←');
  if (frame.dpadRight) out.push('→');
  return out;
}

/**
 * Unified HarmonyOS NEXT real physical gamepad service:
 * 1. Native GameControllerKit (libohgame_controller.z.so, API 21+) for zero-latency hardware
 *    hot-plug, analog sticks, analog triggers, D-pad, Home/Menu, and multi-player P1-P4 slots.
 * 2. @kit.InputKit inputDevice monitoring for API 12-26 USB-C / Bluetooth HID fallback.
 * 3. @kit.ConnectivityKit Bluetooth discovery, paired controller battery/connection lookup,
 *    one-tap in-app pairing, and direct HarmonyOS System Bluetooth Settings deep link.
 */
export class PhysicalGamepadService {
  private started: boolean = false;
  private nativeKitAvailable: boolean = false;
  private nativeDevices: Array<NativePhysicalGamepadInfo> = [];
  private inputDevices: Array<PhysicalGamepadDevice> = [];
  private controllers: Array<PhysicalGamepadDevice> = [];
  private slotFrames: Array<NativeInputFrame> = [
    createZeroFrame(0),
    createZeroFrame(1),
    createZeroFrame(2),
    createZeroFrame(3)
  ];
  private selectedSlotIndex: number = 0;
  private swapNintendoLabels: boolean = false;

  private bluetoothEnabled: boolean = false;
  private bluetoothPermissionGranted: boolean = false;
  private isScanningBluetooth: boolean = false;
  private bluetoothHint: string = '';
  private bluetoothCandidatesMap: Map<string, BluetoothGamepadCandidate> = new Map<string, BluetoothGamepadCandidate>();
  private btScanTimerId: number = -1;
  private btFindHandler: ((data: Array<string>) => void) | null = null;
  private btBondHandler: ((data: connection.BondStateParam) => void) | null = null;
  private btStateHandler: ((state: access.BluetoothState) => void) | null = null;
  private inputChangeHandler: ((data: inputDevice.DeviceListener) => void) | null = null;

  private frameSink: GamepadFrameSink | null = null;
  private slotsChangedSink: GamepadSlotsChangedSink | null = null;
  private listeners: Set<GamepadTelemetryListener> = new Set<GamepadTelemetryListener>();
  private lastUiEmitMs: number = 0;
  private deferredUiEmitId: number = -1;

  start(): void {
    if (this.started) {
      return;
    }
    this.started = true;

    // 1. Initialize native GameControllerKit (dynamically loaded via dlopen on API 21+)
    try {
      const initRes = xboxpadNative.initPhysicalGamepads({
        onDevicesChanged: (devices: Array<NativePhysicalGamepadInfo>) => {
          this.nativeDevices = devices;
          this.rebuildControllerList();
        },
        onStateChanged: (slotIndex: number, frame: NativeInputFrame) => {
          const safeSlot = Math.max(0, Math.min(3, slotIndex));
          this.slotFrames[safeSlot] = frame;
          if (this.frameSink) {
            this.frameSink(safeSlot, frame, true);
          }
          if (safeSlot === this.selectedSlotIndex || this.controllers.length <= 1) {
            this.scheduleUiEmit();
          }
        }
      });
      this.nativeKitAvailable = initRes.nativeKitAvailable;
      this.nativeDevices = initRes.devices || [];
      hilog.info(
        LOG_DOMAIN,
        LOG_TAG,
        'Native GameControllerKit available=%{public}s initialDevices=%{public}d',
        String(this.nativeKitAvailable),
        this.nativeDevices.length
      );
    } catch (_) {
      this.nativeKitAvailable = false;
      this.nativeDevices = [];
    }

    // 2. Listen to @kit.InputKit inputDevice hot-plug (works on all API 12-26)
    try {
      this.inputChangeHandler = (_data: inputDevice.DeviceListener) => {
        this.refreshHardwareDevices();
      };
      inputDevice.on('change', this.inputChangeHandler);
    } catch (_) {
      this.inputChangeHandler = null;
    }

    // 3. Observe Bluetooth adapter state safely (does not require runtime dialog)
    this.probeBluetoothStateOnly();
    try {
      this.btStateHandler = (state: access.BluetoothState) => {
        this.bluetoothEnabled = state === access.BluetoothState.STATE_ON;
        if (this.bluetoothEnabled && this.bluetoothPermissionGranted) {
          this.refreshPairedBluetoothGamepads();
        }
        this.emitNow();
      };
      access.on('stateChange', this.btStateHandler);
    } catch (_) {
      this.btStateHandler = null;
    }

    this.refreshHardwareDevices();
  }

  setFrameSink(sink: GamepadFrameSink | null): void {
    this.frameSink = sink;
  }

  setSlotsChangedSink(sink: GamepadSlotsChangedSink | null): void {
    this.slotsChangedSink = sink;
  }

  setSwapNintendoLabels(swap: boolean): void {
    this.swapNintendoLabels = swap;
  }

  isNativeKitActive(): boolean {
    return this.nativeKitAvailable;
  }

  getConnectedControllers(): Array<PhysicalGamepadDevice> {
    return this.controllers.slice();
  }

  getSelectedSlotIndex(): number {
    return this.selectedSlotIndex;
  }

  selectSlot(slotIndex: number): void {
    if (slotIndex >= 0 && slotIndex < 4) {
      this.selectedSlotIndex = slotIndex;
      this.emitNow();
    }
  }

  subscribe(listener: GamepadTelemetryListener): void {
    this.listeners.add(listener);
    listener(this.getTelemetry());
  }

  unsubscribe(listener: GamepadTelemetryListener): void {
    this.listeners.delete(listener);
  }

  /**
   * Called by InputController when ArkUI onKeyEvent / onFocusAxisEvent delivers hardware input
   * on API 12-20 devices or for keys (like View/Select 2311) arriving via ArkUI.
   */
  reportFallbackHardwareFrame(frame: NativeInputFrame): void {
    this.slotFrames[0] = {
      gamepadIndex: 0,
      nexus: frame.nexus,
      menu: frame.menu,
      view: frame.view,
      a: frame.a,
      b: frame.b,
      x: frame.x,
      y: frame.y,
      dpadUp: frame.dpadUp,
      dpadDown: frame.dpadDown,
      dpadLeft: frame.dpadLeft,
      dpadRight: frame.dpadRight,
      leftShoulder: frame.leftShoulder,
      rightShoulder: frame.rightShoulder,
      leftThumb: frame.leftThumb,
      rightThumb: frame.rightThumb,
      leftThumbX: frame.leftThumbX,
      leftThumbY: frame.leftThumbY,
      rightThumbX: frame.rightThumbX,
      rightThumbY: frame.rightThumbY,
      leftTrigger: frame.leftTrigger,
      rightTrigger: frame.rightTrigger
    };
    this.scheduleUiEmit();
  }

  getTelemetry(): PhysicalGamepadTelemetry {
    const activeSlot = Math.max(0, Math.min(3, this.selectedSlotIndex));
    const frame = this.slotFrames[activeSlot] || createZeroFrame(0);
    const candidates: Array<BluetoothGamepadCandidate> = [];
    this.bluetoothCandidatesMap.forEach((item: BluetoothGamepadCandidate) => {
      candidates.push(item);
    });
    // Sort: connected first, then paired, then newly discovered
    candidates.sort((a: BluetoothGamepadCandidate, b: BluetoothGamepadCandidate) => {
      const scoreA = (a.connected ? 4 : 0) + (a.paired ? 2 : 0);
      const scoreB = (b.connected ? 4 : 0) + (b.paired ? 2 : 0);
      if (scoreA !== scoreB) {
        return scoreB - scoreA;
      }
      return a.name.localeCompare(b.name);
    });

    return {
      connected: this.controllers.length > 0,
      controllers: this.controllers.slice(),
      selectedSlotIndex: activeSlot,
      leftStickX: frame.leftThumbX,
      leftStickY: frame.leftThumbY,
      rightStickX: frame.rightThumbX,
      rightStickY: frame.rightThumbY,
      leftTrigger: frame.leftTrigger,
      rightTrigger: frame.rightTrigger,
      activeButtons: extractActiveButtonLabels(frame, this.swapNintendoLabels),
      nativeKitAvailable: this.nativeKitAvailable,
      engineLabel: this.nativeKitAvailable ? 'GameControllerKit 原生驱动' : 'HID 焦点轴兼容驱动',
      bluetoothEnabled: this.bluetoothEnabled,
      bluetoothPermissionGranted: this.bluetoothPermissionGranted,
      isScanningBluetooth: this.isScanningBluetooth,
      bluetoothCandidates: candidates,
      bluetoothHint: this.bluetoothHint
    };
  }

  async refreshHardwareDevices(): Promise<void> {
    if (this.nativeKitAvailable) {
      try {
        this.nativeDevices = xboxpadNative.refreshPhysicalGamepads() || [];
      } catch (_) {
        // Keep last snapshot
      }
    }

    const foundInput: Array<PhysicalGamepadDevice> = [];
    try {
      const ids: Array<number> = await inputDevice.getDeviceList();
      for (let i = 0; i < ids.length; i++) {
        try {
          const info = await inputDevice.getDeviceInfo(ids[i]);
          const sources = info.sources || [];
          const name = info.name || '';
          const isJoystick = sources.indexOf('joystick') >= 0 || looksLikeGamepadName(name);
          if (!isJoystick) {
            continue;
          }
          const vendor = info.vendor || 0;
          const product = info.product || 0;
          const phys = info.phys || '';
          const brand = detectBrand(name, vendor);
          const transport = detectTransport(phys, name);
          foundInput.push({
            slotIndex: foundInput.length,
            id: `input:${info.id}`,
            name: name.length > 0 ? name : `实体手柄 #${foundInput.length + 1}`,
            brand: brand,
            brandLabel: brandDisplayLabel(brand),
            transport: transport,
            transportLabel: transportDisplayLabel(transport),
            vendor: vendor,
            product: product,
            physicalAddress: phys,
            batteryPercent: -1,
            source: 'inputdevice'
          });
        } catch (_) {
          // Skip unreadable device
        }
      }
    } catch (_) {
      // Ignore on unsupported runtime
    }
    this.inputDevices = foundInput;
    this.rebuildControllerList();

    if (this.bluetoothPermissionGranted) {
      this.refreshPairedBluetoothGamepads();
    }
  }

  private rebuildControllerList(): void {
    const merged: Array<PhysicalGamepadDevice> = [];
    const seenKeys: Set<string> = new Set<string>();

    // Priority 1: Native GameControllerKit devices (preserve exact slot index 0..3)
    for (let i = 0; i < this.nativeDevices.length && merged.length < 4; i++) {
      const d = this.nativeDevices[i];
      const brand = detectBrand(d.name, d.vendor);
      const transport = detectTransport(d.physicalAddress, d.name);
      const key = (d.physicalAddress || d.name || d.deviceId).toLowerCase();
      seenKeys.add(key);
      merged.push({
        slotIndex: d.slotIndex >= 0 && d.slotIndex < 4 ? d.slotIndex : merged.length,
        id: d.deviceId,
        name: d.name.length > 0 ? d.name : `实体手柄 P${merged.length + 1}`,
        brand: brand,
        brandLabel: brandDisplayLabel(brand),
        transport: transport,
        transportLabel: transportDisplayLabel(transport),
        vendor: d.vendor,
        product: d.product,
        physicalAddress: d.physicalAddress,
        batteryPercent: this.lookupBatteryForDevice(d.name, d.physicalAddress),
        source: 'gamecontrollerkit'
      });
    }

    // Priority 2: Supplement with inputDevice entries not already covered by GameControllerKit
    for (let i = 0; i < this.inputDevices.length && merged.length < 4; i++) {
      const d = this.inputDevices[i];
      const keyA = (d.physicalAddress || '').toLowerCase();
      const keyB = d.name.toLowerCase();
      if ((keyA.length > 0 && seenKeys.has(keyA)) || seenKeys.has(keyB)) {
        continue;
      }
      seenKeys.add(keyB);
      let freeSlot = 0;
      while (freeSlot < 4 && merged.some((m: PhysicalGamepadDevice) => m.slotIndex === freeSlot)) {
        freeSlot++;
      }
      if (freeSlot >= 4) {
        break;
      }
      merged.push({
        slotIndex: freeSlot,
        id: d.id,
        name: d.name,
        brand: d.brand,
        brandLabel: d.brandLabel,
        transport: d.transport,
        transportLabel: d.transportLabel,
        vendor: d.vendor,
        product: d.product,
        physicalAddress: d.physicalAddress,
        batteryPercent: this.lookupBatteryForDevice(d.name, d.physicalAddress),
        source: 'inputdevice'
      });
    }

    merged.sort((a: PhysicalGamepadDevice, b: PhysicalGamepadDevice) => a.slotIndex - b.slotIndex);

    const prevSig = this.controllers.map((c: PhysicalGamepadDevice) => `${c.slotIndex}:${c.id}`).join(',');
    const nextSig = merged.map((c: PhysicalGamepadDevice) => `${c.slotIndex}:${c.id}`).join(',');
    this.controllers = merged;

    if (merged.length > 0 && !merged.some((c: PhysicalGamepadDevice) => c.slotIndex === this.selectedSlotIndex)) {
      this.selectedSlotIndex = merged[0].slotIndex;
    } else if (merged.length === 0) {
      this.selectedSlotIndex = 0;
    }

    if (prevSig !== nextSig && this.slotsChangedSink) {
      this.slotsChangedSink(this.controllers.slice());
    }
    this.emitNow();
  }

  private lookupBatteryForDevice(name: string, phys: string): number {
    let found = -1;
    const lowerName = name.toLowerCase();
    const lowerPhys = phys.toLowerCase();
    this.bluetoothCandidatesMap.forEach((cand: BluetoothGamepadCandidate) => {
      if (cand.batteryPercent < 0) {
        return;
      }
      if (
        (lowerPhys.length > 0 && lowerPhys.includes(cand.mac.toLowerCase())) ||
        (lowerName.length > 0 && cand.name.toLowerCase() === lowerName)
      ) {
        found = cand.batteryPercent;
      }
    });
    return found;
  }

  // --- Real Bluetooth Discovery, Paired Device Inspection & In-App Pairing ---

  private probeBluetoothStateOnly(): void {
    try {
      const state = access.getState();
      this.bluetoothEnabled = state === access.BluetoothState.STATE_ON;
    } catch (_) {
      this.bluetoothEnabled = false;
    }
  }

  async ensureBluetoothPermission(context: common.UIAbilityContext): Promise<boolean> {
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const permissions: Array<Permissions> = ['ohos.permission.ACCESS_BLUETOOTH'];
      const result = await atManager.requestPermissionsFromUser(context, permissions);
      const granted = result.authResults.length > 0 && result.authResults[0] === 0;
      this.bluetoothPermissionGranted = granted;
      return granted;
    } catch (error) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'requestPermissionsFromUser bluetooth failed: %{public}s', String(error));
      this.bluetoothPermissionGranted = false;
      return false;
    }
  }

  async startBluetoothGamepadScan(context: common.UIAbilityContext | null): Promise<string> {
    await this.refreshHardwareDevices();

    if (!context) {
      this.bluetoothHint = '无法获取应用上下文，请前往系统蓝牙设置配对手柄';
      this.emitNow();
      return this.bluetoothHint;
    }

    const granted = await this.ensureBluetoothPermission(context);
    if (!granted) {
      this.bluetoothHint = '未授蓝牙权限，可点击「系统蓝牙」直接配对实体手柄';
      this.emitNow();
      return this.bluetoothHint;
    }

    this.probeBluetoothStateOnly();
    if (!this.bluetoothEnabled) {
      this.bluetoothHint = '当前设备蓝牙未开启或无蓝牙硬件，请前往系统蓝牙开启后配对';
      this.emitNow();
      return this.bluetoothHint;
    }

    this.refreshPairedBluetoothGamepads();
    this.stopBluetoothScan();

    try {
      this.btFindHandler = (devices: Array<string>) => {
        for (let i = 0; i < devices.length; i++) {
          this.inspectBluetoothDevice(devices[i], false, false);
        }
        this.emitNow();
      };
      connection.on('bluetoothDeviceFind', this.btFindHandler);

      if (!this.btBondHandler) {
        this.btBondHandler = (param: connection.BondStateParam) => {
          const mac = param.deviceId;
          const existing = this.bluetoothCandidatesMap.get(mac);
          if (existing) {
            if (param.state === connection.BondState.BOND_STATE_BONDED) {
              existing.paired = true;
              existing.pairing = false;
              this.bluetoothHint = `已完成配对：${existing.name}，等待手柄建立输入通道`;
              setTimeout(() => {
                this.refreshHardwareDevices();
              }, 800);
            } else if (param.state === connection.BondState.BOND_STATE_BONDING) {
              existing.pairing = true;
            } else {
              existing.pairing = false;
            }
            this.bluetoothCandidatesMap.set(mac, existing);
            this.emitNow();
          }
        };
        connection.on('bondStateChange', this.btBondHandler);
      }

      connection.startBluetoothDiscovery();
      this.isScanningBluetooth = true;
      this.bluetoothHint = '正在搜索附近蓝牙手柄（请长按手柄配对键进入快闪模式）...';
      this.emitNow();

      this.btScanTimerId = setTimeout(() => {
        this.stopBluetoothScan();
        if (this.controllers.length === 0 && this.bluetoothCandidatesMap.size === 0) {
          this.bluetoothHint = '未发现配对中的蓝牙手柄，也可点击「系统蓝牙」或插入 USB-C 数据线直连';
        } else if (this.controllers.length === 0) {
          this.bluetoothHint = '点击下方已发现的手柄即可配对连接';
        } else {
          this.bluetoothHint = '';
        }
        this.emitNow();
      }, 12000);
      return '';
    } catch (error) {
      this.isScanningBluetooth = false;
      this.bluetoothHint = '蓝牙扫描启动失败，请点击「系统蓝牙」进行配对';
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'startBluetoothDiscovery failed: %{public}s', String(error));
      this.emitNow();
      return this.bluetoothHint;
    }
  }

  stopBluetoothScan(): void {
    if (this.btScanTimerId >= 0) {
      clearTimeout(this.btScanTimerId);
      this.btScanTimerId = -1;
    }
    if (this.btFindHandler) {
      try {
        connection.off('bluetoothDeviceFind', this.btFindHandler);
      } catch (_) {
        // Ignore
      }
      this.btFindHandler = null;
    }
    if (this.isScanningBluetooth) {
      try {
        connection.stopBluetoothDiscovery();
      } catch (_) {
        // Ignore
      }
      this.isScanningBluetooth = false;
    }
  }

  refreshPairedBluetoothGamepads(): void {
    if (!this.bluetoothPermissionGranted) {
      return;
    }
    this.probeBluetoothStateOnly();
    if (!this.bluetoothEnabled) {
      return;
    }

    const connectedHidMacs: Set<string> = new Set<string>();
    try {
      const hidProfile = hid.createHidHostProfile();
      const connected = hidProfile.getConnectedDevices();
      for (let i = 0; i < connected.length; i++) {
        connectedHidMacs.add(connected[i]);
      }
    } catch (_) {
      // HID host profile query optional
    }

    try {
      const paired = connection.getPairedDevices();
      for (let i = 0; i < paired.length; i++) {
        const mac = paired[i];
        this.inspectBluetoothDevice(mac, true, connectedHidMacs.has(mac));
      }
    } catch (_) {
      // Ignore if Bluetooth service unavailable
    }
    this.emitNow();
  }

  private inspectBluetoothDevice(mac: string, isPaired: boolean, isConnectedHid: boolean): void {
    if (!mac || mac.length === 0) {
      return;
    }
    let name = '';
    try {
      name = connection.getRemoteDeviceName(mac) || '';
    } catch (_) {
      name = '';
    }

    let isGamepadClass = false;
    try {
      const cls = connection.getRemoteDeviceClass(mac);
      if (cls) {
        const mm = cls.majorMinorClass;
        isGamepadClass =
          mm === constant.MajorMinorClass.PERIPHERAL_GAMEPAD ||
          mm === constant.MajorMinorClass.PERIPHERAL_JOYSTICK ||
          (cls.majorClass === constant.MajorClass.MAJOR_PERIPHERAL && looksLikeGamepadName(name));
      }
    } catch (_) {
      isGamepadClass = false;
    }

    if (!isGamepadClass && !looksLikeGamepadName(name)) {
      return;
    }

    const displayName = name.length > 0 ? name : `蓝牙游戏手柄 (${mac.slice(-5)})`;
    const brand = detectBrand(displayName, 0);
    const prev = this.bluetoothCandidatesMap.get(mac);
    const entry: BluetoothGamepadCandidate = {
      mac: mac,
      name: displayName,
      brand: brand,
      brandLabel: brandDisplayLabel(brand),
      paired: isPaired || (prev ? prev.paired : false),
      connected: isConnectedHid || (prev ? prev.connected : false),
      pairing: prev ? prev.pairing : false,
      batteryPercent: prev ? prev.batteryPercent : -1
    };
    this.bluetoothCandidatesMap.set(mac, entry);

    if (entry.paired) {
      try {
        connection.getRemoteDeviceBatteryInfo(mac).then((bat: connection.BatteryInfo) => {
          if (bat && bat.batteryLevel >= 0 && bat.batteryLevel <= 100) {
            const cur = this.bluetoothCandidatesMap.get(mac);
            if (cur) {
              cur.batteryPercent = bat.batteryLevel;
              this.bluetoothCandidatesMap.set(mac, cur);
              this.rebuildControllerList();
            }
          }
        }).catch(() => {
          // Battery info optional
        });
      } catch (_) {
        // Optional
      }
    }
  }

  async pairBluetoothCandidate(mac: string): Promise<boolean> {
    const existing = this.bluetoothCandidatesMap.get(mac);
    if (existing) {
      existing.pairing = true;
      this.bluetoothCandidatesMap.set(mac, existing);
      this.emitNow();
    }
    try {
      this.stopBluetoothScan();
      await connection.pairDevice(mac);
      this.bluetoothHint = `正在与 ${existing ? existing.name : mac} 配对，请在系统弹窗确认...`;
      this.emitNow();
      return true;
    } catch (error) {
      if (existing) {
        existing.pairing = false;
        this.bluetoothCandidatesMap.set(mac, existing);
      }
      this.bluetoothHint = '直接配对未完成，建议点击「系统蓝牙」在系统设置中完成首次配对';
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'pairDevice failed: %{public}s', String(error));
      this.emitNow();
      return false;
    }
  }

  async openSystemBluetoothSettings(context: common.UIAbilityContext | null): Promise<boolean> {
    if (!context) {
      return false;
    }
    const bluetoothWant: Want = {
      bundleName: 'com.huawei.hmos.settings',
      abilityName: 'com.huawei.hmos.settings.MainAbility',
      uri: 'bluetooth_entry'
    };
    try {
      await context.startAbility(bluetoothWant);
      return true;
    } catch (_) {
      // Fallback to Settings home
      try {
        const fallbackWant: Want = {
          bundleName: 'com.huawei.hmos.settings',
          abilityName: 'com.huawei.hmos.settings.MainAbility'
        };
        await context.startAbility(fallbackWant);
        return true;
      } catch (err) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'Failed to open HarmonyOS Bluetooth Settings: %{public}s', String(err));
        return false;
      }
    }
  }

  private scheduleUiEmit(): void {
    const now = Date.now();
    if (now - this.lastUiEmitMs >= 32) {
      this.emitNow();
      return;
    }
    if (this.deferredUiEmitId < 0) {
      this.deferredUiEmitId = setTimeout(() => {
        this.deferredUiEmitId = -1;
        this.emitNow();
      }, 32);
    }
  }

  private emitNow(): void {
    this.lastUiEmitMs = Date.now();
    if (this.listeners.size === 0) {
      return;
    }
    const snap = this.getTelemetry();
    this.listeners.forEach((cb: GamepadTelemetryListener) => {
      cb(snap);
    });
  }
}
