package site.lynkco.xboxpad.z10.input

import android.content.Context
import android.hardware.input.InputManager
import android.os.Build
import android.os.CombinedVibration
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.util.Log
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import site.lynkco.xboxpad.z10.model.AppSettings
import site.lynkco.xboxpad.z10.model.ConnectedGamepadInfo
import site.lynkco.xboxpad.z10.model.GamepadInputState
import site.lynkco.xboxpad.z10.nativebridge.XboxPadNative
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

class GamepadController(context: Context) {
    private val inputManager = context.applicationContext.getSystemService(Context.INPUT_SERVICE) as InputManager
    private val mainHandler = Handler(Looper.getMainLooper())

    private var settings: AppSettings = AppSettings()
    private var streamingActive: Boolean = false
    private var inputBlockedByGuard: Boolean = false

    private val slotDeviceIds = IntArray(4) { -1 }
    private val slotRawStates = Array(4) { GamepadInputState(gamepadIndex = it) }
    private val lastSentStates = Array<GamepadInputState?>(4) { null }
    private val slotNotifiedExtra = BooleanArray(4) { false }

    private var virtualState = GamepadInputState(gamepadIndex = 0)
    private var dpadKeyMask = IntArray(4)
    private var dpadHatMask = IntArray(4)
    private var hasAnalogLt = BooleanArray(4)
    private var hasAnalogRt = BooleanArray(4)

    var onDevicesChanged: ((List<ConnectedGamepadInfo>) -> Unit)? = null
    var onDiagnosticsStateChanged: ((GamepadInputState) -> Unit)? = null
    var onRawKeyEvent: ((RawKeyEventInfo) -> Unit)? = null

    private val deviceListener = object : InputManager.InputDeviceListener {
        override fun onInputDeviceAdded(deviceId: Int) = refreshDevices()
        override fun onInputDeviceRemoved(deviceId: Int) = refreshDevices()
        override fun onInputDeviceChanged(deviceId: Int) = refreshDevices()
    }

    private var registered = false

    fun register() {
        if (!registered) {
            registered = true
            inputManager.registerInputDeviceListener(deviceListener, mainHandler)
            refreshDevices()
        }
    }

    fun unregister() {
        if (registered) {
            registered = false
            inputManager.unregisterInputDeviceListener(deviceListener)
        }
    }

    fun updateSettings(newSettings: AppSettings) {
        settings = newSettings
    }

    fun setGuardBlocked(blocked: Boolean) {
        if (inputBlockedByGuard == blocked) return
        inputBlockedByGuard = blocked
        if (blocked && streamingActive) {
            for (slot in 0 until 4) {
                val neutral = GamepadInputState(gamepadIndex = slot)
                lastSentStates[slot] = neutral
                XboxPadNative.sendInput(neutral)
            }
        }
    }

    fun startStreaming() {
        streamingActive = true
        virtualState = GamepadInputState(gamepadIndex = 0)
        for (i in 0 until 4) {
            lastSentStates[i] = null
            slotNotifiedExtra[i] = false
        }
        mainHandler.postDelayed({
            if (streamingActive) {
                syncSecondarySlots()
            }
        }, 900L)
    }

    fun stopStreaming() {
        streamingActive = false
        virtualState = GamepadInputState(gamepadIndex = 0)
        for (i in 0 until 4) {
            lastSentStates[i] = null
            slotNotifiedExtra[i] = false
        }
    }

    fun listInputDevices(): List<ConnectedGamepadInfo> {
        val ids = inputManager.inputDeviceIds
        val devices = mutableListOf<ConnectedGamepadInfo>()
        var nextSlot = 0
        val newSlots = IntArray(4) { -1 }

        for (id in ids) {
            val dev = inputManager.getInputDevice(id) ?: continue
            val isGp = isGamepadDevice(dev)
            val assignedSlot = if (isGp && nextSlot < 4) {
                newSlots[nextSlot] = id
                nextSlot++
            } else {
                -1
            }
            devices.add(inspectDevice(dev, assignedSlot, isGp))
        }

        for (i in 0 until 4) {
            slotDeviceIds[i] = newSlots[i]
        }
        if (streamingActive) {
            syncSecondarySlots()
        }
        return devices.sortedWith(compareByDescending<ConnectedGamepadInfo> { it.isGamepad }.thenBy { it.deviceId })
    }

