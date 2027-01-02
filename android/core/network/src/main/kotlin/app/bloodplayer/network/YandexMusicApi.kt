package app.bloodplayer.network

import app.bloodplayer.model.Song
import java.security.MessageDigest
import java.util.Base64
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import okhttp3.FormBody
import okhttp3.HttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.concurrent.TimeUnit

/**
 * Клиент Яндекс Музыки API (`https://api.music.yandex.net`).
 * Порт bloodPlayer/Services/YandexMusicClient.swift.
 * Блокирующие вызовы — вызывать из Dispatchers.IO. Токен — только через [tokenProvider].
 */
class YandexMusicApi(
    private val tokenProvider: () -> String?,
) {

    private val client = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(45, TimeUnit.SECONDS)
        .build()

    private val baseHost = "api.music.yandex.net"
    private val fileInfoSecret = "kzqU4XhfCaY6B6JTHODeq5"
    private val signSalt = "XGRlBW9FXlekgbPrRHuSiA"

    /** Экономия трафика: пропускать Lossless и уменьшать обложки (SPEC §3). */
    @Volatile
    var dataSaver: Boolean = false
        set(value) {
            field = value
            coverSize = if (value) "200x200" else "400x400"
        }

    @Volatile
    private var coverSize: String = "400x400"
    private val explicitAlternativeCache = mutableMapOf<String, String>()
    private val streamCache = mutableMapOf<String, Pair<ResolvedStream, Long>>()
    private val streamTtlMs = 10 * 60 * 1000L

    private fun token(): String = tokenProvider()?.let(::normalizeToken)?.takeIf { it.isNotEmpty() }
        ?: throw YmError.MissingToken

    private fun buildUrl(path: String, query: Map<String, String> = emptyMap()): HttpUrl {
        val builder = HttpUrl.Builder()
            .scheme("https")
            .host(baseHost)
        path.trim('/').split('/').filter { it.isNotEmpty() }.forEach { builder.addPathSegment(it) }
        query.forEach { (k, v) -> builder.addQueryParameter(k, v) }
        return builder.build()
    }

    private fun makeRequest(
        path: String,
        method: String = "GET",
        query: Map<String, String> = emptyMap(),
        form: Map<String, String>? = null,
        clientHeader: String = "YandexMusicAndroid/24023621",
    ): Request {
        val reqBuilder = Request.Builder().url(buildUrl(path, query))
        if (form != null) {
            val formBuilder = FormBody.Builder()
            form.forEach { (k, v) -> formBuilder.add(k, v) }
            reqBuilder.post(formBuilder.build())
        } else if (method == "POST") {
            reqBuilder.post(okhttp3.RequestBody.create(null, ByteArray(0)))
        }
        return reqBuilder
            .addHeader("Authorization", "OAuth ${token()}")
            .addHeader("X-Yandex-Music-Client", clientHeader)
            .addHeader("Accept-Language", "ru")
            .build()
    }

    private enum class RetryMarker { RETRY }

    private fun execute(request: Request, retries: Int = 2): JsonObject {
        var attempt = 0
        while (true) {
            client.newCall(request).execute().use { response ->
                if (!response.isSuccessful) {
                    val retryable = response.code == 429 || response.code >= 500
                    if (retryable && attempt < retries) {
                        attempt++
                        Thread.sleep(if (attempt == 1) 300L else 800L)
                        return@use RetryMarker.RETRY
                    }
                    throw YmError.HttpStatus(response.code)
                }
                val body = response.body?.string() ?: throw YmError.DecodingFailed
                return runCatching { body.toJsonObject() }.getOrElse { throw YmError.DecodingFailed }
            }
        }
    }

    // MARK: - Аккаунт

    fun fetchAccountStatus(): YMUser {
        val json = execute(makeRequest("/account/status"))
        return parseAccount(json)
    }

    /** Проверка токена ДО сохранения (при входе). Принимает как сам токен, так и полную OAuth-ссылку. */
    fun fetchAccountStatusWithToken(overrideToken: String): YMUser {
        val clean = normalizeToken(overrideToken)
        require(clean.isNotEmpty()) { "Не удалось извлечь OAuth-токен" }
        val request = Request.Builder()
            .url(buildUrl("/account/status"))
            .addHeader("Authorization", "OAuth $clean")
            .addHeader("X-Yandex-Music-Client", "YandexMusicAndroid/24023621")
            .addHeader("Accept-Language", "ru")
            .build()
        return parseAccount(execute(request))
    }

    private fun parseAccount(json: JsonObject): YMUser {
        val result = json.obj("result") ?: throw YmError.DecodingFailed
        val account = result.obj("account") ?: throw YmError.DecodingFailed
        val uid = account["uid"].idString() ?: throw YmError.DecodingFailed
        val login = account.str("login").orEmpty()
        val displayName = account.str("displayName") ?: account.str("fullName") ?: login
        return YMUser(uid = uid, login = login, displayName = displayName)
    }

    // MARK: - Лайки треков

    fun fetchLikedTrackIds(uid: String): List<String> {
        val json = execute(makeRequest("/users/$uid/likes/tracks"))
        val tracks = json.obj("result")?.obj("library")?.arr("tracks") ?: return emptyList()
        return tracks.mapNotNull { item ->
            (item as? JsonObject)?.get("id")?.idString() ?: item.idString()
        }
    }

    /** Детали треков батчами (SPEC: сначала 50 — быстрый старт UI, далее по 100). */
    fun fetchTracksBatch(ids: List<String>, onChunk: (isFirst: Boolean, songs: List<Song>) -> Unit) {
        if (ids.isEmpty()) return
        var start = 0
        var isFirst = true
        while (start < ids.size) {
            val size = if (isFirst) 50 else 100
            val chunk = ids.subList(start, minOf(start + size, ids.size))
            start += chunk.size
            val currentIsFirst = isFirst
            isFirst = false
            val json = execute(makeRequest("/tracks", method = "POST", form = mapOf("track-ids" to chunk.joinToString(","))))
            val list = json.arr("result") ?: continue
            val songs = list.mapNotNull { parseTrack(it.jsonObject) }
            if (songs.isNotEmpty()) onChunk(currentIsFirst, songs)
        }
    }

    fun likeTrack(uid: String, ymId: String) {
        execute(makeRequest("/users/$uid/likes/tracks/add-multiple", method = "POST", form = mapOf("track-ids" to ymId)))
    }

    fun unlikeTrack(uid: String, ymId: String) {
        execute(makeRequest("/users/$uid/likes/tracks/remove", method = "POST", form = mapOf("track-ids" to ymId)))
    }

    // MARK: - Плейлисты

    /** Плейлисты пользователя: (uri, kind, ownerUid, title, trackCount, coverRef). */
    data class YmPlaylistMeta(
        val uri: String,
        val kind: String,
        val ownerUid: String,
        val title: String,
        val trackCount: Int,
        val coverRef: String?,
    )

    fun fetchUserPlaylists(uid: String): List<YmPlaylistMeta> {
        val json = execute(makeRequest("/users/$uid/playlists/list"))
        val list = json.arr("result") ?: return emptyList()
        return list.mapNotNull { it.jsonObject.toPlaylistMeta(uid, customOrder = 100) }
    }

    fun fetchLikedPlaylists(uid: String): List<YmPlaylistMeta> {
        val json = execute(makeRequest("/users/$uid/likes/playlists"))
        val list = json.arr("result") ?: return emptyList()
        return list.mapNotNull { entry ->
            val dict = (entry as? JsonObject)?.obj("playlist") ?: entry as? JsonObject ?: return@mapNotNull null
            dict.toPlaylistMeta(uid, customOrder = 200)
        }
    }

    private fun JsonObject.toPlaylistMeta(uid: String, customOrder: Int): YmPlaylistMeta? {
        val kind = this["kind"].idString() ?: return null
        val owner = this.obj("owner")?.let { it["uid"].idString() } ?: this["uid"].idString() ?: uid
        val title = str("title") ?: "Плейлист"
        val trackCount = int("trackCount") ?: 0
        val coverRef = extractCoverUri(obj("cover"))
            ?: str("ogImage")?.takeIf { it.isNotEmpty() }?.let { "https://" + it.replace("%%", "400x400") }
        val uri = if (owner == uid) "ym:pl:$kind" else "ym:pl:$owner:$kind"
        return YmPlaylistMeta(uri, kind, owner, title, trackCount, coverRef)
    }

    fun likePlaylist(uid: String, ownerUid: String, kind: String) {
        execute(makeRequest("/users/$uid/likes/playlists/add-multiple", method = "POST", form = mapOf("playlist-ids" to "$ownerUid:$kind")))
    }

    fun unlikePlaylist(uid: String, ownerUid: String, kind: String) {
        execute(makeRequest("/users/$uid/likes/playlists/remove", method = "POST", form = mapOf("playlist-ids" to "$ownerUid:$kind")))
    }

    fun fetchPlaylistTracks(ownerUid: String, kind: String): List<Song> {
        val json = execute(makeRequest("/users/$ownerUid/playlists/$kind"))
        val tracks = json.obj("result")?.arr("tracks") ?: return emptyList()
        val parsedSlots = arrayOfNulls<Song>(tracks.size)
        val stubIdsByIndex = mutableListOf<Pair<Int, String>>()

        tracks.forEachIndexed { index, item ->
            val obj = item as? JsonObject ?: return@forEachIndexed
            val trackObj = obj.obj("track")
            val hasFullMeta = trackObj != null && !trackObj.str("title").isNullOrBlank()
            if (hasFullMeta) {
                parsedSlots[index] = parseTrack(trackObj!!)
            } else {
                val idObj = trackObj ?: obj
                val stubId = idObj["id"].idString() ?: idObj["realId"].idString()
                if (!stubId.isNullOrBlank()) {
                    stubIdsByIndex += index to stubId
                } else {
                    parsedSlots[index] = parseTrack(idObj)
                }
            }
        }

        if (stubIdsByIndex.isNotEmpty()) {
            val hydratedByYmId = mutableMapOf<String, Song>()
            val uniqueMissingIds = stubIdsByIndex.map { it.second }.distinct()
            fetchTracksBatch(uniqueMissingIds) { _, songs ->
                for (song in songs) {
                    song.ymId?.let { hydratedByYmId[it] = song }
                    hydratedByYmId[song.id.removePrefix("ym:")] = song
                }
            }
            for ((index, stubId) in stubIdsByIndex) {
                val cleanId = stubId.substringBefore(":")
                parsedSlots[index] = hydratedByYmId[stubId] ?: hydratedByYmId[cleanId]
            }
        }

        val seen = mutableSetOf<String>()
        return buildList {
            for (song in parsedSlots) {
                if (song != null && seen.add(song.id)) add(song)
            }
        }
    }

    fun fetchChartTracks(): List<Song> {
        val result = mutableListOf<Song>()
        val seen = mutableSetOf<String>()
        val json = execute(makeRequest("/landing3/chart", query = mapOf("cache-control" to "no-cache")))
        val tracks = json.obj("result")?.obj("chart")?.arr("tracks") ?: return emptyList()
        for (item in tracks) {
            val track = item.jsonObject.obj("track") ?: item.jsonObject
            val song = parseTrack(track) ?: continue
            if (seen.add(song.id)) result += song
        }
        return result
    }

    // MARK: - Поиск и страница автора

    fun searchTracks(queryRaw: String, limit: Int = 30): List<Song> {
        val query = queryRaw.trim()
        if (query.isEmpty()) return emptyList()
        val json = execute(makeRequest("/search", query = mapOf("type" to "track", "text" to query, "page" to "0")), retries = 1)
        val results = json.obj("result")?.obj("tracks")?.arr("results") ?: return emptyList()
        return results.mapNotNull { parseTrack(it.jsonObject) }.take(limit)
    }

    fun searchArtistId(name: String): String? = runCatching {
        val json = execute(makeRequest("/search", query = mapOf("type" to "artist", "text" to name.trim(), "page" to "0")))
        json.obj("result")?.obj("artists")?.arr("results")?.firstOrNull()?.let { it.jsonObject["id"].idString() }
    }.getOrNull()

    fun searchAlbumId(title: String, artist: String = ""): String? {
        val cleanTitle = title.trim()
        if (cleanTitle.isEmpty()) return null
        val cleanArtist = artist.trim()
        val queries = buildList {
            if (cleanArtist.isNotEmpty() && cleanArtist != "Неизвестный исполнитель") {
                add("$cleanArtist $cleanTitle")
            }
            add(cleanTitle)
        }
        for (q in queries) {
            val found = runCatching {
                val json = execute(makeRequest("/search", query = mapOf("type" to "album", "text" to q, "page" to "0")), retries = 1)
                val results = json.obj("result")?.obj("albums")?.arr("results") ?: return@runCatching null
                val exact = results.firstOrNull {
                    (it as? JsonObject)?.str("title")?.equals(cleanTitle, ignoreCase = true) == true
                } ?: results.firstOrNull()
                (exact as? JsonObject)?.get("id").idString()
            }.getOrNull()
            if (!found.isNullOrBlank()) return found
        }
        return null
    }

    fun fetchAlbumCover(title: String, artist: String = ""): String? {
        val cleanTitle = title.trim()
        if (cleanTitle.isEmpty()) return null
        val cleanArtist = artist.trim()
        val queries = buildList {
            if (cleanArtist.isNotEmpty() && cleanArtist != "Неизвестный исполнитель") {
                add("$cleanArtist $cleanTitle")
            }
            add(cleanTitle)
        }
        for (q in queries) {
            val cover = runCatching {
                val json = execute(makeRequest("/search", query = mapOf("type" to "album", "text" to q, "page" to "0")), retries = 1)
                val results = json.obj("result")?.obj("albums")?.arr("results") ?: return@runCatching null
                val matched = results.firstOrNull {
                    (it as? JsonObject)?.str("title")?.equals(cleanTitle, ignoreCase = true) == true
                } ?: results.firstOrNull()
                val obj = matched as? JsonObject ?: return@runCatching null
                val raw = obj.str("coverUri")?.takeIf { it.isNotBlank() }
                    ?: obj.str("ogImage")?.takeIf { it.isNotBlank() }
                raw?.let {
                    val normalized = it.replace("%%", "400x400")
                    if (normalized.startsWith("http://") || normalized.startsWith("https://")) normalized else "https://$normalized"
                } ?: extractCoverUri(obj.obj("cover"))
            }.getOrNull()
            if (!cover.isNullOrBlank()) return cover
        }
        return null
    }

    fun fetchArtistCover(artistId: String?, name: String): String? {
        val query = name.trim()
        if (query.isNotEmpty()) {
            runCatching {
                val json = execute(makeRequest("/search", query = mapOf("type" to "artist", "text" to query, "page" to "0")), retries = 1)
                val results = json.obj("result")?.obj("artists")?.arr("results") ?: emptyList()
                if (results.isNotEmpty()) {
                    val matched = if (!artistId.isNullOrEmpty()) {
                        results.firstOrNull { it.jsonObject["id"].idString() == artistId }
                            ?: results.firstOrNull { it.jsonObject.str("name")?.equals(query, ignoreCase = true) == true }
                            ?: results.first()
                    } else {
                        results.firstOrNull { it.jsonObject.str("name")?.equals(query, ignoreCase = true) == true }
                            ?: results.first()
                    }
                    val cover = extractCoverUri(matched.jsonObject.obj("cover"))
                        ?: matched.jsonObject.str("ogImage")?.takeIf { it.isNotEmpty() }
                            ?.let { "https://" + it.replace("%%", "400x400") }
                    if (cover != null) return cover
                }
            }
        }
        if (!artistId.isNullOrEmpty()) {
            runCatching {
                val brief = fetchArtistBriefInfo(artistId)
                if (brief.coverRef != null) return brief.coverRef
            }
        }
        return null
    }

    fun fetchArtistBriefInfo(artistId: String): YmArtistBriefInfo {
        val json = execute(makeRequest("/artists/$artistId/brief-info"))
        val result = json.obj("result") ?: throw YmError.DecodingFailed
        val artist = result.obj("artist") ?: throw YmError.DecodingFailed
        val name = artist.str("name") ?: "Автор"
        val coverRef = extractCoverUri(artist.obj("cover"))?.replace("400x400", "600x600")
            ?: artist.str("ogImage")?.takeIf { it.isNotEmpty() }?.let { "https://" + it.replace("%%", "1000x1000") }
        val description = artist.obj("description")?.str("text") ?: artist.str("description") ?: ""
        val genres = artist.arr("genres")?.mapNotNull { (it as? kotlinx.serialization.json.JsonPrimitive)?.content } ?: emptyList()
        val likesCount = artist.int("likesCount") ?: 0
        val monthlyListeners = result.obj("stats")?.int("lastMonthListeners")
        val popularTracks = result.arr("popularTracks")?.mapNotNull { parseTrack(it.jsonObject) } ?: emptyList()
        val albums = result.arr("albums")?.mapNotNull { dict ->
            val d = dict.jsonObject
            val id = d["id"].idString() ?: return@mapNotNull null
            val title = d.str("title") ?: "Альбом"
            val artists = d.arr("artists")?.mapNotNull { it.jsonObject.str("name") } ?: emptyList()
            val aName = if (artists.isEmpty()) name else artists.joinToString(", ")
            YmAlbumSummary(
                id = id,
                title = title,
                artist = aName,
                year = d.int("year"),
                trackCount = d.int("trackCount") ?: 0,
                coverRef = d.str("coverUri")?.takeIf { it.isNotEmpty() }
                    ?.let { "https://" + it.replace("%%", "400x400") }
                    ?: extractCoverUri(d.obj("cover")),
            )
        } ?: emptyList()
        val similar = result.arr("similarArtists")?.mapNotNull { dict ->
            val d = dict.jsonObject
            val id = d["id"].idString() ?: return@mapNotNull null
            val sName = d.str("name") ?: return@mapNotNull null
            Song(
                id = "ym_artist:$id:$sName",
                uri = "ym_artist:$id:$sName",
                title = sName,
                artist = sName,
                album = "",
                durationMs = 0,
                coverRef = extractCoverUri(dict.jsonObject.obj("cover")),
                addedAt = System.currentTimeMillis(),
                ymArtistId = id,
            )
        } ?: emptyList()

        return YmArtistBriefInfo(artistId, name, coverRef, description, genres, likesCount, monthlyListeners, popularTracks, albums, similar)
    }

    fun fetchAlbumTracks(albumId: String): Pair<YmAlbumSummary, List<Song>> {
        val json = execute(makeRequest("/albums/$albumId/with-tracks"))
        val result = json.obj("result") ?: throw YmError.DecodingFailed
        val title = result.str("title") ?: "Альбом"
        val artists = result.arr("artists")?.mapNotNull { it.jsonObject.str("name") } ?: emptyList()
        val artist = if (artists.isEmpty()) "Исполнитель" else artists.joinToString(", ")
        val year = result.int("year")
        val rawCover = result.str("coverUri")?.takeIf { it.isNotBlank() }
            ?: result.str("ogImage")?.takeIf { it.isNotBlank() }
        val coverRef = rawCover?.let {
            val normalized = it.replace("%%", "600x600")
            if (normalized.startsWith("http://") || normalized.startsWith("https://")) normalized else "https://$normalized"
        } ?: extractCoverUri(result.obj("cover"))
        val tracks = mutableListOf<Song>()
        result.arr("volumes")?.forEach { volume ->
            volume.jsonArray.forEach { item -> parseTrack(item.jsonObject)?.let { tracks += it } }
        }
        return YmAlbumSummary(albumId, title, artist, year, tracks.size, coverRef) to tracks
    }

    // MARK: - Моя волна

    fun fetchMyWave(queueLastTrackId: String? = null): List<Song> {
        val query = if (queueLastTrackId.isNullOrEmpty()) emptyMap()
        else mapOf("queue" to queueLastTrackId)
        val json = execute(makeRequest("/rotor/station/user:onyourwave/tracks", query = query))
        val sequence = json.obj("result")?.arr("sequence") ?: return emptyList()
        return sequence.mapNotNull { it.jsonObject.obj("track")?.let { t -> parseTrack(t) } }
    }

    // MARK: - Стриминг: Lossless FLAC (/get-file-info) + fallback MP3 320

    fun resolveStream(ymId: String): ResolvedStream {
        streamCache[ymId]?.let { (info, at) ->
            if (System.currentTimeMillis() - at < streamTtlMs) return info
        }
        if (!dataSaver) {
            runCatching { resolveFileInfoStream(ymId) }.getOrNull()?.let { hi ->
                streamCache[ymId] = hi to System.currentTimeMillis()
                return hi
            }
        }
        val mp3Url = resolveLegacyMp3Url(ymId)
        val fallback = ResolvedStream(
            urls = listOf(mp3Url),
            fileExtension = "mp3",
            codec = "mp3",
            isLossless = false,
            bitrate = 320,
        )
        streamCache[ymId] = fallback to System.currentTimeMillis()
        return fallback
    }

    fun invalidateStreamCache(ymId: String) {
        streamCache.remove(ymId)
    }

    /** Текст песни (LRC/обычный) напрямую из Яндекс Музыки API. */
    fun fetchTrackLyrics(ymId: String): String? = runCatching {
        val ts = (System.currentTimeMillis() / 1000).toString()
        val sign = hmacSha256Base64(fileInfoSecret, "$ymId$ts")
        val json = execute(
            makeRequest(
                "/tracks/$ymId/lyrics",
                query = mapOf(
                    "format" to "LRC",
                    "timeStamp" to ts,
                    "sign" to sign,
                ),
            ),
            retries = 0,
        )
        val downloadUrl = json.obj("result")?.str("downloadUrl")?.takeIf { it.isNotBlank() }
            ?: return@runCatching null
        val req = Request.Builder().url(downloadUrl).get().build()
        client.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) return@runCatching null
            resp.body?.string()?.takeIf { it.isNotBlank() }
        }
    }.getOrNull()

    private fun resolveFileInfoStream(ymId: String): ResolvedStream {
        val ts = (System.currentTimeMillis() / 1000).toString()
        val quality = "lossless"
        val codecsParam = "flac,aac,he-aac,mp3"
        val codecsSign = "flacaache-aacmp3"
        val transports = "raw"
        val signPayload = "$ts$ymId$quality$codecsSign$transports"
        val sign = hmacSha256Base64(fileInfoSecret, signPayload)

        val json = execute(
            makeRequest(
                "/get-file-info",
                query = mapOf(
                    "ts" to ts,
                    "trackId" to ymId,
                    "quality" to quality,
                    "codecs" to codecsParam,
                    "transports" to transports,
                    "sign" to sign,
                ),
                clientHeader = "YandexMusicDesktopAppWindows/5.13.2",
            ),
            retries = 1,
        )
        val info = json.obj("result")?.obj("downloadInfo") ?: throw YmError.NoDownloadInfo
        val urls = buildList {
            info.str("url")?.takeIf { it.isNotEmpty() }?.let { add(it) }
            info.arr("urls")?.forEach { u -> (u as? kotlinx.serialization.json.JsonPrimitive)?.content?.takeIf { it.isNotEmpty() && !contains(it) }?.let { add(it) } }
        }
        if (urls.isEmpty()) throw YmError.NoDownloadInfo
        val codec = info.str("codec")?.lowercase() ?: "mp3"
        val qualityStr = info.str("quality")?.lowercase().orEmpty()
        val bitrate = info.int("bitrate") ?: 0
        val isLossless = qualityStr == "lossless" || codec.contains("flac")
        val ext = when {
            codec.contains("flac") -> "flac"
            codec.contains("aac") || codec.contains("mp4") -> "m4a"
            else -> "mp3"
        }
        return ResolvedStream(urls, ext, codec, isLossless, bitrate)
    }

    private fun resolveLegacyMp3Url(ymId: String): String {
        val json = execute(makeRequest("/tracks/$ymId/download-info"))
        val list = json.arr("result") ?: throw YmError.NoDownloadInfo
        val candidates = list.filter { it.jsonObject.str("codec")?.lowercase() == "mp3" }
        val best = (if (candidates.isEmpty()) list else candidates).maxByOrNull {
            it.jsonObject.int("bitrateInKbps") ?: 0
        } ?: throw YmError.NoDownloadInfo
        val infoUrl = best.jsonObject.str("downloadInfoUrl") ?: throw YmError.NoDownloadInfo

        val xmlRequest = Request.Builder().url(infoUrl).build()
        client.newCall(xmlRequest).execute().use { response ->
            if (!response.isSuccessful) throw YmError.HttpStatus(response.code)
            val xml = response.body?.string() ?: throw YmError.DecodingFailed
            val host = extractXmlTag("host", xml) ?: throw YmError.DecodingFailed
            val path = extractXmlTag("path", xml) ?: throw YmError.DecodingFailed
            val ts = extractXmlTag("ts", xml) ?: throw YmError.DecodingFailed
            val s = extractXmlTag("s", xml) ?: throw YmError.DecodingFailed
            val pathWithoutSlash = if (path.startsWith("/")) path.drop(1) else path
            val sign = md5Hex(signSalt + pathWithoutSlash + s)
            return "https://$host/get-mp3/$sign/$ts$path"
        }
    }

    // MARK: - Анти-цензура (уровень 1)

    /** Возвращает ymId explicit-альтернативы или null, если подходящей нет. */
    fun findExplicitAlternative(song: Song): String? {
        val origId = song.ymId ?: return null
        val origVersionLower = (song.version ?: "").lowercase()
        val origTitleLower = song.title.lowercase()
        if (song.isExplicit && !isCleanMarker(origVersionLower) && !isCleanMarker(origTitleLower)) return null
        if (explicitAlternativeCache.containsKey(origId)) {
            val cached = explicitAlternativeCache[origId]
            return if (cached == origId) null else cached
        }

        val cleanTitle = stripCleanMarkers(song.title)
        val primaryArtist = extractPrimaryArtist(song.artist)
        val query = listOf(primaryArtist, cleanTitle)
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .joinToString(" ")
        if (query.isEmpty()) {
            explicitAlternativeCache[origId] = origId
            return null
        }

        runCatching {
            val json = execute(makeRequest("/search", query = mapOf("type" to "track", "text" to query, "page" to "0")))
            val results = json.obj("result")?.obj("tracks")?.arr("results") ?: emptyList()
            val normalizedOrigTitle = stripCleanMarkers(song.title).lowercase()
            val normalizedOrigArtist = primaryArtist.lowercase()
            val origCombined = "$origTitleLower $origVersionLower"
            val variantKeywords = listOf(
                "remix", "slowed", "speed up", "sped up", "live",
                "acoustic", "cover", "karaoke", "instrumental",
                "clean", "radio edit", "censored",
            )

            var bestId: String? = null
            var bestScore = Int.MIN_VALUE
            var bestDurationDiff = Int.MAX_VALUE

            for (dict in results) {
                val d = dict.jsonObject
                if (d.bool("available") == false) continue
                val candidate = parseTrack(d) ?: continue
                val candId = candidate.ymId ?: continue
                if (candId == origId || candidate.isExplicit != true) continue
                val candTitleLower = candidate.title.lowercase()
                val candVersionLower = (candidate.version ?: "").lowercase()
                val candCombined = "$candTitleLower $candVersionLower"

                var variantMismatch = false
                for (kw in variantKeywords) {
                    if (candCombined.contains(kw) && !origCombined.contains(kw)) { variantMismatch = true; break }
                }
                if (variantMismatch) continue
                if (stripCleanMarkers(candidate.title).lowercase() != normalizedOrigTitle) continue

                val candPrimaryArtist = extractPrimaryArtist(candidate.artist).lowercase()
                val candAllArtists = candidate.artist.lowercase()
                val artistMatches = normalizedOrigArtist.isNotEmpty() && (
                    candPrimaryArtist.contains(normalizedOrigArtist) ||
                        normalizedOrigArtist.contains(candPrimaryArtist) ||
                        candAllArtists.contains(normalizedOrigArtist)
                    )
                if (!artistMatches) continue

                val durationDiff: Int
                if (song.durationMs > 0 && candidate.durationMs > 0) {
                    durationDiff = kotlin.math.abs((candidate.durationMs - song.durationMs).toInt())
                    if (durationDiff > 15_000) continue
                } else {
                    durationDiff = 0
                }

                val cleanedOrigVer = stripCleanMarkers(song.version ?: "").lowercase()
                val cleanedCandVer = stripCleanMarkers(candidate.version ?: "").lowercase()
                var score = 0
                when {
                    cleanedCandVer.isEmpty() && cleanedOrigVer.isEmpty() -> score += 30
                    cleanedOrigVer.isNotEmpty() && cleanedCandVer == cleanedOrigVer -> score += 25
                    cleanedCandVer.isEmpty() -> score += 15
                }
                if (score > bestScore || (score == bestScore && durationDiff < bestDurationDiff)) {
                    bestScore = score
                    bestDurationDiff = durationDiff
                    bestId = candId
                }
            }
            explicitAlternativeCache[origId] = bestId ?: origId
            return bestId
        }.getOrElse {
            explicitAlternativeCache[origId] = origId
            return null
        }
    }

    // MARK: - Парсинг треков (ориентир на realId — без дубликатов)

    fun parseTrack(dict: JsonObject): Song? {
        val sub = dict.obj("substituted")
        val ymId = dict["realId"].idString()
            ?: dict["id"].idString()
            ?: sub?.get("realId").idString()
            ?: sub?.get("id").idString()
            ?: return null
        val title = dict.str("title")?.takeIf { it.isNotBlank() }
            ?: sub?.str("title")?.takeIf { it.isNotBlank() }
            ?: "Без названия"
        val artists = dict.arr("artists")?.takeIf { it.isNotEmpty() }
            ?: sub?.arr("artists")
            ?: JsonArray(emptyList())
        val artistNames = artists.mapNotNull { (it as? JsonObject)?.str("name") }
        val artist = if (artistNames.isEmpty()) "Неизвестный исполнитель" else artistNames.joinToString(", ")
        val primaryArtistId = artists.firstOrNull()?.let { (it as? JsonObject)?.get("id").idString() }
        val albums = dict.arr("albums")?.takeIf { it.isNotEmpty() }
            ?: sub?.arr("albums")
            ?: JsonArray(emptyList())
        val albumTitle = albums.firstOrNull()?.let { (it as? JsonObject)?.str("title") } ?: ""
        val durationMs = dict.int("durationMs")?.takeIf { it > 0 }
            ?: sub?.int("durationMs")
            ?: 0
        val contentWarning = dict.str("contentWarning")?.lowercase()
            ?: sub?.str("contentWarning")?.lowercase()
        val disclaimers = (dict.arr("disclaimers") ?: sub?.arr("disclaimers"))
            ?.mapNotNull { (it as? kotlinx.serialization.json.JsonPrimitive)?.content?.lowercase() }
            ?: emptyList()
        val isExplicit = contentWarning == "explicit" || disclaimers.contains("explicit")
        val version = dict.str("version") ?: sub?.str("version")

        var isLossless: Boolean? = null
        for (key in listOf("derivedQuality", "bestQuality", "availableQuality")) {
            val q = (dict.str(key) ?: sub?.str(key))?.lowercase()
            if (q != null && (q.contains("lossless") || q.contains("flac"))) { isLossless = true; break }
        }

        val firstAlbum = albums.firstOrNull() as? JsonObject
        val rawCover = dict.str("coverUri")?.takeIf { it.isNotBlank() }
            ?: dict.str("ogImage")?.takeIf { it.isNotBlank() }
            ?: firstAlbum?.str("coverUri")?.takeIf { it.isNotBlank() }
            ?: firstAlbum?.str("ogImage")?.takeIf { it.isNotBlank() }
            ?: sub?.str("coverUri")?.takeIf { it.isNotBlank() }
            ?: sub?.str("ogImage")?.takeIf { it.isNotBlank() }
            ?: (sub?.arr("albums")?.firstOrNull() as? JsonObject)?.str("coverUri")?.takeIf { it.isNotBlank() }
        val coverUrl = rawCover?.let { raw ->
            val normalized = raw.replace("%%", coverSize)
            if (normalized.startsWith("http://") || normalized.startsWith("https://")) normalized else "https://$normalized"
        }

        val uri = "ym:$ymId"
        return Song(
            id = uri,
            uri = uri,
            title = title,
            artist = artist,
            album = albumTitle,
            durationMs = durationMs.toLong(),
            coverRef = coverUrl,
            addedAt = System.currentTimeMillis(),
            ymId = ymId,
            isExplicit = isExplicit,
            isLossless = isLossless ?: false,
            version = version,
            ymArtistId = primaryArtistId,
        )
    }

    // MARK: - Хелперы

    private fun extractCoverUri(cover: JsonObject?): String? {
        cover ?: return null
        cover.str("uri")?.takeIf { it.isNotEmpty() }?.let {
            return "https://" + it.replace("%%", "400x400")
        }
        cover.arr("itemsUri")?.firstOrNull()?.let {
            val first = (it as? kotlinx.serialization.json.JsonPrimitive)?.content
            if (!first.isNullOrEmpty()) return "https://" + first.replace("%%", "400x400")
        }
        return null
    }

    private fun isCleanMarker(text: String): Boolean {
        val lower = text.lowercase()
        return lower.contains("clean") || lower.contains("radio edit") ||
            lower.contains("censored") || lower.contains("edited")
    }

    private fun stripCleanMarkers(text: String): String {
        var result = text
        val patterns = listOf(
            Regex("""\(\s*(?:clean|radio edit|censored|edited)(?:\s+version)?\s*\)""", RegexOption.IGNORE_CASE),
            Regex("""\[\s*(?:clean|radio edit|censored|edited)(?:\s+version)?\s*\]""", RegexOption.IGNORE_CASE),
            Regex("""\b(?:clean version|radio edit|censored|edited)\b""", RegexOption.IGNORE_CASE),
        )
        for (pattern in patterns) {
            result = pattern.replace(result, "")
        }
        return result.replace("  ", " ").trim()
    }

    /** Основной исполнитель (до `,`, `;`, feat., ft., x) — как в LyricsClient. */
    fun extractPrimaryArtist(artist: String): String {
        var name = artist
        for (sep in listOf(",", ";", " feat.", " ft.", " x ")) {
            val idx = name.indexOf(sep)
            if (idx > 0) { name = name.substring(0, idx); break }
        }
        return name.trim()
    }

    private fun extractXmlTag(tag: String, xml: String): String? {
        val open = "<$tag>"
        val close = "</$tag>"
        val start = xml.indexOf(open)
        if (start < 0) return null
        val valueStart = start + open.length
        val end = xml.indexOf(close, valueStart)
        if (end < 0) return null
        return xml.substring(valueStart, end)
    }

    private fun hmacSha256Base64(secret: String, data: String): String {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(secret.toByteArray(Charsets.UTF_8), "HmacSHA256"))
        val digest = mac.doFinal(data.toByteArray(Charsets.UTF_8))
        return Base64.getEncoder().encodeToString(digest).trimEnd('=')
    }

    private fun md5Hex(input: String): String {
        val digest = MessageDigest.getInstance("MD5").digest(input.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }

    companion object {
        private val ACCESS_TOKEN_REGEX = Regex(
            """(?:[#?&]|\b)(?:access_token|token)=([^&\s#?"']+)""",
            RegexOption.IGNORE_CASE,
        )
        private val Y0_TOKEN_REGEX = Regex("""y0_[A-Za-z0-9_-]+""")

        /**
         * Извлекает чистый OAuth-токен из:
         * - полной redirect-ссылки (`https://music.yandex.ru/#access_token=...&token_type=...`, `?access_token=...`, percent-encoded)
         * - строки с префиксом `OAuth ...` или `Bearer ...`
         * - произвольного текста, содержащего `y0_...`
         * - самого токена (обрезая пробелы, переводы строк, невидимые символы и кавычки).
         * Никогда не логирует токен.
         */
        fun normalizeToken(raw: String): String {
            var s = raw.trim().trim('"', '\'', '`', ' ')
            if (s.isEmpty()) return ""
            repeat(2) {
                if (s.contains('%')) {
                    val decoded = runCatching { java.net.URLDecoder.decode(s, "UTF-8") }.getOrNull()
                    if (!decoded.isNullOrEmpty() && decoded != s) s = decoded
                }
            }
            ACCESS_TOKEN_REGEX.find(s)?.groupValues?.getOrNull(1)?.let { found ->
                s = found
            }
            s = s.trim().trim('"', '\'', '`', ' ')
            if (s.startsWith("OAuth ", ignoreCase = true)) s = s.substring(6)
            if (s.startsWith("Bearer ", ignoreCase = true)) s = s.substring(7)
            Y0_TOKEN_REGEX.find(s)?.value?.let { return it }
            return s.filter { it.code in 0x21..0x7E && (it.isLetterOrDigit() || it == '_' || it == '-' || it == '.') }
        }
    }
}
