package app.bloodplayer.ym

import app.bloodplayer.data.PlaylistRepository
import app.bloodplayer.data.SettingsRepository
import app.bloodplayer.data.SongRepository
import app.bloodplayer.model.Song
import app.bloodplayer.network.YMUser
import app.bloodplayer.network.YandexMusicApi
import app.bloodplayer.network.YmError
import app.bloodplayer.security.TokenStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext

/**
 * Оркестрация Яндекс Музыки: модуль, токен, аккаунт, синхронизация (лайки/плейлисты),
 * волна, поиск, стриминг. Все сетевые вызовы — на Dispatchers.IO.
 */
class YmRepository(
    private val api: YandexMusicApi,
    private val songRepository: SongRepository,
    private val playlistRepository: PlaylistRepository,
    private val tokenStore: TokenStore,
    private val settingsRepository: SettingsRepository,
) {
    private val _account = MutableStateFlow<YMUser?>(null)
    val account: StateFlow<YMUser?> = _account.asStateFlow()

    /** Дедупликация Я.Волны внутри сессии (ymWaveSeen). */
    private val waveSeen = mutableSetOf<String>()

    fun isLoggedIn(): Boolean = tokenStore.hasToken()

    /** При включении модуля токен сохраняется (удаляется только кнопкой «Выйти»). */
    suspend fun setModuleEnabled(enabled: Boolean) = withContext(Dispatchers.IO) {
        settingsRepository.setYmEnabled(enabled)
    }

    /** Сохраняет токен только после успешной проверки /account/status (поддерживает и полную ссылку с access_token=...). */
    suspend fun saveToken(rawToken: String): Result<YMUser> = withContext(Dispatchers.IO) {
        runCatching {
            val clean = YandexMusicApi.normalizeToken(rawToken)
            require(clean.isNotEmpty()) { "Не удалось извлечь OAuth-токен" }
            val user = api.fetchAccountStatusWithToken(clean)
            tokenStore.yandexMusicToken = clean
            _account.value = user
            user
        }
    }

    suspend fun logout() = withContext(Dispatchers.IO) {
        tokenStore.clear()
        _account.value = null
        waveSeen.clear()
    }

    suspend fun refreshAccount() = withContext(Dispatchers.IO) {
        if (!tokenStore.hasToken()) return@withContext
        runCatching { api.fetchAccountStatus() }
            .onSuccess { _account.value = it }
    }

    /**
     * Синхронизация «Мне нравится» (чанки 50+100) и плейлистов в Room.
     * Токен при выключенном модуле не удаляется (инвариант).
     */
    suspend fun syncLibrary(): Result<Unit> = withContext(Dispatchers.IO) {
        try {
            val user = api.fetchAccountStatus()
            _account.value = user
            val uid = user.uid

            // 1. «Мне нравится» (Яндекс): чанки (50 + 100), с прогрессивным сохранением в Room.
            val likedIds = api.fetchLikedTrackIds(uid)
            val likedSongs = mutableListOf<Song>()
            var start = 0
            var firstChunk = true
            while (start < likedIds.size) {
                val size = if (firstChunk) 50 else 100
                firstChunk = false
                val idChunk = likedIds.subList(start, minOf(start + size, likedIds.size))
                start += idChunk.size
                val chunkSongs = mutableListOf<Song>()
                api.fetchTracksBatch(idChunk) { _, songs ->
                    chunkSongs += songs
                }
                if (chunkSongs.isNotEmpty()) {
                    songRepository.upsertAll(chunkSongs)
                    likedSongs += chunkSongs
                }
            }
            if (likedSongs.isNotEmpty()) {
                playlistRepository.upsertYmPlaylist(
                    id = "ym:liked",
                    name = "Мне нравится (Яндекс)",
                    songIds = likedSongs.map { it.id },
                    coverRef = likedSongs.firstOrNull()?.coverRef,
                )
            }

            // 2. Плейлисты пользователя + понравившиеся (чужие) плейлисты.
            val ownMetas = runCatching { api.fetchUserPlaylists(uid) }.getOrDefault(emptyList())
            val likedMetas = runCatching { api.fetchLikedPlaylists(uid) }.getOrDefault(emptyList())
            val metas = (ownMetas + likedMetas).distinctBy { it.uri }

            for (meta in metas) {
                runCatching {
                    val songs = api.fetchPlaylistTracks(meta.ownerUid, meta.kind)
                    if (songs.isNotEmpty()) {
                        songRepository.upsertAll(songs)
                    }
                    playlistRepository.upsertYmPlaylist(
                        id = meta.uri,
                        name = meta.title,
                        songIds = songs.map { it.id },
                        coverRef = meta.coverRef ?: songs.firstOrNull()?.coverRef,
                    )
                }
            }
            Result.success(Unit)
        } catch (e: Exception) {
            Result.failure(e)
        }
    }

    /** «Моя волна»: свежая пачка без автозапуска при старте (SPEC §6). */
    suspend fun fetchWave(queueLastTrackId: String? = null): List<Song> = withContext(Dispatchers.IO) {
        api.fetchMyWave(queueLastTrackId).filter { waveSeen.add(it.id) }
    }

    fun clearWaveSeen() {
        waveSeen.clear()
    }

    suspend fun searchTracks(query: String): List<Song> = withContext(Dispatchers.IO) {
        api.searchTracks(query)
    }

    /** Разрешение потока для воспроизведения ym:-трека (анти-цензура + Lossless). */
    suspend fun resolveStreamUrl(song: Song): String? = withContext(Dispatchers.IO) {
        val ymId = song.ymId ?: return@withContext null
        runCatching {
            val altId = api.findExplicitAlternative(song) ?: ymId
            val resolved = api.resolveStream(altId)
            if (resolved.isLossless) {
                songRepository.markLossless(song.id)
            }
            resolved.urls.firstOrNull()
        }.getOrNull()
    }

    suspend fun syncDataSaver(enabled: Boolean) = withContext(Dispatchers.IO) {
        api.dataSaver = enabled
    }
}
