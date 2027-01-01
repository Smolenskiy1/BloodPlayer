package app.bloodplayer.offline

import android.content.Context
import app.bloodplayer.model.Song
import app.bloodplayer.network.YandexMusicApi
import java.io.File
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request

/**
 * Менеджер офлайн-хранилища (Этап 4):
 * - Скачанные треки: `filesDir/offline/ym_<id>.<ext>` (не затрагиваются «Очистить кэш»)
 * - Обложки скачанных треков: `filesDir/offline_covers/ym_<id>.jpg` (не затрагиваются «Очистить кэш»)
 * - Атомарная запись через `.tmp` + rename.
 */
class OfflineManager(
    private val context: Context,
    private val api: YandexMusicApi,
) {
    private val offlineDir = File(context.filesDir, "offline").apply { mkdirs() }
    private val coversDir = File(context.filesDir, "offline_covers").apply { mkdirs() }

    private val client = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(60, TimeUnit.SECONDS)
        .followRedirects(true)
        .build()

    private val _offlineIds = MutableStateFlow<Set<String>>(emptySet())
    val offlineIds: StateFlow<Set<String>> = _offlineIds.asStateFlow()

    private val _downloadingIds = MutableStateFlow<Set<String>>(emptySet())
    val downloadingIds: StateFlow<Set<String>> = _downloadingIds.asStateFlow()

    private val _offlineBytes = MutableStateFlow(0L)
    val offlineBytes: StateFlow<Long> = _offlineBytes.asStateFlow()

    private val _cacheBytes = MutableStateFlow(0L)
    val cacheBytes: StateFlow<Long> = _cacheBytes.asStateFlow()

    init {
        refreshIndex()
    }

    /** Пересканирует локальные папки `offline/` и `offline_covers/`, обновляет размеры. */
    fun refreshIndex() {
        val ids = mutableSetOf<String>()
        var offSize = 0L
        offlineDir.listFiles().orEmpty().forEach { f ->
            if (f.isFile && !f.name.endsWith(".tmp")) {
                val id = parseYmId(f.name)
                if (id != null && f.length() > 0L) {
                    ids.add(id)
                }
                offSize += f.length()
            }
        }
        coversDir.listFiles().orEmpty().forEach { f ->
            if (f.isFile && !f.name.endsWith(".tmp")) {
                offSize += f.length()
            }
        }
        _offlineIds.value = ids
        _offlineBytes.value = offSize
        _cacheBytes.value = dirSize(context.cacheDir)
    }

    fun refreshSizes() {
        _offlineBytes.value = dirSize(offlineDir) + dirSize(coversDir)
        _cacheBytes.value = dirSize(context.cacheDir)
    }

    fun localFileFor(ymId: String): File? {
        for (ext in AUDIO_EXTS) {
            val f = File(offlineDir, "ym_$ymId.$ext")
            if (f.exists() && f.length() > 0L) return f
        }
        return null
    }

    fun localCoverFor(ymId: String): File? {
        val f = File(coversDir, "ym_$ymId.jpg")
        return if (f.exists() && f.length() > 0L) f else null
    }

    /** Возвращает true, если трек доступен без интернета (локальный файл или скачанный ЯМ). */
    fun isOfflineAvailable(song: Song): Boolean {
        val ymId = song.ymId
        if (ymId.isNullOrBlank()) return !song.uri.startsWith("yt:")
        return _offlineIds.value.contains(ymId) || localFileFor(ymId) != null
    }

    /** Выбирает локальную офлайн-обложку (если есть), иначе сетевой URL. */
    fun resolveCoverModel(coverRef: String?, ymId: String?): Any? {
        if (!ymId.isNullOrBlank()) {
            localCoverFor(ymId)?.let { return it }
        }
        return coverRef?.takeIf { it.isNotBlank() }
    }

    /** Скачивает один трек Яндекс Музыки и его обложку в постоянное офлайн-хранилище. */
    suspend fun downloadSong(song: Song): Boolean = withContext(Dispatchers.IO) {
        val ymId = song.ymId?.takeIf { it.isNotBlank() } ?: return@withContext false
        if (localFileFor(ymId) != null) {
            if (localCoverFor(ymId) == null && !song.coverRef.isNullOrBlank()) {
                downloadToFile(song.coverRef!!, File(coversDir, "ym_$ymId.jpg"), verifyImage = true)
                refreshSizes()
            }
            return@withContext true
        }
        if (!_downloadingIds.value.contains(ymId)) {
            _downloadingIds.update { it + ymId }
        }
        try {
            val targetId = runCatching { api.findExplicitAlternative(song) }.getOrNull() ?: ymId
            val stream = api.resolveStream(targetId)
            val url = stream.urls.firstOrNull() ?: return@withContext false
            val ext = if (stream.isLossless) "flac" else "mp3"
            val dest = File(offlineDir, "ym_$ymId.$ext")
            val ok = downloadToFile(url, dest, verifyImage = false)
            if (!ok) return@withContext false

            if (!song.coverRef.isNullOrBlank()) {
                downloadToFile(song.coverRef!!, File(coversDir, "ym_$ymId.jpg"), verifyImage = true)
            }
            _offlineIds.update { it + ymId }
            refreshSizes()
            true
        } catch (_: Exception) {
            false
        } finally {
            _downloadingIds.update { it - ymId }
        }
    }

    /** Скачивает список треков последовательно (используется для плейлистов и альбомов). */
    suspend fun downloadSongs(songs: List<Song>) = withContext(Dispatchers.IO) {
        val ymSongs = songs.filter { !it.ymId.isNullOrBlank() }
        for (song in ymSongs) {
            downloadSong(song)
        }
    }

    /** Удаляет один скачанный трек и его офлайн-обложку. */
    suspend fun removeOffline(ymId: String) = withContext(Dispatchers.IO) {
        for (ext in AUDIO_EXTS) {
            File(offlineDir, "ym_$ymId.$ext").delete()
        }
        File(coversDir, "ym_$ymId.jpg").delete()
        _offlineIds.update { it - ymId }
        refreshSizes()
    }

    /** Полная очистка всех скачанных треков и офлайн-обложек. */
    suspend fun clearAllOffline() = withContext(Dispatchers.IO) {
        offlineDir.listFiles().orEmpty().forEach { it.delete() }
        coversDir.listFiles().orEmpty().forEach { it.delete() }
        _offlineIds.value = emptySet()
        _downloadingIds.value = emptySet()
        refreshSizes()
    }

    /** Очищает только временный кэш (НЕ трогает `offline/` и `offline_covers/`). */
    suspend fun clearCache() = withContext(Dispatchers.IO) {
        context.cacheDir.listFiles().orEmpty().forEach { it.deleteRecursively() }
        refreshSizes()
    }

    private fun downloadToFile(url: String, dest: File, verifyImage: Boolean): Boolean {
        val tmp = File(dest.parentFile, dest.name + ".tmp")
        return try {
            val req = Request.Builder().url(url).build()
            client.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return false
                val body = resp.body ?: return false
                tmp.outputStream().use { out ->
                    body.byteStream().copyTo(out)
                }
            }
            if (tmp.length() <= 0L) {
                tmp.delete()
                return false
            }
            if (verifyImage && !looksLikeImage(tmp)) {
                tmp.delete()
                return false
            }
            if (dest.exists()) dest.delete()
            tmp.renameTo(dest)
        } catch (_: Exception) {
            tmp.delete()
            false
        }
    }

    private fun looksLikeImage(file: File): Boolean {
        val head = ByteArray(12)
        val n = file.inputStream().use { it.read(head) }
        if (n < 4) return false
        val isJpeg = head[0] == 0xFF.toByte() && head[1] == 0xD8.toByte()
        val isPng = head[0] == 0x89.toByte() && head[1] == 0x50.toByte() && head[2] == 0x4E.toByte() && head[3] == 0x47.toByte()
        val isWebp = n >= 12 &&
            head[0] == 'R'.code.toByte() && head[1] == 'I'.code.toByte() && head[2] == 'F'.code.toByte() && head[3] == 'F'.code.toByte() &&
            head[8] == 'W'.code.toByte() && head[9] == 'E'.code.toByte() && head[10] == 'B'.code.toByte() && head[11] == 'P'.code.toByte()
        return isJpeg || isPng || isWebp
    }

    private fun parseYmId(name: String): String? {
        if (!name.startsWith("ym_")) return null
        val dot = name.lastIndexOf('.')
        if (dot <= 3) return null
        return name.substring(3, dot)
    }

    private fun dirSize(dir: File?): Long {
        if (dir == null || !dir.exists()) return 0L
        var total = 0L
        dir.walkTopDown().forEach { if (it.isFile) total += it.length() }
        return total
    }

    companion object {
        private val AUDIO_EXTS = listOf("flac", "mp3", "m4a", "ogg")

        fun formatSize(bytes: Long): String {
            if (bytes < 1024L * 1024L) return "${bytes / 1024L} КБ"
            val mb10 = bytes * 10L / (1024L * 1024L)
            return "${mb10 / 10L}.${mb10 % 10L} МБ"
        }
    }
}
