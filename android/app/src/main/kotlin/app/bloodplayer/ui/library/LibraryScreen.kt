package app.bloodplayer.ui.library

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import app.bloodplayer.data.PlaylistRepository
import app.bloodplayer.designsystem.BloodPalette
import app.bloodplayer.model.Playlist
import app.bloodplayer.model.Song
import app.bloodplayer.player.PlayerViewModel
import app.bloodplayer.ui.common.CoverImage
import app.bloodplayer.ui.common.SongRow

/**
 * Медиатека (паритет с iOS LibraryView):
 * - кнопка «+» в заголовке (всегда видна) → создание плейлиста или синяя кнопка импорта по ссылке
 * - встроенный поиск по плейлистам, альбомам, локальным трекам и Яндекс Музыке
 * - фильтры Все / Плейлисты / Альбомы / Авторы / Скрытые
 */
@Composable
fun LibraryScreen(
    playerViewModel: PlayerViewModel,
    onOpenPlaylist: (String) -> Unit,
    onOpenAlbum: (title: String, artist: String) -> Unit = { _, _ -> },
    onOpenArtist: (name: String, artistId: String?) -> Unit = { _, _ -> },
    libraryViewModel: LibraryViewModel = viewModel(),
) {
    val filter by libraryViewModel.filter.collectAsState()
    val query by libraryViewModel.searchQuery.collectAsState()
    val allSongs by libraryViewModel.songs.collectAsState()
    val songsById = remember(allSongs) { allSongs.associateBy { it.id } }
    val songs by libraryViewModel.filteredSongs.collectAsState()
    val localMatches by libraryViewModel.filteredLocalSongs.collectAsState()
    val ymMatches by libraryViewModel.ymSearchMatches.collectAsState()
    val ymSearching by libraryViewModel.ymSearching.collectAsState()
    val ymEnabled by libraryViewModel.ymEnabled.collectAsState()
    val playlists by libraryViewModel.visiblePlaylists.collectAsState()
    val playlistMatches by libraryViewModel.filteredPlaylists.collectAsState()
    val albumMatches by libraryViewModel.filteredAlbums.collectAsState()
    val albumEntries by libraryViewModel.albumEntries.collectAsState()
    val artistEntries by libraryViewModel.artistEntries.collectAsState()
    val offlineIds by libraryViewModel.offlineIds.collectAsState()
    val downloadingIds by libraryViewModel.downloadingIds.collectAsState()
    val offlineMode by libraryViewModel.offlineMode.collectAsState()

    val isSearching = query.trim().isNotEmpty()
    val clipboard = LocalClipboardManager.current

    var showCreateDialog by remember { mutableStateOf(false) }
    var showLinkDialog by remember { mutableStateOf(false) }
    var linkBusy by remember { mutableStateOf(false) }
    var linkError by remember { mutableStateOf<String?>(null) }
    var playlistMenu by remember { mutableStateOf<Playlist?>(null) }
    var renameTarget by remember { mutableStateOf<Playlist?>(null) }
    var songMenu by remember { mutableStateOf<Song?>(null) }

    Column(modifier = Modifier.fillMaxSize()) {
        // Заголовок + постоянная кнопка «+» (создать плейлист / добавить по ссылке)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 16.dp, end = 12.dp, top = 16.dp, bottom = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = "Медиатека",
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.weight(1f),
            )
            Box(
                modifier = Modifier
                    .size(38.dp)
                    .clip(CircleShape)
                    .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f))
                    .clickable { showCreateDialog = true },
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = Icons.Filled.Add,
                    contentDescription = "Новый плейлист или ссылка",
                    tint = MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.size(22.dp),
                )
            }
        }

        // Встроенная строка поиска (капсула, как на iOS)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp)
                .height(44.dp)
                .clip(RoundedCornerShape(50))
                .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.07f))
                .padding(start = 14.dp, end = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = Icons.Filled.Search,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(20.dp),
            )
            Spacer(modifier = Modifier.width(8.dp))
            Box(modifier = Modifier.weight(1f)) {
                if (query.isEmpty()) {
                    Text(
                        text = "Треки, альбомы, плейлисты...",
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.7f),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                BasicTextField(
                    value = query,
                    onValueChange = { libraryViewModel.setSearchQuery(it) },
                    singleLine = true,
                    textStyle = MaterialTheme.typography.bodyLarge.copy(
                        color = MaterialTheme.colorScheme.onSurface,
                    ),
                    cursorBrush = SolidColor(BloodPalette.Bright),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            if (isSearching) {
                IconButton(onClick = { libraryViewModel.setSearchQuery("") }) {
                    Icon(
                        imageVector = Icons.Filled.Close,
                        contentDescription = "Очистить",
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
            IconButton(onClick = { clipboard.getText()?.let { libraryViewModel.setSearchQuery(it.text) } }) {
                Icon(
                    imageVector = Icons.Filled.ContentPaste,
                    contentDescription = "Вставить из буфера",
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(18.dp),
                )
            }
        }

        if (isSearching) {
            // Единые результаты поиска внутри Медиатеки
            UnifiedSearchResults(
                playlistMatches = playlistMatches,
                albumMatches = albumMatches,
                localMatches = localMatches,
                ymMatches = ymMatches,
                songsById = songsById,
                ymEnabled = ymEnabled,
                ymSearching = ymSearching,
                offlineIds = offlineIds,
                downloadingIds = downloadingIds,
                offlineMode = offlineMode,
                onOpenPlaylist = onOpenPlaylist,
                onPlayAlbum = { album -> onOpenAlbum(album.name, album.artist) },
                onPlaySong = { playerViewModel.playSong(it) },
                onDownload = { libraryViewModel.downloadSong(it) },
                onRemoveOffline = { libraryViewModel.removeOffline(it) },
                onMenu = { songMenu = it },
            )
        } else {
            // Фильтры Медиатеки
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                LibraryFilter.entries.forEach { f ->
                    FilterChip(
                        selected = filter == f,
                        onClick = { libraryViewModel.setFilter(f) },
                        label = {
                            Text(
                                when (f) {
                                    LibraryFilter.ALL -> "Все"
                                    LibraryFilter.PLAYLISTS -> "Плейлисты"
                                    LibraryFilter.ALBUMS -> "Альбомы"
                                    LibraryFilter.ARTISTS -> "Авторы"
                                    LibraryFilter.HIDDEN -> "Скрытые"
                                },
                            )
                        },
                    )
                }
            }

            AnimatedContent(
                targetState = filter,
                transitionSpec = {
                    fadeIn(tween(200)) togetherWith fadeOut(tween(140))
                },
                label = "libraryFilterContent",
            ) { currentFilter ->
                when (currentFilter) {
                    LibraryFilter.ALL, LibraryFilter.PLAYLISTS, LibraryFilter.HIDDEN -> PlaylistList(
                        playlists = playlists,
                        songsById = songsById,
                        showOfflineRow = currentFilter != LibraryFilter.HIDDEN && offlineIds.isNotEmpty(),
                        offlineCount = offlineIds.size,
                        onOpen = onOpenPlaylist,
                        onMenu = { playlistMenu = it },
                    )

                    LibraryFilter.ALBUMS -> AlbumList(
                        albums = albumEntries,
                        onPlay = { onOpenAlbum(it.name, it.artist) },
                    )
                    LibraryFilter.ARTISTS -> ArtistList(
                        artists = artistEntries,
                        onPlay = { onOpenArtist(it.name, it.ymArtistId) },
                    )
                }
            }
        }
    }

    if (showCreateDialog) {
        CreatePlaylistDialog(
            onDismiss = { showCreateDialog = false },
            onCreate = {
                libraryViewModel.createPlaylist(it)
                showCreateDialog = false
            },
            onOpenLink = {
                showCreateDialog = false
                linkError = null
                showLinkDialog = true
            },
        )
    }

    if (showLinkDialog) {
        LinkImportDialog(
            busy = linkBusy,
            error = linkError,
            onDismiss = {
                if (!linkBusy) {
                    showLinkDialog = false
                    linkError = null
                }
            },
            onSubmit = { url, save ->
                linkBusy = true
                linkError = null
                libraryViewModel.importLink(url, save) { result ->
                    linkBusy = false
                    result
                        .onSuccess { song ->
                            showLinkDialog = false
                            playerViewModel.playSong(song)
                        }
                        .onFailure { e ->
                            linkError = e.message ?: "Не удалось разобрать ссылку"
                        }
                }
            },
        )
    }

    songMenu?.let { song ->
        SongMenuDialog(
            song = song,
            playlists = playlists,
            onDismiss = { songMenu = null },
            onAddTo = { id ->
                libraryViewModel.addSongToPlaylist(id, song.id)
                songMenu = null
            },
            onRemoveFromLibrary = {
                libraryViewModel.removeSongFromLibrary(song.id)
                songMenu = null
            },
        )
    }

    playlistMenu?.let { playlist ->
        PlaylistMenu(
            playlist = playlist,
            onDismiss = { playlistMenu = null },
            onTogglePinned = {
                libraryViewModel.setPlaylistPinned(playlist.id, !playlist.isPinned)
                playlistMenu = null
            },
            onRename = { renameTarget = playlist; playlistMenu = null },
            onToggleHidden = {
                libraryViewModel.setPlaylistHidden(playlist.id, !playlist.isHidden)
                playlistMenu = null
            },
            onDelete = {
                libraryViewModel.deletePlaylist(playlist.id)
                playlistMenu = null
            },
        )
    }

    renameTarget?.let { playlist ->
        RenamePlaylistDialog(
            currentName = playlist.name,
            onDismiss = { renameTarget = null },
            onRename = {
                libraryViewModel.renamePlaylist(playlist.id, it)
                renameTarget = null
            },
        )
    }
}

@Composable
private fun UnifiedSearchResults(
    playlistMatches: List<Playlist>,
    albumMatches: List<LibraryAlbum>,
    localMatches: List<Song>,
    ymMatches: List<Song>,
    songsById: Map<String, Song>,
    ymEnabled: Boolean,
    ymSearching: Boolean,
    offlineIds: Set<String>,
    downloadingIds: Set<String>,
    offlineMode: Boolean,
    onOpenPlaylist: (String) -> Unit,
    onPlayAlbum: (LibraryAlbum) -> Unit,
    onPlaySong: (Song) -> Unit,
    onDownload: (Song) -> Unit,
    onRemoveOffline: (String) -> Unit,
    onMenu: (Song) -> Unit,
) {
    val allEmpty = playlistMatches.isEmpty() && albumMatches.isEmpty() && localMatches.isEmpty() && ymMatches.isEmpty()
    LazyColumn(modifier = Modifier.fillMaxSize()) {
        item { Spacer(modifier = Modifier.height(8.dp)) }

        if (playlistMatches.isNotEmpty()) {
            item { SearchSectionTitle("Плейлисты") }
            items(playlistMatches, key = { "pl:${it.id}" }) { pl ->
                val firstSong = pl.songIds.firstNotNullOfOrNull { songsById[it] }
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { onOpenPlaylist(pl.id) }
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    CoverImage(
                        coverRef = pl.coverRef ?: firstSong?.coverRef,
                        ymId = firstSong?.ymId,
                        seed = pl.name,
                        size = 48.dp,
                        radius = 8.dp,
                    )
                    Spacer(modifier = Modifier.width(12.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(pl.name, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(
                            if (pl.id.startsWith("ym:")) "Плейлист · Я.Музыка · ${pl.songIds.size} треков" else "Плейлист · ${pl.songIds.size} треков",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }

        if (albumMatches.isNotEmpty()) {
            item { SearchSectionTitle("Альбомы") }
            items(albumMatches, key = { "al:${it.name}:${it.artist}" }) { album ->
                val first = album.songs.firstOrNull()
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { onPlayAlbum(album) }
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    CoverImage(
                        coverRef = album.coverRef ?: first?.coverRef,
                        ymId = first?.ymId,
                        seed = album.name,
                        size = 44.dp,
                        radius = 8.dp,
                    )
                    Spacer(modifier = Modifier.width(12.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(album.name, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(
                            "Альбом · ${album.artist}",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }

        if (localMatches.isNotEmpty()) {
            item { SearchSectionTitle("На устройстве") }
            items(localMatches, key = { "loc:${it.id}" }) { song ->
                SongRow(
                    song = song,
                    onClick = { onPlaySong(song) },
                    trailing = {
                        IconButton(onClick = { onMenu(song) }) {
                            Icon(Icons.Filled.MoreVert, contentDescription = "Действия")
                        }
                    },
                )
            }
        }

        if (ymEnabled && (ymMatches.isNotEmpty() || ymSearching)) {
            item {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = "Яндекс Музыка",
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.weight(1f),
                    )
                    if (ymSearching) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = BloodPalette.Blood,
                        )
                    }
                }
            }
            items(ymMatches, key = { "ym:${it.id}" }) { song ->
                val ymId = song.ymId
                val isOffline = ymId != null && offlineIds.contains(ymId)
                val isDownloading = ymId != null && downloadingIds.contains(ymId)
                val dimmed = offlineMode && ymId != null && !isOffline
                SongRow(
                    song = song,
                    dimmed = dimmed,
                    onClick = { onPlaySong(song) },
                    trailing = {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            if (ymId != null) {
                                when {
                                    isDownloading -> CircularProgressIndicator(
                                        modifier = Modifier.size(20.dp),
                                        strokeWidth = 2.dp,
                                        color = BloodPalette.Blood,
                                    )
                                    isOffline -> IconButton(onClick = { onRemoveOffline(ymId) }) {
                                        Icon(
                                            Icons.Filled.CheckCircle,
                                            contentDescription = "Удалить из скачанных",
                                            tint = BloodPalette.Success,
                                        )
                                    }
                                    !offlineMode -> IconButton(onClick = { onDownload(song) }) {
                                        Icon(
                                            Icons.Filled.Download,
                                            contentDescription = "Скачать офлайн",
                                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }
                                }
                            }
                            IconButton(onClick = { onMenu(song) }) {
                                Icon(Icons.Filled.MoreVert, contentDescription = "Действия")
                            }
                        }
                    },
                )
            }
        }

        if (allEmpty && !ymSearching) {
            item { EmptyHint("Ничего не найдено") }
        }
    }
}

@Composable
private fun SearchSectionTitle(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.titleMedium,
        fontWeight = FontWeight.SemiBold,
        color = MaterialTheme.colorScheme.onSurface,
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
    )
}

@Composable
private fun SongList(
    songs: List<Song>,
    offlineIds: Set<String>,
    downloadingIds: Set<String>,
    offlineMode: Boolean,
    onPlay: (Song) -> Unit,
    onDownload: (Song) -> Unit,
    onRemoveOffline: (String) -> Unit,
    onMenu: (Song) -> Unit,
) {
    if (songs.isEmpty()) {
        EmptyHint("Треки появятся после сканирования библиотеки")
        return
    }
    LazyColumn {
        items(songs, key = { it.id }) { song ->
            val ymId = song.ymId
            val isOffline = ymId != null && offlineIds.contains(ymId)
            val isDownloading = ymId != null && downloadingIds.contains(ymId)
            val dimmed = offlineMode && ymId != null && !isOffline
            SongRow(
                song = song,
                dimmed = dimmed,
                onClick = { onPlay(song) },
                trailing = {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        if (ymId != null) {
                            when {
                                isDownloading -> CircularProgressIndicator(
                                    modifier = Modifier.size(20.dp),
                                    strokeWidth = 2.dp,
                                    color = BloodPalette.Blood,
                                )
                                isOffline -> IconButton(onClick = { onRemoveOffline(ymId) }) {
                                    Icon(
                                        Icons.Filled.CheckCircle,
                                        contentDescription = "Удалить из скачанных",
                                        tint = BloodPalette.Success,
                                    )
                                }
                                !offlineMode -> IconButton(onClick = { onDownload(song) }) {
                                    Icon(
                                        Icons.Filled.Download,
                                        contentDescription = "Скачать офлайн",
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                        }
                        IconButton(onClick = { onMenu(song) }) {
                            Icon(Icons.Filled.MoreVert, contentDescription = "Действия")
                        }
                    }
                },
            )
        }
    }
}

@Composable
private fun PlaylistList(
    playlists: List<Playlist>,
    songsById: Map<String, Song>,
    showOfflineRow: Boolean,
    offlineCount: Int,
    onOpen: (String) -> Unit,
    onMenu: (Playlist) -> Unit,
) {
    val pinned = playlists.filter { it.isPinned }
    val regular = playlists.filterNot { it.isPinned }
    LazyColumn {
        if (showOfflineRow) {
            item(key = PlaylistRepository.OFFLINE_PLAYLIST_ID) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { onOpen(PlaylistRepository.OFFLINE_PLAYLIST_ID) }
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        modifier = Modifier
                            .size(48.dp)
                            .clip(RoundedCornerShape(8.dp))
                            .background(BloodPalette.Success.copy(alpha = 0.16f)),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            Icons.Filled.CheckCircle,
                            contentDescription = null,
                            tint = BloodPalette.Success,
                            modifier = Modifier.size(26.dp),
                        )
                    }
                    Spacer(modifier = Modifier.width(12.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = "Скачанные треки",
                            style = MaterialTheme.typography.bodyLarge,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            text = "$offlineCount треков · офлайн",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }
        if (pinned.isNotEmpty()) {
            item(key = "hdr:pinned") {
                SearchSectionTitle("Закреплённые")
            }
            items(pinned, key = { "pin:${it.id}" }) { playlist ->
                PlaylistRowItem(playlist = playlist, songsById = songsById, onOpen = onOpen, onMenu = onMenu)
            }
            if (regular.isNotEmpty()) {
                item(key = "hdr:all") {
                    SearchSectionTitle("Плейлисты")
                }
            }
        }
        if (playlists.isEmpty() && !showOfflineRow) {
            item { EmptyHint("Плейлистов пока нет") }
        }
        items(regular, key = { it.id }) { playlist ->
            PlaylistRowItem(playlist = playlist, songsById = songsById, onOpen = onOpen, onMenu = onMenu)
        }
    }
}

@Composable
private fun PlaylistRowItem(
    playlist: Playlist,
    songsById: Map<String, Song>,
    onOpen: (String) -> Unit,
    onMenu: (Playlist) -> Unit,
) {
    val firstSong = playlist.songIds.firstNotNullOfOrNull { songsById[it] }
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable { onOpen(playlist.id) }
            .padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        CoverImage(
            coverRef = playlist.coverRef ?: firstSong?.coverRef,
            ymId = firstSong?.ymId,
            seed = playlist.name,
            size = 48.dp,
            radius = 8.dp,
        )
        Spacer(modifier = Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                if (playlist.isPinned) {
                    Icon(
                        imageVector = Icons.Filled.PushPin,
                        contentDescription = "Закреплён",
                        tint = BloodPalette.Bright,
                        modifier = Modifier.size(14.dp),
                    )
                }
                Text(
                    text = playlist.name,
                    style = MaterialTheme.typography.bodyLarge,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Text(
                text = "${playlist.songIds.size} треков",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        IconButton(onClick = { onMenu(playlist) }) {
            Icon(Icons.Filled.MoreVert, contentDescription = "Действия")
        }
    }
}

@Composable
private fun AlbumList(
    albums: List<LibraryAlbum>,
    onPlay: (LibraryAlbum) -> Unit,
) {
    if (albums.isEmpty()) {
        EmptyHint("Пусто")
        return
    }
    LazyColumn {
        items(albums, key = { "${it.name}:${it.artist}" }) { album ->
            val first = album.songs.firstOrNull { !it.coverRef.isNullOrBlank() } ?: album.songs.firstOrNull()
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable { onPlay(album) }
                    .padding(horizontal = 16.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                CoverImage(
                    coverRef = album.coverRef ?: first?.coverRef,
                    ymId = first?.ymId,
                    seed = album.name,
                    size = 48.dp,
                    radius = 8.dp,
                )
                Spacer(modifier = Modifier.width(12.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = album.name,
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = "${album.artist} · ${album.songs.size} треков",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }
}

@Composable
private fun ArtistList(
    artists: List<LibraryArtist>,
    onPlay: (LibraryArtist) -> Unit,
) {
    if (artists.isEmpty()) {
        EmptyHint("Пусто")
        return
    }
    LazyColumn {
        items(artists, key = { it.name.lowercase() }) { artist ->
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable { onPlay(artist) }
                    .padding(horizontal = 16.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                CoverImage(
                    coverRef = artist.coverRef,
                    ymId = artist.ymId,
                    seed = artist.name,
                    size = 48.dp,
                    radius = 24.dp,
                )
                Spacer(modifier = Modifier.width(12.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = artist.name,
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = "${artist.songs.size} треков",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }
}

@Composable
private fun EmptyHint(text: String) {
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(32.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(text = text, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun CreatePlaylistDialog(
    onDismiss: () -> Unit,
    onCreate: (String) -> Unit,
    onOpenLink: () -> Unit,
) {
    var name by remember { mutableStateOf("") }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Новый плейлист") },
        text = {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    singleLine = true,
                    placeholder = { Text("Название") },
                    modifier = Modifier.weight(1f),
                )
                // Заметная синяя круглая кнопка добавления по ссылке (как на iOS/macOS/Windows)
                Box(
                    modifier = Modifier
                        .size(44.dp)
                        .clip(CircleShape)
                        .background(Color(0xFF2A6BFF))
                        .clickable(onClick = onOpenLink),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.Filled.Link,
                        contentDescription = "Добавить по ссылке",
                        tint = Color.White,
                        modifier = Modifier.size(22.dp),
                    )
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { if (name.isNotBlank()) onCreate(name.trim()) }, enabled = name.isNotBlank()) {
                Text("Создать")
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Отмена") } },
    )
}

@Composable
private fun LinkImportDialog(
    busy: Boolean,
    error: String?,
    onDismiss: () -> Unit,
    onSubmit: (url: String, saveToLibrary: Boolean) -> Unit,
) {
    var url by remember { mutableStateOf("") }
    var saveToLibrary by remember { mutableStateOf(true) }
    val clipboard = LocalClipboardManager.current

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Добавить по ссылке") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedTextField(
                    value = url,
                    onValueChange = { url = it },
                    singleLine = true,
                    enabled = !busy,
                    placeholder = { Text("https://...") },
                    trailingIcon = {
                        IconButton(
                            enabled = !busy,
                            onClick = { clipboard.getText()?.let { url = it.text } },
                        ) {
                            Icon(Icons.Filled.ContentPaste, contentDescription = "Вставить из буфера")
                        }
                    },
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = "Сохранить в медиатеку",
                        style = MaterialTheme.typography.bodyMedium,
                        modifier = Modifier.weight(1f),
                    )
                    Switch(
                        checked = saveToLibrary,
                        onCheckedChange = { saveToLibrary = it },
                        enabled = !busy,
                    )
                }
                if (busy) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp, color = BloodPalette.Blood)
                        Text("Загружаю информацию…", style = MaterialTheme.typography.bodyMedium)
                    }
                }
                if (!error.isNullOrBlank()) {
                    Text(
                        text = error,
                        style = MaterialTheme.typography.bodyMedium,
                        color = BloodPalette.Bright,
                    )
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = { if (url.isNotBlank()) onSubmit(url.trim(), saveToLibrary) },
                enabled = !busy && url.isNotBlank(),
            ) {
                Text(if (saveToLibrary) "Добавить" else "Воспроизвести")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !busy) { Text("Отмена") }
        },
    )
}

@Composable
private fun SongMenuDialog(
    song: Song,
    playlists: List<Playlist>,
    onDismiss: () -> Unit,
    onAddTo: (String) -> Unit,
    onRemoveFromLibrary: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(song.title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        text = {
            Column {
                Text("Добавить в плейлист:", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                playlists.forEach { p ->
                    TextButton(onClick = { onAddTo(p.id) }) {
                        Text(p.name)
                    }
                }
                Spacer(modifier = Modifier.size(8.dp))
                TextButton(onClick = onRemoveFromLibrary) {
                    Icon(Icons.Filled.Delete, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(modifier = Modifier.width(8.dp))
                    Text("Удалить из библиотеки")
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Готово") } },
    )
}

@Composable
private fun PlaylistMenu(
    playlist: Playlist,
    onDismiss: () -> Unit,
    onTogglePinned: () -> Unit,
    onRename: () -> Unit,
    onToggleHidden: () -> Unit,
    onDelete: () -> Unit,
) {
    DropdownMenu(expanded = true, onDismissRequest = onDismiss) {
        DropdownMenuItem(
            text = { Text(if (playlist.isPinned) "Открепить" else "Закрепить") },
            onClick = onTogglePinned,
        )
        DropdownMenuItem(text = { Text("Переименовать") }, onClick = onRename)
        DropdownMenuItem(
            text = { Text(if (playlist.isHidden) "Убрать из скрытых" else "Добавить в скрытые") },
            onClick = onToggleHidden,
        )
        DropdownMenuItem(text = { Text("Удалить") }, onClick = onDelete)
    }
}

@Composable
private fun RenamePlaylistDialog(currentName: String, onDismiss: () -> Unit, onRename: (String) -> Unit) {
    var name by remember { mutableStateOf(currentName) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Переименовать плейлист") },
        text = {
            OutlinedTextField(
                value = name,
                onValueChange = { name = it },
                singleLine = true,
            )
        },
        confirmButton = {
            TextButton(onClick = { if (name.isNotBlank()) onRename(name.trim()) }, enabled = name.isNotBlank()) {
                Text("Сохранить")
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Отмена") } },
    )
}
