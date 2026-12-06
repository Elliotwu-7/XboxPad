import { KeyCode, pointer } from '@kit.InputKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { vibrator } from '@kit.SensorServiceKit';
import { NativeInputFrame, NativeRumbleEvent } from 'libxboxpad_ohos.so';
import xboxpadNative from 'libxboxpad_ohos.so';
import { DeviceHelper } from '../common/DeviceHelper';
import { AppSettings, KeyboardMouseMode } from '../model/XboxModels';
import { PhysicalGamepadDevice, PhysicalGamepadService } from './PhysicalGamepadService';

const LOG_DOMAIN: number = 0x3219;
const LOG_TAG: string = 'InputController';

// Exact HarmonyOS multimodalInput gamepad keycodes (SDK 15+ KeyCode.KEYCODE_BUTTON_*),
// declared as numeric constants so compatibleSdkVersion 5.0.0(12) builds with zero warnings.
const GP_BTN_A: number = 2301;
const GP_BTN_B: number = 2302;
const GP_BTN_X: number = 2304;
const GP_BTN_Y: number = 2305;
const GP_BTN_L1: number = 2307;
const GP_BTN_R1: number = 2308;
const GP_BTN_L2: number = 2309;
const GP_BTN_R2: number = 2310;
const GP_BTN_SELECT: number = 2311;
const GP_BTN_START: number = 2312;
const GP_BTN_MODE: number = 2313;
const GP_BTN_THUMBL: number = 2314;
const GP_BTN_THUMBR: number = 2315;

// HarmonyOS ArkUI AxisModel numeric values (@since 15 / 23), declared numerically for API 12 compatibility
const AXIS_ABS_X: number = 0;
const AXIS_ABS_Y: number = 1;
const AXIS_ABS_Z: number = 2;
const AXIS_ABS_RZ: number = 3;
const AXIS_ABS_GAS: number = 4;
const AXIS_ABS_BRAKE: number = 5;
const AXIS_ABS_HAT0X: number = 6;
const AXIS_ABS_HAT0Y: number = 7;
const AXIS_ABS_RX: number = 8;
const AXIS_ABS_RY: number = 9;

