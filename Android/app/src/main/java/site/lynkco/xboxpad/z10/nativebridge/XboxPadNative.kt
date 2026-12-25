package site.lynkco.xboxpad.z10.nativebridge

import android.util.Log
import android.view.Surface
import org.json.JSONObject
import site.lynkco.xboxpad.z10.model.GamepadInputState
import site.lynkco.xboxpad.z10.model.H264SelfTestResult

interface NativeStreamCallback {
    fun onStatus(stage: String, message: String, terminal: Boolean)

    fun onStats(
        rttMs: Double,
        jitterMs: Double,
        fps: Double,
        bitrateMbps: Double,
        packetLossPct: Double,
        framesDropped: Long,
        framesReceived: Long,
        decodeMs: Double,
        audioBufferMs: Double,
        routeKind: Int,
        renderedFrames: Long,
        hwDecoderActive: Boolean,
        hwDecoderName: String
    )

    fun onRumble(
        gamepadIndex: Int,
        durationMs: Int,
        strongMagnitude: Float,
        weakMagnitude: Float,
        leftTrigger: Float,
        rightTrigger: Float
    )

    fun onFirstFrame()
}

object XboxPadNative {
    private const val TAG = "XboxPadNative"

    @Volatile
    var isLoaded: Boolean = false
        private set

    @Volatile
    var loadError: String = ""
        private set

    init {
        try {
            System.loadLibrary("xboxpad_android")
            isLoaded = true
            Log.i(TAG, "Loaded libxboxpad_android.so (hasBuiltinIce=${nativeHasBuiltinIce()})")
        } catch (t: Throwable) {
            isLoaded = false
            loadError = t.message ?: t.javaClass.simpleName
            Log.e(TAG, "Failed to load libxboxpad_android.so: $loadError", t)
        }
    }

    fun hasBuiltinIce(): Boolean = if (isLoaded) nativeHasBuiltinIce() else false

    fun probeRelayNodesJson(customIceUrl: String): String =
        if (isLoaded) nativeProbeRelayNodesJson(customIceUrl) else "[]"

    fun wakeConsoleLan(liveId: String): Int =
        if (isLoaded) nativeWakeConsoleLan(liveId) else -1

    fun attachSurface(surface: Surface?, width: Int, height: Int): Int =
        if (isLoaded) nativeAttachSurface(surface, width, height) else -1

    fun detachSurface() {
        if (isLoaded) nativeDetachSurface()
    }

    fun startStream(
        sessionId: String,
        streamType: String,
        baseUri: String,
        gsToken: String,
        connectUserToken: String,
        resolution: Int,
        preferredLanguage: String,
        iceServerUrl: String,
        iceServerUsername: String,
        iceServerCredential: String,
        stereoAudioEnabled: Boolean,
        coop: Boolean,
        networkMode: Int,
        maxVideoDelayMs: Int,
        forceRegionIp: String,
        maxVideoBitrateKbps: Int,
        callback: NativeStreamCallback
    ): Int {
        if (!isLoaded) return -100
        return nativeStartStream(
            sessionId,
            streamType,
            baseUri,
            gsToken,
            connectUserToken,
            resolution,
            preferredLanguage,
            iceServerUrl,
            iceServerUsername,
            iceServerCredential,
            stereoAudioEnabled,
            coop,
            networkMode,
            maxVideoDelayMs,
            forceRegionIp,
            maxVideoBitrateKbps,
            callback
        )
    }

    fun stopStream() {
        if (isLoaded) nativeStopStream()
    }

    fun sendInput(frame: GamepadInputState): Int {
        if (!isLoaded) return -100
        return nativeSendInput(
            frame.gamepadIndex,
            if (frame.nexus) 1 else 0,
            if (frame.menu) 1 else 0,
            if (frame.view) 1 else 0,
            if (frame.a) 1 else 0,
            if (frame.b) 1 else 0,
            if (frame.x) 1 else 0,
            if (frame.y) 1 else 0,
            if (frame.dpadUp) 1 else 0,
            if (frame.dpadDown) 1 else 0,
            if (frame.dpadLeft) 1 else 0,
            if (frame.dpadRight) 1 else 0,
            if (frame.leftShoulder) 1 else 0,
            if (frame.rightShoulder) 1 else 0,
            if (frame.leftThumb) 1 else 0,
            if (frame.rightThumb) 1 else 0,
            frame.leftThumbX,
            frame.leftThumbY,
            frame.rightThumbX,
            frame.rightThumbY,
            frame.leftTrigger,
            frame.rightTrigger
        )
    }

    fun requestKeyframe(): Int = if (isLoaded) nativeRequestKeyframe() else -100

    fun setLiveBitrateKbps(kbps: Int): Int =
        if (isLoaded) nativeSetLiveBitrateKbps(kbps.coerceAtLeast(0)) else -100

