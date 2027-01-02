package app.bloodplayer.ui.playlist

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.viewModelScope
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.data.PlaylistRepository
import app.bloodplayer.model.Playlist
import app.bloodplayer.model.Song
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

private fun Song.isYandex(): Boolean =
    !ymId.isNullOrBlank() || uri.startsWith("ym:") || id.startsWith("ym:")

/** Экран плейлиста (в т.ч. `bloodplayer:offline`): состав, «Играть все», офлайн-управление, скрытие. */
class PlaylistDetailViewModel(
    app: Application,
    savedStateHandle: SavedStateHandle,
) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    val playlistId: String = savedStateHandle.get<String>("playlistId").orEmpty()
    val isOfflinePlaylist: Boolean = playlistId == PlaylistRepository.OFFLINE_PLAYLIST_ID

    private val ymEnabledFlow = container.settingsRepository.ymEnabled

    val offlineIds: StateFlow<Set<String>> = container.offlineManager.offlineIds
    val downloadingIds: StateFlow<Set<String>> = container.offlineManager.downloadingIds
    val offlineMode: StateFlow<Boolean> = container.settingsRepository.offlineMode
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    val playlist: StateFlow<Playlist?> = container.playlistRepository.playlists
        .map { list -> list.find { it.id == playlistId } }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), null)

    val songs: StateFlow<List<Song>> =
        if (isOfflinePlaylist) {
            combine(container.songRepository.songs, offlineIds) { all, ids ->
                all.filter { !it.ymId.isNullOrBlank() && ids.contains(it.ymId) }
            }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())
        } else {
            combine(container.songRepository.songs, playlist, ymEnabledFlow, offlineIds) { all, pl, ymOn, offIds ->
                val ids = pl?.songIds ?: emptyList()
                val byId = all.associateBy { it.id }
                val items = ids.mapNotNull { byId[it] }
                if (ymOn) items
                else items.filter { !it.isYandex() || (!it.ymId.isNullOrBlank() && it.ymId in offIds) }
            }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())
        }

    fun rename(name: String) {
        viewModelScope.launch { container.playlistRepository.rename(playlistId, name) }
    }

    fun delete() {
        viewModelScope.launch { container.playlistRepository.delete(playlistId) }
    }

    fun setHidden(hidden: Boolean) {
        viewModelScope.launch { container.playlistRepository.setHidden(playlistId, hidden) }
    }

    fun setPinned(pinned: Boolean) {
        viewModelScope.launch { container.playlistRepository.setPinned(playlistId, pinned) }
    }

    fun removeSong(songId: String) {
        viewModelScope.launch { container.playlistRepository.removeSong(playlistId, songId) }
    }

    fun downloadSong(song: Song) {
        viewModelScope.launch {
            if (!ymEnabledFlow.first()) return@launch
            container.offlineManager.downloadSong(song)
        }
    }

    fun downloadAll() {
        viewModelScope.launch {
            if (!ymEnabledFlow.first()) return@launch
            container.offlineManager.downloadSongs(songs.value)
        }
    }

    fun removeOffline(ymId: String) {
        viewModelScope.launch { container.offlineManager.removeOffline(ymId) }
    }

    fun clearAllOffline() {
        viewModelScope.launch { container.offlineManager.clearAllOffline() }
    }
}