    fun refreshDevices() {
        val list = listInputDevices()
        onDevicesChanged?.invoke(list)
    }

    private fun syncSecondarySlots() {
        for (slot in 1 until 4) {
            val connected = slotDeviceIds[slot] != -1
            if (connected != slotNotifiedExtra[slot]) {
                slotNotifiedExtra[slot] = connected
                XboxPadNative.setGamepadConnected(slot, connected)
            }
        }
    }

    fun getCurrentState(slot: Int = 0): GamepadInputState {
        val idx = slot.coerceIn(0, 3)
        return buildOutgoingState(idx)
    }

    fun setVirtualButton(button: String, pressed: Boolean) {
        if (inputBlockedByGuard) return
        virtualState = when (button) {
            "a" -> virtualState.copy(a = pressed)
            "b" -> virtualState.copy(b = pressed)
            "x" -> virtualState.copy(x = pressed)
            "y" -> virtualState.copy(y = pressed)
            "lb" -> virtualState.copy(leftShoulder = pressed)
            "rb" -> virtualState.copy(rightShoulder = pressed)
            "lt" -> virtualState.copy(leftTrigger = if (pressed) 1f else 0f)
            "rt" -> virtualState.copy(rightTrigger = if (pressed) 1f else 0f)
            "l3" -> virtualState.copy(leftThumb = pressed)
            "r3" -> virtualState.copy(rightThumb = pressed)
            "up" -> virtualState.copy(dpadUp = pressed)
            "down" -> virtualState.copy(dpadDown = pressed)
            "left" -> virtualState.copy(dpadLeft = pressed)
            "right" -> virtualState.copy(dpadRight = pressed)
            "view" -> virtualState.copy(view = pressed)
            "menu" -> virtualState.copy(menu = pressed)
            "nexus" -> virtualState.copy(nexus = pressed)
            else -> virtualState
        }
        flushSlot(0, force = true)
    }

    fun setVirtualLeftStick(x: Float, y: Float) {
        if (inputBlockedByGuard) return
        virtualState = virtualState.copy(
            leftThumbX = x.coerceIn(-1f, 1f),
            leftThumbY = y.coerceIn(-1f, 1f)
        )
        flushSlot(0, force = false)
    }

    fun setVirtualRightStick(x: Float, y: Float) {
        if (inputBlockedByGuard) return
        virtualState = virtualState.copy(
            rightThumbX = x.coerceIn(-1f, 1f),
            rightThumbY = y.coerceIn(-1f, 1f)
        )
        flushSlot(0, force = false)
    }

    fun pulseNexusButton() {
        if (inputBlockedByGuard) return
        virtualState = virtualState.copy(nexus = true)
        flushSlot(0, force = true)
        mainHandler.postDelayed({
            virtualState = virtualState.copy(nexus = false)
            flushSlot(0, force = true)
        }, 160L)
    }

