package app.bloodplayer.data

import app.bloodplayer.data.db.PlaylistDao
import app.bloodplayer.data.db.PlaylistEntity
import app.bloodplayer.data.db.PlaylistSongDao
import app.bloodplayer.data.db.PlaylistSongEntity
import app.bloodplayer.model.Playlist
import java.util.UUID
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.map

/** Плейлисты + состав (защита от дубликатов: одна запись songId в плейлисте). */
class PlaylistRepository(
    private val playlistDao: PlaylistDao,
    private val playlistSongDao: PlaylistSongDao,
) {

    val playlists: Flow<List<Playlist>> =
        combine(playlistDao.observeAll(), playlistSongDao.observeAll()) { playlists, links ->
            playlists.map { p ->
                p.toDomain(
                    links.filter { it.isFor(p.id) }
                        .sortedBy { it.position }
                        .map { it.songId }
                )
            }
        }.map { list -> list.sortedByDescending { it.createdAt } }

    suspend fun create(name: String): String {
        val id = "pl:${UUID.randomUUID()}"
        playlistDao.insert(
            PlaylistEntity(id = id, name = name, createdAt = System.currentTimeMillis())
        )
        return id
    }

    suspend fun rename(id: String, name: String) {
        playlistDao.rename(id, name)
    }

    suspend fun delete(id: String) {
        playlistSongDao.deleteForPlaylist(id)
        playlistDao.delete(id)
    }

    suspend fun setHidden(id: String, hidden: Boolean) {
        playlistDao.setHidden(id, hidden)
    }

    suspend fun setPinned(id: String, pinned: Boolean) {
        playlistDao.setPinned(id, pinned)
    }

    suspend fun addSong(playlistId: String, songId: String) {
        val position = playlistSongDao.nextPosition(playlistId)
        playlistSongDao.insert(PlaylistSongEntity(playlistId, songId, position))
    }

    suspend fun removeSong(playlistId: String, songId: String) {
        playlistSongDao.removeSong(playlistId, songId)
    }

    /**
     * Плейлист Яндекс Музыки (id = URI `ym:pl:...` / `ym:liked`): пересоздание состава.
     * Скрытые (isHidden) сохраняются и не возвращаются после повторного синка.
     */
    suspend fun upsertYmPlaylist(
        id: String,
        name: String,
        songIds: List<String>,
        hidden: Boolean = false,
        coverRef: String? = null,
    ) {
        val existing = playlistDao.byId(id)
        val keepHidden = existing?.isHidden ?: hidden
        val keepPinned = existing?.isPinned ?: false
        val createdAt = existing?.createdAt ?: System.currentTimeMillis()
        val keepCover = coverRef ?: existing?.coverRef
        playlistDao.insert(
            PlaylistEntity(
                id = id,
                name = name,
                isHidden = keepHidden,
                isPinned = keepPinned,
                createdAt = createdAt,
                coverRef = keepCover,
            )
        )
        if (songIds.isNotEmpty()) {
            playlistSongDao.deleteForPlaylist(id)
            songIds.forEachIndexed { index, songId ->
                playlistSongDao.insert(PlaylistSongEntity(playlistId = id, songId = songId, position = index))
            }
        }
    }

    companion object {
        const val OFFLINE_PLAYLIST_ID = "bloodplayer:offline"
        const val LIKED_PLAYLIST_ID = "bloodplayer:liked"
    }
}
