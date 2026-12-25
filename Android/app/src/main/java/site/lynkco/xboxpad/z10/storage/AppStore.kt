package site.lynkco.xboxpad.z10.storage

import android.content.Context
import android.content.SharedPreferences
import org.json.JSONArray
import org.json.JSONObject
import site.lynkco.xboxpad.z10.model.AppSettings
import site.lynkco.xboxpad.z10.model.AuthSessionSnapshot
import site.lynkco.xboxpad.z10.model.NetworkStackMode
import site.lynkco.xboxpad.z10.model.OAuthUserToken
import site.lynkco.xboxpad.z10.model.StreamResolution
import site.lynkco.xboxpad.z10.model.StreamingRegion
import site.lynkco.xboxpad.z10.model.StreamingTokenBundle
import site.lynkco.xboxpad.z10.model.XstsTokenData

class AppStore(context: Context) {
    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun loadOAuthToken(): OAuthUserToken? {
        val raw = prefs.getString(KEY_OAUTH_TOKEN, null) ?: return null
        return try {
            val obj = JSONObject(raw)
            val access = obj.optString("accessToken", "")
            val refresh = obj.optString("refreshToken", "")
            if (refresh.isBlank()) return null
            OAuthUserToken(
                accessToken = access,
                refreshToken = refresh,
                scope = obj.optString("scope", ""),
                expiresAtMs = obj.optLong("expiresAtMs", 0L)
            )
        } catch (_: Exception) {
            null
        }
    }

    fun saveOAuthToken(token: OAuthUserToken?) {
        if (token == null) {
            prefs.edit().remove(KEY_OAUTH_TOKEN).apply()
            return
        }
        val obj = JSONObject()
            .put("accessToken", token.accessToken)
            .put("refreshToken", token.refreshToken)
            .put("scope", token.scope)
            .put("expiresAtMs", token.expiresAtMs)
        prefs.edit().putString(KEY_OAUTH_TOKEN, obj.toString()).apply()
    }

    fun loadSessionSnapshot(): AuthSessionSnapshot? {
        val raw = prefs.getString(KEY_SESSION_SNAPSHOT, null) ?: return null
        return try {
            val obj = JSONObject(raw)
            val home = parseBundle(obj.optJSONObject("xHomeToken")) ?: return null
            val cloud = parseBundle(obj.optJSONObject("xCloudToken"))
            val web = parseXsts(obj.optJSONObject("webToken")) ?: return null
            AuthSessionSnapshot(home, cloud, web)
        } catch (_: Exception) {
            null
        }
    }

    fun saveSessionSnapshot(snapshot: AuthSessionSnapshot?) {
        if (snapshot == null) {
            prefs.edit().remove(KEY_SESSION_SNAPSHOT).apply()
            return
        }
        val obj = JSONObject()
            .put("xHomeToken", serializeBundle(snapshot.xHomeToken))
            .put("webToken", serializeXsts(snapshot.webToken))
        if (snapshot.xCloudToken != null) {
            obj.put("xCloudToken", serializeBundle(snapshot.xCloudToken))
        }
        prefs.edit().putString(KEY_SESSION_SNAPSHOT, obj.toString()).apply()
    }

    fun loadGamertag(): String = prefs.getString(KEY_GAMERTAG, "").orEmpty()

    fun saveGamertag(tag: String) {
        prefs.edit().putString(KEY_GAMERTAG, tag).apply()
    }

    fun clearCredentials() {
        prefs.edit()
            .remove(KEY_OAUTH_TOKEN)
            .remove(KEY_SESSION_SNAPSHOT)
            .remove(KEY_GAMERTAG)
            .apply()
    }

    fun loadSettings(): AppSettings {
        val raw = prefs.getString(KEY_SETTINGS, null) ?: return AppSettings()
        return try {
            val obj = JSONObject(raw)
            val favs = mutableSetOf<String>()
            val favArr = obj.optJSONArray("favoriteGameIds")
            if (favArr != null) {
                for (i in 0 until favArr.length()) {
                    val id = favArr.optString(i, "")
                    if (id.isNotBlank()) favs.add(id)
                }
            }
            AppSettings(
                resolution = obj.optInt("resolution", StreamResolution.P1080_HQ),
                maxBitrateMbps = obj.optInt("maxBitrateMbps", 24).coerceIn(4, 60),
                maxVideoDelayMs = obj.optInt("maxVideoDelayMs", 80).coerceIn(60, 220),
                networkMode = obj.optInt("networkMode", NetworkStackMode.AUTO),
                stereoAudio = obj.optBoolean("stereoAudio", true),
                preferredLanguage = obj.optString("preferredLanguage", "zh-CN"),
                forceRegionIP = obj.optString("forceRegionIP", ""),
                selectedHomeRegion = obj.optString("selectedHomeRegion", ""),
                selectedCloudRegion = obj.optString("selectedCloudRegion", ""),
                useBuiltInRelay = obj.optBoolean("useBuiltInRelay", true),
                customIceUrl = obj.optString("customIceUrl", ""),
                customIceUser = obj.optString("customIceUser", ""),
                customIcePass = obj.optString("customIcePass", ""),
                swapNintendoButtons = obj.optBoolean("swapNintendoButtons", false),
                comboNexusEnabled = obj.optBoolean("comboNexusEnabled", true),
                showVirtualGamepad = obj.optBoolean("showVirtualGamepad", false),
                showStatsOverlay = obj.optBoolean("showStatsOverlay", true),
                hapticsEnabled = obj.optBoolean("hapticsEnabled", true),
                stickDeadzone = obj.optDouble("stickDeadzone", 0.06).toFloat().coerceIn(0f, 0.25f),
                favoriteGameIds = favs
            )
        } catch (_: Exception) {
            AppSettings()
        }
    }

