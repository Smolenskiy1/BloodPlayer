package app.bloodplayer.ui.playlist

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.viewModelScope
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.model.Playlist
import app.bloodplayer.model.Song
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

/** Экран плейлиста: состав, «Играть все», редактирование/удаление/скрытие. */
class PlaylistDetailViewModel(
    app: Application,
    savedStateHandle: SavedStateHandle,
) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    val playlistId: String = savedStateHandle.get<String>("playlistId").orEmpty()

    val playlist: StateFlow<Playlist?> = container.playlistRepository.playlists
        .map { list -> list.find { it.id == playlistId } }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), null)

    val songs: StateFlow<List<Song>> =
        combine(container.songRepository.songs, playlist) { all, pl ->
            val ids = pl?.songIds ?: emptyList()
            val byId = all.associateBy { it.id }
            ids.mapNotNull { byId[it] }
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    fun rename(name: String) {
        viewModelScope.launch { container.playlistRepository.rename(playlistId, name) }
    }

    fun delete() {
        viewModelScope.launch { container.playlistRepository.delete(playlistId) }
    }

    fun setHidden(hidden: Boolean) {
        viewModelScope.launch { container.playlistRepository.setHidden(playlistId, hidden) }
    }

    fun removeSong(songId: String) {
        viewModelScope.launch { container.playlistRepository.removeSong(playlistId, songId) }
    }
}
