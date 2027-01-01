package app.bloodplayer

import android.content.Context
import app.bloodplayer.data.PlaylistRepository
import app.bloodplayer.data.RecentRepository
import app.bloodplayer.data.SettingsRepository
import app.bloodplayer.data.SongRepository
import app.bloodplayer.data.db.BloodPlayerDatabase

/**
 * Простой ручной DI-контейнер (до появления более сложного решения).
 * Единая точка доступа к базе, репозиториям и настройкам для сервисов и ViewModel.
 */
class AppContainer(context: Context) {

    private val database = BloodPlayerDatabase.build(context)

    val songRepository = SongRepository(database.songDao())
    val playlistRepository = PlaylistRepository(
        database.playlistDao(),
        database.playlistSongDao(),
    )
    val recentRepository = RecentRepository(database.recentDao(), database.songDao())
    val settingsRepository = SettingsRepository(context.applicationContext)
}
