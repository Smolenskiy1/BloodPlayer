package app.bloodplayer.data.db

import androidx.room.Entity
import androidx.room.PrimaryKey

/** Трек в локальной библиотеке (маппится из app.bloodplayer.model.Song). */
@Entity(tableName = "songs")
data class SongEntity(
    @PrimaryKey val id: String,
    val uri: String,
    val title: String,
    val artist: String,
    val album: String,
    val durationMs: Long,
    val coverRef: String? = null,
    val addedAt: Long,
    // Опциональные поля (SPEC §2) — backward-compatible
    val ymId: String? = null,
    val isExplicit: Boolean = false,
    val isLossless: Boolean = false,
    val version: String? = null,
    val ymArtistId: String? = null,
)

@Entity(tableName = "playlists")
data class PlaylistEntity(
    @PrimaryKey val id: String,
    val name: String,
    val isHidden: Boolean = false,
    val isPinned: Boolean = false,
    val createdAt: Long,
    val coverRef: String? = null,
)

@Entity(tableName = "playlist_songs", primaryKeys = ["playlistId", "position"])
data class PlaylistSongEntity(
    val playlistId: String,
    val songId: String,
    val position: Int,
)

@Entity(tableName = "recent")
data class RecentEntity(
    @PrimaryKey val songId: String,
    val playedAt: Long,
)
