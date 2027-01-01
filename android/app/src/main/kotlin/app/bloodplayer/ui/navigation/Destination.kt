package app.bloodplayer.ui.navigation

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.ui.graphics.vector.ImageVector

/** Нижние вкладки (таб-бар). Экраны плеера/плейлиста/автора будут открываться поверх на Этапе 2. */
enum class Destination(
    val route: String,
    val label: String,
    val icon: ImageVector
) {
    Home("home", "Главная", Icons.Filled.Home),
    Library("library", "Медиатека", Icons.Filled.LibraryMusic),
    Search("search", "Поиск", Icons.Filled.Search),
    Settings("settings", "Настройки", Icons.Filled.Settings),
}