    fun handleKeyEvent(event: KeyEvent, diagnosticsMode: Boolean): Boolean {
        if (inputBlockedByGuard) {
            return streamingActive
        }
        if (!diagnosticsMode && !streamingActive) {
            return false
        }
        val dev = event.device
        val fromGamepad = dev != null && isGamepadDevice(dev)
        val keyCode = event.keyCode
        val scanCode = event.scanCode
        val mapped = resolveMappedButton(keyCode, scanCode, fromGamepad)

        if (diagnosticsMode &&
            event.repeatCount == 0 &&
            (event.action == KeyEvent.ACTION_DOWN || event.action == KeyEvent.ACTION_UP)
        ) {
            val devName = dev?.name ?: "Unknown#${event.deviceId}"
            val vidPid = if (dev != null) {
                String.format("%04X:%04X", dev.vendorId and 0xFFFF, dev.productId and 0xFFFF)
            } else {
                "0000:0000"
            }
            val actionLabel = if (event.action == KeyEvent.ACTION_DOWN) "DOWN" else "UP"
            val mappedLabel = mapped?.displayName ?: "未映射"
            onRawKeyEvent?.invoke(
                RawKeyEventInfo(
                    keyCode = keyCode,
                    keyCodeName = KeyEvent.keyCodeToString(keyCode),
                    scanCode = scanCode,
                    actionLabel = actionLabel,
                    deviceName = devName,
                    vidPid = vidPid,
                    mappedLabel = mappedLabel
                )
            )
        }

        if (mapped == null) {
            return false
        }
        if (event.repeatCount > 0) {
            return true
        }
        val pressed = event.action == KeyEvent.ACTION_DOWN
        val slot = resolveSlotForDevice(event.deviceId)
        val cur = slotRawStates[slot]

        val updated = when (mapped) {
            MappedGamepadButton.A -> cur.copy(a = pressed)
            MappedGamepadButton.B -> cur.copy(b = pressed)
            MappedGamepadButton.X -> cur.copy(x = pressed)
            MappedGamepadButton.Y -> cur.copy(y = pressed)
            MappedGamepadButton.LB -> cur.copy(leftShoulder = pressed)
            MappedGamepadButton.RB -> cur.copy(rightShoulder = pressed)
            MappedGamepadButton.LT -> if (!hasAnalogLt[slot]) cur.copy(leftTrigger = if (pressed) 1f else 0f) else cur
            MappedGamepadButton.RT -> if (!hasAnalogRt[slot]) cur.copy(rightTrigger = if (pressed) 1f else 0f) else cur
            MappedGamepadButton.L3 -> cur.copy(leftThumb = pressed)
            MappedGamepadButton.R3 -> cur.copy(rightThumb = pressed)
            MappedGamepadButton.VIEW -> cur.copy(view = pressed)
            MappedGamepadButton.MENU -> cur.copy(menu = pressed)
            MappedGamepadButton.NEXUS -> cur.copy(nexus = pressed)
            MappedGamepadButton.DPAD_UP -> {
                updateDpadBit(dpadKeyMask, slot, 1, pressed)
                applyMergedDpad(cur, slot)
            }
            MappedGamepadButton.DPAD_DOWN -> {
                updateDpadBit(dpadKeyMask, slot, 2, pressed)
                applyMergedDpad(cur, slot)
            }
            MappedGamepadButton.DPAD_LEFT -> {
                updateDpadBit(dpadKeyMask, slot, 4, pressed)
                applyMergedDpad(cur, slot)
            }
            MappedGamepadButton.DPAD_RIGHT -> {
                updateDpadBit(dpadKeyMask, slot, 8, pressed)
                applyMergedDpad(cur, slot)
            }
        }
        slotRawStates[slot] = updated
        flushSlot(slot, force = true)
        return true
    }

