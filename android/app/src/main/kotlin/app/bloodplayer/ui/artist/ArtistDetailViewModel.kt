package app.bloodplayer.ui.artist

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.viewModelScope
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.model.Song
import app.bloodplayer.network.YmAlbumSummary
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

data class ArtistDetailUiState(
    val name: String = "",
    val coverRef: String? = null,
    val description: String = "",
    val genres: List<String> = emptyList(),
    val likesCount: Int = 0,
    val monthlyListeners: Int? = null,
    val tracks: List<Song> = emptyList(),
    val albums: List<YmAlbumSummary> = emptyList(),
    val similarArtists: List<Song> = emptyList(),
    val loading: Boolean = false,
    val error: String? = null,
)

private fun Song.isYandex(): Boolean =
    !ymId.isNullOrBlank() || uri.startsWith("ym:") || id.startsWith("ym:")

class ArtistDetailViewModel(
    app: Application,
    savedStateHandle: SavedStateHandle,
) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    private val initialName: String = savedStateHandle.get<String>("name").orEmpty()
    private val initialArtistId: String? = savedStateHandle.get<String>("artistId")?.takeIf { it.isNotBlank() }

    val ymEnabled: StateFlow<Boolean> = container.settingsRepository.ymEnabled
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)
    val offlineMode: StateFlow<Boolean> = container.settingsRepository.offlineMode
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)
    val offlineIds: StateFlow<Set<String>> = container.offlineManager.offlineIds
    val downloadingIds: StateFlow<Set<String>> = container.offlineManager.downloadingIds

    private val _uiState = MutableStateFlow(ArtistDetailUiState(name = initialName))
    val uiState: StateFlow<ArtistDetailUiState> = _uiState.asStateFlow()

    init {
        load()
    }

    fun downloadSong(song: Song) {
        viewModelScope.launch {
            if (!container.settingsRepository.ymEnabled.first()) return@launch
            container.offlineManager.downloadSong(song)
        }
    }

    fun removeOffline(ymId: String) {
        viewModelScope.launch { container.offlineManager.removeOffline(ymId) }
    }

    fun load() {
        viewModelScope.launch {
            val ymOn = container.settingsRepository.ymEnabled.first()
            val offline = container.settingsRepository.offlineMode.first()

            val allSongs = container.songRepository.songs.first()
            val localTracks = allSongs
                .filter { ymOn || !it.isYandex() }
                .filter { it.artist.equals(initialName, ignoreCase = true) }

            val localCover = localTracks.firstOrNull { !it.coverRef.isNullOrBlank() }?.coverRef
            val localArtistId = initialArtistId ?: localTracks.firstOrNull { !it.ymArtistId.isNullOrBlank() }?.ymArtistId

            _uiState.value = _uiState.value.copy(
                name = initialName,
                coverRef = _uiState.value.coverRef ?: localCover,
                tracks = localTracks,
                loading = ymOn && !offline,
                error = null,
            )

            if (!ymOn || offline) return@launch

            try {
                val brief = withContext(Dispatchers.IO) {
                    val primaryName = container.yandexMusicApi.extractPrimaryArtist(initialName)
                    val resolvedId = localArtistId
                        ?: container.yandexMusicApi.searchArtistId(primaryName)
                        ?: return@withContext null
                    container.yandexMusicApi.fetchArtistBriefInfo(resolvedId)
                }
                if (brief != null) {
                    val mergedTracks = if (brief.popularTracks.isNotEmpty()) brief.popularTracks else localTracks
                    _uiState.value = _uiState.value.copy(
                        name = brief.name.ifBlank { initialName },
                        coverRef = brief.coverRef ?: _uiState.value.coverRef,
                        description = brief.description,
                        genres = brief.genres,
                        likesCount = brief.likesCount,
                        monthlyListeners = brief.monthlyListeners,
                        tracks = mergedTracks,
                        albums = brief.albums,
                        similarArtists = brief.similarArtists,
                    )
                }
            } catch (e: Exception) {
                _uiState.value = _uiState.value.copy(
                    error = if (localTracks.isEmpty()) e.message ?: "Не удалось загрузить автора" else null,
                )
            } finally {
                _uiState.value = _uiState.value.copy(loading = false)
            }
        }
    }
}
