package site.lynkco.xboxpad.z10.services

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import site.lynkco.xboxpad.z10.model.CloudGame

object XboxCloudApi {
    private val httpClient: OkHttpClient = XboxAuthService.defaultHttpClient()
    private val JSON_MEDIA_TYPE = "application/json; charset=utf-8".toMediaType()

    private data class V2TitleEntry(val titleId: String, val productId: String)
    private data class V2TitleFetchResult(val entries: List<V2TitleEntry>, val errorMessage: String)

    suspend fun fetchCloudGames(
        baseUri: String,
        gsToken: String,
        preferredLanguage: String,
        market: String = "US",
        forwardedIP: String = ""
    ): List<CloudGame> = withContext(Dispatchers.IO) {
        val trimmed = baseUri.trimEnd('/')
        val allRes = fetchV2Titles("$trimmed/v2/titles", gsToken, forwardedIP)
        val recentRes = fetchV2Titles("$trimmed/v2/titles/mru?mr=25", gsToken, forwardedIP)

        val recentSet = recentRes.entries.map { it.productId }.toSet()
        val titleIdByProduct = linkedMapOf<String, String>()
        val orderedProductIds = mutableListOf<String>()

        (recentRes.entries + allRes.entries).forEach { entry ->
            if (!titleIdByProduct.containsKey(entry.productId)) {
                titleIdByProduct[entry.productId] = entry.titleId
                orderedProductIds.add(entry.productId)
            }
        }

        val normalizedMarket = market.ifBlank { "US" }.uppercase()
        if (orderedProductIds.isEmpty()) {
            val publicIds = fetchPublicCloudProductIds(normalizedMarket)
            if (publicIds.isNotEmpty()) {
                orderedProductIds.addAll(publicIds)
            } else if (allRes.errorMessage.isNotBlank()) {
                throw IllegalStateException(allRes.errorMessage)
            } else {
                throw IllegalStateException("未获取到云游戏列表，请切换日本 / 韩国 / 美国节点后刷新")
            }
        }

        val catalogLang = if (preferredLanguage.lowercase().contains("zh")) "zh-TW" else "en-US"
        val chunks = orderedProductIds.chunked(100)
        val allGames = mutableListOf<CloudGame>()
        val seen = mutableSetOf<String>()

        coroutineScope {
            chunks.chunked(4).forEach { batch ->
                val results = batch.map { chunk ->
                    async(Dispatchers.IO) {
                        fetchCatalogChunk(chunk, titleIdByProduct, recentSet, catalogLang, normalizedMarket)
                    }
                }.awaitAll()
                results.forEach { list ->
                    list.forEach { game ->
                        if (seen.add(game.productId)) {
                            allGames.add(game)
                        }
                    }
                }
            }
        }

        if (allGames.isEmpty()) {
            throw IllegalStateException("未获取到云游戏列表，请切换日本 / 韩国 / 美国节点后刷新")
        }

        allGames.sortedWith(compareByDescending<CloudGame> { it.isRecent }.thenBy { it.title.lowercase() })
    }

    private fun fetchV2Titles(url: String, gsToken: String, forwardedIP: String): V2TitleFetchResult {
        val reqBuilder = Request.Builder()
            .url(url)
            .get()
            .header("Accept", "application/json")
            .header("Content-Type", "application/json")
            .header("Authorization", "Bearer $gsToken")
        if (forwardedIP.isNotBlank()) {
            reqBuilder.header("X-Forwarded-For", forwardedIP)
        }
        return try {
            httpClient.newCall(reqBuilder.build()).execute().use { resp ->
                val body = resp.body?.string().orEmpty()
                if (!resp.isSuccessful) {
                    return@use V2TitleFetchResult(
                        emptyList(),
                        "云游戏库请求失败 (HTTP ${resp.code}): ${body.take(140)}"
                    )
                }
                val rawItems = mutableListOf<JSONObject>()
                val trimmed = body.trim()
                if (trimmed.startsWith("[")) {
                    val arr = JSONArray(trimmed)
                    for (i in 0 until arr.length()) {
                        arr.optJSONObject(i)?.let { rawItems.add(it) }
                    }
                } else if (trimmed.startsWith("{")) {
                    val arr = JSONObject(trimmed).optJSONArray("results")
                    if (arr != null) {
                        for (i in 0 until arr.length()) {
                            arr.optJSONObject(i)?.let { rawItems.add(it) }
                        }
                    }
                }

                val entries = rawItems.mapNotNull { item ->
                    val titleId = item.optString("titleId", "")
                    val details = item.optJSONObject("details")
                    val productId = details?.optString("productId", "").orEmpty()
                        .ifBlank { item.optString("productId", "") }
                    if (titleId.isNotBlank() && productId.isNotBlank()) {
                        V2TitleEntry(titleId, productId)
                    } else {
                        null
                    }
                }
                V2TitleFetchResult(entries, "")
            }
        } catch (e: Exception) {
            V2TitleFetchResult(emptyList(), e.message ?: "网络请求异常")
        }
    }

