package site.lynkco.xboxpad.z10.services

import android.util.Log
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import okhttp3.FormBody
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import site.lynkco.xboxpad.z10.model.AuthSessionSnapshot
import site.lynkco.xboxpad.z10.model.AuthTokenUtils
import site.lynkco.xboxpad.z10.model.DeviceCodeInfo
import site.lynkco.xboxpad.z10.model.OAuthUserToken
import site.lynkco.xboxpad.z10.model.StreamingRegion
import site.lynkco.xboxpad.z10.model.StreamingTokenBundle
import site.lynkco.xboxpad.z10.model.XstsTokenData
import site.lynkco.xboxpad.z10.storage.AppStore
import java.time.Instant
import java.util.concurrent.TimeUnit

class XboxAuthService(
    private val store: AppStore,
    private val httpClient: OkHttpClient = defaultHttpClient()
) {
    @Volatile
    private var cachedUserToken: OAuthUserToken? = store.loadOAuthToken()

    @Volatile
    private var cachedXblUserToken: XstsTokenData? = null

    @Volatile
    private var cachedSnapshot: AuthSessionSnapshot? = store.loadSessionSnapshot()

    @Volatile
    private var pollingCancelled: Boolean = false

    @Volatile
    var lastCloudAuthError: String = ""
        private set

    fun hasCachedLogin(): Boolean = !cachedUserToken?.refreshToken.isNullOrBlank()

    fun cancelDeviceCodePolling() {
        pollingCancelled = true
    }

    fun logout() {
        pollingCancelled = true
        cachedUserToken = null
        cachedXblUserToken = null
        cachedSnapshot = null
        lastCloudAuthError = ""
        store.clearCredentials()
    }

    suspend fun requestDeviceCode(forceRegionIP: String = ""): DeviceCodeInfo = withContext(Dispatchers.IO) {
        val form = FormBody.Builder()
            .add("client_id", XBOX_CLIENT_ID)
            .add("scope", XBOX_SCOPE)
            .build()
        val resp = sendPost(
            url = "https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode",
            body = form,
            extraHeaders = mapOf("Cache-Control" to "no-store, must-revalidate, no-cache"),
            forceRegionIP = forceRegionIP
        )
        if (resp.code !in 200..299) {
            throw IllegalStateException("设备码请求失败 (HTTP ${resp.code}): ${resp.body.take(180)}")
        }
        val json = JSONObject(resp.body)
        val deviceCode = json.optString("device_code", "")
        val userCode = json.optString("user_code", "")
        val verificationUri = json.optString("verification_uri", "https://www.microsoft.com/link")
            .ifBlank { "https://www.microsoft.com/link" }
        if (deviceCode.isBlank() || userCode.isBlank()) {
            throw IllegalStateException("未获取到微软设备登录码，请检查网络后重试")
        }
        DeviceCodeInfo(
            deviceCode = deviceCode,
            userCode = userCode,
            verificationUri = verificationUri,
            expiresIn = json.optInt("expires_in", 900),
            interval = json.optInt("interval", 5).coerceAtLeast(2),
            message = json.optString("message", "")
        )
    }

    suspend fun pollForDeviceCodeToken(
        info: DeviceCodeInfo,
        forceRegionIP: String = ""
    ): OAuthUserToken = withContext(Dispatchers.IO) {
        pollingCancelled = false
        val deadlineMs = System.currentTimeMillis() + info.expiresIn * 1000L
        var pollIntervalMs = info.interval.coerceAtLeast(2) * 1000L

        while (System.currentTimeMillis() < deadlineMs) {
            if (pollingCancelled) {
                throw IllegalStateException("已取消登录")
            }
            val form = FormBody.Builder()
                .add("grant_type", "urn:ietf:params:oauth:grant-type:device_code")
                .add("client_id", XBOX_CLIENT_ID)
                .add("device_code", info.deviceCode)
                .build()
            val resp = sendPost(
                url = "https://login.microsoftonline.com/consumers/oauth2/v2.0/token",
                body = form,
                extraHeaders = emptyMap(),
                forceRegionIP = forceRegionIP
            )
            val json = runCatching { JSONObject(resp.body) }.getOrNull()
            if (resp.code in 200..299 && json != null) {
                val accessToken = json.optString("access_token", "")
                val refreshToken = json.optString("refresh_token", "")
                if (accessToken.isNotBlank() && refreshToken.isNotBlank()) {
                    val expiresIn = json.optInt("expires_in", 3600)
                    val token = OAuthUserToken(
                        accessToken = accessToken,
                        refreshToken = refreshToken,
                        scope = json.optString("scope", XBOX_SCOPE),
                        expiresAtMs = System.currentTimeMillis() + expiresIn * 1000L
                    )
                    importUserToken(token)
                    return@withContext token
                }
            }

            val errCode = json?.optString("error", "").orEmpty()
            when (errCode) {
                "authorization_pending" -> Unit
                "slow_down" -> pollIntervalMs += 2000L
                "expired_token" -> throw IllegalStateException("设备登录码已过期，请重新获取")
                "access_denied" -> throw IllegalStateException("登录授权已被取消")
                else -> if (errCode.isNotBlank()) {
                    val desc = json?.optString("error_description", errCode).orEmpty()
                    throw IllegalStateException("认证失败 (HTTP ${resp.code}): $desc")
                }
            }
            delay(pollIntervalMs)
        }
        throw IllegalStateException("设备登录码已过期，请重新获取")
    }

    private fun importUserToken(token: OAuthUserToken) {
        cachedUserToken = token
        cachedXblUserToken = null
        cachedSnapshot = null
        store.saveSessionSnapshot(null)
        store.saveOAuthToken(token)
    }

    suspend fun getValidSessionSnapshot(
        forceRefresh: Boolean = false,
        forceRegionIP: String = "",
        requireCloud: Boolean = false
    ): AuthSessionSnapshot = withContext(Dispatchers.IO) {
        val current = cachedSnapshot
        if (
            !forceRefresh &&
            current != null &&
            AuthTokenUtils.isStreamingBundleValid(current.xHomeToken) &&
            AuthTokenUtils.isXstsTokenValid(current.webToken) &&
            (!requireCloud || AuthTokenUtils.isStreamingBundleValid(current.xCloudToken))
        ) {
            return@withContext current
        }

        val xblUser = authenticateXboxUser(forceRegionIP)
        val webToken = authorizeXsts(xblUser.token, "http://xboxlive.com", forceRegionIP)
        val gssvToken = authorizeXsts(xblUser.token, "http://gssv.xboxlive.com/", forceRegionIP)

        val xHomeToken = fetchStreamingToken(gssvToken.token, "xhome", forceRegionIP)
        val xCloudToken = fetchCloudTokenWithFallback(gssvToken.token, forceRegionIP)

        val snapshot = AuthSessionSnapshot(
            xHomeToken = xHomeToken,
            xCloudToken = xCloudToken,
            webToken = webToken
        )
        cachedSnapshot = snapshot
        store.saveSessionSnapshot(snapshot)
        snapshot
    }

    suspend fun fetchConnectTransferToken(forceRegionIP: String = ""): String = withContext(Dispatchers.IO) {
        getOrRefreshUserToken(forceRegionIP)
        val refresh = cachedUserToken?.refreshToken.orEmpty()
        if (refresh.isBlank()) {
            throw IllegalStateException("未找到微软登录凭证，请重新登录")
        }
        val form = FormBody.Builder()
            .add("client_id", XBOX_CLIENT_ID)
            .add("scope", TRANSFER_SCOPE)
            .add("grant_type", "refresh_token")
            .add("refresh_token", refresh)
            .build()
        val resp = sendPost(
            url = "https://login.live.com/oauth20_token.srf",
            body = form,
            extraHeaders = mapOf("Cache-Control" to "no-store, must-revalidate, no-cache"),
            forceRegionIP = forceRegionIP
        )
        if (resp.code !in 200..299) {
            throw IllegalStateException("获取连接令牌 LPT 失败 (HTTP ${resp.code})")
        }
        val lpt = JSONObject(resp.body).optString("access_token", "")
        if (lpt.isBlank()) {
            throw IllegalStateException("获取 Xbox 串流连接授权令牌 (LPT) 失败")
        }
        lpt
    }

    private fun fetchCloudTokenWithFallback(
        gssvToken: String,
        preferredRegionIP: String
    ): StreamingTokenBundle? {
        lastCloudAuthError = ""
        val candidateIPs = if (preferredRegionIP.isBlank()) {
            listOf("", "133.130.100.1", "211.233.10.1", "4.2.2.2")
        } else {
            listOf(preferredRegionIP)
        }
        val offerings = listOf("xgpuweb", "xgpuwebf2p")
        var lastErr = ""
        for (offering in offerings) {
            for (ip in candidateIPs) {
                try {
                    val bundle = fetchStreamingToken(gssvToken, offering, ip)
                    if (bundle.regions.isNotEmpty() || bundle.gsToken.isNotBlank()) {
                        lastCloudAuthError = ""
                        return bundle
                    }
                } catch (e: Exception) {
                    lastErr = e.message ?: e.javaClass.simpleName
                }
            }
        }
        lastCloudAuthError = lastErr
        return null
    }

    private fun getOrRefreshUserToken(forceRegionIP: String): String {
        if (cachedUserToken == null) {
            cachedUserToken = store.loadOAuthToken()
        }
        val existing = cachedUserToken
        if (existing != null && AuthTokenUtils.isOAuthTokenValid(existing)) {
            return existing.accessToken
        }
        return refreshUserToken(forceRegionIP).accessToken
    }

    private fun refreshUserToken(forceRegionIP: String): OAuthUserToken {
        val current = cachedUserToken
        if (current == null || current.refreshToken.isBlank()) {
            throw IllegalStateException("未找到微软登录凭证，请重新登录")
        }
        val form = FormBody.Builder()
            .add("client_id", XBOX_CLIENT_ID)
            .add("grant_type", "refresh_token")
            .add("refresh_token", current.refreshToken)
            .add("scope", XBOX_SCOPE)
            .build()
        val resp = sendPost(
            url = "https://login.microsoftonline.com/consumers/oauth2/v2.0/token",
            body = form,
            extraHeaders = mapOf("Cache-Control" to "no-store, must-revalidate, no-cache"),
            forceRegionIP = forceRegionIP
        )
        if (resp.code !in 200..299) {
            throw IllegalStateException("刷新微软令牌失败 (HTTP ${resp.code})")
        }
        val json = JSONObject(resp.body)
        val accessToken = json.optString("access_token", "")
        if (accessToken.isBlank()) {
            throw IllegalStateException("刷新微软令牌失败：响应缺少 access_token")
        }
        val nextRefresh = json.optString("refresh_token", "").ifBlank { current.refreshToken }
        val expiresIn = json.optInt("expires_in", 3600)
        val refreshed = OAuthUserToken(
            accessToken = accessToken,
            refreshToken = nextRefresh,
            scope = json.optString("scope", XBOX_SCOPE),
            expiresAtMs = System.currentTimeMillis() + expiresIn * 1000L
        )
        cachedUserToken = refreshed
        store.saveOAuthToken(refreshed)
        return refreshed
    }

    private fun authenticateXboxUser(forceRegionIP: String): XstsTokenData {
        val cached = cachedXblUserToken
        if (cached != null && AuthTokenUtils.isXstsTokenValid(cached)) {
            return cached
        }
        val accessToken = getOrRefreshUserToken(forceRegionIP)
        val payload = JSONObject()
            .put(
                "Properties",
                JSONObject()
                    .put("AuthMethod", "RPS")
                    .put("RpsTicket", "d=$accessToken")
                    .put("SiteName", "user.auth.xboxlive.com")
            )
            .put("RelyingParty", "http://auth.xboxlive.com")
            .put("TokenType", "JWT")
            .toString()

        val resp = sendJsonPost(
            url = "https://user.auth.xboxlive.com/user/authenticate",
            jsonBody = payload,
            extraHeaders = mapOf(
                "x-xbl-contract-version" to "1",
                "Cache-Control" to "no-cache",
                "Origin" to "https://www.xbox.com",
                "Referer" to "https://www.xbox.com/"
            ),
            forceRegionIP = forceRegionIP
        )
        val token = parseXstsToken(resp.body)
        cachedXblUserToken = token
        return token
    }

    private fun authorizeXsts(
        xblUserToken: String,
        relyingParty: String,
        forceRegionIP: String
    ): XstsTokenData {
        val payload = JSONObject()
            .put(
                "Properties",
                JSONObject()
                    .put("SandboxId", "RETAIL")
                    .put("UserTokens", JSONArray().put(xblUserToken))
            )
            .put("RelyingParty", relyingParty)
            .put("TokenType", "JWT")
            .toString()

        val resp = sendJsonPost(
            url = "https://xsts.auth.xboxlive.com/xsts/authorize",
            jsonBody = payload,
            extraHeaders = mapOf(
                "x-xbl-contract-version" to "1",
                "Cache-Control" to "no-cache",
                "Origin" to "https://www.xbox.com",
                "Referer" to "https://www.xbox.com/",
                "Accept" to "*/*",
                "ms-cv" to "0",
                "User-Agent" to CHROME_UA
            ),
            forceRegionIP = forceRegionIP
        )
        return parseXstsToken(resp.body)
    }

    private fun fetchStreamingToken(
        gssvToken: String,
        offering: String,
        forceRegionIP: String
    ): StreamingTokenBundle {
        val payload = JSONObject()
            .put("token", gssvToken)
            .put("offeringId", offering)
            .toString()

        val resp = sendJsonPost(
            url = "https://$offering.gssv-play-prod.xboxlive.com/v2/login/user",
            jsonBody = payload,
            extraHeaders = mapOf(
                "Cache-Control" to "no-store, must-revalidate, no-cache",
                "x-gssv-client" to "XboxComBrowser"
            ),
            forceRegionIP = forceRegionIP
        )
        val json = JSONObject(resp.body)
        val gsToken = json.optString("gsToken", "")
        if (gsToken.isBlank()) {
            throw IllegalStateException("未获取到 $offering 串流凭证")
        }
        val market = json.optString("market", "US").ifBlank { "US" }
        val duration = json.optInt("durationInSeconds", 14400)
        val regions = mutableListOf<StreamingRegion>()
        val rawRegions = json.optJSONObject("offeringSettings")?.optJSONArray("regions")
        if (rawRegions != null) {
            for (i in 0 until rawRegions.length()) {
                val item = rawRegions.optJSONObject(i) ?: continue
                val name = item.optString("name", "")
                val baseUri = item.optString("baseUri", "")
                if (name.isNotBlank() && baseUri.isNotBlank()) {
                    regions.add(StreamingRegion(name, baseUri, item.optBoolean("isDefault", false)))
                }
            }
        }
        return StreamingTokenBundle(
            gsToken = gsToken,
            market = market,
            durationInSeconds = duration,
            createdAtMs = System.currentTimeMillis(),
            regions = regions,
            offering = offering,
            resolvedRegionIP = forceRegionIP
        )
    }

    private fun parseXstsToken(body: String): XstsTokenData {
        val json = JSONObject(body)
        val token = json.optString("Token", "")
        if (token.isBlank()) {
            throw IllegalStateException("XSTS 授权返回缺少 Token")
        }
        var uhs = ""
        var xid = ""
        val xui = json.optJSONObject("DisplayClaims")?.optJSONArray("xui")
        if (xui != null && xui.length() > 0) {
            val first = xui.optJSONObject(0)
            if (first != null) {
                uhs = first.optString("uhs", "")
                xid = first.optString("xid", "")
            }
        }
        var notAfterMs = 0L
        val notAfterStr = json.optString("NotAfter", "")
        if (notAfterStr.isNotBlank()) {
            notAfterMs = runCatching { Instant.parse(notAfterStr).toEpochMilli() }.getOrDefault(0L)
        }
        return XstsTokenData(token = token, uhs = uhs, xid = xid, notAfterMs = notAfterMs)
    }

    private data class HttpResult(val code: Int, val body: String)

    private fun sendJsonPost(
        url: String,
        jsonBody: String,
        extraHeaders: Map<String, String>,
        forceRegionIP: String
    ): HttpResult {
        val res = sendPost(
            url = url,
            body = jsonBody.toRequestBody(JSON_MEDIA_TYPE),
            extraHeaders = extraHeaders,
            forceRegionIP = forceRegionIP
        )
        if (res.code !in 200..299) {
            throw IllegalStateException("认证请求失败 (HTTP ${res.code}): ${res.body.take(180)}")
        }
        return res
    }

    private fun sendPost(
        url: String,
        body: okhttp3.RequestBody,
        extraHeaders: Map<String, String>,
        forceRegionIP: String
    ): HttpResult {
        val reqBuilder = Request.Builder()
            .url(url)
            .post(body)
        extraHeaders.forEach { (k, v) -> reqBuilder.header(k, v) }
        if (forceRegionIP.isNotBlank()) {
            reqBuilder.header("X-Forwarded-For", forceRegionIP)
        }
        return try {
            httpClient.newCall(reqBuilder.build()).execute().use { resp ->
                HttpResult(resp.code, resp.body?.string().orEmpty())
            }
        } catch (e: Exception) {
            Log.e(TAG, "HTTP POST $url failed: ${e.message}")
            throw IllegalStateException(e.message ?: "网络请求异常", e)
        }
    }

    companion object {
        private const val TAG = "XboxAuthSvc"
        const val XBOX_CLIENT_ID = "1f907974-e22b-4810-a9de-d9647380c97e"
        const val XBOX_SCOPE = "xboxlive.signin openid profile offline_access"
        const val TRANSFER_SCOPE =
            "service::http://Passport.NET/purpose::PURPOSE_XBOX_CLOUD_CONSOLE_TRANSFER_TOKEN"
        private const val CHROME_UA =
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        private val JSON_MEDIA_TYPE = "application/json; charset=utf-8".toMediaType()

        fun defaultHttpClient(): OkHttpClient = OkHttpClient.Builder()
            .connectTimeout(18, TimeUnit.SECONDS)
            .readTimeout(25, TimeUnit.SECONDS)
            .writeTimeout(18, TimeUnit.SECONDS)
            .build()
    }
}
