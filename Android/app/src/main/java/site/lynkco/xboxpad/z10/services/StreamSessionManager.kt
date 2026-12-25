package site.lynkco.xboxpad.z10.services

import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Surface
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import site.lynkco.xboxpad.z10.input.GamepadController
import site.lynkco.xboxpad.z10.model.AppSettings
import site.lynkco.xboxpad.z10.model.AuthTokenUtils
import site.lynkco.xboxpad.z10.model.LiveStreamStats
import site.lynkco.xboxpad.z10.model.NetworkStackMode
import site.lynkco.xboxpad.z10.model.RelayNodeProbe
import site.lynkco.xboxpad.z10.model.StreamTarget
import site.lynkco.xboxpad.z10.nativebridge.NativeStreamCallback
import site.lynkco.xboxpad.z10.nativebridge.XboxPadNative
import site.lynkco.xboxpad.z10.storage.AppStore

enum class StreamPhase {
    IDLE,
    CONNECTING,
    STREAMING,
    RECONNECTING,
    FAILED
}

interface StreamUiListener {
    fun onPhaseChanged(phase: StreamPhase, message: String)
    fun onStatsChanged(stats: LiveStreamStats)
    fun onToast(message: String)
}

class StreamSessionManager(
    private val authService: XboxAuthService,
    private val gamepadController: GamepadController,
    private val store: AppStore
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private var listener: StreamUiListener? = null
    private var target: StreamTarget? = null
    private var settings: AppSettings = AppSettings()

    @Volatile
    private var stoppedByUser: Boolean = false

    @Volatile
    private var userMuted: Boolean = false

    private var reconnectAttempt: Int = 0
    private val maxReconnectAttempts: Int = 5
    private var forceIPv4RetryOnce: Boolean = false
    private var connectJob: Job? = null
    private var watchdogRunnable: Runnable? = null
    private var lastRenderedSampleFrames: Long = -1L
    private var lastRenderedSampleTimeNs: Long = 0L
    private var statsLogTick: Long = 0L

    fun setListener(l: StreamUiListener?) {
        listener = l
    }

    fun attachSurface(surface: Surface?, width: Int, height: Int): Int =
        XboxPadNative.attachSurface(surface, width, height)

    fun detachSurface() {
        XboxPadNative.detachSurface()
    }

    fun start(streamTarget: StreamTarget, appSettings: AppSettings) {
        clearTimers()
        target = streamTarget
        settings = appSettings
        stoppedByUser = false
        reconnectAttempt = 0
        forceIPv4RetryOnce = false
        resetRenderedFpsTracker()

        gamepadController.updateSettings(appSettings)
        gamepadController.startStreaming()
        XboxPadNative.setUserMuted(userMuted)

        connectOnce(forceTokenRefresh = false)
    }

    fun stop() {
        stoppedByUser = true
        clearTimers()
        resetRenderedFpsTracker()
        gamepadController.stopStreaming()
        XboxPadNative.stopStream()
        notifyPhase(StreamPhase.IDLE, "")
    }

    fun reconnectManually() {
        val currentTarget = target ?: return
        stoppedByUser = false
        reconnectAttempt = 0
        forceIPv4RetryOnce = false
        clearTimers()
        resetRenderedFpsTracker()
        XboxPadNative.stopStream()
        target = currentTarget
        connectOnce(forceTokenRefresh = true)
    }

    fun toggleUserMute(): Boolean {
        userMuted = !userMuted
        XboxPadNative.setUserMuted(userMuted)
        return userMuted
    }

    fun isUserMuted(): Boolean = userMuted

    fun setGuardMuted(muted: Boolean) {
        XboxPadNative.setGuardMuted(muted)
        gamepadController.setGuardBlocked(muted)
    }

    fun requestKeyframe() {
        XboxPadNative.requestKeyframe()
    }

    fun setLiveBitrateMbps(mbps: Int): Int {
        val clamped = mbps.coerceIn(4, 60)
        settings = settings.copy(maxBitrateMbps = clamped)
        store.saveSettings(settings)
        val rc = XboxPadNative.setLiveBitrateKbps(clamped * 1000)
        Log.i(TAG, "live bitrate updated mbps=$clamped rc=$rc")
        return rc
    }

    fun setLiveVideoDelayMs(delayMs: Int): Int {
        val clamped = delayMs.coerceIn(60, 220)
        settings = settings.copy(maxVideoDelayMs = clamped)
        store.saveSettings(settings)
        val rc = XboxPadNative.setLiveVideoDelayMs(clamped)
        Log.i(TAG, "live video delay updated ms=$clamped rc=$rc")
        return rc
    }

    private fun connectOnce(forceTokenRefresh: Boolean) {
        if (stoppedByUser) return
        val currentTarget = target ?: return
        val isHome = currentTarget.streamType == "home"

        notifyPhase(
            if (reconnectAttempt == 0) StreamPhase.CONNECTING else StreamPhase.RECONNECTING,
            if (reconnectAttempt == 0) {
                "正在获取 Xbox 串流授权"
            } else {
                "正在重新连接 ($reconnectAttempt/$maxReconnectAttempts)"
            }
        )

        connectJob?.cancel()
        connectJob = scope.launch {
            try {
                val snapshot = authService.getValidSessionSnapshot(
                    forceRefresh = forceTokenRefresh,
                    forceRegionIP = settings.forceRegionIP,
                    requireCloud = !isHome
                )
                val transferToken = authService.fetchConnectTransferToken(settings.forceRegionIP)
                if (stoppedByUser) return@launch

                val bundle = if (isHome) snapshot.xHomeToken else snapshot.xCloudToken
                val preferredRegion = if (isHome) settings.selectedHomeRegion else settings.selectedCloudRegion
                if (bundle == null) {
                    notifyPhase(StreamPhase.FAILED, "未获取到 xCloud 凭证，请切换日本 / 韩国 / 美国节点后重试")
                    return@launch
                }
                val baseUri = AuthTokenUtils.resolveStreamingBaseUri(bundle, preferredRegion)
                if (baseUri.isBlank()) {
                    notifyPhase(StreamPhase.FAILED, "未找到可用的 Xbox 串流区域地址")
                    return@launch
                }
                val effectiveCloudIp = if (isHome) "" else bundle.resolvedRegionIP.ifBlank { settings.forceRegionIP }
                launchNativeEngine(currentTarget, baseUri, bundle.gsToken, transferToken, effectiveCloudIp)
            } catch (e: Exception) {
                if (stoppedByUser) return@launch
                handleTerminalFailure(e.message ?: "串流连接失败")
            }
        }
    }

    private fun launchNativeEngine(
        streamTarget: StreamTarget,
        baseUri: String,
        gsToken: String,
        connectUserToken: String,
        forceRegionIP: String
    ) {
        val trimmedCustomIce = settings.customIceUrl.trim()
        var iceUrl = "off"
        var iceUser = ""
        var icePass = ""
        if (trimmedCustomIce.isNotEmpty()) {
            iceUrl = trimmedCustomIce
            iceUser = settings.customIceUser
            icePass = settings.customIcePass
        } else if (settings.useBuiltInRelay && XboxPadNative.hasBuiltinIce()) {
            iceUrl = "builtin"
        }

        val effectiveNetMode = if (forceIPv4RetryOnce && settings.networkMode == NetworkStackMode.AUTO) {
            NetworkStackMode.IPV4_ONLY
        } else {
            settings.networkMode
        }

        val callback = object : NativeStreamCallback {
            override fun onStatus(stage: String, message: String, terminal: Boolean) {
                mainHandler.post {
                    handleNativeStatus(stage, message, terminal)
                }
            }

            override fun onStats(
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
            ) {
                val nowNs = System.nanoTime()
                val renderedFps = computeRenderedFps(
                    prevFrames = lastRenderedSampleFrames,
                    prevTimeNs = lastRenderedSampleTimeNs,
                    currentFrames = renderedFrames,
                    currentTimeNs = nowNs
                )
                lastRenderedSampleFrames = renderedFrames
                lastRenderedSampleTimeNs = nowNs
                statsLogTick += 1L

                if (renderedFps >= 0.0 && fps >= 15.0 && (fps - renderedFps) >= 8.0) {
                    Log.w(
                        TAG,
                        String.format(
                            "render fps lag: renderedFps=%.1f netFps=%.1f renderedFrames=%d rxFrames=%d decMs=%.1f",
                            renderedFps,
                            fps,
                            renderedFrames,
                            framesReceived,
                            decodeMs
                        )
                    )
                } else if (renderedFrames > 0L && (statsLogTick == 2L || statsLogTick % 5L == 0L)) {
                    Log.i(
                        TAG,
                        String.format(
                            "stats renderedFps=%.1f netFps=%.1f renderedFrames=%d rxFrames=%d rtt=%.0fms bitrate=%.1fMbps dec=%.1fms route=%d",
                            renderedFps,
                            fps,
                            renderedFrames,
                            framesReceived,
                            rttMs,
                            bitrateMbps,
                            decodeMs,
                            routeKind
                        )
                    )
                }

                val stats = LiveStreamStats(
                    rttMs = rttMs,
                    jitterMs = jitterMs,
                    fps = fps,
                    renderedFps = renderedFps,
                    bitrateMbps = bitrateMbps,
                    packetLossPct = packetLossPct,
                    framesDropped = framesDropped,
                    framesReceived = framesReceived,
                    decodeMs = decodeMs,
                    audioBufferMs = audioBufferMs,
                    routeKind = routeKind,
                    renderedFrames = renderedFrames,
                    hwDecoderActive = hwDecoderActive,
                    hwDecoderName = hwDecoderName
                )
                mainHandler.post {
                    listener?.onStatsChanged(stats)
                }
            }

            override fun onRumble(
                gamepadIndex: Int,
                durationMs: Int,
                strongMagnitude: Float,
                weakMagnitude: Float,
                leftTrigger: Float,
                rightTrigger: Float
            ) {
                mainHandler.post {
                    gamepadController.handleRumble(
                        gamepadIndex,
                        durationMs,
                        strongMagnitude,
                        weakMagnitude,
                        leftTrigger,
                        rightTrigger
                    )
                }
            }

            override fun onFirstFrame() {
                mainHandler.post {
                    clearTimers()
                    reconnectAttempt = 0
                    forceIPv4RetryOnce = false
                    notifyPhase(StreamPhase.STREAMING, "")
                }
            }
        }

        val rc = XboxPadNative.startStream(
            sessionId = streamTarget.sessionId,
            streamType = streamTarget.streamType,
            baseUri = baseUri,
            gsToken = gsToken,
            connectUserToken = connectUserToken,
            resolution = settings.resolution,
            preferredLanguage = settings.preferredLanguage,
            iceServerUrl = iceUrl,
            iceServerUsername = iceUser,
            iceServerCredential = icePass,
            stereoAudioEnabled = settings.stereoAudio,
            coop = false,
            networkMode = effectiveNetMode,
            maxVideoDelayMs = settings.maxVideoDelayMs,
            forceRegionIp = forceRegionIP,
            maxVideoBitrateKbps = (settings.maxBitrateMbps.coerceAtLeast(0)) * 1000,
            callback = callback
        )

        if (rc != 0) {
            handleTerminalFailure("启动原生串流引擎失败 (错误码 $rc)")
            return
        }
        startIceWatchdog()
    }

    private fun handleNativeStatus(stage: String, message: String, terminal: Boolean) {
        if (stoppedByUser) return
        val lower = stage.lowercase()
        Log.i(TAG, "status stage=$stage terminal=$terminal msg=$message")

        if (terminal || lower == "failed" || lower == "closed" || lower == "disconnected") {
            handleTerminalFailure(message.ifBlank { "连接中断 ($stage)" })
            return
        }
        if (lower == "ice-exchanged") {
            startIceWatchdog(15_000L)
            if (message.isNotBlank()) {
                notifyPhase(StreamPhase.CONNECTING, message)
            }
            return
        }
        if (lower == "streaming" || lower == "connected") {
            notifyPhase(StreamPhase.CONNECTING, "WebRTC 通道已建立，等待首帧硬件解码")
            return
        }
        if (message.isNotBlank()) {
            notifyPhase(StreamPhase.CONNECTING, message)
        }
    }

    private fun startIceWatchdog(timeoutMs: Long = 24_000L) {
        watchdogRunnable?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable {
            watchdogRunnable = null
            if (stoppedByUser) return@Runnable
            if (!forceIPv4RetryOnce && settings.networkMode == NetworkStackMode.AUTO) {
                forceIPv4RetryOnce = true
                listener?.onToast("双栈连接超时，自动切换 IPv4 重试")
                handleTerminalFailure("ICE 连接超时，切换 IPv4 重试")
            }
        }
        watchdogRunnable = r
        mainHandler.postDelayed(r, timeoutMs)
    }

    private fun handleTerminalFailure(message: String) {
        if (stoppedByUser) return
        clearTimers()
        resetRenderedFpsTracker()
        XboxPadNative.stopStream()

        if (reconnectAttempt < maxReconnectAttempts) {
            reconnectAttempt += 1
            val delayMs = (1500L * reconnectAttempt).coerceAtMost(6000L)
            notifyPhase(
                StreamPhase.RECONNECTING,
                "$message · ${delayMs / 1000}秒后自动重连 ($reconnectAttempt/$maxReconnectAttempts)"
            )
            connectJob = scope.launch {
                delay(delayMs)
                if (reconnectAttempt >= 2) {
                    forceIPv4RetryOnce = false
                }
                connectOnce(forceTokenRefresh = reconnectAttempt >= 2)
            }
        } else {
            notifyPhase(StreamPhase.FAILED, message)
        }
    }

    private fun clearTimers() {
        connectJob?.cancel()
        connectJob = null
        watchdogRunnable?.let { mainHandler.removeCallbacks(it) }
        watchdogRunnable = null
    }

    private fun resetRenderedFpsTracker() {
        lastRenderedSampleFrames = -1L
        lastRenderedSampleTimeNs = 0L
        statsLogTick = 0L
    }

    private fun notifyPhase(phase: StreamPhase, message: String) {
        listener?.onPhaseChanged(phase, message)
    }

    companion object {
        private const val TAG = "StreamSession"
        const val PUBLIC_STUN_FALLBACK =
            "小米公网 STUN|stun:stun.miwifi.com:3478,腾讯公网 STUN|stun:stun.qq.com:3478,Cloudflare STUN|stun:stun.cloudflare.com:3478"
        val LIVE_BITRATE_PRESETS: List<Int> = listOf(10, 12, 16, 24)

        fun nextLiveBitrateMbps(currentMbps: Int): Int {
            val idx = LIVE_BITRATE_PRESETS.indexOf(currentMbps)
            if (idx >= 0) {
                return LIVE_BITRATE_PRESETS[(idx + 1) % LIVE_BITRATE_PRESETS.size]
            }
            return LIVE_BITRATE_PRESETS.firstOrNull { it > currentMbps }
                ?: LIVE_BITRATE_PRESETS.first()
        }

        fun liveBitrateButtonLabel(mbps: Int): String = when (mbps) {
            10 -> "稳帧 10M"
            12 -> "均衡 12M"
            16 -> "高清 16M"
            24 -> "极清 24M"
            else -> "码率 ${mbps}M"
        }

        fun liveBitrateToastText(mbps: Int): String = when (mbps) {
            10 -> "已实时切换至 10 Mbps（稳帧，不断流）"
            12 -> "已实时切换至 12 Mbps（均衡，不断流）"
            16 -> "已实时切换至 16 Mbps（高清，不断流）"
            24 -> "已实时切换至 24 Mbps（极清，不断流）"
            else -> "已实时切换至 $mbps Mbps（不断流）"
        }

        fun computeRenderedFps(
            prevFrames: Long,
            prevTimeNs: Long,
            currentFrames: Long,
            currentTimeNs: Long
        ): Double {
            if (prevFrames < 0L || prevTimeNs <= 0L) return -1.0
            val dtSec = (currentTimeNs - prevTimeNs) / 1_000_000_000.0
            if (dtSec <= 0.1 || currentFrames < prevFrames) return -1.0
            return ((currentFrames - prevFrames).toDouble() / dtSec).coerceIn(0.0, 120.0)
        }

        fun resolveProbeTargetArg(
            customIceUrl: String,
            useBuiltInRelay: Boolean,
            hasBuiltInIce: Boolean
        ): String {
            val trimmed = customIceUrl.trim()
            return when {
                trimmed.isNotEmpty() -> trimmed
                useBuiltInRelay && hasBuiltInIce -> ""
                else -> PUBLIC_STUN_FALLBACK
            }
        }

        fun relayNodeBadgeLabel(isBuiltIn: Boolean): String =
            if (isBuiltIn) "内置加速" else "自定义"

        suspend fun probeRelayNodes(
            customIceUrl: String = "",
            useBuiltInRelay: Boolean = true
        ): List<RelayNodeProbe> =
            withContext(Dispatchers.IO) {
                val arg = resolveProbeTargetArg(
                    customIceUrl = customIceUrl,
                    useBuiltInRelay = useBuiltInRelay,
                    hasBuiltInIce = XboxPadNative.hasBuiltinIce()
                )
                parseRelayProbeJson(XboxPadNative.probeRelayNodesJson(arg))
            }

        fun parseRelayProbeJson(rawJson: String): List<RelayNodeProbe> {
            return try {
                val arr = JSONArray(rawJson)
                val out = mutableListOf<RelayNodeProbe>()
                for (i in 0 until arr.length()) {
                    val obj = arr.optJSONObject(i) ?: continue
                    val idx = obj.optInt("index", i + 1)
                    out.add(
                        RelayNodeProbe(
                            index = idx,
                            location = obj.optString("location", "节点 #$idx"),
                            rttMs = obj.optLong("rttMs", -1L),
                            reachable = obj.optBoolean("reachable", false),
                            isBuiltIn = obj.optBoolean("isBuiltIn", false),
                            transport = obj.optString("transport", "")
                        )
                    )
                }
                out
            } catch (_: Exception) {
                emptyList()
            }
        }
    }
}