    private fun fetchPublicCloudProductIds(market: String): List<String> {
        val url = "https://catalog.gamepass.com/sigls/v2?id=29a81209-df6f-41fd-a528-2ae6b91f719c&language=en-us&market=$market"
        val req = Request.Builder().url(url).get().build()
        return runCatching {
            httpClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use emptyList()
                val arr = JSONArray(resp.body?.string().orEmpty())
                val out = mutableListOf<String>()
                for (i in 0 until arr.length()) {
                    val id = arr.optJSONObject(i)?.optString("id", "").orEmpty()
                    if (id.isNotBlank()) out.add(id)
                }
                out
            }
        }.getOrDefault(emptyList())
    }

    private fun fetchCatalogChunk(
        productIds: List<String>,
        titleIdByProduct: Map<String, String>,
        recentProductIds: Set<String>,
        language: String,
        market: String
    ): List<CloudGame> {
        if (productIds.isEmpty()) return emptyList()
        val url = "https://catalog.gamepass.com/v3/products?market=$market&language=$language&hydration=RemoteLowJade0"
        val bodyJson = JSONObject().put("Products", JSONArray(productIds)).toString()
        val req = Request.Builder()
            .url(url)
            .post(bodyJson.toRequestBody(JSON_MEDIA_TYPE))
            .header("Accept", "application/json")
            .header("ms-cv", "0")
            .header("calling-app-name", "Xbox Cloud Gaming Web")
            .header("calling-app-version", "24.17.63")
            .build()

        return runCatching {
            httpClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use emptyList()
                val products = JSONObject(resp.body?.string().orEmpty()).optJSONObject("Products")
                    ?: return@use emptyList()
                val out = mutableListOf<CloudGame>()
                val keys = products.keys()
                while (keys.hasNext()) {
                    val productId = keys.next()
                    val info = products.optJSONObject(productId) ?: continue
                    val titleId = titleIdByProduct[productId]
                        ?: info.optString("XCloudTitleId", "").ifBlank { info.optString("XboxTitleId", "") }
                    if (titleId.isBlank()) continue
                    val title = info.optString("ProductTitle", titleId).ifBlank { titleId }
                    val publisher = info.optString("PublisherName", "")
                    val tileRaw = info.optJSONObject("Image_Tile")?.optString("URL", "").orEmpty()
                        .ifBlank { info.optJSONObject("Image_Hero")?.optString("URL", "").orEmpty() }
                    val posterRaw = info.optJSONObject("Image_Poster")?.optString("URL", "").orEmpty()
                        .ifBlank { tileRaw }
                    out.add(
                        CloudGame(
                            productId = productId,
                            titleId = titleId,
                            title = title,
                            publisher = publisher,
                            tileImageUrl = normalizeImageUrl(tileRaw, 260, 260),
                            posterImageUrl = normalizeImageUrl(posterRaw, 260, 360),
                            isRecent = recentProductIds.contains(productId)
                        )
                    )
                }
                out
            }
        }.getOrDefault(emptyList())
    }

    private fun normalizeImageUrl(raw: String, width: Int, height: Int): String {
        if (raw.isBlank()) return ""
        var url = when {
            raw.startsWith("//") -> "https:$raw"
            !raw.startsWith("http://") && !raw.startsWith("https://") -> "https://$raw"
            else -> raw
        }
        if (url.contains("store-images.s-microsoft.com") && !url.contains("?")) {
            url = "$url?w=$width&h=$height&q=75&format=jpg"
        }
        return url
    }
}
