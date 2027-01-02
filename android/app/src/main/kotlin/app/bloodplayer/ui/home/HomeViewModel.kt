package app.bloodplayer.ui.home

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.model.Playlist
import app.bloodplayer.model.Song
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

data class Album(
    val name: String,
    val artist: String,
    val songs: List<Song>,
    val coverRef: String? = null,
)

data class HomeArtist(
    val name: String,
    val coverRef: String?,
    val ymId: String?,
    val ymArtistId: String? = null,
    val songs: List<Song>,
)

private fun Song.isYandex(): Boolean =
    !ymId.isNullOrBlank() || uri.startsWith("ym:") || id.startsWith("ym:")

/**
 * Главная (паритет с iOS HomeView):
 * - «Недавние» (RecentRepository)
 * - «Альбомы»
 * - «Яндекс Музыка · Плейлисты» (не скрытые ym: плейлисты)
 * - «Новое и популярное» (чарт ЯМ)
 * - «Авторы» (круглые аватарки)
 * При выключенном модуле Яндекс Музыки все YM-треки и элементы полностью скрываются.
 */
class HomeViewModel(app: Application) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    private val ymEnabled = container.settingsRepository.ymEnabled
    private val offlineIds = container.offlineManager.offlineIds

    val recent: StateFlow<List<Song>> = combine(
        container.recentRepository.recent,
        ymEnabled,
        offlineIds,
    ) { list, enabled, offIds ->
        if (enabled) list
        else list.filter { !it.isYandex() || (!it.ymId.isNullOrBlank() && it.ymId in offIds) }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val songs: StateFlow<List<Song>> = combine(
        container.songRepository.songs,
        ymEnabled,
        offlineIds,
    ) { list, enabled, offIds ->
        if (enabled) list
        else list.filter { !it.isYandex() || (!it.ymId.isNullOrBlank() && it.ymId in offIds) }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val songsById: StateFlow<Map<String, Song>> = songs.map { list ->
        list.associateBy { it.id }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyMap())

    val albums: StateFlow<List<Album>> = combine(
        songs,
        container.ymRepository.albumCovers,
    ) { list, ymCovers ->
        list.groupBy { it.album.lowercase() }
            .filterKeys { it.isNotBlank() }
            .map { (key, group) ->
                val localCover = group.firstOrNull { !it.coverRef.isNullOrBlank() }?.coverRef
                Album(
                    name = group.first().album,
                    artist = group.first().artist,
                    songs = group,
                    coverRef = ymCovers[key] ?: localCover,
                )
            }
            .sortedBy { it.name.lowercase() }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val ymPlaylists: StateFlow<List<Playlist>> = combine(
        container.playlistRepository.playlists,
        ymEnabled,
    ) { list, enabled ->
        if (!enabled) emptyList()
        else list.filter { !it.isHidden && it.id.startsWith("ym:") }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val artists: StateFlow<List<HomeArtist>> = combine(
        songs,
        container.ymRepository.artistCovers,
    ) { list, ymCovers ->
        list.filter { it.artist.isNotBlank() && it.artist != "Неизвестный исполнитель" }
            .groupBy { it.artist.lowercase() }
            .values
            .sortedByDescending { it.size }
            .take(20)
            .map { group ->
                val withCover = group.firstOrNull { !it.coverRef.isNullOrBlank() } ?: group.first()
                val ymArtistId = group.firstOrNull { !it.ymArtistId.isNullOrBlank() }?.ymArtistId
                val name = group.first().artist
                HomeArtist(
                    name = name,
                    coverRef = ymCovers[name.lowercase()] ?: withCover.coverRef,
                    ymId = withCover.ymId,
                    ymArtistId = ymArtistId,
                    songs = group,
                )
            }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    private val _ymChart = MutableStateFlow<List<Song>>(emptyList())
    val ymChart: StateFlow<List<Song>> = _ymChart.asStateFlow()

    init {
        viewModelScope.launch {
            container.songRepository.scanFromMediaStore(getApplication())
        }
        viewModelScope.launch {
            combine(
                container.settingsRepository.ymEnabled,
                container.settingsRepository.offlineMode,
            ) { ymOn, offline -> ymOn && !offline }
                .distinctUntilChanged()
                .collect { shouldLoadChart ->
                    if (!shouldLoadChart) {
                        _ymChart.value = emptyList()
                    } else {
                        val tracks = withContext(Dispatchers.IO) {
                            runCatching { container.yandexMusicApi.fetchChartTracks() }
                                .getOrDefault(emptyList())
                        }
                        _ymChart.value = tracks
                    }
                }
        }
        // Приоритетная подгрузка обложек авторов и альбомов с Яндекс Музыки
        viewModelScope.launch {
            combine(
                songs,
                ymEnabled,
                container.settingsRepository.offlineMode,
            ) { list, ymOn, offline -> Triple(list, ymOn, offline) }
                .collect { (list, ymOn, offline) ->
                    if (!ymOn || offline || list.isEmpty()) return@collect
                    val artistPairs = list
                        .filter { it.artist.isNotBlank() && it.artist != "Неизвестный исполнитель" }
                        .groupBy { it.artist.lowercase() }
                        .values
                        .take(25)
                        .map { g -> g.first().artist to g.firstOrNull { !it.ymArtistId.isNullOrBlank() }?.ymArtistId }
                    val albumPairs = list
                        .filter { it.album.isNotBlank() }
                        .groupBy { it.album.lowercase() }
                        .values
                        .take(25)
                        .map { g -> g.first().album to g.first().artist }
                    launch { container.ymRepository.ensureArtistCovers(artistPairs) }
                    launch { container.ymRepository.ensureAlbumCovers(albumPairs) }
                }
        }
    }
}
