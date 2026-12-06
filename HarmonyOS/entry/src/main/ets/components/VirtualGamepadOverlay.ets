import { XboxTheme } from '../common/Theme';
import { InputController } from '../services/InputController';
import { AppStore } from '../store/AppStore';

/**
 * Multi-touch on-screen Xbox virtual controller for HarmonyOS Phone & Tablet.
 */
@Component
export struct VirtualGamepadOverlay {
  @Prop opacityValue: number = 0.72;
  inputController: InputController | null = null;

  @State leftKnobX: number = 0;
  @State leftKnobY: number = 0;
  @State rightKnobX: number = 0;
  @State rightKnobY: number = 0;
  @State pressedMap: Record<string, boolean> = {};

  private readonly stickSize: number = 116;
  private readonly stickMaxRadius: number = 42;
  private leftStickTouchId: number = -1;
  private rightStickTouchId: number = -1;
  private pressStartedMs: Map<string, number> = new Map<string, number>();
  private releaseTimers: Map<string, number> = new Map<string, number>();

  private getController(): InputController {
    return this.inputController ?? AppStore.getInstance().inputController;
  }

  private isPressed(key: string): boolean {
    return this.pressedMap[key] === true;
  }

  private updatePressedUi(key: string, pressed: boolean): void {
    const next: Record<string, boolean> = {};
    const keys = Object.keys(this.pressedMap);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      if (this.pressedMap[k] && k !== key) {
        next[k] = true;
      }
    }
    if (pressed) {
      next[key] = true;
    }
    this.pressedMap = next;
  }

  private sendBtn(key: string, pressed: boolean): void {
    const existingTimer = this.releaseTimers.get(key);
    if (existingTimer !== undefined) {
      clearTimeout(existingTimer);
      this.releaseTimers.delete(key);
    }

    if (pressed) {
      this.pressStartedMs.set(key, Date.now());
      this.updatePressedUi(key, true);
      this.getController().setVirtualButton(key, true);
      return;
    }

    // Minimum 65ms button latch for quick taps (matches iOS HoldControlSurface so Xbox always registers)
    const started = this.pressStartedMs.get(key) ?? 0;
    const elapsed = Date.now() - started;
    if (elapsed < 65) {
      const waitMs = 65 - elapsed;
      const tid = setTimeout(() => {
        this.releaseTimers.delete(key);
        this.updatePressedUi(key, false);
        this.getController().setVirtualButton(key, false);
      }, waitMs);
      this.releaseTimers.set(key, tid);
    } else {
      this.updatePressedUi(key, false);
      this.getController().setVirtualButton(key, false);
    }
  }

  private findTouchForStick(isLeft: boolean, event: TouchEvent): TouchObject | null {
    const trackedId = isLeft ? this.leftStickTouchId : this.rightStickTouchId;
    const changed = event.changedTouches;
    if (changed && changed.length > 0) {
      if (trackedId >= 0) {
        for (let i = 0; i < changed.length; i++) {
          if (changed[i].id === trackedId) {
            return changed[i];
          }
        }
      }
      if (event.type === TouchType.Down) {
        return changed[0];
      }
    }
    const touches = event.touches;
    if (touches && touches.length > 0) {
      if (trackedId >= 0) {
        for (let i = 0; i < touches.length; i++) {
          if (touches[i].id === trackedId) {
            return touches[i];
          }
        }
      }
      return touches[0];
    }
    return null;
  }

  private handleStickTouch(isLeft: boolean, event: TouchEvent): void {
    event.stopPropagation();
    const t = this.findTouchForStick(isLeft, event);
    if (!t) {
      return;
    }
    if (t.type === TouchType.Down) {
      if (isLeft) {
        this.leftStickTouchId = t.id;
      } else {
        this.rightStickTouchId = t.id;
      }
    }
    if (t.type === TouchType.Up || t.type === TouchType.Cancel ||
      event.type === TouchType.Up || event.type === TouchType.Cancel) {
      if (isLeft) {
        this.leftStickTouchId = -1;
        this.leftKnobX = 0;
        this.leftKnobY = 0;
        this.getController().setVirtualLeftStick(0, 0);
      } else {
        this.rightStickTouchId = -1;
        this.rightKnobX = 0;
        this.rightKnobY = 0;
        this.getController().setVirtualRightStick(0, 0);
      }
      return;
    }

    const center = this.stickSize / 2;
    let dx = t.x - center;
    let dy = t.y - center;
    const dist = Math.sqrt(dx * dx + dy * dy);
    if (dist > this.stickMaxRadius && dist > 0) {
      const scale = this.stickMaxRadius / dist;
      dx *= scale;
      dy *= scale;
    }
    const normX = dx / this.stickMaxRadius;
    const normY = dy / this.stickMaxRadius;

    if (isLeft) {
      this.leftKnobX = dx;
      this.leftKnobY = dy;
      this.getController().setVirtualLeftStick(normX, normY);
    } else {
      this.rightKnobX = dx;
      this.rightKnobY = dy;
      this.getController().setVirtualRightStick(normX, normY);
    }
  }

  @Builder
  RoundButton(label: string, keyName: string, size: number, accentColor: string) {
    Column() {
      Text(label)
        .fontSize(size >= 44 ? 15 : 12)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
    }
    .width(size)
    .height(size)
    .borderRadius(size / 2)
    .backgroundColor(this.isPressed(keyName) ? '#CC1FD670' : '#7A0E1217')
    .border({ width: this.isPressed(keyName) ? 2 : 1.5, color: this.isPressed(keyName) ? '#FFFFFF' : accentColor })
    .scale({ x: this.isPressed(keyName) ? 0.92 : 1.0, y: this.isPressed(keyName) ? 0.92 : 1.0 })
    .justifyContent(FlexAlign.Center)
    .hitTestBehavior(HitTestMode.Block)
    .onTouch((event: TouchEvent) => {
      event.stopPropagation();
      if (event.type === TouchType.Down) {
        this.sendBtn(keyName, true);
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.sendBtn(keyName, false);
      }
    })
  }

  @Builder
  DpadArrowButton(rotateAngle: number, keyName: string, size: number) {
    Column() {
      Polygon({ width: 12, height: 10 })
        .points([[6, 0.5], [11.5, 9.5], [0.5, 9.5]])
        .fill('#FFFFFF')
        .antiAlias(true)
        .rotate({ angle: rotateAngle })
    }
    .width(size)
    .height(size)
    .borderRadius(size / 2)
    .backgroundColor(this.isPressed(keyName) ? '#CC1FD670' : '#7A0E1217')
    .border({ width: this.isPressed(keyName) ? 2 : 1.5, color: this.isPressed(keyName) ? '#FFFFFF' : '#88FFFFFF' })
    .scale({ x: this.isPressed(keyName) ? 0.92 : 1.0, y: this.isPressed(keyName) ? 0.92 : 1.0 })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .hitTestBehavior(HitTestMode.Block)
    .onTouch((event: TouchEvent) => {
      event.stopPropagation();
      if (event.type === TouchType.Down) {
        this.sendBtn(keyName, true);
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.sendBtn(keyName, false);
      }
    })
  }

  @Builder
  PillButton(label: string, keyName: string, w: number, h: number) {
    Column() {
      Text(label)
        .fontSize(12)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
    }
    .width(w)
    .height(h)
    .borderRadius(12)
    .backgroundColor(this.isPressed(keyName) ? '#CC1FD670' : '#7A0E1217')
    .border({ width: this.isPressed(keyName) ? 1.8 : 1.2, color: this.isPressed(keyName) ? '#FFFFFF' : '#66FFFFFF' })
    .scale({ x: this.isPressed(keyName) ? 0.94 : 1.0, y: this.isPressed(keyName) ? 0.94 : 1.0 })
    .justifyContent(FlexAlign.Center)
    .hitTestBehavior(HitTestMode.Block)
    .onTouch((event: TouchEvent) => {
      event.stopPropagation();
      if (event.type === TouchType.Down) {
        this.sendBtn(keyName, true);
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.sendBtn(keyName, false);
      }
    })
  }

  @Builder
  AnalogStick(isLeft: boolean, label: string) {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width(this.stickSize)
        .height(this.stickSize)
        .borderRadius(this.stickSize / 2)
        .backgroundColor('#4A0E1217')
        .border({ width: 1.5, color: '#59FFFFFF' })

      Column() {
        Text(label)
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
      }
      .width(46)
      .height(46)
      .borderRadius(23)
      .backgroundColor('#B31FD670')
      .border({ width: 1.5, color: '#FFFFFFFF' })
      .justifyContent(FlexAlign.Center)
      .translate({
        x: isLeft ? this.leftKnobX : this.rightKnobX,
        y: isLeft ? this.leftKnobY : this.rightKnobY
      })
    }
    .width(this.stickSize)
    .height(this.stickSize)
    .hitTestBehavior(HitTestMode.Block)
    .onTouch((event: TouchEvent) => {
      this.handleStickTouch(isLeft, event);
    })
  }

  build() {
    Column() {
      // Top Shoulder & System Buttons Row
      Row() {
        Row({ space: 10 }) {
          this.PillButton('LT', 'lt', 54, 34)
          this.PillButton('LB', 'lb', 54, 34)
        }

        Row({ space: 10 }) {
          this.PillButton('View', 'view', 48, 30)
          this.RoundButton('X', 'nexus', 36, XboxTheme.EMERALD)
          this.PillButton('Menu', 'menu', 48, 30)
        }

        Row({ space: 10 }) {
          this.PillButton('RB', 'rb', 54, 34)
          this.PillButton('RT', 'rt', 54, 34)
        }
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)
      .padding({ left: 20, right: 20, top: 48 })
      .hitTestBehavior(HitTestMode.None)

      Blank()

      // Bottom Sticks + D-Pad + ABXY Cluster
      Row() {
        // Left Side: Left Stick + L3 + D-Pad
        Row({ space: 16 }) {
          Column({ space: 6 }) {
            this.AnalogStick(true, 'L')
            this.PillButton('L3', 'l3', 44, 24)
          }
          .alignItems(HorizontalAlign.Center)
          .hitTestBehavior(HitTestMode.None)

          // Compact D-Pad (unified pure vector triangles across all 4 directions, immune to emoji fallback)
          Column({ space: 4 }) {
            this.DpadArrowButton(0, 'up', 38)
            Row({ space: 28 }) {
              this.DpadArrowButton(270, 'left', 38)
              this.DpadArrowButton(90, 'right', 38)
            }
            .hitTestBehavior(HitTestMode.None)
            this.DpadArrowButton(180, 'down', 38)
          }
          .alignItems(HorizontalAlign.Center)
          .hitTestBehavior(HitTestMode.None)
        }
        .alignItems(VerticalAlign.Bottom)
        .hitTestBehavior(HitTestMode.None)

        Blank()

        // Right Side: Right Stick + R3 + ABXY
        Row({ space: 16 }) {
          Column({ space: 6 }) {
            this.AnalogStick(false, 'R')
            this.PillButton('R3', 'r3', 44, 24)
          }
          .alignItems(HorizontalAlign.Center)
          .hitTestBehavior(HitTestMode.None)

          // Xbox Colored ABXY Diamond
          Column({ space: 4 }) {
            this.RoundButton('Y', 'y', 44, '#F5C430')
            Row({ space: 36 }) {
              this.RoundButton('X', 'x', 44, '#3898FF')
              this.RoundButton('B', 'b', 44, '#F04D52')
            }
            .hitTestBehavior(HitTestMode.None)
            this.RoundButton('A', 'a', 44, '#1FD670')
          }
          .alignItems(HorizontalAlign.Center)
          .hitTestBehavior(HitTestMode.None)
        }
        .alignItems(VerticalAlign.Bottom)
        .hitTestBehavior(HitTestMode.None)
      }
      .width('100%')
      .padding({ left: 20, right: 20, bottom: 22 })
      .hitTestBehavior(HitTestMode.None)
    }
    .width('100%')
    .height('100%')
    .opacity(this.opacityValue)
    .hitTestBehavior(HitTestMode.None)
  }
}
