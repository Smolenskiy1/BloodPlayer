package app.bloodplayer.ui.navigation

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.Settings
import androidx.compose.ui.graphics.vector.ImageVector

/** Нижние вкладки (таб-бар). Поиск встроен внутрь Медиатеки (как на iOS). */
enum class Destination(
    val route: String,
    val label: String,
    val icon: ImageVector,
) {
    Home("home", "Главная", Icons.Filled.Home),
    Library("library", "Медиатека", Icons.Filled.LibraryMusic),
    Settings("settings", "Настройки", Icons.Filled.Settings),
}

/** Маршруты поверх таб-бара (плеер, плейлист, альбом, автор, эквалайзер). */
object Routes {
    const val Player = "player"
    const val Equalizer = "equalizer"
    const val Playlist = "playlist/{playlistId}"
    const val Artist = "artist?name={name}&artistId={artistId}"
    const val Album = "album?title={title}&artist={artist}&albumId={albumId}"

    fun playlist(id: String) = "playlist/$id"

    fun artist(name: String, artistId: String? = null): String =
        "artist?name=${android.net.Uri.encode(name)}&artistId=${android.net.Uri.encode(artistId.orEmpty())}"

    fun album(title: String, artist: String = "", albumId: String? = null): String =
        "album?title=${android.net.Uri.encode(title)}&artist=${android.net.Uri.encode(artist)}&albumId=${android.net.Uri.encode(albumId.orEmpty())}"
}
