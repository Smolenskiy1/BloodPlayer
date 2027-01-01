package app.bloodplayer.network

import java.net.URI
import java.security.MessageDigest
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

data class ExtractedTrack(
    val id: String,
    val sourceUrl: String,
    val audioUrl: String,
    val title: String,
    val artist: String,
    val durationMs: Long,
    val coverRef: String?,
)

/**
 * Нативный парсер аудиоссылок (Этап 6):
 * 1. Прямые аудиофайлы (`.mp3`, `.m4a`, `.aac`, `.flac`, `.ogg`, `.wav`).
 * 2. YouTube (видео / youtu.be / Shorts) через InnerTube `/youtubei/v1/player`.
 * 3. Любые HTML-страницы с мета-тегом `og:audio`.
 */
class StreamExtractorClient {

    private val json = Json {
        ignoreUnknownKeys = true
        isLenient = true
    }

    private val client = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(25, TimeUnit.SECONDS)
        .followRedirects(true)
        .build()

    suspend fun extract(rawUrl: String): Result<ExtractedTrack> = withContext(Dispatchers.IO) {
        runCatching {
            val clean = normalizeInputUrl(rawUrl)
            require(clean.startsWith("http://") || clean.startsWith("https://")) {
                "Некорректная ссылка"
            }

            // 1. Прямая ссылка на аудиофайл
            if (isDirectAudioUrl(clean)) {
                val title = runCatching {
                    val path = URI(clean).path.orEmpty()
                    path.substringAfterLast('/').substringBeforeLast('.').ifBlank { "Аудио по ссылке" }
                }.getOrDefault("Аудио по ссылке")
                return@runCatching ExtractedTrack(
                    id = "yt:${hashId(clean)}",
                    sourceUrl = clean,
                    audioUrl = clean,
                    title = title,
                    artist = "По ссылке",
                    durationMs = 0L,
                    coverRef = null,
                )
            }

            // 2. YouTube (InnerTube ANDROID client)
            val ytId = extractYouTubeId(clean)
            if (ytId != null) {
                return@runCatching extractYouTube(ytId, clean)
            }

            // 3. Общий HTML fallback: og:audio
            extractOgAudio(clean)
        }
    }

