package site.lynkco.xboxpad.z10.services

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import site.lynkco.xboxpad.z10.model.AuthTokenUtils
import site.lynkco.xboxpad.z10.model.XboxConsole
import site.lynkco.xboxpad.z10.model.XstsTokenData
import site.lynkco.xboxpad.z10.nativebridge.XboxPadNative
import java.util.UUID

object XboxHomeApi {
    private val httpClient: OkHttpClient = XboxAuthService.defaultHttpClient()
    private val JSON_MEDIA_TYPE = "application/json; charset=utf-8".toMediaType()

    private const val DEVICE_INFO_HEADER =
        """{"appInfo":{"env":{"clientAppId":"www.xbox.com","clientAppType":"browser","clientAppVersion":"26.1.97","clientSdkVersion":"10.3.7","httpEnvironment":"prod","sdkInstallId":""}},"dev":{"hw":{"make":"Microsoft","model":"unknown","sdktype":"web"},"os":{"name":"windows","ver":"22631.2715","platform":"desktop"},"displayInfo":{"dimensions":{"widthInPixels":1920,"heightInPixels":1080},"pixelDensity":{"dpiX":1,"dpiY":1}},"browser":{"browserName":"chrome","browserVersion":"130.0"}}}"""

    suspend fun fetchConsoles(baseUri: String, gsToken: String): List<XboxConsole> = withContext(Dispatchers.IO) {
        val trimmed = baseUri.trimEnd('/')
        val url = "$trimmed/v6/servers/home?mr=50"
        val req = Request.Builder()
            .url(url)
            .get()
            .header("Content-Type", "application/json")
            .header("X-MS-Device-Info", DEVICE_INFO_HEADER)
            .header("Authorization", "Bearer $gsToken")
            .build()

        httpClient.newCall(req).execute().use { resp ->
            val body = resp.body?.string().orEmpty()
            if (!resp.isSuccessful) {
                throw IllegalStateException("获取主机列表失败 (HTTP ${resp.code}): ${body.take(160)}")
            }
            val results = JSONObject(body).optJSONArray("results") ?: JSONArray()
            val out = mutableListOf<XboxConsole>()
            for (i in 0 until results.length()) {
                val item = results.optJSONObject(i) ?: continue
                val serverId = item.optString("serverId", "")
                if (serverId.isBlank()) continue
                out.add(
                    XboxConsole(
                        serverId = serverId,
                        deviceName = item.optString("deviceName", "Xbox").ifBlank { "Xbox" },
                        consoleType = item.optString("consoleType", ""),
                        powerState = item.optString("powerState", "Unknown"),
                        outOfHomeWarning = item.optBoolean("outOfHomeWarning", false)
                    )
                )
            }
            out
        }
    }

    fun sendLocalSmartGlassWakeUp(liveId: String): Int = XboxPadNative.wakeConsoleLan(liveId)

    suspend fun sendPowerCommand(
        consoleId: String,
        wakeUp: Boolean,
        webToken: XstsTokenData
    ) = withContext(Dispatchers.IO) {
        if (wakeUp) {
            sendLocalSmartGlassWakeUp(consoleId)
        }
        val payload = JSONObject()
            .put("destination", "Xbox")
            .put("type", "Power")
            .put("command", if (wakeUp) "WakeUp" else "TurnOff")
            .put("sessionId", UUID.randomUUID().toString())
            .put("sourceId", "com.microsoft.smartglass")
            .put("parameters", JSONArray())
            .put("linkedXboxId", consoleId)
            .toString()

        val req = Request.Builder()
            .url("https://xccs.xboxlive.com/commands")
            .post(payload.toRequestBody(JSON_MEDIA_TYPE))
            .header("Authorization", AuthTokenUtils.formatXblAuthHeader(webToken))
            .header("Accept-Language", "en-US")
            .header("skillplatform", "RemoteManagement")
            .header("x-xbl-contract-version", "4")
            .header("x-xbl-client-name", "XboxApp")
            .header("x-xbl-client-type", "UWA")
            .header("x-xbl-client-version", "39.39.22001.0")
            .build()

        httpClient.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) {
                val body = resp.body?.string().orEmpty()
                throw IllegalStateException("远程电源指令失败 (HTTP ${resp.code}): ${body.take(140)}")
            }
        }
    }

    suspend fun fetchGamertag(webToken: XstsTokenData): String = withContext(Dispatchers.IO) {
        if (webToken.xid.isBlank()) return@withContext ""
        val url = "https://profile.xboxlive.com/users/xuid(${webToken.xid})/profile/settings?settings=Gamertag"
        val req = Request.Builder()
            .url(url)
            .get()
            .header("Authorization", AuthTokenUtils.formatXblAuthHeader(webToken))
            .header("x-xbl-contract-version", "2")
            .build()
        runCatching {
            httpClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use ""
                val body = resp.body?.string().orEmpty()
                val users = JSONObject(body).optJSONArray("profileUsers") ?: return@use ""
                if (users.length() == 0) return@use ""
                val settings = users.optJSONObject(0)?.optJSONArray("settings") ?: return@use ""
                for (i in 0 until settings.length()) {
                    val s = settings.optJSONObject(i) ?: continue
                    if (s.optString("id") == "Gamertag") {
                        return@use s.optString("value", "")
                    }
                }
                ""
            }
        }.getOrDefault("")
    }
}
