package app.bloodplayer.ui.library

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.model.Playlist
import app.bloodplayer.model.Song
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

enum class LibraryFilter { ALL, PLAYLISTS, ALBUMS, ARTISTS, HIDDEN }

/**
 * Медиатека: фильтры Все / Плейлисты / Альбомы / Авторы / Скрытые,
 * локальный поиск по названию/исполнителю/альбому, CRUD плейлистов.
 */
class LibraryViewModel(app: Application) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    val songs: StateFlow<List<Song>> = container.songRepository.songs
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val playlists: StateFlow<List<Playlist>> = container.playlistRepository.playlists
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val offlineIds: StateFlow<Set<String>> = container.offlineManager.offlineIds
    val downloadingIds: StateFlow<Set<String>> = container.offlineManager.downloadingIds
    val offlineMode: StateFlow<Boolean> = container.settingsRepository.offlineMode
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    private val _searchQuery = MutableStateFlow("")
    val searchQuery: StateFlow<String> = _searchQuery

    private val _filter = MutableStateFlow(LibraryFilter.ALL)
    val filter: StateFlow<LibraryFilter> = _filter

    val visiblePlaylists: StateFlow<List<Playlist>> =
        combine(playlists, _filter) { list, f ->
            when (f) {
                LibraryFilter.HIDDEN -> list.filter { it.isHidden }
                else -> list.filter { !it.isHidden }
            }
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val albums: StateFlow<List<String>> = songs.map { list ->
        list.map { it.album }.distinct().sorted()
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val artists: StateFlow<List<String>> = songs.map { list ->
        list.map { it.artist }.distinct().sorted()
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val filteredSongs: StateFlow<List<Song>> =
        combine(songs, _searchQuery) { list, query ->
            if (query.isBlank()) list
            else {
                val q = query.trim().lowercase()
                list.filter {
                    it.title.lowercase().contains(q) ||
                        it.artist.lowercase().contains(q) ||
                        it.album.lowercase().contains(q)
                }
            }
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    fun setSearchQuery(q: String) {
        _searchQuery.value = q
    }

    fun setFilter(f: LibraryFilter) {
        _filter.value = f
    }

    fun refreshScan() {
        viewModelScope.launch {
            container.songRepository.scanFromMediaStore(getApplication())
        }
    }

    fun createPlaylist(name: String) {
        viewModelScope.launch {
            container.playlistRepository.create(name)
        }
    }

    fun renamePlaylist(id: String, name: String) {
        viewModelScope.launch {
            container.playlistRepository.rename(id, name)
        }
    }

    fun deletePlaylist(id: String) {
        viewModelScope.launch {
            container.playlistRepository.delete(id)
        }
    }

    fun setPlaylistHidden(id: String, hidden: Boolean) {
        viewModelScope.launch {
            container.playlistRepository.setHidden(id, hidden)
        }
    }

    fun addSongToPlaylist(playlistId: String, songId: String) {
        viewModelScope.launch {
            container.playlistRepository.addSong(playlistId, songId)
        }
    }

    fun removeSongFromLibrary(songId: String) {
        viewModelScope.launch {
            container.songRepository.remove(songId)
        }
    }

    fun playPlaylist(player: app.bloodplayer.player.PlayerViewModel, playlist: Playlist) {
        val byId = songs.value.associateBy { it.id }
        val items = playlist.songIds.mapNotNull { byId[it] }
        player.playSongs(items)
    }

    fun downloadSong(song: Song) {
        viewModelScope.launch { container.offlineManager.downloadSong(song) }
    }

    fun removeOffline(ymId: String) {
        viewModelScope.launch { container.offlineManager.removeOffline(ymId) }
    }

    fun importLink(
        rawUrl: String,
        saveToLibrary: Boolean,
        onResult: (Result<Song>) -> Unit,
    ) {
        viewModelScope.launch {
            val extracted = container.streamExtractor.extract(rawUrl)
            val result = extracted.map { t ->
                val song = Song(
                    id = t.id,
                    uri = "yt:${t.sourceUrl}",
                    title = t.title,
                    artist = t.artist,
                    album = "По ссылке",
                    durationMs = t.durationMs,
                    coverRef = t.coverRef,
                    addedAt = System.currentTimeMillis(),
                )
                if (saveToLibrary) {
                    container.songRepository.upsertAll(listOf(song))
                }
                song
            }
            onResult(result)
        }
    }
}
