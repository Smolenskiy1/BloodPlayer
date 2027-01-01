package app.bloodplayer.network

import app.bloodplayer.model.Song

/** Пользователь Яндекс Музыки (result.account из /account/status). */
data class YMUser(
    val uid: String,
    val login: String,
    val displayName: String,
)

/** Разрешённый поток (Lossless FLAC / AAC / MP3). */
data class ResolvedStream(
    val urls: List<String>,
    val fileExtension: String,
    val codec: String,
    val isLossless: Boolean,
    val bitrate: Int,
)

/** Сводка альбома из brief-info. */
data class YmAlbumSummary(
    val id: String,
    val title: String,
    val artist: String,
    val year: Int?,
    val trackCount: Int,
    val coverRef: String?,
)

/** Страница автора (/artists/<id>/brief-info). */
data class YmArtistBriefInfo(
    val artistId: String,
    val name: String,
    val coverRef: String?,
    val description: String,
    val genres: List<String>,
    val likesCount: Int,
    val monthlyListeners: Int?,
    val popularTracks: List<Song>,
    val albums: List<YmAlbumSummary>,
    val similarArtists: List<Song>,
)

/** Ошибки клиента (сообщения как в Swift). */
sealed class YmError(message: String) : Exception(message) {
    data object MissingToken : YmError("Токен Яндекс Музыки не найден")
    data object DecodingFailed : YmError("Не удалось разобрать ответ API")
    data object NoDownloadInfo : YmError("Трек недоступен для воспроизведения")
    data class HttpStatus(val code: Int) : YmError("Ошибка Яндекс Музыки (HTTP $code)")
}
