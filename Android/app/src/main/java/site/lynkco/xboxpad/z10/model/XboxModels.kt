package site.lynkco.xboxpad.z10.model

data class OAuthUserToken(
    val accessToken: String,
    val refreshToken: String,
    val scope: String,
    val expiresAtMs: Long
)

data class XstsTokenData(
    val token: String,
    val uhs: String,
    val xid: String,
    val notAfterMs: Long
)

data class StreamingRegion(
    val name: String,
    val baseUri: String,
    val isDefault: Boolean
)

data class StreamingTokenBundle(
    val gsToken: String,
    val market: String,
    val durationInSeconds: Int,
    val createdAtMs: Long,
    val regions: List<StreamingRegion>,
    val offering: String,
    val resolvedRegionIP: String
)

data class DeviceCodeInfo(
    val deviceCode: String,
    val userCode: String,
    val verificationUri: String,
    val expiresIn: Int,
    val interval: Int,
    val message: String
)

data class AuthSessionSnapshot(
    val xHomeToken: StreamingTokenBundle,
    val xCloudToken: StreamingTokenBundle?,
    val webToken: XstsTokenData
)

data class XboxConsole(
    val serverId: String,
    val deviceName: String,
    val consoleType: String,
    val powerState: String,
    val outOfHomeWarning: Boolean = false
) {
    fun isOnline(): Boolean = powerState.equals("on", ignoreCase = true)
    fun isStandby(): Boolean = powerState.equals("connectedstandby", ignoreCase = true)

    fun powerDisplayText(): String = when {
        isOnline() -> "已开机"
        isStandby() -> "待机可唤醒"
        powerState.equals("off", ignoreCase = true) -> "已关机"
        powerState.equals("systemupdate", ignoreCase = true) -> "系统更新中"
        powerState.isBlank() || powerState.equals("unknown", ignoreCase = true) -> "离线"
        else -> powerState
    }

    fun friendlyConsoleType(): String = when (consoleType) {
        "XboxSeriesX" -> "Xbox Series X"
        "XboxSeriesS" -> "Xbox Series S"
        "XboxOneX" -> "Xbox One X"
        "XboxOneS" -> "Xbox One S"
        "XboxOne" -> "Xbox One"
        else -> consoleType.ifBlank { "Xbox 主机" }
    }
}

data class CloudGame(
    val productId: String,
    val titleId: String,
    val title: String,
    val publisher: String,
    val tileImageUrl: String,
    val posterImageUrl: String,
    val isRecent: Boolean = false
)

data class StreamTarget(
    val streamType: String, // "home" or "cloud"
    val sessionId: String,
    val displayTitle: String,
    val subtitle: String
)

data class CloudRegionPreset(
    val id: String,
    val name: String,
    val ip: String
)

object CloudRegionPresets {
    val ALL: List<CloudRegionPreset> = listOf(
        CloudRegionPreset("auto", "自动优选", ""),
        CloudRegionPreset("jp", "日本 · 东京", "133.130.100.1"),
        CloudRegionPreset("kr", "韩国 · 首尔", "211.233.10.1"),
        CloudRegionPreset("us-west", "美国西部", "4.2.2.2"),
        CloudRegionPreset("uk", "英国", "185.15.58.1"),
        CloudRegionPreset("au", "澳大利亚", "1.1.1.1")
    )

    fun labelForIp(ip: String): String =
        ALL.firstOrNull { it.ip == ip }?.name ?: ip.ifBlank { "自动优选" }
}

object StreamResolution {
    const val P720 = 720
    const val P1080 = 1080
    const val P1080_HQ = 1081

    fun label(res: Int): String = when (res) {
        P720 -> "720p"
        P1080 -> "1080p"
        P1080_HQ -> "1080p HQ"
        else -> "${res}p"
    }
}

object NetworkStackMode {
    const val AUTO = 0
    const val IPV4_ONLY = 1
    const val IPV6_ONLY = 2

    fun label(mode: Int): String = when (mode) {
        IPV4_ONLY -> "仅 IPv4"
        IPV6_ONLY -> "仅 IPv6"
        else -> "自动双栈"
    }
}

data class AppSettings(
    val resolution: Int = StreamResolution.P1080,
    val maxBitrateMbps: Int = 12, // 4..60 Mbps (0=auto)
    val maxVideoDelayMs: Int = 140, // 60..220 ms
    val networkMode: Int = NetworkStackMode.AUTO,
    val stereoAudio: Boolean = true,
    val preferredLanguage: String = "zh-CN",
    val forceRegionIP: String = "",
    val selectedHomeRegion: String = "",
    val selectedCloudRegion: String = "",
    val useBuiltInRelay: Boolean = true,
    val customIceUrl: String = "",
    val customIceUser: String = "",
    val customIcePass: String = "",
    val swapNintendoButtons: Boolean = false,
    val comboNexusEnabled: Boolean = true,
    val showVirtualGamepad: Boolean = false,
    val showStatsOverlay: Boolean = true,
    val hapticsEnabled: Boolean = true,
    val stickDeadzone: Float = 0.06f,
    val favoriteGameIds: Set<String> = emptySet()
)

