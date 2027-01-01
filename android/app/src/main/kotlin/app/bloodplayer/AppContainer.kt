package app.bloodplayer

import android.content.Context
import android.net.Uri
import app.bloodplayer.data.PlaylistRepository
import app.bloodplayer.data.RecentRepository
import app.bloodplayer.data.SettingsRepository
import app.bloodplayer.data.SongRepository
import app.bloodplayer.data.db.BloodPlayerDatabase
import app.bloodplayer.model.Song
import app.bloodplayer.network.LyricsClient
import app.bloodplayer.network.StreamExtractorClient
import app.bloodplayer.network.UpdateChecker
import app.bloodplayer.network.YandexMusicApi
import app.bloodplayer.offline.OfflineManager
import app.bloodplayer.security.TokenStore
import app.bloodplayer.ym.YmRepository
import kotlinx.coroutines.flow.first

/**
 * Простой ручной DI-контейнер. Единая точка доступа к базе, репозиториям,
 * хранилищу токенов, офлайн-хранилищу и API Яндекс Музыки.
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

    val lyricsClient = LyricsClient(context = context.applicationContext)
    val streamExtractor = StreamExtractorClient()
    val updateChecker = UpdateChecker()

    val offlineManager = OfflineManager(
        context = context.applicationContext,
        api = yandexMusicApi,
    )

    val ymRepository = YmRepository(
        api = yandexMusicApi,
        songRepository = songRepository,
        playlistRepository = playlistRepository,
        tokenStore = tokenStore,
        settingsRepository = settingsRepository,
    )

    /** Резолвер URL для воспроизведения: сначала локальный офлайн-файл, иначе стрим ЯМ. */
    val ymPlaybackUrlResolver: suspend (Song) -> String? = { song ->
        if (!settingsRepository.ymEnabled.first()) {
            null
        } else {
            val ymId = song.ymId
            val local = if (!ymId.isNullOrBlank()) offlineManager.localFileFor(ymId) else null
            if (local != null) {
                Uri.fromFile(local).toString()
            } else if (settingsRepository.offlineMode.first()) {
                null
            } else {
                ymRepository.resolveStreamUrl(song)
            }
        }
    }
}