export function createEmptyInputFrame(gamepadIndex: number = 0): NativeInputFrame {
  const frame: NativeInputFrame = {
    gamepadIndex: gamepadIndex,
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
  return frame;
}

/**
 * Unified input engine for HarmonyOS PC (2in1), Tablet, and Phone:
 * - Physical gamepads (Bluetooth/USB Xbox/PS/Switch/generic via KeyEvent + AxisEvent)
 * - PC/Tablet keyboard & mouse (Gamepad Emulation + Native Xbox K&M pass-through + cursor hide)
 * - Touch virtual gamepad (multi-touch sticks, triggers, face buttons)
 * - Haptic vibration feedback via @kit.SensorServiceKit
 */
export class InputController {
  private settings: AppSettings = new AppSettings();
  private active: boolean = false;
  private flushTimerId: number = -1;
  private mouseCaptured: boolean = false;
  private lastMouseX: number = -1;
  private lastMouseY: number = -1;
  private mouseVelX: number = 0;
  private mouseVelY: number = 0;
  private mouseButtonsMask: number = 0;

  // Separate layers merged into one XboxPadInputFrame (deduplicated like iOS/macOS GamepadManager)
  private hwFrame: NativeInputFrame = createEmptyInputFrame(0);
  private nativeSlotFrames: Array<NativeInputFrame> = [
    createEmptyInputFrame(0),
    createEmptyInputFrame(1),
    createEmptyInputFrame(2),
    createEmptyInputFrame(3)
  ];
  private virtualFrame: NativeInputFrame = createEmptyInputFrame(0);
  private lastSentSlotFrames: Array<NativeInputFrame> = [
    createEmptyInputFrame(0),
    createEmptyInputFrame(1),
    createEmptyInputFrame(2),
    createEmptyInputFrame(3)
  ];
  private hasSentSlotFrame: Array<boolean> = [false, false, false, false];
  private extraSlotsNotified: Array<boolean> = [false, false, false, false];
  private extraSlotsTimerId: number = -1;
  private pressedKeys: Set<number> = new Set<number>();
  private physicalGamepadService: PhysicalGamepadService | null = null;
  private dpadKeyUp: boolean = false;
  private dpadKeyDown: boolean = false;
  private dpadKeyLeft: boolean = false;
  private dpadKeyRight: boolean = false;
  private dpadHatUp: boolean = false;
  private dpadHatDown: boolean = false;
  private dpadHatLeft: boolean = false;
  private dpadHatRight: boolean = false;
  private hasAnalogLtAxis: boolean = false;
  private hasAnalogRtAxis: boolean = false;

  private onMouseCaptureChanged: ((captured: boolean) => void) | null = null;
  private onEscapePressed: (() => void) | null = null;

  bindPhysicalGamepadService(service: PhysicalGamepadService): void {
    this.physicalGamepadService = service;
    service.setSwapNintendoLabels(this.settings.swapNintendoButtons);
    service.setFrameSink((slotIndex: number, frame: NativeInputFrame, _fromNativeKit: boolean) => {
      const slot = Math.max(0, Math.min(3, slotIndex));
      this.nativeSlotFrames[slot] = frame;
      if (!this.active) {
        return;
      }
      if (slot === 0) {
        this.pumpMergedInput(false);
      } else {
        this.pumpSecondarySlot(slot, false);
      }
    });
    service.setSlotsChangedSink((controllers: Array<PhysicalGamepadDevice>) => {
      this.syncSecondaryGamepadSlots(controllers);
    });
  }

  updateSettings(settings: AppSettings): void {
    this.settings = settings;
    if (this.physicalGamepadService) {
      this.physicalGamepadService.setSwapNintendoLabels(settings.swapNintendoButtons);
    }
  }

  setUiCallbacks(
    onMouseCaptureChanged: ((captured: boolean) => void) | null,
    onEscapePressed: (() => void) | null
  ): void {
    this.onMouseCaptureChanged = onMouseCaptureChanged;
    this.onEscapePressed = onEscapePressed;
  }

  start(): void {
    this.stop();
    this.active = true;
    this.hwFrame = createEmptyInputFrame(0);
    this.virtualFrame = createEmptyInputFrame(0);
    for (let i = 0; i < 4; i++) {
      this.lastSentSlotFrames[i] = createEmptyInputFrame(i);
      this.hasSentSlotFrame[i] = false;
      this.extraSlotsNotified[i] = false;
    }
    this.pressedKeys.clear();
    this.mouseVelX = 0;
    this.mouseVelY = 0;
    this.mouseButtonsMask = 0;
    this.dpadKeyUp = false;
    this.dpadKeyDown = false;
    this.dpadKeyLeft = false;
    this.dpadKeyRight = false;
    this.dpadHatUp = false;
    this.dpadHatDown = false;
    this.dpadHatLeft = false;
    this.dpadHatRight = false;
    this.hasAnalogLtAxis = false;
    this.hasAnalogRtAxis = false;
    hilog.info(LOG_DOMAIN, LOG_TAG, 'InputController started');

    // Notify P2-P4 extra physical controllers AFTER RustCore finishes slot-0 HandshakeAck (500ms)
    this.extraSlotsTimerId = setTimeout(() => {
      this.extraSlotsTimerId = -1;
      if (this.active && this.physicalGamepadService) {
        this.syncSecondaryGamepadSlots(this.physicalGamepadService.getConnectedControllers());
      }
    }, 900);

    // 60Hz steady pump for smooth mouse-look decay (only transmits when state changes)
    this.flushTimerId = setInterval(() => {
      if (!this.active) {
        return;
      }
      this.pumpMergedInput(false);
      // Decay emulated mouse velocity smoothly toward zero when mouse stops
      this.mouseVelX *= 0.45;
      this.mouseVelY *= 0.45;
      if (Math.abs(this.mouseVelX) < 0.01) {
        this.mouseVelX = 0;
      }
      if (Math.abs(this.mouseVelY) < 0.01) {
        this.mouseVelY = 0;
      }
    }, 16);
  }

  stop(): void {
    this.active = false;
    if (this.extraSlotsTimerId >= 0) {
      clearTimeout(this.extraSlotsTimerId);
      this.extraSlotsTimerId = -1;
    }
    if (this.flushTimerId >= 0) {
      clearInterval(this.flushTimerId);
      this.flushTimerId = -1;
    }
    this.setMouseCaptured(false);
    this.pressedKeys.clear();
    this.hwFrame = createEmptyInputFrame(0);
    this.virtualFrame = createEmptyInputFrame(0);
    for (let i = 0; i < 4; i++) {
      this.lastSentSlotFrames[i] = createEmptyInputFrame(i);
      this.hasSentSlotFrame[i] = false;
      this.extraSlotsNotified[i] = false;
    }
  }

  private syncSecondaryGamepadSlots(controllers: Array<PhysicalGamepadDevice>): void {
    if (!this.active) {
      return;
    }
    // NEVER call setGamepadConnected on slot 0 (RustCore manages slot 0 via HandshakeAck)
    for (let slot = 1; slot < 4; slot++) {
      const connectedNow = controllers.some((c: PhysicalGamepadDevice) => c.slotIndex === slot);
      if (connectedNow !== this.extraSlotsNotified[slot]) {
        this.extraSlotsNotified[slot] = connectedNow;
        try {
          xboxpadNative.setGamepadConnected(slot, connectedNow);
          hilog.info(LOG_DOMAIN, LOG_TAG, 'Secondary gamepad slot P%{public}d connected=%{public}s',
            slot + 1, String(connectedNow));
        } catch (_) {
          // Ignore if stream stopped
        }
      }
    }
  }

  isMouseCaptured(): boolean {
    return this.mouseCaptured;
  }

  setMouseCaptured(captured: boolean): void {
    if (this.mouseCaptured === captured) {
      return;
    }
    this.mouseCaptured = captured;
    this.lastMouseX = -1;
    this.lastMouseY = -1;
    try {
      pointer.setPointerVisible(!captured);
    } catch (_) {
      // Ignore on devices without pointer service
    }
    if (this.onMouseCaptureChanged) {
      this.onMouseCaptureChanged(captured);
    }
  }

  // --- Virtual Touch Gamepad API ---

  setVirtualButton(button: string, pressed: boolean): void {
    const val = pressed ? 1 : 0;
    if (button === 'a') {
      this.virtualFrame.a = val;
    } else if (button === 'b') {
      this.virtualFrame.b = val;
    } else if (button === 'x') {
      this.virtualFrame.x = val;
    } else if (button === 'y') {
      this.virtualFrame.y = val;
    } else if (button === 'lb') {
      this.virtualFrame.leftShoulder = val;
    } else if (button === 'rb') {
      this.virtualFrame.rightShoulder = val;
    } else if (button === 'lt') {
      this.virtualFrame.leftTrigger = pressed ? 1.0 : 0.0;
    } else if (button === 'rt') {
      this.virtualFrame.rightTrigger = pressed ? 1.0 : 0.0;
    } else if (button === 'l3') {
      this.virtualFrame.leftThumb = val;
    } else if (button === 'r3') {
      this.virtualFrame.rightThumb = val;
    } else if (button === 'up') {
      this.virtualFrame.dpadUp = val;
    } else if (button === 'down') {
      this.virtualFrame.dpadDown = val;
    } else if (button === 'left') {
      this.virtualFrame.dpadLeft = val;
    } else if (button === 'right') {
      this.virtualFrame.dpadRight = val;
    } else if (button === 'view') {
      this.virtualFrame.view = val;
    } else if (button === 'menu') {
      this.virtualFrame.menu = val;
    } else if (button === 'nexus') {
      this.virtualFrame.nexus = val;
    }
    this.pumpMergedInput(true);
  }

  setVirtualLeftStick(x: number, y: number): void {
    this.virtualFrame.leftThumbX = this.clampAxis(x);
    this.virtualFrame.leftThumbY = this.clampAxis(y);
    this.pumpMergedInput(false);
  }

  setVirtualRightStick(x: number, y: number): void {
    this.virtualFrame.rightThumbX = this.clampAxis(x);
    this.virtualFrame.rightThumbY = this.clampAxis(y);
    this.pumpMergedInput(false);
  }

  pulseNexusButton(): void {
    this.virtualFrame.nexus = 1;
    this.pumpMergedInput(true);
    setTimeout(() => {
      this.virtualFrame.nexus = 0;
      this.pumpMergedInput(true);
    }, 150);
  }

  // --- Physical Gamepad Axis (ArkUI FocusAxisEvent, API 15+) & Key Events ---

  handleFocusAxisEvent(event: FocusAxisEvent, diagnosticsOnly: boolean = false): void {
    if (!diagnosticsOnly && !this.active) {
      return;
    }
    const axisMap = event.axisMap;
    if (!axisMap) {
      return;
    }

    const getAxis = (code: number): number | undefined => {
      try {
        return axisMap.get(code as AxisModel);
      } catch (_) {
        return undefined;
      }
    };

    const lx = getAxis(AXIS_ABS_X);
    if (lx !== undefined) {
      this.hwFrame.leftThumbX = this.clampAxis(lx);
    }
    const ly = getAxis(AXIS_ABS_Y);
    if (ly !== undefined) {
      this.hwFrame.leftThumbY = this.clampAxis(ly);
    }

    const rzX = getAxis(AXIS_ABS_Z);
    const rxAlt = getAxis(AXIS_ABS_RX);
    if (rzX !== undefined) {
      this.hwFrame.rightThumbX = this.clampAxis(rzX);
    } else if (rxAlt !== undefined) {
      this.hwFrame.rightThumbX = this.clampAxis(rxAlt);
    }

    const rzY = getAxis(AXIS_ABS_RZ);
    const ryAlt = getAxis(AXIS_ABS_RY);
    if (rzY !== undefined) {
      this.hwFrame.rightThumbY = this.clampAxis(rzY);
    } else if (ryAlt !== undefined) {
      this.hwFrame.rightThumbY = this.clampAxis(ryAlt);
    }

    const brake = getAxis(AXIS_ABS_BRAKE);
    if (brake !== undefined) {
      this.hasAnalogLtAxis = true;
      this.hwFrame.leftTrigger = this.clampTrigger(brake);
    }
    const gas = getAxis(AXIS_ABS_GAS);
    if (gas !== undefined) {
      this.hasAnalogRtAxis = true;
      this.hwFrame.rightTrigger = this.clampTrigger(gas);
    }

    const hatX = getAxis(AXIS_ABS_HAT0X);
    if (hatX !== undefined) {
      this.dpadHatLeft = hatX < -0.5;
      this.dpadHatRight = hatX > 0.5;
      this.syncArkUiDpad();
    }
    const hatY = getAxis(AXIS_ABS_HAT0Y);
    if (hatY !== undefined) {
      this.dpadHatUp = hatY < -0.5;
      this.dpadHatDown = hatY > 0.5;
      this.syncArkUiDpad();
    }

    if (this.physicalGamepadService && !this.physicalGamepadService.isNativeKitActive()) {
      this.physicalGamepadService.reportFallbackHardwareFrame(this.hwFrame);
    }
    if (this.active) {
      this.pumpMergedInput(false);
    }
  }

  handleDiagnosticsKeyEvent(event: KeyEvent): boolean {
    const pressed: boolean = event.type === KeyType.Down;
    const code: number = event.keyCode;
    if (!this.handleGamepadButton(code, pressed)) {
      return false;
    }
    if (this.physicalGamepadService && !this.physicalGamepadService.isNativeKitActive()) {
      this.physicalGamepadService.reportFallbackHardwareFrame(this.hwFrame);
    }
    return true;
  }

  handleKeyEvent(event: KeyEvent): boolean {
    if (!this.active) {
      return false;
    }
    const pressed: boolean = event.type === KeyType.Down;
    const code: number = event.keyCode;

    // Esc releases PC mouse capture or toggles overlay
    if (code === KeyCode.KEYCODE_ESCAPE) {
      if (pressed) {
        if (this.mouseCaptured) {
          this.setMouseCaptured(false);
        } else if (this.onEscapePressed) {
          this.onEscapePressed();
        }
      }
      return true;
    }

    // 1. Hardware Gamepad Buttons
    if (this.handleGamepadButton(code, pressed)) {
      if (this.physicalGamepadService && !this.physicalGamepadService.isNativeKitActive()) {
        this.physicalGamepadService.reportFallbackHardwareFrame(this.hwFrame);
      }
      this.pumpMergedInput();
      return true;
    }

    // 2. Keyboard Handling (PC 2in1 & Tablet external keyboards)
    if (this.settings.keyboardMouseMode === KeyboardMouseMode.OFF) {
      return false;
    }

    if (this.settings.keyboardMouseMode === KeyboardMouseMode.NATIVE_KM) {
      const vk = this.ohosKeyToWindowsVk(code);
      if (vk > 0) {
        try {
          xboxpadNative.sendKeyboard(vk, pressed);
        } catch (_) {
          // Ignore
        }
        return true;
      }
      return false;
    }

    // Gamepad Emulation Mode
    if (pressed) {
      this.pressedKeys.add(code);
    } else {
      this.pressedKeys.delete(code);
    }
    this.pumpMergedInput();
    return true;
  }

  private handleGamepadButton(code: number, pressed: boolean): boolean {
    const val = pressed ? 1 : 0;
    const swap = this.settings.swapNintendoButtons;
    if (code === GP_BTN_A) {
      if (swap) {
        this.hwFrame.b = val;
      } else {
        this.hwFrame.a = val;
      }
      return true;
    }
    if (code === GP_BTN_B) {
      if (swap) {
        this.hwFrame.a = val;
      } else {
        this.hwFrame.b = val;
      }
      return true;
    }
    if (code === GP_BTN_X) {
      if (swap) {
        this.hwFrame.y = val;
      } else {
        this.hwFrame.x = val;
      }
      return true;
    }
    if (code === GP_BTN_Y) {
      if (swap) {
        this.hwFrame.x = val;
      } else {
        this.hwFrame.y = val;
      }
      return true;
    }
    if (code === GP_BTN_L1) {
      this.hwFrame.leftShoulder = val;
      return true;
    }
    if (code === GP_BTN_R1) {
      this.hwFrame.rightShoulder = val;
      return true;
    }
    if (code === GP_BTN_L2) {
      if (!this.hasAnalogLtAxis) {
        this.hwFrame.leftTrigger = pressed ? 1.0 : 0.0;
      }
      return true;
    }
    if (code === GP_BTN_R2) {
      if (!this.hasAnalogRtAxis) {
        this.hwFrame.rightTrigger = pressed ? 1.0 : 0.0;
      }
      return true;
    }
    if (code === GP_BTN_THUMBL) {
      this.hwFrame.leftThumb = val;
      return true;
    }
    if (code === GP_BTN_THUMBR) {
      this.hwFrame.rightThumb = val;
      return true;
    }
    if (code === GP_BTN_START) {
      this.hwFrame.menu = val;
      return true;
    }
    if (code === GP_BTN_SELECT) {
      this.hwFrame.view = val;
      return true;
    }
    if (code === GP_BTN_MODE) {
      this.hwFrame.nexus = val;
      return true;
    }
    if (code === KeyCode.KEYCODE_DPAD_UP) {
      this.dpadKeyUp = pressed;
      this.syncArkUiDpad();
      return true;
    }
    if (code === KeyCode.KEYCODE_DPAD_DOWN) {
      this.dpadKeyDown = pressed;
      this.syncArkUiDpad();
      return true;
    }
    if (code === KeyCode.KEYCODE_DPAD_LEFT) {
      this.dpadKeyLeft = pressed;
      this.syncArkUiDpad();
      return true;
    }
    if (code === KeyCode.KEYCODE_DPAD_RIGHT) {
      this.dpadKeyRight = pressed;
      this.syncArkUiDpad();
      return true;
    }
    return false;
  }

  private syncArkUiDpad(): void {
    this.hwFrame.dpadUp = (this.dpadKeyUp || this.dpadHatUp) ? 1 : 0;
    this.hwFrame.dpadDown = (this.dpadKeyDown || this.dpadHatDown) ? 1 : 0;
    this.hwFrame.dpadLeft = (this.dpadKeyLeft || this.dpadHatLeft) ? 1 : 0;
    this.hwFrame.dpadRight = (this.dpadKeyRight || this.dpadHatRight) ? 1 : 0;
  }

  // --- Mouse Events (PC 2in1 & Tablet Mouse) ---

  handleMouseEvent(event: MouseEvent): void {
    if (!this.active || DeviceHelper.isPhone() || this.settings.keyboardMouseMode === KeyboardMouseMode.OFF) {
      return;
    }

    const action = event.action;
    const button = event.button;

    if (action === MouseAction.Press) {
      if (!this.mouseCaptured && button === MouseButton.Left) {
        this.setMouseCaptured(true);
      }
      if (button === MouseButton.Left) {
        this.mouseButtonsMask |= 1;
      } else if (button === MouseButton.Right) {
        this.mouseButtonsMask |= 2;
      } else if (button === MouseButton.Middle) {
        this.mouseButtonsMask |= 4;
      }
    } else if (action === MouseAction.Release) {
      if (button === MouseButton.Left) {
        this.mouseButtonsMask &= ~1;
      } else if (button === MouseButton.Right) {
        this.mouseButtonsMask &= ~2;
      } else if (button === MouseButton.Middle) {
        this.mouseButtonsMask &= ~4;
      }
    }

    let dx = 0;
    let dy = 0;
    if (this.lastMouseX >= 0 && this.lastMouseY >= 0) {
      dx = event.x - this.lastMouseX;
      dy = event.y - this.lastMouseY;
    }
    this.lastMouseX = event.x;
    this.lastMouseY = event.y;

    if (this.settings.keyboardMouseMode === KeyboardMouseMode.NATIVE_KM) {
      try {
        xboxpadNative.sendMouse(Math.round(dx), Math.round(dy), 0, 0, this.mouseButtonsMask, 0);
      } catch (_) {
        // Ignore
      }
      return;
    }

    // Emulate Right Thumbstick with mouse delta
    if (this.mouseCaptured && (dx !== 0 || dy !== 0)) {
      const sens = this.settings.mouseSensitivity * 0.045;
      this.mouseVelX = this.clampAxis(this.mouseVelX * 0.35 + dx * sens);
      this.mouseVelY = this.clampAxis(this.mouseVelY * 0.35 + dy * sens);
    }
    this.pumpMergedInput();
  }

  // --- Rumble / Haptic Feedback ---

  handleRumble(rumble: NativeRumbleEvent): void {
    if (!this.settings.hapticsEnabled) {
      return;
    }
    const peak = Math.max(rumble.strongMagnitude, rumble.weakMagnitude, rumble.leftTrigger, rumble.rightTrigger);
    if (peak < 0.08) {
      return;
    }
    const duration = Math.min(Math.max(rumble.durationMs, 20), 220);
    try {
      vibrator.startVibration(
        { type: 'time', duration: duration },
        { id: 0, usage: 'physicalFeedback' }
      ).catch(() => {
        // Ignore unsupported hardware (e.g. PC without vibrator)
      });
    } catch (_) {
      // Ignore
    }
  }

  // --- Merge & Dispatch to RustCore ---

  private pumpMergedInput(force: boolean = false): void {
    if (!this.active) {
      return;
    }
    const out = createEmptyInputFrame();

    // Keyboard emulation overlay
    let kbLx = 0;
    let kbLy = 0;
    let kbA = 0;
    let kbB = 0;
    let kbX = 0;
    let kbY = 0;
    let kbLb = 0;
    let kbRb = 0;
    let kbL3 = 0;
    let kbR3 = 0;
    let kbView = 0;
    let kbMenu = 0;
    let kbNexus = 0;
    let kbUp = 0;
    let kbDown = 0;
    let kbLeft = 0;
    let kbRight = 0;
    let kbLt = 0;
    let kbRt = 0;

    if (this.settings.keyboardMouseMode === KeyboardMouseMode.GAMEPAD_EMULATION) {
      if (this.pressedKeys.has(KeyCode.KEYCODE_W)) {
        kbLy -= 1.0;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_S)) {
        kbLy += 1.0;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_A)) {
        kbLx -= 1.0;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_D)) {
        kbLx += 1.0;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_SPACE)) {
        kbA = 1;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_C)) {
        kbB = 1;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_R)) {
        kbX = 1;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_E)) {
        kbY = 1;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_Q)) {
        kbLb = 1;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_F)) {
        kbRb = 1;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_SHIFT_LEFT)) {
        kbL3 = 1;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_V)) {
        kbR3 = 1;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_TAB)) {
        kbView = 1;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_M)) {
        kbMenu = 1;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_F12)) {
        kbNexus = 1;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_1)) {
        kbUp = 1;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_2)) {
        kbDown = 1;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_3)) {
        kbLeft = 1;
      }
      if (this.pressedKeys.has(KeyCode.KEYCODE_4)) {
        kbRight = 1;
      }
      if ((this.mouseButtonsMask & 1) !== 0) {
        kbRt = 1.0;
      }
      if ((this.mouseButtonsMask & 2) !== 0) {
        kbLt = 1.0;
      }
      if ((this.mouseButtonsMask & 4) !== 0) {
        kbR3 = 1;
      }
    }

    const n0 = this.nativeSlotFrames[0];
    const swap = this.settings.swapNintendoButtons;
    const natA = swap ? n0.b : n0.a;
    const natB = swap ? n0.a : n0.b;
    const natX = swap ? n0.y : n0.x;
    const natY = swap ? n0.x : n0.y;

    out.gamepadIndex = 0;
    out.a = (natA || this.hwFrame.a || this.virtualFrame.a || kbA) ? 1 : 0;
    out.b = (natB || this.hwFrame.b || this.virtualFrame.b || kbB) ? 1 : 0;
    out.x = (natX || this.hwFrame.x || this.virtualFrame.x || kbX) ? 1 : 0;
    out.y = (natY || this.hwFrame.y || this.virtualFrame.y || kbY) ? 1 : 0;
    out.leftShoulder = (n0.leftShoulder || this.hwFrame.leftShoulder || this.virtualFrame.leftShoulder || kbLb) ? 1 : 0;
    out.rightShoulder = (n0.rightShoulder || this.hwFrame.rightShoulder || this.virtualFrame.rightShoulder || kbRb) ? 1 : 0;
    out.leftThumb = (n0.leftThumb || this.hwFrame.leftThumb || this.virtualFrame.leftThumb || kbL3) ? 1 : 0;
    out.rightThumb = (n0.rightThumb || this.hwFrame.rightThumb || this.virtualFrame.rightThumb || kbR3) ? 1 : 0;
    out.view = (n0.view || this.hwFrame.view || this.virtualFrame.view || kbView) ? 1 : 0;
    out.menu = (n0.menu || this.hwFrame.menu || this.virtualFrame.menu || kbMenu) ? 1 : 0;
    out.nexus = (n0.nexus || this.hwFrame.nexus || this.virtualFrame.nexus || kbNexus) ? 1 : 0;
    out.dpadUp = (n0.dpadUp || this.hwFrame.dpadUp || this.virtualFrame.dpadUp || kbUp) ? 1 : 0;
    out.dpadDown = (n0.dpadDown || this.hwFrame.dpadDown || this.virtualFrame.dpadDown || kbDown) ? 1 : 0;
    out.dpadLeft = (n0.dpadLeft || this.hwFrame.dpadLeft || this.virtualFrame.dpadLeft || kbLeft) ? 1 : 0;
    out.dpadRight = (n0.dpadRight || this.hwFrame.dpadRight || this.virtualFrame.dpadRight || kbRight) ? 1 : 0;

    out.leftThumbX = this.applyDeadzone(this.pickStrongest4(n0.leftThumbX, this.hwFrame.leftThumbX, this.virtualFrame.leftThumbX, kbLx));
    out.leftThumbY = this.applyDeadzone(this.pickStrongest4(n0.leftThumbY, this.hwFrame.leftThumbY, this.virtualFrame.leftThumbY, kbLy));
    out.rightThumbX = this.applyDeadzone(this.pickStrongest4(n0.rightThumbX, this.hwFrame.rightThumbX, this.virtualFrame.rightThumbX, this.mouseVelX));
    out.rightThumbY = this.applyDeadzone(this.pickStrongest4(n0.rightThumbY, this.hwFrame.rightThumbY, this.virtualFrame.rightThumbY, this.mouseVelY));
    out.leftTrigger = Math.max(n0.leftTrigger, this.hwFrame.leftTrigger, this.virtualFrame.leftTrigger, kbLt);
    out.rightTrigger = Math.max(n0.rightTrigger, this.hwFrame.rightTrigger, this.virtualFrame.rightTrigger, kbRt);

    if (!force && this.hasSentSlotFrame[0] && this.framesEqual(out, this.lastSentSlotFrames[0])) {
      return;
    }
    this.lastSentSlotFrames[0] = out;
    this.hasSentSlotFrame[0] = true;

    try {
      xboxpadNative.sendInputFrame(out);
    } catch (_) {
      // Ignore if stream stopped
    }
  }

  private pumpSecondarySlot(slot: number, force: boolean): void {
    if (!this.active || slot < 1 || slot > 3) {
      return;
    }
    const raw = this.nativeSlotFrames[slot];
    const swap = this.settings.swapNintendoButtons;
    const out = createEmptyInputFrame(slot);
    out.a = swap ? raw.b : raw.a;
    out.b = swap ? raw.a : raw.b;
    out.x = swap ? raw.y : raw.x;
    out.y = swap ? raw.x : raw.y;
    out.leftShoulder = raw.leftShoulder;
    out.rightShoulder = raw.rightShoulder;
    out.leftThumb = raw.leftThumb;
    out.rightThumb = raw.rightThumb;
    out.view = raw.view;
    out.menu = raw.menu;
    out.nexus = raw.nexus;
    out.dpadUp = raw.dpadUp;
    out.dpadDown = raw.dpadDown;
    out.dpadLeft = raw.dpadLeft;
    out.dpadRight = raw.dpadRight;
    out.leftThumbX = this.applyDeadzone(raw.leftThumbX);
    out.leftThumbY = this.applyDeadzone(raw.leftThumbY);
    out.rightThumbX = this.applyDeadzone(raw.rightThumbX);
    out.rightThumbY = this.applyDeadzone(raw.rightThumbY);
    out.leftTrigger = this.clampTrigger(raw.leftTrigger);
    out.rightTrigger = this.clampTrigger(raw.rightTrigger);

    if (!force && this.hasSentSlotFrame[slot] && this.framesEqual(out, this.lastSentSlotFrames[slot])) {
      return;
    }
    this.lastSentSlotFrames[slot] = out;
    this.hasSentSlotFrame[slot] = true;

    try {
      xboxpadNative.sendInputFrame(out);
    } catch (_) {
      // Ignore if stream stopped
    }
  }

  private framesEqual(a: NativeInputFrame, b: NativeInputFrame): boolean {
    return a.gamepadIndex === b.gamepadIndex &&
      a.nexus === b.nexus &&
      a.menu === b.menu &&
      a.view === b.view &&
      a.a === b.a &&
      a.b === b.b &&
      a.x === b.x &&
      a.y === b.y &&
      a.dpadUp === b.dpadUp &&
      a.dpadDown === b.dpadDown &&
      a.dpadLeft === b.dpadLeft &&
      a.dpadRight === b.dpadRight &&
      a.leftShoulder === b.leftShoulder &&
      a.rightShoulder === b.rightShoulder &&
      a.leftThumb === b.leftThumb &&
      a.rightThumb === b.rightThumb &&
      Math.abs(a.leftThumbX - b.leftThumbX) < 0.002 &&
      Math.abs(a.leftThumbY - b.leftThumbY) < 0.002 &&
      Math.abs(a.rightThumbX - b.rightThumbX) < 0.002 &&
      Math.abs(a.rightThumbY - b.rightThumbY) < 0.002 &&
      Math.abs(a.leftTrigger - b.leftTrigger) < 0.002 &&
      Math.abs(a.rightTrigger - b.rightTrigger) < 0.002;
  }

  private clampAxis(v: number): number {
    if (v > 1.0) {
      return 1.0;
    }
    if (v < -1.0) {
      return -1.0;
    }
    return v;
  }

  private clampTrigger(v: number): number {
    if (v < 0.0) {
      return 0.0;
    }
    if (v > 1.0) {
      return 1.0;
    }
    return v;
  }

  private applyDeadzone(v: number): number {
    const dz = this.settings.stickDeadzone;
    if (Math.abs(v) < dz) {
      return 0;
    }
    return this.clampAxis(v);
  }

  private pickStrongest4(a: number, b: number, c: number, d: number): number {
    let best = a;
    if (Math.abs(b) > Math.abs(best)) {
      best = b;
    }
    if (Math.abs(c) > Math.abs(best)) {
      best = c;
    }
    if (Math.abs(d) > Math.abs(best)) {
      best = d;
    }
    return best;
  }

  private ohosKeyToWindowsVk(code: number): number {
    // Letters A-Z: OHOS KeyCode 2017..2042 -> Windows VK 0x41..0x5A
    if (code >= KeyCode.KEYCODE_A && code <= KeyCode.KEYCODE_Z) {
      return 0x41 + (code - KeyCode.KEYCODE_A);
    }
    // Digits 0-9: OHOS KeyCode 2000..2009 -> Windows VK 0x30..0x39
    if (code >= KeyCode.KEYCODE_0 && code <= KeyCode.KEYCODE_9) {
      return 0x30 + (code - KeyCode.KEYCODE_0);
    }
    if (code === KeyCode.KEYCODE_SPACE) {
      return 0x20;
    }
    if (code === KeyCode.KEYCODE_ENTER) {
      return 0x0D;
    }
    if (code === KeyCode.KEYCODE_TAB) {
      return 0x09;
    }
    if (code === KeyCode.KEYCODE_DEL) {
      return 0x08;
    }
    if (code === KeyCode.KEYCODE_SHIFT_LEFT || code === KeyCode.KEYCODE_SHIFT_RIGHT) {
      return 0x10;
    }
    if (code === KeyCode.KEYCODE_CTRL_LEFT || code === KeyCode.KEYCODE_CTRL_RIGHT) {
      return 0x11;
    }
    if (code === KeyCode.KEYCODE_ALT_LEFT || code === KeyCode.KEYCODE_ALT_RIGHT) {
      return 0x12;
    }
    if (code === KeyCode.KEYCODE_DPAD_UP) {
      return 0x26;
    }
    if (code === KeyCode.KEYCODE_DPAD_DOWN) {
      return 0x28;
    }
    if (code === KeyCode.KEYCODE_DPAD_LEFT) {
      return 0x25;
    }
    if (code === KeyCode.KEYCODE_DPAD_RIGHT) {
      return 0x27;
    }
    return 0;
  }
}
