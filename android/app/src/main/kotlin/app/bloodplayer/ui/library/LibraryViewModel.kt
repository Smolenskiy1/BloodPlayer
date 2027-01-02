package app.bloodplayer.ui.library

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.model.Playlist
import app.bloodplayer.model.Song
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

enum class LibraryFilter { ALL, PLAYLISTS, ALBUMS, ARTISTS, HIDDEN }

data class LibraryAlbum(
    val name: String,
    val artist: String,
    val songs: List<Song>,
    val coverRef: String? = null,
)

data class LibraryArtist(
    val name: String,
    val coverRef: String?,
    val ymId: String?,
    val ymArtistId: String? = null,
    val songs: List<Song>,
)

private fun Song.isYandex(): Boolean =
    !ymId.isNullOrBlank() || uri.startsWith("ym:") || id.startsWith("ym:")

/**
 * Медиатека (паритет с iOS LibraryView):
 * - встроенный поиск (локальные треки, альбомы, плейлисты + Яндекс Музыка API)
 * - фильтры Все / Плейлисты / Альбомы / Авторы / Скрытые
 * - создание плейлистов, импорт по ссылке, офлайн-статусы.
 * При выключенном модуле Яндекс Музыки все YM-треки и плейлисты полностью скрываются.
 */
class LibraryViewModel(app: Application) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    val ymEnabled: StateFlow<Boolean> = container.settingsRepository.ymEnabled
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    val offlineIds: StateFlow<Set<String>> = container.offlineManager.offlineIds
    val downloadingIds: StateFlow<Set<String>> = container.offlineManager.downloadingIds

    val songs: StateFlow<List<Song>> = combine(
        container.songRepository.songs,
        container.settingsRepository.ymEnabled,
        offlineIds,
    ) { list, enabled, offIds ->
        if (enabled) list
        else list.filter { !it.isYandex() || (!it.ymId.isNullOrBlank() && it.ymId in offIds) }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val playlists: StateFlow<List<Playlist>> = combine(
        container.playlistRepository.playlists,
        container.settingsRepository.ymEnabled,
    ) { list, enabled ->
        if (enabled) list else list.filterNot { it.id.startsWith("ym:") }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val offlineMode: StateFlow<Boolean> = container.settingsRepository.offlineMode
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    private val _searchQuery = MutableStateFlow("")
    val searchQuery: StateFlow<String> = _searchQuery.asStateFlow()

    private val _filter = MutableStateFlow(LibraryFilter.ALL)
    val filter: StateFlow<LibraryFilter> = _filter.asStateFlow()

    private val _ymRemoteResults = MutableStateFlow<List<Song>>(emptyList())
    val ymRemoteResults: StateFlow<List<Song>> = _ymRemoteResults.asStateFlow()

    private val _ymSearching = MutableStateFlow(false)
    val ymSearching: StateFlow<Boolean> = _ymSearching.asStateFlow()

    private var remoteSearchJob: Job? = null

    val visiblePlaylists: StateFlow<List<Playlist>> =
        combine(playlists, _filter) { list, f ->
            when (f) {
                LibraryFilter.HIDDEN -> list.filter { it.isHidden }
                else -> list.filter { !it.isHidden }.sortedByDescending { it.isPinned }
            }
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val filteredPlaylists: StateFlow<List<Playlist>> =
        combine(playlists, _searchQuery) { list, query ->
            val q = query.trim().lowercase()
            if (q.isEmpty()) emptyList()
            else list.filter { !it.isHidden && it.name.lowercase().contains(q) }
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val albumEntries: StateFlow<List<LibraryAlbum>> = combine(
        songs,
        container.ymRepository.albumCovers,
    ) { list, ymCovers ->
        list.groupBy { it.album }
            .filterKeys { it.isNotBlank() }
            .map { (name, items) ->
                val localCover = items.firstOrNull { !it.coverRef.isNullOrBlank() }?.coverRef
                LibraryAlbum(
                    name = name,
                    artist = items.firstOrNull()?.artist.orEmpty(),
                    songs = items,
                    coverRef = ymCovers[name.lowercase()] ?: localCover,
                )
            }
            .sortedBy { it.name.lowercase() }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val filteredAlbums: StateFlow<List<LibraryAlbum>> =
        combine(albumEntries, _searchQuery) { list, query ->
            val q = query.trim().lowercase()
            if (q.isEmpty()) emptyList()
            else list.filter {
                it.name.lowercase().contains(q) || it.artist.lowercase().contains(q)
            }
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val albums: StateFlow<List<String>> = albumEntries.map { list -> list.map { it.name } }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val artists: StateFlow<List<String>> = songs.map { list ->
        list.map { it.artist }.filter { it.isNotBlank() }.distinct().sorted()
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val artistEntries: StateFlow<List<LibraryArtist>> = combine(
        songs,
        container.ymRepository.artistCovers,
    ) { list, ymCovers ->
        list.filter { it.artist.isNotBlank() }
            .groupBy { it.artist.lowercase() }
            .values
            .map { group ->
                val withCover = group.firstOrNull { !it.coverRef.isNullOrBlank() } ?: group.first()
                val ymArtistId = group.firstOrNull { !it.ymArtistId.isNullOrBlank() }?.ymArtistId
                val name = group.first().artist
                LibraryArtist(
                    name = name,
                    coverRef = ymCovers[name.lowercase()] ?: withCover.coverRef,
                    ymId = withCover.ymId,
                    ymArtistId = ymArtistId,
                    songs = group,
                )
            }
            .sortedBy { it.name.lowercase() }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    init {
        viewModelScope.launch {
            combine(songs, ymEnabled, offlineMode) { list, ymOn, offline ->
                Triple(list, ymOn, offline)
            }.collect { (list, ymOn, offline) ->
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

    val filteredLocalSongs: StateFlow<List<Song>> =
        combine(songs, _searchQuery) { list, query ->
            val q = query.trim().lowercase()
            if (q.isEmpty()) list.filter { it.ymId.isNullOrBlank() }
            else list.filter {
                it.ymId.isNullOrBlank() && (
                    it.title.lowercase().contains(q) ||
                        it.artist.lowercase().contains(q) ||
                        it.album.lowercase().contains(q)
                    )
            }
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val filteredSongs: StateFlow<List<Song>> =
        combine(songs, _searchQuery) { list, query ->
            val q = query.trim().lowercase()
            if (q.isEmpty()) list
            else list.filter {
                it.title.lowercase().contains(q) ||
                    it.artist.lowercase().contains(q) ||
                    it.album.lowercase().contains(q)
            }
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    val ymSearchMatches: StateFlow<List<Song>> =
        combine(songs, _searchQuery, _ymRemoteResults, ymEnabled) { all, query, remote, enabled ->
            val q = query.trim().lowercase()
            if (!enabled || q.isEmpty()) return@combine emptyList()
            val seen = mutableSetOf<String>()
            val out = mutableListOf<Song>()
            for (song in all) {
                if (!song.ymId.isNullOrBlank() &&
                    (song.title.lowercase().contains(q) ||
                        song.artist.lowercase().contains(q) ||
                        song.album.lowercase().contains(q))
                ) {
                    if (seen.add(song.id)) out += song
                }
            }
            for (song in remote) {
                if (seen.add(song.id)) out += song
            }
            out
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    fun setSearchQuery(q: String) {
        _searchQuery.value = q
        remoteSearchJob?.cancel()
        val trimmed = q.trim()
        if (trimmed.length < 2 || !ymEnabled.value || offlineMode.value) {
            _ymRemoteResults.value = emptyList()
            _ymSearching.value = false
            return
        }
        remoteSearchJob = viewModelScope.launch {
            delay(350)
            _ymSearching.value = true
            runCatching { container.ymRepository.searchTracks(trimmed) }
                .onSuccess { _ymRemoteResults.value = it }
                .onFailure { _ymRemoteResults.value = emptyList() }
            _ymSearching.value = false
        }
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

    fun setPlaylistPinned(id: String, pinned: Boolean) {
        viewModelScope.launch {
            container.playlistRepository.setPinned(id, pinned)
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