    fun handleGenericMotionEvent(event: MotionEvent, diagnosticsMode: Boolean): Boolean {
        if (inputBlockedByGuard) {
            return streamingActive
        }
        if (!diagnosticsMode && !streamingActive) {
            return false
        }
        val isJoystick = (event.source and InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK ||
            (event.source and InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD
        if (!isJoystick || event.action != MotionEvent.ACTION_MOVE) {
            return false
        }
        val slot = resolveSlotForDevice(event.deviceId)
        val dev = event.device

        val lx = centeredAxis(event, dev, MotionEvent.AXIS_X)
        val ly = centeredAxis(event, dev, MotionEvent.AXIS_Y)

        val rxRaw = if (hasAxis(dev, MotionEvent.AXIS_Z)) {
            centeredAxis(event, dev, MotionEvent.AXIS_Z)
        } else {
            centeredAxis(event, dev, MotionEvent.AXIS_RX)
        }
        val ryRaw = if (hasAxis(dev, MotionEvent.AXIS_RZ)) {
            centeredAxis(event, dev, MotionEvent.AXIS_RZ)
        } else {
            centeredAxis(event, dev, MotionEvent.AXIS_RY)
        }

        val ltAxis = max(
            event.getAxisValue(MotionEvent.AXIS_LTRIGGER),
            event.getAxisValue(MotionEvent.AXIS_BRAKE)
        ).coerceIn(0f, 1f)
        val rtAxis = max(
            event.getAxisValue(MotionEvent.AXIS_RTRIGGER),
            event.getAxisValue(MotionEvent.AXIS_GAS)
        ).coerceIn(0f, 1f)

        if (ltAxis > 0.02f || hasAxis(dev, MotionEvent.AXIS_LTRIGGER) || hasAxis(dev, MotionEvent.AXIS_BRAKE)) {
            hasAnalogLt[slot] = true
        }
        if (rtAxis > 0.02f || hasAxis(dev, MotionEvent.AXIS_RTRIGGER) || hasAxis(dev, MotionEvent.AXIS_GAS)) {
            hasAnalogRt[slot] = true
        }

        val hatX = event.getAxisValue(MotionEvent.AXIS_HAT_X)
        val hatY = event.getAxisValue(MotionEvent.AXIS_HAT_Y)
        updateDpadBit(dpadHatMask, slot, 4, hatX < -0.5f)
        updateDpadBit(dpadHatMask, slot, 8, hatX > 0.5f)
        updateDpadBit(dpadHatMask, slot, 1, hatY < -0.5f)
        updateDpadBit(dpadHatMask, slot, 2, hatY > 0.5f)

        val cur = slotRawStates[slot].copy(
            leftThumbX = lx,
            leftThumbY = ly,
            rightThumbX = rxRaw,
            rightThumbY = ryRaw,
            leftTrigger = if (hasAnalogLt[slot]) ltAxis else slotRawStates[slot].leftTrigger,
            rightTrigger = if (hasAnalogRt[slot]) rtAxis else slotRawStates[slot].rightTrigger
        )
        slotRawStates[slot] = applyMergedDpad(cur, slot)
        flushSlot(slot, force = false)
        return true
    }

    fun handleRumble(
        gamepadIndex: Int,
        durationMs: Int,
        strongMagnitude: Float,
        weakMagnitude: Float,
        leftTrigger: Float,
        rightTrigger: Float
    ) {
        if (!settings.hapticsEnabled || inputBlockedByGuard) return
        val slot = gamepadIndex.coerceIn(0, 3)
        val devId = slotDeviceIds[slot].takeIf { it != -1 }
            ?: slotDeviceIds.firstOrNull { it != -1 }
            ?: return
        val strong = max(strongMagnitude, leftTrigger).coerceIn(0f, 1f)
        val weak = max(weakMagnitude, rightTrigger).coerceIn(0f, 1f)
        triggerDeviceRumble(devId, strong, weak, durationMs.coerceIn(25, 400))
    }

    fun testRumble(deviceId: Int, strong: Float, weak: Float, durationMs: Int = 260): Boolean {
        val targetId = if (deviceId >= 0) deviceId else slotDeviceIds.firstOrNull { it != -1 } ?: -1
        if (targetId < 0) return false
        return triggerDeviceRumble(targetId, strong.coerceIn(0f, 1f), weak.coerceIn(0f, 1f), durationMs)
    }

    private fun triggerDeviceRumble(deviceId: Int, strong: Float, weak: Float, durationMs: Int): Boolean {
        val dev = inputManager.getInputDevice(deviceId) ?: return false
        val peak = max(strong, weak)
        if (peak < 0.04f) return false
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = dev.vibratorManager
                val ids = vm.vibratorIds
                if (ids.isEmpty()) return false
                if (ids.size >= 2) {
                    val leftAmp = (strong * 255f).roundToInt().coerceIn(0, 255)
                    val rightAmp = (weak * 255f).roundToInt().coerceIn(0, 255)
                    val builder = CombinedVibration.startParallel()
                    if (leftAmp > 0) {
                        builder.addVibrator(ids[0], VibrationEffect.createOneShot(durationMs.toLong(), leftAmp))
                    }
                    if (rightAmp > 0) {
                        builder.addVibrator(ids[1], VibrationEffect.createOneShot(durationMs.toLong(), rightAmp))
                    }
                    if (leftAmp > 0 || rightAmp > 0) {
                        vm.vibrate(builder.combine())
                    }
                } else {
                    val amp = (peak * 255f).roundToInt().coerceIn(1, 255)
                    vm.vibrate(CombinedVibration.createParallel(VibrationEffect.createOneShot(durationMs.toLong(), amp)))
                }
                true
            } else {
                @Suppress("DEPRECATION")
                val vib = dev.vibrator
                if (!vib.hasVibrator()) return false
                val amp = (peak * 255f).roundToInt().coerceIn(1, 255)
                vib.vibrate(VibrationEffect.createOneShot(durationMs.toLong(), amp))
                true
            }
        } catch (e: Exception) {
            Log.w(TAG, "Rumble failed on device $deviceId: ${e.message}")
            false
        }
    }

