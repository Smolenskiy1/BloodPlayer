package app.bloodplayer.data

import app.bloodplayer.data.db.PlaylistEntity
import app.bloodplayer.data.db.PlaylistSongEntity
import app.bloodplayer.data.db.SongEntity
import app.bloodplayer.model.Playlist
import app.bloodplayer.model.Song

fun SongEntity.toDomain(): Song = Song(
    id = id,
    uri = uri,
    title = title,
    artist = artist,
    album = album,
    durationMs = durationMs,
    coverRef = coverRef,
    addedAt = addedAt,
    ymId = ymId,
    isExplicit = isExplicit,
    isLossless = isLossless,
    version = version,
    ymArtistId = ymArtistId,
)

fun Song.toEntity(): SongEntity = SongEntity(
    id = id,
    uri = uri,
    title = title,
    artist = artist,
    album = album,
    durationMs = durationMs,
    coverRef = coverRef,
    addedAt = addedAt,
    ymId = ymId,
    isExplicit = isExplicit,
    isLossless = isLossless,
    version = version,
    ymArtistId = ymArtistId,
)

fun PlaylistEntity.toDomain(songIds: List<String>): Playlist = Playlist(
    id = id,
    name = name,
    isHidden = isHidden,
    isPinned = isPinned,
    createdAt = createdAt,
    songIds = songIds,
    coverRef = coverRef,
)

fun PlaylistSongEntity.isFor(playlistId: String): Boolean = this.playlistId == playlistId
