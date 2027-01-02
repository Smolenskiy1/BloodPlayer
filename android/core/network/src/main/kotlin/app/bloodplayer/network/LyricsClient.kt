package app.bloodplayer.network

import android.content.Context
import java.io.File
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.OkHttpClient
import okhttp3.Request

@Serializable
data class LyricsLine(
    val timeMs: Long,
    val text: String,
)

@Serializable
data class LyricsResult(
    val syncedLines: List<LyricsLine> = emptyList(),
    val plainText: String? = null,
) {
    val hasSynced: Boolean get() = syncedLines.isNotEmpty()
    val isEmpty: Boolean get() = syncedLines.isEmpty() && plainText.isNullOrBlank()
}

/**
 * Клиент LRCLIB с очисткой названий, каскадным поиском и постоянным офлайн-кэшем
 * в `filesDir/lyrics_cache` (не затирается кнопкой «Очистить кэш»).
 *
 * Загружается только по явному открытию панели текста в плеере.
 */
class LyricsClient(context: Context) {

    private val baseUrl = "https://lrclib.net"
    private val cacheDir = File(context.applicationContext.filesDir, "lyrics_cache").apply { mkdirs() }

    private val json = Json {
        ignoreUnknownKeys = true
        isLenient = true
    }

    private val client = OkHttpClient.Builder()
        .connectTimeout(12, TimeUnit.SECONDS)
        .readTimeout(12, TimeUnit.SECONDS)
        .build()

    suspend fun fetchLyrics(
        rawTitle: String,
        rawArtist: String,
        offlineOnly: Boolean = false,
        ymLyricsProvider: (suspend () -> String?)? = null,
    ): LyricsResult? = withContext(Dispatchers.IO) {
        val (cleanArtist, cleanTitle) = cleanMetadata(rawTitle, rawArtist)
        if (cleanTitle.isBlank()) return@withContext null
        val primaryArtist = extractPrimaryArtist(cleanArtist)

        // 1. Мгновенный хит из локального диска
        loadCached(cleanArtist, cleanTitle)?.let { return@withContext it }
        if (primaryArtist != cleanArtist) {
            loadCached(primaryArtist, cleanTitle)?.let { return@withContext it }
        }
        if (offlineOnly) return@withContext null

        // 2. Яндекс Музыка (если передан провайдер и модуль включён)
        if (ymLyricsProvider != null) {
            val rawYm = runCatching { ymLyricsProvider() }.getOrNull()
            if (!rawYm.isNullOrBlank()) {
                val lines = parseLrc(rawYm)
                val ymResult = if (lines.isNotEmpty()) {
                    LyricsResult(syncedLines = lines, plainText = null)
                } else {
                    LyricsResult(syncedLines = emptyList(), plainText = rawYm.trim())
                }
                if (!ymResult.isEmpty) {
                    saveCached(ymResult, cleanArtist, cleanTitle)
                    if (primaryArtist != cleanArtist) {
                        saveCached(ymResult, primaryArtist, cleanTitle)
                    }
                    return@withContext ymResult
                }
            }
        }

        // 3. Каскад запросов LRCLIB: /api/get -> /api/search
        val urls = buildCascadeUrls(cleanArtist, primaryArtist, cleanTitle)
        var fallbackPlain: String? = null

        for (url in urls) {
            val result = fetchUrl(url) ?: continue
            if (result.hasSynced) {
                saveCached(result, cleanArtist, cleanTitle)
                if (primaryArtist != cleanArtist) {
                    saveCached(result, primaryArtist, cleanTitle)
                }
                return@withContext result
            }
            if (fallbackPlain == null && !result.plainText.isNullOrBlank()) {
                fallbackPlain = result.plainText
            }
        }

        fallbackPlain?.let { plain ->
            val plainResult = LyricsResult(syncedLines = emptyList(), plainText = plain)
            saveCached(plainResult, cleanArtist, cleanTitle)
            if (primaryArtist != cleanArtist) {
                saveCached(plainResult, primaryArtist, cleanTitle)
            }
            plainResult
        }
    }