    fun setLiveVideoDelayMs(delayMs: Int): Int =
        if (isLoaded) nativeSetLiveVideoDelayMs(delayMs.coerceAtLeast(0)) else -100

    fun setGamepadConnected(gamepadIndex: Int, connected: Boolean): Int =
        if (isLoaded) nativeSetGamepadConnected(gamepadIndex, connected) else -100

    fun sendMouse(x: Int, y: Int, wheelX: Int, wheelY: Int, buttons: Int, relative: Int): Int =
        if (isLoaded) nativeSendMouse(x, y, wheelX, wheelY, buttons, relative) else -100

    fun sendKeyboard(keyCode: Int, pressed: Boolean): Int =
        if (isLoaded) nativeSendKeyboard(keyCode, pressed) else -100

    fun setUserMuted(muted: Boolean) {
        if (isLoaded) nativeSetUserMuted(muted)
    }

    fun setGuardMuted(muted: Boolean) {
        if (isLoaded) nativeSetGuardMuted(muted)
    }

    fun getDecoderInfoJson(): String = if (isLoaded) nativeGetDecoderInfo() else "{}"

    fun runH264SelfTest(surface: Surface, durationMs: Int = 1800): H264SelfTestResult {
        if (!isLoaded) {
            return H264SelfTestResult(
                passed = false,
                hwDecoderActive = false,
                decoderName = "",
                decodedFrames = 0,
                avgDecodeMs = -1.0,
                width = 0,
                height = 0,
                audioEngineOk = false,
                detail = "Native library not loaded: $loadError"
            )
        }
        val raw = nativeRunH264SelfTest(surface, durationMs)
        return try {
            val obj = JSONObject(raw)
            H264SelfTestResult(
                passed = obj.optBoolean("passed", false),
                hwDecoderActive = obj.optBoolean("hwDecoderActive", false),
                decoderName = obj.optString("decoderName", ""),
                decodedFrames = obj.optInt("decodedFrames", 0),
                avgDecodeMs = obj.optDouble("avgDecodeMs", -1.0),
                width = obj.optInt("width", 640),
                height = obj.optInt("height", 360),
                audioEngineOk = obj.optBoolean("audioEngineOk", false),
                detail = obj.optString("detail", "")
            )
        } catch (e: Exception) {
            H264SelfTestResult(
                passed = false,
                hwDecoderActive = false,
                decoderName = "",
                decodedFrames = 0,
                avgDecodeMs = -1.0,
                width = 0,
                height = 0,
                audioEngineOk = false,
                detail = "Parse error: ${e.message}"
            )
        }
    }

    private external fun nativeHasBuiltinIce(): Boolean
    private external fun nativeProbeRelayNodesJson(customIceUrl: String): String
    private external fun nativeWakeConsoleLan(liveId: String): Int
    private external fun nativeAttachSurface(surface: Surface?, width: Int, height: Int): Int
    private external fun nativeDetachSurface()
    private external fun nativeStartStream(
        sessionId: String,
        streamType: String,
        baseUri: String,
        gsToken: String,
        connectUserToken: String,
        resolution: Int,
        preferredLanguage: String,
        iceServerUrl: String,
        iceServerUsername: String,
        iceServerCredential: String,
        stereoAudioEnabled: Boolean,
        coop: Boolean,
        networkMode: Int,
        maxVideoDelayMs: Int,
        forceRegionIp: String,
        maxVideoBitrateKbps: Int,
        callbackObj: NativeStreamCallback
    ): Int
    private external fun nativeStopStream()
    private external fun nativeSendInput(
        gamepadIndex: Int,
        nexus: Int,
        menu: Int,
        view: Int,
        a: Int,
        b: Int,
        x: Int,
        y: Int,
        dpadUp: Int,
        dpadDown: Int,
        dpadLeft: Int,
        dpadRight: Int,
        leftShoulder: Int,
        rightShoulder: Int,
        leftThumb: Int,
        rightThumb: Int,
        leftThumbX: Float,
        leftThumbY: Float,
        rightThumbX: Float,
        rightThumbY: Float,
        leftTrigger: Float,
        rightTrigger: Float
    ): Int
    private external fun nativeRequestKeyframe(): Int
    private external fun nativeSetLiveBitrateKbps(kbps: Int): Int
    private external fun nativeSetLiveVideoDelayMs(delayMs: Int): Int
    private external fun nativeSetGamepadConnected(gamepadIndex: Int, connected: Boolean): Int
    private external fun nativeSendMouse(
        x: Int,
        y: Int,
        wheelX: Int,
        wheelY: Int,
        buttons: Int,
        relative: Int
    ): Int
    private external fun nativeSendKeyboard(keyCode: Int, pressed: Boolean): Int
    private external fun nativeSetUserMuted(muted: Boolean)
    private external fun nativeSetGuardMuted(muted: Boolean)
    private external fun nativeGetDecoderInfo(): String
    private external fun nativeRunH264SelfTest(surface: Surface, durationMs: Int): String
}
