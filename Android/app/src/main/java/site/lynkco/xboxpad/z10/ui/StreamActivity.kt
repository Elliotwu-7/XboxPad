package site.lynkco.xboxpad.z10.ui

import android.graphics.Color
import android.graphics.SurfaceTexture
import android.graphics.Typeface
import android.os.Bundle
import android.text.TextUtils
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import site.lynkco.xboxpad.z10.input.GamepadController
import site.lynkco.xboxpad.z10.model.H264SelfTestResult
import site.lynkco.xboxpad.z10.model.LiveStreamStats
import site.lynkco.xboxpad.z10.model.StreamTarget
import site.lynkco.xboxpad.z10.nativebridge.XboxPadNative
import site.lynkco.xboxpad.z10.services.DrivingRestrictionGuard
import site.lynkco.xboxpad.z10.services.StreamPhase
import site.lynkco.xboxpad.z10.services.StreamSessionManager
import site.lynkco.xboxpad.z10.services.StreamUiListener
import site.lynkco.xboxpad.z10.services.XboxAuthService
import site.lynkco.xboxpad.z10.storage.AppStore

class StreamActivity : AppCompatActivity(), TextureView.SurfaceTextureListener {
    private val uiScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private lateinit var store: AppStore
    private lateinit var authService: XboxAuthService
    private lateinit var gamepadController: GamepadController
    private lateinit var sessionManager: StreamSessionManager
    private lateinit var drivingGuard: DrivingRestrictionGuard

    private lateinit var rootContainer: FrameLayout
    private lateinit var textureView: TextureView
    private lateinit var virtualPadOverlay: VirtualGamepadOverlayView
    private lateinit var drivingGuardOverlay: DrivingGuardOverlayView

    private lateinit var hudBar: LinearLayout
    private lateinit var statDecoderView: TextView
    private lateinit var statFpsView: TextView
    private lateinit var statRttView: TextView
    private lateinit var statBitrateView: TextView
    private lateinit var statDecodeMsView: TextView
    private lateinit var bitrateButton: Button
    private lateinit var muteButton: Button
    private lateinit var virtualPadButton: Button

    private lateinit var statusOverlay: LinearLayout
    private lateinit var statusTitleView: TextView
    private lateinit var statusDetailView: TextView
    private lateinit var retryButton: Button

    private var activeSurface: Surface? = null
    private var isSelfTestMode: Boolean = false
    private var selfTestStarted: Boolean = false
    private var streamStarted: Boolean = false
    private var streamTarget: StreamTarget? = null
    private var currentLiveBitrateMbps: Int = 12

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        store = AppStore(this)
        authService = XboxAuthService(store)
        gamepadController = GamepadController(this)
        sessionManager = StreamSessionManager(authService, gamepadController, store)
        val initialSettings = store.loadSettings()
        currentLiveBitrateMbps = initialSettings.maxBitrateMbps

        isSelfTestMode = intent.getBooleanExtra(EXTRA_SELFTEST_H264, false)
        if (!isSelfTestMode) {
            val streamType = intent.getStringExtra(EXTRA_STREAM_TYPE).orEmpty()
            val sessionId = intent.getStringExtra(EXTRA_SESSION_ID).orEmpty()
            val title = intent.getStringExtra(EXTRA_DISPLAY_TITLE).orEmpty().ifBlank { "Xbox 串流" }
            val subtitle = intent.getStringExtra(EXTRA_SUBTITLE).orEmpty()
            if (streamType.isNotBlank() && sessionId.isNotBlank()) {
                streamTarget = StreamTarget(streamType, sessionId, title, subtitle)
            }
        }

        buildUi()
        setContentView(rootContainer)
        applyZ10WindowBaseline(this, rootContainer)

        gamepadController.updateSettings(initialSettings)
        virtualPadOverlay.visibility =
            if (!isSelfTestMode && initialSettings.showVirtualGamepad) View.VISIBLE else View.GONE

