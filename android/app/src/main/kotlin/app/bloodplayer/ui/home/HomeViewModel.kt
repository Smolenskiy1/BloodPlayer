package app.bloodplayer.ui.home

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.model.Song
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

data class Album(
    val name: String,
    val artist: String,
    val songs: List<Song>,
)

/**
 * Главная: «Недавнее» (RecentRepository) и «Альбомы» (группировка по названию альбома).
 * При старте сканирует MediaStore (если разрешение уже выдано).
 */
class HomeViewModel(app: Application) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    val recent: StateFlow<List<Song>> = container.recentRepository.recent
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val songs: StateFlow<List<Song>> = container.songRepository.songs
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val albums: StateFlow<List<Album>> = songs.map { list ->
        list.groupBy { it.album.lowercase() }
            .map { (_, group) ->
                Album(
                    name = group.first().album,
                    artist = group.first().artist,
                    songs = group,
                )
            }
            .sortedBy { it.name }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    init {
        viewModelScope.launch {
            container.songRepository.scanFromMediaStore(getApplication())
        }
    }
}
