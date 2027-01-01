package app.bloodplayer.ui.navigation

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.ui.graphics.vector.ImageVector

/** Нижние вкладки (таб-бар). */
enum class Destination(
    val route: String,
    val label: String,
    val icon: ImageVector,
) {
    Home("home", "Главная", Icons.Filled.Home),
    Library("library", "Медиатека", Icons.Filled.LibraryMusic),
    Search("search", "Поиск", Icons.Filled.Search),
    Settings("settings", "Настройки", Icons.Filled.Settings),
}

/** Маршруты поверх таб-бара (плеер, плейлист, эквалайзер). */
object Routes {
    const val Player = "player"
    const val Equalizer = "equalizer"
    const val Playlist = "playlist/{playlistId}"
    fun playlist(id: String) = "playlist/$id"
}
