package app.bloodplayer

import android.content.Context
import app.bloodplayer.data.PlaylistRepository
import app.bloodplayer.data.RecentRepository
import app.bloodplayer.data.SettingsRepository
import app.bloodplayer.data.SongRepository
import app.bloodplayer.data.db.BloodPlayerDatabase
import app.bloodplayer.model.Song
import app.bloodplayer.network.YandexMusicApi
import app.bloodplayer.security.TokenStore
import app.bloodplayer.ym.YmRepository

/**
 * Простой ручной DI-контейнер. Единая точка доступа к базе, репозиториям,
 * хранилищу токенов и API Яндекс Музыки.
 */
class AppContainer(context: Context) {

    private val database = BloodPlayerDatabase.build(context)

    val tokenStore = TokenStore(context)
    val settingsRepository = SettingsRepository(context.applicationContext)

    val songRepository = SongRepository(database.songDao())
    val playlistRepository = PlaylistRepository(
        database.playlistDao(),
        database.playlistSongDao(),
    )
    val recentRepository = RecentRepository(database.recentDao(), database.songDao())

    val yandexMusicApi = YandexMusicApi(tokenProvider = { tokenStore.yandexMusicToken })

    val ymRepository = YmRepository(
        api = yandexMusicApi,
        songRepository = songRepository,
        playlistRepository = playlistRepository,
        tokenStore = tokenStore,
        settingsRepository = settingsRepository,
    )

    /** Резолвер URL для воспроизведения: ym:-треки → стрим (анти-цензура + Lossless). */
    val ymPlaybackUrlResolver: suspend (Song) -> String? = { song ->
        ymRepository.resolveStreamUrl(song)
    }
}
