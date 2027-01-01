package app.bloodplayer.data

import android.content.Context
import app.bloodplayer.data.db.SongDao
import app.bloodplayer.model.Song
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map

/** Локальная медиатека (аналог SongStore + LocalLibraryScanner). */
class SongRepository(private val songDao: SongDao) {

    val songs: Flow<List<Song>> =
        songDao.observeAll().map { list -> list.map { it.toDomain() } }

    suspend fun upsertAll(songs: List<Song>) {
        songDao.upsertAll(songs.map { it.toEntity() })
    }

    suspend fun remove(id: String) {
        songDao.deleteById(id)
    }

    /** Полное сканирование MediaStore с перезаписью (upsert по id). */
    suspend fun scanFromMediaStore(context: Context) {
        val scanned = LibraryScanner.scan(context)
        upsertAll(scanned)
    }
}