    private fun flushSlot(slot: Int, force: Boolean) {
        val outgoing = buildOutgoingState(slot)
        if (slot == 0) {
            onDiagnosticsStateChanged?.invoke(outgoing)
        }
        if (!streamingActive || inputBlockedByGuard) return
        val prev = lastSentStates[slot]
        if (!force && prev != null && framesNearlyEqual(prev, outgoing)) {
            return
        }
        lastSentStates[slot] = outgoing
        XboxPadNative.sendInput(outgoing)
    }

    private fun buildOutgoingState(slot: Int): GamepadInputState {
        val raw = slotRawStates[slot]
        val v = if (slot == 0) virtualState else GamepadInputState(gamepadIndex = slot)
        val merged = mergeRawAndVirtual(raw, v, settings.swapNintendoButtons, settings.comboNexusEnabled, settings.stickDeadzone)
        return merged.copy(gamepadIndex = slot)
    }

    private fun resolveSlotForDevice(deviceId: Int): Int {
        for (i in 0 until 4) {
            if (slotDeviceIds[i] == deviceId) return i
        }
        for (i in 0 until 4) {
            if (slotDeviceIds[i] == -1) {
                slotDeviceIds[i] = deviceId
                return i
            }
        }
        return 0
    }

    private fun updateDpadBit(masks: IntArray, slot: Int, bit: Int, set: Boolean) {
        masks[slot] = if (set) (masks[slot] or bit) else (masks[slot] and bit.inv())
    }

    private fun applyMergedDpad(state: GamepadInputState, slot: Int): GamepadInputState {
        val combined = dpadKeyMask[slot] or dpadHatMask[slot]
        return state.copy(
            dpadUp = (combined and 1) != 0,
            dpadDown = (combined and 2) != 0,
            dpadLeft = (combined and 4) != 0,
            dpadRight = (combined and 8) != 0
        )
    }

    private fun hasAxis(dev: InputDevice?, axis: Int): Boolean =
        dev?.getMotionRange(axis, InputDevice.SOURCE_JOYSTICK) != null ||
            dev?.getMotionRange(axis, InputDevice.SOURCE_GAMEPAD) != null

    private fun centeredAxis(event: MotionEvent, dev: InputDevice?, axis: Int): Float {
        val value = event.getAxisValue(axis)
        val range = dev?.getMotionRange(axis, event.source)
        return normalizeCenteredAxisValue(
            rawValue = value,
            vendorId = dev?.vendorId ?: 0,
            productId = dev?.productId ?: 0,
            axisFlat = range?.flat,
            userDeadzone = settings.stickDeadzone
        )
    }

