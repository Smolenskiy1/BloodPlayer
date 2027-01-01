package app.bloodplayer.data

import app.bloodplayer.data.db.RecentDao
import app.bloodplayer.data.db.RecentEntity
import app.bloodplayer.data.db.SongDao
import app.bloodplayer.model.Song
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map

/** «Недавнее»: треки, отсортированные по времени последнего прослушивания. */
class RecentRepository(
    private val recentDao: RecentDao,
    private val songDao: SongDao,
) {

    val recent: Flow<List<Song>> = recentDao.observeAll()
        .flatMapLatest { recents ->
            val ids = recents.map { it.songId }
            if (ids.isEmpty()) {
                flowOf(emptyList())
            } else {
                songDao.observeByIds(ids).map { songs ->
                    val byId = songs.associateBy { it.id }
                    ids.mapNotNull { byId[it] }.map { it.toDomain() }
                }
            }
        }

    suspend fun record(songId: String) {
        recentDao.upsert(RecentEntity(songId, System.currentTimeMillis()))
    }
}