    fun saveSettings(settings: AppSettings) {
        val favArr = JSONArray()
        settings.favoriteGameIds.forEach { favArr.put(it) }
        val obj = JSONObject()
            .put("resolution", settings.resolution)
            .put("maxBitrateMbps", settings.maxBitrateMbps)
            .put("maxVideoDelayMs", settings.maxVideoDelayMs)
            .put("networkMode", settings.networkMode)
            .put("stereoAudio", settings.stereoAudio)
            .put("preferredLanguage", settings.preferredLanguage)
            .put("forceRegionIP", settings.forceRegionIP)
            .put("selectedHomeRegion", settings.selectedHomeRegion)
            .put("selectedCloudRegion", settings.selectedCloudRegion)
            .put("useBuiltInRelay", settings.useBuiltInRelay)
            .put("customIceUrl", settings.customIceUrl)
            .put("customIceUser", settings.customIceUser)
            .put("customIcePass", settings.customIcePass)
            .put("swapNintendoButtons", settings.swapNintendoButtons)
            .put("comboNexusEnabled", settings.comboNexusEnabled)
            .put("showVirtualGamepad", settings.showVirtualGamepad)
            .put("showStatsOverlay", settings.showStatsOverlay)
            .put("hapticsEnabled", settings.hapticsEnabled)
            .put("stickDeadzone", settings.stickDeadzone.toDouble())
            .put("favoriteGameIds", favArr)
        prefs.edit().putString(KEY_SETTINGS, obj.toString()).apply()
    }

    private fun serializeBundle(b: StreamingTokenBundle): JSONObject {
        val regArr = JSONArray()
        b.regions.forEach { r ->
            regArr.put(
                JSONObject()
                    .put("name", r.name)
                    .put("baseUri", r.baseUri)
                    .put("isDefault", r.isDefault)
            )
        }
        return JSONObject()
            .put("gsToken", b.gsToken)
            .put("market", b.market)
            .put("durationInSeconds", b.durationInSeconds)
            .put("createdAtMs", b.createdAtMs)
            .put("regions", regArr)
            .put("offering", b.offering)
            .put("resolvedRegionIP", b.resolvedRegionIP)
    }

    private fun parseBundle(obj: JSONObject?): StreamingTokenBundle? {
        if (obj == null) return null
        val gsToken = obj.optString("gsToken", "")
        if (gsToken.isBlank()) return null
        val regions = mutableListOf<StreamingRegion>()
        val arr = obj.optJSONArray("regions")
        if (arr != null) {
            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                val name = item.optString("name", "")
                val uri = item.optString("baseUri", "")
                if (name.isNotBlank() && uri.isNotBlank()) {
                    regions.add(StreamingRegion(name, uri, item.optBoolean("isDefault", false)))
                }
            }
        }
        return StreamingTokenBundle(
            gsToken = gsToken,
            market = obj.optString("market", "US"),
            durationInSeconds = obj.optInt("durationInSeconds", 14400),
            createdAtMs = obj.optLong("createdAtMs", 0L),
            regions = regions,
            offering = obj.optString("offering", ""),
            resolvedRegionIP = obj.optString("resolvedRegionIP", "")
        )
    }

    private fun serializeXsts(t: XstsTokenData): JSONObject =
        JSONObject()
            .put("token", t.token)
            .put("uhs", t.uhs)
            .put("xid", t.xid)
            .put("notAfterMs", t.notAfterMs)

    private fun parseXsts(obj: JSONObject?): XstsTokenData? {
        if (obj == null) return null
        val token = obj.optString("token", "")
        if (token.isBlank()) return null
        return XstsTokenData(
            token = token,
            uhs = obj.optString("uhs", ""),
            xid = obj.optString("xid", ""),
            notAfterMs = obj.optLong("notAfterMs", 0L)
        )
    }

    companion object {
        private const val PREFS_NAME = "xboxpad_z10_store"
        private const val KEY_OAUTH_TOKEN = "oauth_token"
        private const val KEY_SESSION_SNAPSHOT = "session_snapshot"
        private const val KEY_GAMERTAG = "gamertag"
        private const val KEY_SETTINGS = "app_settings"
    }
}
