package app.bloodplayer.data

import android.content.Context
import android.net.Uri
import app.bloodplayer.data.db.SongDao
import app.bloodplayer.model.Song
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.withContext

/** Локальная медиатека (аналог SongStore + LocalLibraryScanner). */
class SongRepository(private val songDao: SongDao) {

    val songs: Flow<List<Song>> =
        songDao.observeAll().map { list -> list.map { it.toDomain() } }

    suspend fun upsertAll(songs: List<Song>) {
        if (songs.isEmpty()) return
        val existingLossless = songDao.losslessIds().toSet()
        val merged = if (existingLossless.isEmpty()) {
            songs
        } else {
            songs.map { s -> if (!s.isLossless && s.id in existingLossless) s.copy(isLossless = true) else s }
        }
        songDao.upsertAll(merged.map { it.toEntity() })
    }

    suspend fun markLossless(id: String) {
        songDao.markLossless(id)
    }

    suspend fun isLossless(id: String): Boolean = songDao.byId(id)?.isLossless == true

    suspend fun remove(id: String) {
        songDao.deleteById(id)
    }

    /** Полное сканирование MediaStore с перезаписью (upsert по id). */
    suspend fun scanFromMediaStore(context: Context): Int = withContext(Dispatchers.IO) {
        val scanned = LibraryScanner.scan(context)
        if (scanned.isNotEmpty()) upsertAll(scanned)
        scanned.size
    }

    /** Импорт выбранных аудиофайлов (OpenMultipleDocuments). */
    suspend fun importAudioUris(context: Context, uris: List<Uri>): Int = withContext(Dispatchers.IO) {
        val imported = LibraryScanner.importAudioUris(context, uris)
        if (imported.isNotEmpty()) upsertAll(imported)
        imported.size
    }

    /** Сканирование выбранной папки через SAF (OpenDocumentTree). */
    suspend fun scanFolderTree(context: Context, treeUri: Uri): Int = withContext(Dispatchers.IO) {
        val imported = LibraryScanner.scanFolderTree(context, treeUri)
        if (imported.isNotEmpty()) upsertAll(imported)
        imported.size
    }
}