data class LiveStreamStats(
    val rttMs: Double = -1.0,
    val jitterMs: Double = -1.0,
    val fps: Double = -1.0,
    val renderedFps: Double = -1.0,
    val bitrateMbps: Double = -1.0,
    val packetLossPct: Double = -1.0,
    val framesDropped: Long = 0,
    val framesReceived: Long = 0,
    val decodeMs: Double = -1.0,
    val audioBufferMs: Double = 0.0,
    val routeKind: Int = 0,
    val renderedFrames: Long = 0,
    val hwDecoderActive: Boolean = false,
    val hwDecoderName: String = ""
) {
    fun routeBadgeText(): String = when (routeKind) {
        1 -> "局域网直连"
        2 -> "P2P 直连"
        3 -> "中继加速"
        else -> "探测中"
    }
}

data class RelayNodeProbe(
    val index: Int,
    val location: String,
    val rttMs: Long,
    val reachable: Boolean,
    val isBuiltIn: Boolean,
    val transport: String
)

data class GamepadInputState(
    val gamepadIndex: Int = 0,
    val nexus: Boolean = false,
    val menu: Boolean = false,
    val view: Boolean = false,
    val a: Boolean = false,
    val b: Boolean = false,
    val x: Boolean = false,
    val y: Boolean = false,
    val dpadUp: Boolean = false,
    val dpadDown: Boolean = false,
    val dpadLeft: Boolean = false,
    val dpadRight: Boolean = false,
    val leftShoulder: Boolean = false,
    val rightShoulder: Boolean = false,
    val leftThumb: Boolean = false,
    val rightThumb: Boolean = false,
    val leftThumbX: Float = 0f,
    val leftThumbY: Float = 0f,
    val rightThumbX: Float = 0f,
    val rightThumbY: Float = 0f,
    val leftTrigger: Float = 0f,
    val rightTrigger: Float = 0f
)

data class ConnectedGamepadInfo(
    val deviceId: Int,
    val slotIndex: Int, // 0..3 for active gamepads, -1 for non-gamepad input devices
    val name: String,
    val vendorId: Int,
    val productId: Int,
    val busType: String, // "Bluetooth" / "USB" / "uinput / Xkey" / "Built-in"
    val isGamepad: Boolean,
    val supportedAxes: List<String>,
    val supportedButtonsSummary: String,
    val hasVibrator: Boolean,
    val vibratorCount: Int
) {
    fun vidPidHex(): String = String.format("%04X:%04X", vendorId and 0xFFFF, productId and 0xFFFF)
}

data class H264SelfTestResult(
    val passed: Boolean,
    val hwDecoderActive: Boolean,
    val decoderName: String,
    val decodedFrames: Int,
    val avgDecodeMs: Double,
    val width: Int,
    val height: Int,
    val audioEngineOk: Boolean,
    val detail: String
)

object AuthTokenUtils {
    fun isOAuthTokenValid(token: OAuthUserToken?, nowMs: Long = System.currentTimeMillis()): Boolean {
        if (token == null || token.accessToken.isBlank()) return false
        return token.expiresAtMs - nowMs > 60_000L
    }

    fun isXstsTokenValid(token: XstsTokenData?, nowMs: Long = System.currentTimeMillis()): Boolean {
        if (token == null || token.token.isBlank()) return false
        if (token.notAfterMs <= 0L) return true
        return token.notAfterMs - nowMs > 60_000L
    }

    fun formatXblAuthHeader(token: XstsTokenData): String = "XBL3.0 x=${token.uhs};${token.token}"

    fun isStreamingBundleValid(
        bundle: StreamingTokenBundle?,
        nowMs: Long = System.currentTimeMillis()
    ): Boolean {
        if (bundle == null || bundle.gsToken.isBlank()) return false
        val expiresAt = bundle.createdAtMs + bundle.durationInSeconds * 1000L
        return expiresAt - nowMs > 90_000L
    }

    fun resolveStreamingBaseUri(bundle: StreamingTokenBundle, preferredRegionName: String): String {
        if (preferredRegionName.isNotBlank()) {
            bundle.regions.firstOrNull { it.name == preferredRegionName }?.let { return it.baseUri }
        }
        bundle.regions.firstOrNull { it.isDefault }?.let { return it.baseUri }
        return bundle.regions.firstOrNull()?.baseUri.orEmpty()
    }
}