    private fun fetchUrl(url: String): LyricsResult? = try {
        val req = Request.Builder()
            .url(url)
            .header("User-Agent", "bloodPlayer/1.1 (Android)")
            .build()
        client.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) return null
            val body = resp.body?.string()?.takeIf { it.isNotBlank() } ?: return null
            parseResponse(body)
        }
    } catch (_: Exception) {
        null
    }

    private fun parseResponse(raw: String): LyricsResult? {
        val element = runCatching { json.parseToJsonElement(raw) }.getOrNull() ?: return null
        return when (element) {
            is JsonObject -> parseItem(element)
            is JsonArray -> {
                var plainCandidate: LyricsResult? = null
                for (el in element) {
                    val obj = el as? JsonObject ?: continue
                    val parsed = parseItem(obj) ?: continue
                    if (parsed.hasSynced) return parsed
                    if (plainCandidate == null && !parsed.plainText.isNullOrBlank()) {
                        plainCandidate = parsed
                    }
                }
                plainCandidate
            }
            else -> null
        }
    }

    private fun parseItem(obj: JsonObject): LyricsResult? {
        val syncedRaw = obj["syncedLyrics"]?.jsonPrimitive?.content?.takeIf { it.isNotBlank() && it != "null" }
        val plainRaw = obj["plainLyrics"]?.jsonPrimitive?.content?.takeIf { it.isNotBlank() && it != "null" }
        val lines = syncedRaw?.let(::parseLrc).orEmpty()
        if (lines.isEmpty() && plainRaw.isNullOrBlank()) return null
        return LyricsResult(syncedLines = lines, plainText = plainRaw)
    }

    private fun buildCascadeUrls(
        artist: String,
        primaryArtist: String,
        title: String,
    ): List<String> {
        val urls = mutableListOf<String>()
        val encTitle = encode(title)
        if (artist.isNotBlank()) {
            val encArtist = encode(artist)
            urls += "$baseUrl/api/get?artist_name=$encArtist&track_name=$encTitle"
        }
        if (primaryArtist.isNotBlank() && primaryArtist != artist) {
            urls += "$baseUrl/api/get?artist_name=${encode(primaryArtist)}&track_name=$encTitle"
        }
        if (artist.isNotBlank()) {
            urls += "$baseUrl/api/search?artist_name=${encode(artist)}&track_name=$encTitle"
        }
        if (primaryArtist.isNotBlank() && primaryArtist != artist) {
            urls += "$baseUrl/api/search?artist_name=${encode(primaryArtist)}&track_name=$encTitle"
        }
        if (primaryArtist.isNotBlank()) {
            urls += "$baseUrl/api/search?q=${encode("$primaryArtist $title")}"
        }
        urls += "$baseUrl/api/search?track_name=$encTitle"
        urls += "$baseUrl/api/search?q=${encode(title)}"
        return urls
    }

    private fun cacheFile(artist: String, title: String): File {
        val key = "${artist.lowercase()}|${title.lowercase()}"
        val digest = MessageDigest.getInstance("SHA-256").digest(key.toByteArray(Charsets.UTF_8))
        val hex = digest.take(16).joinToString("") { "%02x".format(it) }
        return File(cacheDir, "$hex.json")
    }

    private fun loadCached(artist: String, title: String): LyricsResult? {
        val f = cacheFile(artist, title)
        if (!f.exists()) return null
        return runCatching {
            val parsed = json.decodeFromString<LyricsResult>(f.readText(Charsets.UTF_8))
            parsed.takeIf { !it.isEmpty }
        }.getOrNull()
    }

    private fun saveCached(result: LyricsResult, artist: String, title: String) {
        if (result.isEmpty) return
        val dest = cacheFile(artist, title)
        val tmp = File(cacheDir, "${dest.name}.tmp")
        runCatching {
            tmp.writeText(json.encodeToString(result), Charsets.UTF_8)
            if (dest.exists()) dest.delete()
            tmp.renameTo(dest)
        }.onFailure { tmp.delete() }
    }

    private fun encode(s: String): String = URLEncoder.encode(s, "UTF-8").replace("+", "%20")

    companion object {
        private val PAREN_REGEX = Regex("""\([^)]*\)""")
        private val BRACKET_REGEX = Regex("""\[[^\]]*]""")
        private val LRC_TAG_REGEX = Regex("""\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?]""")

        fun cleanMetadata(rawTitle: String, rawArtist: String): Pair<String, String> {
            var title = rawTitle.trim()
            var artist = rawArtist.trim()

            val pipeIdx = title.indexOf(" | ")
            if (pipeIdx > 0) title = title.substring(0, pipeIdx)

            title = PAREN_REGEX.replace(title, "")
            title = BRACKET_REGEX.replace(title, "")
            title = title.replace(Regex("""\s+"""), " ").trim()

            for (sep in listOf(" — ", " – ", " - ")) {
                val idx = title.indexOf(sep)
                if (idx > 0) {
                    val left = title.substring(0, idx).trim()
                    val right = title.substring(idx + sep.length).trim()
                    if (left.isNotEmpty() && right.isNotEmpty()) {
                        if (artist.isBlank() || artist.contains("youtube", ignoreCase = true) || artist.equals("unknown", ignoreCase = true)) {
                            artist = left
                        }
                        title = right
                        break
                    }
                }
            }
            return artist to title
        }

        fun extractPrimaryArtist(artist: String): String {
            var result = artist
            for (delim in listOf(",", ";", " feat.", " ft.", " Feat.", " Ft.", " x ", " X ", " × ")) {
                val idx = result.indexOf(delim)
                if (idx > 0) result = result.substring(0, idx)
            }
            return result.trim()
        }

        fun parseLrc(lrc: String): List<LyricsLine> {
            val out = mutableListOf<LyricsLine>()
            for (rawLine in lrc.lineSequence()) {
                val matches = LRC_TAG_REGEX.findAll(rawLine).toList()
                if (matches.isEmpty()) continue
                val text = LRC_TAG_REGEX.replace(rawLine, "").trim()
                for (m in matches) {
                    val min = m.groupValues[1].toLongOrNull() ?: continue
                    val sec = m.groupValues[2].toLongOrNull() ?: continue
                    val fracStr = m.groupValues[3]
                    val ms = when (fracStr.length) {
                        0 -> 0L
                        1 -> (fracStr.toLongOrNull() ?: 0L) * 100L
                        2 -> (fracStr.toLongOrNull() ?: 0L) * 10L
                        else -> fracStr.take(3).toLongOrNull() ?: 0L
                    }
                    out += LyricsLine(timeMs = min * 60_000L + sec * 1000L + ms, text = text)
                }
            }
            return out.sortedBy { it.timeMs }
        }
    }
}