    private fun inspectDevice(dev: InputDevice, slot: Int, isGp: Boolean): ConnectedGamepadInfo {
        val bus = inferBusType(dev)
        val axisNames = mutableListOf<String>()
        val axisChecks = listOf(
            MotionEvent.AXIS_X to "LX",
            MotionEvent.AXIS_Y to "LY",
            MotionEvent.AXIS_Z to "RX(Z)",
            MotionEvent.AXIS_RZ to "RY(RZ)",
            MotionEvent.AXIS_RX to "RX",
            MotionEvent.AXIS_RY to "RY",
            MotionEvent.AXIS_LTRIGGER to "LT",
            MotionEvent.AXIS_RTRIGGER to "RT",
            MotionEvent.AXIS_BRAKE to "BRAKE",
            MotionEvent.AXIS_GAS to "GAS",
            MotionEvent.AXIS_HAT_X to "HAT_X",
            MotionEvent.AXIS_HAT_Y to "HAT_Y"
        )
        for ((axis, label) in axisChecks) {
            if (dev.getMotionRange(axis) != null) {
                axisNames.add(label)
            }
        }

        val btnCodes = intArrayOf(
            KeyEvent.KEYCODE_BUTTON_A,
            KeyEvent.KEYCODE_BUTTON_B,
            KeyEvent.KEYCODE_BUTTON_X,
            KeyEvent.KEYCODE_BUTTON_Y,
            KeyEvent.KEYCODE_BUTTON_L1,
            KeyEvent.KEYCODE_BUTTON_R1,
            KeyEvent.KEYCODE_BUTTON_SELECT,
            KeyEvent.KEYCODE_BUTTON_START,
            KeyEvent.KEYCODE_BUTTON_MODE,
            KeyEvent.KEYCODE_BUTTON_THUMBL,
            KeyEvent.KEYCODE_BUTTON_THUMBR
        )
        val hasKeys = dev.hasKeys(*btnCodes)
        val supportedCount = hasKeys.count { it }
        val modeTag = if (hasKeys.getOrElse(8) { false }) "含西瓜键" else "支持组合西瓜键"
        val klNote = if (isXboxBleMissingKlDevice(dev.vendorId, dev.productId)) " · BLE 缺键补偿" else ""
        val btnSummary = if (isGp) "$supportedCount/${btnCodes.size} 键 ($modeTag$klNote)" else "非手柄外设"

        val vibCount = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            dev.vibratorManager.vibratorIds.size
        } else {
            @Suppress("DEPRECATION")
            if (dev.vibrator.hasVibrator()) 1 else 0
        }

