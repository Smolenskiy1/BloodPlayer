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
)

data class HomeArtist(
    val name: String,
    val coverRef: String?,
    val ymId: String?,
    val songs: List<Song>,
)

/**
 * Главная (паритет с iOS HomeView):
 * - «Недавние» (RecentRepository)
 * - «Альбомы»
 * - «Яндекс Музыка · Плейлисты» (не скрытые ym: плейлисты)
 * - «Новое и популярное» (чарт ЯМ)
 * - «Авторы» (круглые аватарки)
 */
class HomeViewModel(app: Application) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    val recent: StateFlow<List<Song>> = container.recentRepository.recent
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val songs: StateFlow<List<Song>> = container.songRepository.songs
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val songsById: StateFlow<Map<String, Song>> = songs.map { list ->
        list.associateBy { it.id }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyMap())

    val albums: StateFlow<List<Album>> = songs.map { list ->
        list.groupBy { it.album.lowercase() }
            .filterKeys { it.isNotBlank() }
            .map { (_, group) ->
                Album(
                    name = group.first().album,
                    artist = group.first().artist,
                    songs = group,
                )
            }
            .sortedBy { it.name.lowercase() }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val ymPlaylists: StateFlow<List<Playlist>> = container.playlistRepository.playlists.map { list ->
        list.filter { !it.isHidden && it.id.startsWith("ym:") }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val artists: StateFlow<List<HomeArtist>> = songs.map { list ->
        list.filter { it.artist.isNotBlank() && it.artist != "Неизвестный исполнитель" }
            .groupBy { it.artist.lowercase() }
            .values
            .sortedByDescending { it.size }
            .take(20)
            .map { group ->
                val withCover = group.firstOrNull { !it.coverRef.isNullOrBlank() } ?: group.first()
                HomeArtist(
                    name = group.first().artist,
                    coverRef = withCover.coverRef,
                    ymId = withCover.ymId,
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
    }
}