    private fun extractYouTube(videoId: String, sourceUrl: String): ExtractedTrack {
        val payload = buildJsonObject {
            put("videoId", videoId)
            putJsonObject("context") {
                putJsonObject("client") {
                    put("clientName", "ANDROID")
                    put("clientVersion", "19.29.37")
                    put("androidSdkVersion", 34)
                    put("hl", "ru")
                    put("gl", "RU")
                }
            }
        }
        val req = Request.Builder()
            .url("https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
            .header("Content-Type", "application/json")
            .header("User-Agent", "com.google.android.youtube/19.29.37 (Linux; U; Android 14) gzip")
            .post(payload.toString().toRequestBody("application/json".toMediaType()))
            .build()

        client.newCall(req).execute().use { resp ->
            check(resp.isSuccessful) { "YouTube вернул ошибку ${resp.code}" }
            val body = resp.body?.string() ?: error("Пустой ответ YouTube")
            val root = json.parseToJsonElement(body).jsonObject

            val details = root["videoDetails"]?.jsonObject
            val title = details?.get("title")?.jsonPrimitive?.content ?: "YouTube $videoId"
            val artist = details?.get("author")?.jsonPrimitive?.content ?: "YouTube"
            val durationMs = (details?.get("lengthSeconds")?.jsonPrimitive?.longOrNull ?: 0L) * 1000L
            val coverRef = details?.get("thumbnail")?.jsonObject
                ?.get("thumbnails")?.jsonArray
                ?.lastOrNull()?.jsonObject
                ?.get("url")?.jsonPrimitive?.content

            val streamingData = root["streamingData"]?.jsonObject
                ?: error("Не найдены аудиопотоки для этого видео")
            val formats = streamingData["adaptiveFormats"]?.jsonArray.orEmpty()
                .mapNotNull { it as? JsonObject }
                .filter { obj ->
                    val mime = obj["mimeType"]?.jsonPrimitive?.content.orEmpty()
                    mime.startsWith("audio/") && obj["url"] != null
                }
            val best = formats.maxByOrNull { obj ->
                val mime = obj["mimeType"]?.jsonPrimitive?.content.orEmpty()
                val bonus = if (mime.contains("mp4a")) 500_000 else 0
                (obj["bitrate"]?.jsonPrimitive?.intOrNull ?: 0) + bonus
            } ?: error("Не удалось получить прямую ссылку на аудиопоток")

            val audioUrl = best["url"]?.jsonPrimitive?.content
                ?: error("Отсутствует URL аудиопотока")

            return ExtractedTrack(
                id = "yt:$videoId",
                sourceUrl = sourceUrl,
                audioUrl = audioUrl,
                title = title,
                artist = artist,
                durationMs = durationMs,
                coverRef = coverRef,
            )
        }
    }

    private fun extractOgAudio(sourceUrl: String): ExtractedTrack {
        val req = Request.Builder()
            .url(sourceUrl)
            .header("User-Agent", "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/133.0.0.0 Mobile Safari/537.36")
            .build()

        client.newCall(req).execute().use { resp ->
            check(resp.isSuccessful) { "Страница вернула ошибку ${resp.code}" }
            val html = resp.body?.string() ?: error("Пустой ответ страницы")
            val audioUrl = findMetaContent(html, "og:audio:secure_url")
                ?: findMetaContent(html, "og:audio")
                ?: error("На странице не найдено аудио (og:audio)")
            val title = findMetaContent(html, "og:title") ?: "Аудио по ссылке"
            val cover = findMetaContent(html, "og:image")
            return ExtractedTrack(
                id = "yt:${hashId(sourceUrl)}",
                sourceUrl = sourceUrl,
                audioUrl = audioUrl,
                title = title,
                artist = runCatching { URI(sourceUrl).host.orEmpty().removePrefix("www.") }.getOrDefault("Веб"),
                durationMs = 0L,
                coverRef = cover,
            )
        }
    }

    private fun findMetaContent(html: String, property: String): String? {
        val p1 = Regex("""<meta[^>]+(?:property|name)=["']${Regex.escape(property)}["'][^>]+content=["']([^"']+)["']""", RegexOption.IGNORE_CASE)
        p1.find(html)?.groupValues?.getOrNull(1)?.takeIf { it.isNotBlank() }?.let { return it }
        val p2 = Regex("""<meta[^>]+content=["']([^"']+)["'][^>]+(?:property|name)=["']${Regex.escape(property)}["']""", RegexOption.IGNORE_CASE)
        return p2.find(html)?.groupValues?.getOrNull(1)?.takeIf { it.isNotBlank() }
    }

    companion object {
        private val AUDIO_EXTS = setOf("mp3", "m4a", "aac", "wav", "flac", "aiff", "aif", "caf", "ogg")
        private val URL_REGEX = Regex("""(https?://\S+)""")
        private val YT_ID_REGEX = Regex("""^[A-Za-z0-9_-]{11}$""")

        fun normalizeInputUrl(raw: String): String {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return ""
            URL_REGEX.find(trimmed)?.groupValues?.getOrNull(1)?.let { found ->
                return found.trimEnd('.', ',', ';', ')', '>', ']', '"', '\'')
            }
            val lower = trimmed.lowercase()
            val bare = listOf("youtu.be/", "youtube.com/", "www.youtube.com/", "music.youtube.com/", "m.youtube.com/")
            if (bare.any { lower.startsWith(it) }) return "https://$trimmed"
            return trimmed
        }

        private fun isDirectAudioUrl(url: String): Boolean {
            val path = runCatching { URI(url).path.orEmpty() }.getOrDefault("")
            val ext = path.substringAfterLast('.', "").lowercase()
            return ext in AUDIO_EXTS
        }

        fun extractYouTubeId(url: String): String? = runCatching {
            val uri = URI(url)
            val host = uri.host.orEmpty().lowercase().removePrefix("www.").removePrefix("m.")
            if (host == "youtu.be") {
                val id = uri.path.orEmpty().trim('/').substringBefore('/')
                return@runCatching id.takeIf { YT_ID_REGEX.matches(it) }
            }
            if (host == "youtube.com" || host == "music.youtube.com") {
                val path = uri.path.orEmpty()
                if (path.startsWith("/shorts/") || path.startsWith("/embed/")) {
                    val id = path.split('/').getOrNull(2).orEmpty()
                    return@runCatching id.takeIf { YT_ID_REGEX.matches(it) }
                }
                val query = uri.rawQuery.orEmpty()
                for (pair in query.split('&')) {
                    if (pair.startsWith("v=")) {
                        val id = pair.removePrefix("v=").substringBefore('&')
                        return@runCatching id.takeIf { YT_ID_REGEX.matches(it) }
                    }
                }
            }
            null
        }.getOrNull()

        private fun hashId(s: String): String {
            val bytes = MessageDigest.getInstance("SHA-256").digest(s.toByteArray(Charsets.UTF_8))
            return bytes.take(8).joinToString("") { "%02x".format(it) }
        }
    }
}
