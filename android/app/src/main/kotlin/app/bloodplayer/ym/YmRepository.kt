package app.bloodplayer.ym

import app.bloodplayer.data.PlaylistRepository
import app.bloodplayer.data.SettingsRepository
import app.bloodplayer.data.SongRepository
import app.bloodplayer.model.Song
import app.bloodplayer.network.YMUser
import app.bloodplayer.network.YandexMusicApi
import app.bloodplayer.network.YmError
import app.bloodplayer.security.TokenStore
import java.util.Collections
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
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

    /** Приоритетный кэш обложек авторов и альбомов из Яндекс Музыки. */
    private val _artistCovers = MutableStateFlow<Map<String, String>>(emptyMap())
    val artistCovers: StateFlow<Map<String, String>> = _artistCovers.asStateFlow()

    private val _albumCovers = MutableStateFlow<Map<String, String>>(emptyMap())
    val albumCovers: StateFlow<Map<String, String>> = _albumCovers.asStateFlow()

    private val attemptedArtists: MutableSet<String> = Collections.synchronizedSet(mutableSetOf())
    private val attemptedAlbums: MutableSet<String> = Collections.synchronizedSet(mutableSetOf())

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

    /** «Моя волна»: свежая пачка без автозапуска при старте; при исчерпании дедупликации сбрасывает кэш. */
    suspend fun fetchWave(queueLastTrackId: String? = null): List<Song> = withContext(Dispatchers.IO) {
        val raw = api.fetchMyWave(queueLastTrackId)
        val fresh = raw.filter { waveSeen.add(it.id) }
        if (fresh.isNotEmpty()) {
            fresh
        } else if (raw.isNotEmpty()) {
            waveSeen.clear()
            raw.forEach { waveSeen.add(it.id) }
            raw
        } else {
            emptyList()
        }
    }

    /** Подгружает аватарки авторов с Яндекс Музыки в приоритете (пачками по 4). */
    suspend fun ensureArtistCovers(artists: List<Pair<String, String?>>) = withContext(Dispatchers.IO) {
        if (!settingsRepository.ymEnabled.first() || settingsRepository.offlineMode.first()) return@withContext
        val pending = artists
            .filter { (name, _) -> name.isNotBlank() && name != "Неизвестный исполнитель" }
            .distinctBy { it.first.lowercase() }
            .filter { (name, _) -> attemptedArtists.add(name.lowercase()) }
            .take(25)
        for (chunk in pending.chunked(4)) {
            val found = coroutineScope {
                chunk.map { (name, artistId) ->
                    async {
                        val cover = runCatching { api.fetchArtistCover(artistId, name) }.getOrNull()
                        if (!cover.isNullOrBlank()) name.lowercase() to cover else null
                    }
                }.awaitAll().filterNotNull()
            }
            if (found.isNotEmpty()) {
                _artistCovers.update { it + found }
            }
        }
    }

    /** Подгружает обложки альбомов с Яндекс Музыки в приоритете (пачками по 4). */
    suspend fun ensureAlbumCovers(albums: List<Pair<String, String>>) = withContext(Dispatchers.IO) {
        if (!settingsRepository.ymEnabled.first() || settingsRepository.offlineMode.first()) return@withContext
        val pending = albums
            .filter { (title, _) -> title.isNotBlank() && title != "Неизвестный альбом" && title != "Локальные файлы" }
            .distinctBy { it.first.lowercase() }
            .filter { (title, _) -> attemptedAlbums.add(title.lowercase()) }
            .take(25)
        for (chunk in pending.chunked(4)) {
            val found = coroutineScope {
                chunk.map { (title, artist) ->
                    async {
                        val cover = runCatching { api.fetchAlbumCover(title, artist) }.getOrNull()
                        if (!cover.isNullOrBlank()) title.lowercase() to cover else null
                    }
                }.awaitAll().filterNotNull()
            }
            if (found.isNotEmpty()) {
                _albumCovers.update { it + found }
            }
        }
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
