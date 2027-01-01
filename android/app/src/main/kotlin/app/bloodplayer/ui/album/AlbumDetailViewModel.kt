package app.bloodplayer.ui.album

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.viewModelScope
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.model.Song
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

data class AlbumDetailUiState(
    val title: String = "",
    val artist: String = "",
    val artistId: String? = null,
    val year: Int? = null,
    val coverRef: String? = null,
    val tracks: List<Song> = emptyList(),
    val loading: Boolean = false,
    val error: String? = null,
)

private fun Song.isYandex(): Boolean =
    !ymId.isNullOrBlank() || uri.startsWith("ym:") || id.startsWith("ym:")

class AlbumDetailViewModel(
    app: Application,
    savedStateHandle: SavedStateHandle,
) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    private val initialTitle: String = savedStateHandle.get<String>("title").orEmpty()
    private val initialArtist: String = savedStateHandle.get<String>("artist").orEmpty()
    private val initialAlbumId: String? = savedStateHandle.get<String>("albumId")?.takeIf { it.isNotBlank() }

    val ymEnabled: StateFlow<Boolean> = container.settingsRepository.ymEnabled
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)
    val offlineMode: StateFlow<Boolean> = container.settingsRepository.offlineMode
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)
    val offlineIds: StateFlow<Set<String>> = container.offlineManager.offlineIds
    val downloadingIds: StateFlow<Set<String>> = container.offlineManager.downloadingIds

    private val _uiState = MutableStateFlow(
        AlbumDetailUiState(title = initialTitle, artist = initialArtist),
    )
    val uiState: StateFlow<AlbumDetailUiState> = _uiState.asStateFlow()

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
                .filter { it.album.equals(initialTitle, ignoreCase = true) }

            val localCover = localTracks.firstOrNull { !it.coverRef.isNullOrBlank() }?.coverRef
            val localArtist = initialArtist.ifBlank { localTracks.firstOrNull()?.artist.orEmpty() }
            val localArtistId = localTracks.firstOrNull { !it.ymArtistId.isNullOrBlank() }?.ymArtistId

            _uiState.value = _uiState.value.copy(
                title = initialTitle,
                artist = localArtist,
                artistId = localArtistId,
                coverRef = _uiState.value.coverRef ?: localCover,
                tracks = localTracks,
                loading = ymOn && !offline,
                error = null,
            )

            if (!ymOn || offline) return@launch

            try {
                val pair = withContext(Dispatchers.IO) {
                    val resolvedId = initialAlbumId
                        ?: container.yandexMusicApi.searchAlbumId(initialTitle, localArtist)
                        ?: return@withContext null
                    container.yandexMusicApi.fetchAlbumTracks(resolvedId)
                }
                if (pair != null) {
                    val (summary, remoteTracks) = pair
                    val mergedTracks = if (remoteTracks.isNotEmpty()) remoteTracks else localTracks
                    _uiState.value = _uiState.value.copy(
                        title = summary.title.ifBlank { initialTitle },
                        artist = summary.artist.ifBlank { localArtist },
                        artistId = remoteTracks.firstOrNull { !it.ymArtistId.isNullOrBlank() }?.ymArtistId ?: localArtistId,
                        year = summary.year,
                        coverRef = summary.coverRef ?: _uiState.value.coverRef,
                        tracks = mergedTracks,
                    )
                }
            } catch (e: Exception) {
                _uiState.value = _uiState.value.copy(
                    error = if (localTracks.isEmpty()) e.message ?: "Не удалось загрузить альбом" else null,
                )
            } finally {
                _uiState.value = _uiState.value.copy(loading = false)
            }
        }
    }
}