        return ConnectedGamepadInfo(
            deviceId = dev.id,
            slotIndex = slot,
            name = dev.name ?: "InputDevice #${dev.id}",
            vendorId = dev.vendorId,
            productId = dev.productId,
            busType = bus,
            isGamepad = isGp,
            supportedAxes = axisNames,
            supportedButtonsSummary = btnSummary,
            hasVibrator = vibCount > 0,
            vibratorCount = vibCount
        )
    }

    private fun inferBusType(dev: InputDevice): String {
        val nameLower = (dev.name ?: "").lowercase()
        val descLower = (dev.descriptor ?: "").lowercase()
        return when {
            nameLower.contains("xkey") || nameLower.contains("uinput") || descLower.contains("uinput") ->
                "uinput / Xkey 透传"
            !dev.isExternal -> "车机内置"
            nameLower.contains("bluetooth") || nameLower.contains("wireless") || nameLower.contains("ble") ->
                "蓝牙 BT"
            dev.vendorId != 0 && dev.productId != 0 -> "USB / HID 外设"
            else -> "虚拟 / 透传总线"
        }
    }

    enum class MappedGamepadButton(val displayName: String) {
        A("A"),
        B("B"),
        X("X"),
        Y("Y"),
        LB("LB"),
        RB("RB"),
        LT("LT"),
        RT("RT"),
        L3("L3"),
        R3("R3"),
        VIEW("VIEW"),
        MENU("MENU"),
        NEXUS("XBOX 西瓜键"),
        DPAD_UP("DPAD ↑"),
        DPAD_DOWN("DPAD ↓"),
        DPAD_LEFT("DPAD ←"),
        DPAD_RIGHT("DPAD →")
    }

    data class RawKeyEventInfo(
        val keyCode: Int,
        val keyCodeName: String,
        val scanCode: Int,
        val actionLabel: String,
        val deviceName: String,
        val vidPid: String,
        val mappedLabel: String
    ) {
        fun formatLine(): String =
            "最近原始按键事件：keyCode=$keyCode($keyCodeName)  scanCode=$scanCode  [$actionLabel → $mappedLabel]  dev=$deviceName ($vidPid)"
    }

    companion object {
        private const val TAG = "GamepadCtrl"
        const val XBOX_VENDOR_ID = 0x045E
        val XBOX_BLE_MISSING_KL_PIDS: Set<Int> = setOf(0x0B13, 0x0B05, 0x0B22)
        const val XBOX_BLE_MIN_DEADZONE = 0.125f
        const val SMALL_FLAT_THRESHOLD = 0.08f
        const val SCAN_CODE_BACK = 158
        const val SCAN_CODE_HOMEPAGE = 172
        const val SCAN_CODE_BTN_SELECT = 314
        const val SCAN_CODE_BTN_MODE = 316

        fun isXboxBleMissingKlDevice(vendorId: Int, productId: Int): Boolean =
            vendorId == XBOX_VENDOR_ID && productId in XBOX_BLE_MISSING_KL_PIDS

        fun computeEffectiveAxisDeadzone(
            vendorId: Int,
            productId: Int,
            axisFlat: Float?,
            userDeadzone: Float
        ): Float {
            val needsFloor = isXboxBleMissingKlDevice(vendorId, productId) ||
                (axisFlat != null && axisFlat < SMALL_FLAT_THRESHOLD)
            val floor = if (needsFloor) XBOX_BLE_MIN_DEADZONE else 0f
            val reportedFlat = (axisFlat ?: 0f).coerceIn(0f, 0.25f)
            return maxOf(userDeadzone.coerceIn(0f, 0.25f), floor, reportedFlat)
        }

        fun normalizeCenteredAxisValue(
            rawValue: Float,
            vendorId: Int,
            productId: Int,
            axisFlat: Float?,
            userDeadzone: Float
        ): Float {
            val dz = computeEffectiveAxisDeadzone(vendorId, productId, axisFlat, userDeadzone)
            if (abs(rawValue) <= dz) return 0f
            return rawValue.coerceIn(-1f, 1f)
        }

        fun resolveMappedButton(
            keyCode: Int,
            scanCode: Int,
            fromGamepad: Boolean
        ): MappedGamepadButton? {
            if (fromGamepad) {
                if (keyCode == KeyEvent.KEYCODE_BACK ||
                    scanCode == SCAN_CODE_BACK ||
                    scanCode == SCAN_CODE_BTN_SELECT
                ) {
                    return MappedGamepadButton.VIEW
                }
                if (keyCode == KeyEvent.KEYCODE_BUTTON_MODE ||
                    scanCode == SCAN_CODE_HOMEPAGE ||
                    scanCode == SCAN_CODE_BTN_MODE
                ) {
                    return MappedGamepadButton.NEXUS
                }
            }
            return when (keyCode) {
                KeyEvent.KEYCODE_BUTTON_A -> MappedGamepadButton.A
                KeyEvent.KEYCODE_BUTTON_B -> MappedGamepadButton.B
                KeyEvent.KEYCODE_BUTTON_X -> MappedGamepadButton.X
                KeyEvent.KEYCODE_BUTTON_Y -> MappedGamepadButton.Y
                KeyEvent.KEYCODE_BUTTON_L1 -> MappedGamepadButton.LB
                KeyEvent.KEYCODE_BUTTON_R1 -> MappedGamepadButton.RB
                KeyEvent.KEYCODE_BUTTON_L2 -> MappedGamepadButton.LT
                KeyEvent.KEYCODE_BUTTON_R2 -> MappedGamepadButton.RT
                KeyEvent.KEYCODE_BUTTON_THUMBL -> MappedGamepadButton.L3
                KeyEvent.KEYCODE_BUTTON_THUMBR -> MappedGamepadButton.R3
                KeyEvent.KEYCODE_BUTTON_SELECT -> MappedGamepadButton.VIEW
                KeyEvent.KEYCODE_BUTTON_START -> MappedGamepadButton.MENU
                KeyEvent.KEYCODE_BUTTON_MODE -> MappedGamepadButton.NEXUS
                KeyEvent.KEYCODE_DPAD_UP -> if (fromGamepad) MappedGamepadButton.DPAD_UP else null
                KeyEvent.KEYCODE_DPAD_DOWN -> if (fromGamepad) MappedGamepadButton.DPAD_DOWN else null
                KeyEvent.KEYCODE_DPAD_LEFT -> if (fromGamepad) MappedGamepadButton.DPAD_LEFT else null
                KeyEvent.KEYCODE_DPAD_RIGHT -> if (fromGamepad) MappedGamepadButton.DPAD_RIGHT else null
                else -> null
            }
        }

        fun isGamepadDevice(dev: InputDevice): Boolean {
            if (dev.isVirtual) return false
            val sources = dev.sources
            return (sources and InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD ||
                (sources and InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK ||
                isXboxBleMissingKlDevice(dev.vendorId, dev.productId)
        }

        fun isDpadKey(keyCode: Int): Boolean =
            keyCode == KeyEvent.KEYCODE_DPAD_UP ||
                keyCode == KeyEvent.KEYCODE_DPAD_DOWN ||
                keyCode == KeyEvent.KEYCODE_DPAD_LEFT ||
                keyCode == KeyEvent.KEYCODE_DPAD_RIGHT

        fun mergeRawAndVirtual(
            raw: GamepadInputState,
            virtual: GamepadInputState,
            swapNintendo: Boolean,
            comboNexus: Boolean,
            deadzone: Float
        ): GamepadInputState {
            val mappedA = if (swapNintendo) raw.b else raw.a
            val mappedB = if (swapNintendo) raw.a else raw.b
            val mappedX = if (swapNintendo) raw.y else raw.x
            val mappedY = if (swapNintendo) raw.x else raw.y

            val comboTriggered = comboNexus && raw.view && raw.menu
            val finalView = if (comboTriggered) false else (raw.view || virtual.view)
            val finalMenu = if (comboTriggered) false else (raw.menu || virtual.menu)
            val finalNexus = raw.nexus || virtual.nexus || comboTriggered

            return GamepadInputState(
                gamepadIndex = raw.gamepadIndex,
                nexus = finalNexus,
                menu = finalMenu,
                view = finalView,
                a = mappedA || virtual.a,
                b = mappedB || virtual.b,
                x = mappedX || virtual.x,
                y = mappedY || virtual.y,
                dpadUp = raw.dpadUp || virtual.dpadUp,
                dpadDown = raw.dpadDown || virtual.dpadDown,
                dpadLeft = raw.dpadLeft || virtual.dpadLeft,
                dpadRight = raw.dpadRight || virtual.dpadRight,
                leftShoulder = raw.leftShoulder || virtual.leftShoulder,
                rightShoulder = raw.rightShoulder || virtual.rightShoulder,
                leftThumb = raw.leftThumb || virtual.leftThumb,
                rightThumb = raw.rightThumb || virtual.rightThumb,
                leftThumbX = applyDeadzone(pickStrongest(raw.leftThumbX, virtual.leftThumbX), deadzone),
                leftThumbY = applyDeadzone(pickStrongest(raw.leftThumbY, virtual.leftThumbY), deadzone),
                rightThumbX = applyDeadzone(pickStrongest(raw.rightThumbX, virtual.rightThumbX), deadzone),
                rightThumbY = applyDeadzone(pickStrongest(raw.rightThumbY, virtual.rightThumbY), deadzone),
                leftTrigger = max(raw.leftTrigger, virtual.leftTrigger).coerceIn(0f, 1f),
                rightTrigger = max(raw.rightTrigger, virtual.rightTrigger).coerceIn(0f, 1f)
            )
        }

        private fun pickStrongest(a: Float, b: Float): Float = if (abs(b) > abs(a)) b else a

        private fun applyDeadzone(v: Float, deadzone: Float): Float =
            if (abs(v) < deadzone) 0f else v.coerceIn(-1f, 1f)

        private fun framesNearlyEqual(a: GamepadInputState, b: GamepadInputState): Boolean =
            a.gamepadIndex == b.gamepadIndex &&
                a.nexus == b.nexus &&
                a.menu == b.menu &&
                a.view == b.view &&
                a.a == b.a &&
                a.b == b.b &&
                a.x == b.x &&
                a.y == b.y &&
                a.dpadUp == b.dpadUp &&
                a.dpadDown == b.dpadDown &&
                a.dpadLeft == b.dpadLeft &&
                a.dpadRight == b.dpadRight &&
                a.leftShoulder == b.leftShoulder &&
                a.rightShoulder == b.rightShoulder &&
                a.leftThumb == b.leftThumb &&
                a.rightThumb == b.rightThumb &&
                abs(a.leftThumbX - b.leftThumbX) < 0.002f &&
                abs(a.leftThumbY - b.leftThumbY) < 0.002f &&
                abs(a.rightThumbX - b.rightThumbX) < 0.002f &&
                abs(a.rightThumbY - b.rightThumbY) < 0.002f &&
                abs(a.leftTrigger - b.leftTrigger) < 0.002f &&
                abs(a.rightTrigger - b.rightTrigger) < 0.002f
    }
}