        sessionManager.setListener(object : StreamUiListener {
            override fun onPhaseChanged(phase: StreamPhase, message: String) {
                updatePhaseUi(phase, message)
            }

            override fun onStatsChanged(stats: LiveStreamStats) {
                updateStatsHud(stats)
            }

            override fun onToast(message: String) {
                Toast.makeText(this@StreamActivity, message, Toast.LENGTH_SHORT).show()
            }
        })

        drivingGuard = DrivingRestrictionGuard(this) { state, restricted ->
            drivingGuardOverlay.updateRestrictionState(state, restricted)
            sessionManager.setGuardMuted(restricted)
            if (restricted) {
                virtualPadOverlay.resetAll()
            }
        }
    }

    override fun onStart() {
        super.onStart()
        gamepadController.register()
        drivingGuard.start()
        enterImmersiveMode(this)
    }

    override fun onStop() {
        drivingGuard.stop()
        gamepadController.unregister()
        super.onStop()
    }

    override fun onDestroy() {
        uiScope.cancel()
        sessionManager.stop()
        sessionManager.detachSurface()
        activeSurface?.release()
        activeSurface = null
        super.onDestroy()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            enterImmersiveMode(this)
        }
    }

    private fun buildUi() {
        rootContainer = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
        }

        // Single-layer opaque TextureView (strict E371 zero-SurfaceView anti-stall baseline)
        textureView = TextureView(this).apply {
            isOpaque = true
            surfaceTextureListener = this@StreamActivity
        }
        rootContainer.addView(
            textureView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
                Gravity.CENTER
            )
        )

        // Multi-touch Virtual Gamepad Overlay
        virtualPadOverlay = VirtualGamepadOverlayView(
            context = this,
            onButtonChanged = { btn, pressed -> gamepadController.setVirtualButton(btn, pressed) },
            onLeftStickChanged = { x, y -> gamepadController.setVirtualLeftStick(x, y) },
            onRightStickChanged = { x, y -> gamepadController.setVirtualRightStick(x, y) }
        )
        rootContainer.addView(
            virtualPadOverlay,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
        )

        // Status / Connecting / SelfTest Banner Overlay
        statusOverlay = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            background = makeCardDrawable(
                this@StreamActivity,
                fillColor = Color.parseColor("#E6101920"),
                borderColor = UiColors.BORDER_SUBTLE,
                radiusDp = 16,
                strokeDp = 1
            )
            setPadding(dp(36), dp(24), dp(36), dp(24))
        }
        statusTitleView = TextView(this).apply {
            text = if (isSelfTestMode) "硬件 H.264 解码自测中" else "正在连接 Xbox 串流"
            setTextColor(UiColors.TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
            typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
            gravity = Gravity.CENTER
        }
        statusDetailView = TextView(this).apply {
            text = if (isSelfTestMode) "正在初始化单层 TextureView 与 OMX.mesa.video_decoder.avc" else "正在建立 WebRTC 媒体通道"
            setTextColor(UiColors.TEXT_SECONDARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            gravity = Gravity.CENTER
        }
        retryButton = makePrimaryButton(this, "重新连接") {
            sessionManager.reconnectManually()
        }.apply {
            visibility = View.GONE
        }
        statusOverlay.addView(statusTitleView)
        statusOverlay.addView(
            statusDetailView,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(8) }
        )
        statusOverlay.addView(
            retryButton,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(16) }
        )
        rootContainer.addView(
            statusOverlay,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                if (isSelfTestMode) (Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL) else Gravity.CENTER
            ).apply {
                if (isSelfTestMode) bottomMargin = dp(32)
            }
        )

        // Top Lightweight Floating HUD Capsule (fixed-width tabular fields -> zero requestLayout)
        hudBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = makeCardDrawable(
                this@StreamActivity,
                fillColor = Color.parseColor("#CC0D151B"),
                borderColor = UiColors.BORDER_SUBTLE,
                radiusDp = 999,
                strokeDp = 1
            )
            setPadding(dp(18), dp(8), dp(12), dp(8))
        }

        statDecoderView = makeFixedHudField("HW --", dp(236), UiColors.EMERALD_BRIGHT)
        statFpsView = makeFixedHudField("-- FPS", dp(84), UiColors.TEXT_PRIMARY)
        statRttView = makeFixedHudField("RTT --ms", dp(98), UiColors.TEXT_PRIMARY)
        statBitrateView = makeFixedHudField("-- Mbps", dp(100), UiColors.TEXT_SECONDARY)
        statDecodeMsView = makeFixedHudField("DEC --ms", dp(102), UiColors.TEXT_SECONDARY)

        hudBar.addView(statDecoderView)
        hudBar.addView(statFpsView)
        hudBar.addView(statRttView)
        hudBar.addView(statBitrateView)
        hudBar.addView(statDecodeMsView)

        bitrateButton = makeHudActionButton(
            label = StreamSessionManager.liveBitrateButtonLabel(currentLiveBitrateMbps),
            isAccent = true
        ) {
            val nextMbps = StreamSessionManager.nextLiveBitrateMbps(currentLiveBitrateMbps)
            currentLiveBitrateMbps = nextMbps
            bitrateButton.text = StreamSessionManager.liveBitrateButtonLabel(nextMbps)
            sessionManager.setLiveBitrateMbps(nextMbps)
            Toast.makeText(
                this,
                StreamSessionManager.liveBitrateToastText(nextMbps),
                Toast.LENGTH_SHORT
            ).show()
        }.apply {
            maxLines = 1
            gravity = Gravity.CENTER
            setPadding(dp(8), dp(4), dp(8), dp(4))
        }
        virtualPadButton = makeHudActionButton("虚拟手柄") {
            val next = virtualPadOverlay.visibility != View.VISIBLE
            virtualPadOverlay.visibility = if (next) View.VISIBLE else View.GONE
            if (!next) virtualPadOverlay.resetAll()
        }
        val nexusBtn = makeHudActionButton("西瓜键") {
            gamepadController.pulseNexusButton()
        }
        val keyframeBtn = makeHudActionButton("关键帧") {
            sessionManager.requestKeyframe()
            Toast.makeText(this, "已请求 IDR 关键帧", Toast.LENGTH_SHORT).show()
        }
        muteButton = makeHudActionButton("声音开") {
            val muted = sessionManager.toggleUserMute()
            muteButton.text = if (muted) "已静音" else "声音开"
        }.apply {
            maxLines = 1
            gravity = Gravity.CENTER
            setPadding(dp(8), dp(4), dp(8), dp(4))
        }
        val exitBtn = makeHudActionButton("断开", isDanger = true) {
            finish()
        }

        if (!isSelfTestMode) {
            hudBar.addView(bitrateButton, hudFixedBtnLp(dp(106)))
            hudBar.addView(virtualPadButton, hudBtnLp())
            hudBar.addView(nexusBtn, hudBtnLp())
            hudBar.addView(keyframeBtn, hudBtnLp())
            hudBar.addView(muteButton, hudFixedBtnLp(dp(80)))
        }
        hudBar.addView(exitBtn, hudBtnLp())

        rootContainer.addView(
            hudBar,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.TOP or Gravity.CENTER_HORIZONTAL
            ).apply {
                topMargin = dp(16)
            }
        )

        // Driving safety overlay sits on top of everything
        drivingGuardOverlay = DrivingGuardOverlayView(this)
        rootContainer.addView(
            drivingGuardOverlay,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
        )
    }

    private fun makeFixedHudField(initial: String, widthPx: Int, color: Int): TextView =
        makeTabularText(this, initial, 13f, color).apply {
            gravity = Gravity.CENTER_VERTICAL or Gravity.START
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            layoutParams = LinearLayout.LayoutParams(widthPx, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
                marginEnd = dp(8)
            }
        }

    private fun makeHudActionButton(
        label: String,
        isDanger: Boolean = false,
        isAccent: Boolean = false,
        onClick: () -> Unit
    ): Button =
        Button(this).apply {
            text = label
            isAllCaps = false
            setTextColor(
                when {
                    isDanger -> Color.parseColor("#FCA5A5")
                    isAccent -> UiColors.EMERALD_BRIGHT
                    else -> UiColors.TEXT_PRIMARY
                }
            )
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            minHeight = dp(36)
            minimumHeight = dp(36)
            minWidth = dp(76)
            minimumWidth = dp(76)
            setPadding(dp(12), dp(4), dp(12), dp(4))
            background = makeInteractiveDrawable(
                this@StreamActivity,
                normalFill = when {
                    isDanger -> UiColors.RED_SOFT
                    isAccent -> UiColors.EMERALD_SOFT
                    else -> UiColors.BG_ELEVATED
                },
                pressedFill = when {
                    isDanger -> Color.parseColor("#471B21")
                    isAccent -> Color.parseColor("#143B2E")
                    else -> Color.parseColor("#233644")
                },
                normalBorder = when {
                    isDanger -> Color.parseColor("#7F1D1D")
                    isAccent -> Color.parseColor("#1D4D3F")
                    else -> UiColors.BORDER_SUBTLE
                },
                radiusDp = 999
            )
            stateListAnimator = null
            setOnClickListener { onClick() }
        }

    private fun hudBtnLp(): LinearLayout.LayoutParams =
        LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { marginStart = dp(8) }

    private fun hudFixedBtnLp(widthPx: Int): LinearLayout.LayoutParams =
        LinearLayout.LayoutParams(
            widthPx,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { marginStart = dp(8) }

    override fun onSurfaceTextureAvailable(surfaceTexture: SurfaceTexture, width: Int, height: Int) {
        activeSurface?.release()
        val surface = Surface(surfaceTexture)
        activeSurface = surface
        Log.i(TAG, "TextureView surface available: ${width}x${height} selfTest=$isSelfTestMode")

        if (isSelfTestMode) {
            if (!selfTestStarted) {
                selfTestStarted = true
                runH264HardwareSelfTest(surface)
            }
            return
        }

        sessionManager.attachSurface(surface, width, height)
        if (!streamStarted) {
            val target = streamTarget
            if (target != null) {
                streamStarted = true
                sessionManager.start(target, store.loadSettings())
            } else {
                updatePhaseUi(StreamPhase.FAILED, "缺少串流目标参数")
            }
        } else {
            sessionManager.requestKeyframe()
        }
    }

    override fun onSurfaceTextureSizeChanged(surface: SurfaceTexture, width: Int, height: Int) {
        // Keep current MediaCodec attached without tearing down decoder
    }

    override fun onSurfaceTextureDestroyed(surface: SurfaceTexture): Boolean {
        sessionManager.detachSurface()
        activeSurface?.release()
        activeSurface = null
        return true
    }

    override fun onSurfaceTextureUpdated(surface: SurfaceTexture) {
        // Single-layer TextureView frame rendered cleanly
    }

    private fun runH264HardwareSelfTest(surface: Surface) {
        uiScope.launch {
            val result: H264SelfTestResult = withContext(Dispatchers.IO) {
                XboxPadNative.runH264SelfTest(surface, durationMs = 2400)
            }
            Log.i(
                TAG,
                "XboxPadSelfTest: passed=${result.passed} hw=${result.hwDecoderActive} " +
                    "decoder=${result.decoderName} frames=${result.decodedFrames} " +
                    "avgDecodeMs=${String.format("%.2f", result.avgDecodeMs)} " +
                    "audioOk=${result.audioEngineOk} detail=${result.detail}"
            )
            statDecoderView.text = result.decoderName.ifBlank { "video/avc" }
            statFpsView.text = "${result.decodedFrames} 帧"
            statRttView.text = if (result.hwDecoderActive) "HW 硬解" else "SW 软解"
            statBitrateView.text = "${result.width}x${result.height}"
            statDecodeMsView.text = if (result.avgDecodeMs >= 0) {
                String.format("DEC %.1fms", result.avgDecodeMs)
            } else {
                "DEC --"
            }
            statusTitleView.text = if (result.passed) {
                "E371 硬件 H.264 解码自测通过"
            } else {
                "硬件 H.264 解码自测未通过"
            }
            statusTitleView.setTextColor(if (result.passed) UiColors.EMERALD_BRIGHT else UiColors.RED)
            statusDetailView.text = String.format(
                "解码器: %s (%s) · 成功出帧: %d 帧 · 平均解码: %.2f ms · 音频引擎(Opus+AAudio): %s · 单层 TextureView",
                result.decoderName,
                if (result.hwDecoderActive) "硬件解码" else "软件解码",
                result.decodedFrames,
                result.avgDecodeMs.coerceAtLeast(0.0),
                if (result.audioEngineOk) "正常" else "异常"
            )
        }
    }

    private fun updatePhaseUi(phase: StreamPhase, message: String) {
        when (phase) {
            StreamPhase.STREAMING -> {
                statusOverlay.visibility = View.GONE
            }
            StreamPhase.CONNECTING, StreamPhase.RECONNECTING -> {
                statusOverlay.visibility = View.VISIBLE
                statusTitleView.text = if (phase == StreamPhase.CONNECTING) "正在建立串流连接" else "正在自动重连"
                statusTitleView.setTextColor(UiColors.TEXT_PRIMARY)
                statusDetailView.text = message.ifBlank { "等待首帧视频解码" }
                retryButton.visibility = View.GONE
            }
            StreamPhase.FAILED -> {
                statusOverlay.visibility = View.VISIBLE
                statusTitleView.text = "串流连接失败"
                statusTitleView.setTextColor(UiColors.RED)
                statusDetailView.text = message.ifBlank { "请检查网络或 Xbox 电源状态" }
                retryButton.visibility = View.VISIBLE
            }
            StreamPhase.IDLE -> Unit
        }
    }

    private fun updateStatsHud(stats: LiveStreamStats) {
        val decShort = when {
            stats.hwDecoderName.contains("mesa", ignoreCase = true) -> "HW OMX.mesa"
            stats.hwDecoderActive -> "HW ${stats.hwDecoderName.take(14)}"
            stats.hwDecoderName.isNotBlank() -> stats.hwDecoderName.take(16)
            else -> "HW --"
        }
        statDecoderView.text = "$decShort · ${stats.routeBadgeText()}"
        val displayFps = if (stats.renderedFps >= 0.0) stats.renderedFps else stats.fps
        statFpsView.text = if (displayFps >= 0.0) String.format("%2.0f FPS", displayFps) else "-- FPS"
        statFpsView.setTextColor(
            when {
                displayFps < 0.0 -> UiColors.TEXT_PRIMARY
                displayFps < 30.0 -> UiColors.RED
                displayFps < 50.0 -> UiColors.AMBER
                else -> UiColors.TEXT_PRIMARY
            }
        )
        statRttView.text = if (stats.rttMs >= 0) String.format("RTT %3.0fms", stats.rttMs) else "RTT --ms"
        statBitrateView.text = if (stats.bitrateMbps >= 0) String.format("%4.1f Mbps", stats.bitrateMbps) else "-- Mbps"
        statDecodeMsView.text = if (stats.decodeMs >= 0) String.format("DEC %4.1fms", stats.decodeMs) else "DEC --ms"
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (drivingGuard.isRestricted) {
            return true
        }
        if (gamepadController.handleKeyEvent(event, diagnosticsMode = false)) {
            return true
        }
        // Prevent Xbox BLE controllers missing .kl (045e:0b13/0b05/0b22) from closing StreamActivity via View/BACK
        val dev = event.device
        if (!isSelfTestMode &&
            dev != null &&
            GamepadController.isGamepadDevice(dev) &&
            (event.keyCode == KeyEvent.KEYCODE_BACK ||
                event.scanCode == GamepadController.SCAN_CODE_BACK ||
                event.scanCode == GamepadController.SCAN_CODE_HOMEPAGE)
        ) {
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean {
        if (drivingGuard.isRestricted) {
            return true
        }
        if (gamepadController.handleGenericMotionEvent(event, diagnosticsMode = false)) {
            return true
        }
        return super.dispatchGenericMotionEvent(event)
    }

    companion object {
        private const val TAG = "XboxPadStream"
        const val EXTRA_STREAM_TYPE = "stream_type"
        const val EXTRA_SESSION_ID = "session_id"
        const val EXTRA_DISPLAY_TITLE = "display_title"
        const val EXTRA_SUBTITLE = "subtitle"
        const val EXTRA_SELFTEST_H264 = "selftest_h264"
    }
}
