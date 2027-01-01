package app.bloodplayer.ui.library

import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Switch
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import app.bloodplayer.data.PlaylistRepository
import app.bloodplayer.designsystem.BloodPalette
import app.bloodplayer.model.Playlist
import app.bloodplayer.model.Song
import app.bloodplayer.player.PlayerViewModel
import app.bloodplayer.ui.common.SongRow

/**
 * Медиатека (Этап 2): фильтры Все / Плейлисты / Альбомы / Авторы / Скрытые,
 * локальный поиск, создание/редактирование/удаление плейлистов.
 */
@Composable
fun LibraryScreen(
    playerViewModel: PlayerViewModel,
    onOpenPlaylist: (String) -> Unit,
    libraryViewModel: LibraryViewModel = viewModel(),
) {
    val filter by libraryViewModel.filter.collectAsState()
    val query by libraryViewModel.searchQuery.collectAsState()
    val songs by libraryViewModel.filteredSongs.collectAsState()
    val playlists by libraryViewModel.visiblePlaylists.collectAsState()
    val albums by libraryViewModel.albums.collectAsState()
    val artists by libraryViewModel.artists.collectAsState()
    val offlineIds by libraryViewModel.offlineIds.collectAsState()
    val downloadingIds by libraryViewModel.downloadingIds.collectAsState()
    val offlineMode by libraryViewModel.offlineMode.collectAsState()

    var showCreateDialog by remember { mutableStateOf(false) }
    var showLinkDialog by remember { mutableStateOf(false) }
    var linkBusy by remember { mutableStateOf(false) }
    var linkError by remember { mutableStateOf<String?>(null) }
    var playlistToAddTo by remember { mutableStateOf<Song?>(null) }
    var playlistMenu by remember { mutableStateOf<Playlist?>(null) }
    var renameTarget by remember { mutableStateOf<Playlist?>(null) }
    var songMenu by remember { mutableStateOf<Song?>(null) }

    Column(modifier = Modifier.fillMaxSize()) {
        Text(
            text = "Медиатека",
            style = MaterialTheme.typography.headlineSmall,
            color = MaterialTheme.colorScheme.onSurface,
            modifier = Modifier.padding(start = 16.dp, top = 16.dp, bottom = 8.dp),
        )

        OutlinedTextField(
            value = query,
            onValueChange = { libraryViewModel.setSearchQuery(it) },
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            singleLine = true,
            placeholder = { Text("Поиск по библиотеке") },
            leadingIcon = { Icon(Icons.Filled.Search, contentDescription = null) },
        )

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
                            }
                        )
                    },
                )
            }
        }

        when (filter) {
            LibraryFilter.ALL -> SongList(
                songs = songs,
                offlineIds = offlineIds,
                downloadingIds = downloadingIds,
                offlineMode = offlineMode,
                onPlay = { playerViewModel.playSong(it) },
                onDownload = { libraryViewModel.downloadSong(it) },
                onRemoveOffline = { id -> libraryViewModel.removeOffline(id) },
                onMenu = { songMenu = it },
            )

            LibraryFilter.PLAYLISTS, LibraryFilter.HIDDEN -> PlaylistList(
                playlists = playlists,
                showOfflineRow = filter == LibraryFilter.PLAYLISTS && offlineIds.isNotEmpty(),
                offlineCount = offlineIds.size,
                onCreate = { showCreateDialog = true },
                onOpen = onOpenPlaylist,
                onMenu = { playlistMenu = it },
            )

            LibraryFilter.ALBUMS -> TextList(items = albums)
            LibraryFilter.ARTISTS -> TextList(items = artists)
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
    showOfflineRow: Boolean,
    offlineCount: Int,
    onCreate: () -> Unit,
    onOpen: (String) -> Unit,
    onMenu: (Playlist) -> Unit,
) {
    LazyColumn {
        item {
            OutlinedButton(
                onClick = onCreate,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 8.dp),
            ) {
                Icon(Icons.Filled.Add, contentDescription = null)
                Spacer(modifier = Modifier.width(8.dp))
                Text("Создать плейлист")
            }
        }
        if (showOfflineRow) {
            item(key = PlaylistRepository.OFFLINE_PLAYLIST_ID) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { onOpen(PlaylistRepository.OFFLINE_PLAYLIST_ID) }
                        .padding(horizontal = 16.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(Icons.Filled.CheckCircle, contentDescription = null, tint = BloodPalette.Success)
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
        if (playlists.isEmpty() && !showOfflineRow) {
            item { EmptyHint("Плейлистов пока нет") }
        }
        items(playlists, key = { it.id }) { playlist ->
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable { onOpen(playlist.id) }
                    .padding(horizontal = 16.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.Filled.PlayArrow, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(modifier = Modifier.width(12.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = playlist.name,
                        style = MaterialTheme.typography.bodyLarge,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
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
    }
}

@Composable
private fun TextList(items: List<String>) {
    if (items.isEmpty()) {
        EmptyHint("Пусто")
        return
    }
    LazyColumn {
        items(items) { item ->
            Text(
                text = item,
                style = MaterialTheme.typography.bodyLarge,
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 12.dp),
            )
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
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    singleLine = true,
                    placeholder = { Text("Название") },
                    modifier = Modifier.weight(1f),
                )
                IconButton(onClick = onOpenLink) {
                    Icon(
                        imageVector = Icons.Filled.Link,
                        contentDescription = "Добавить по ссылке",
                        tint = Color(0xFF2A6BFF),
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
    onRename: () -> Unit,
    onToggleHidden: () -> Unit,
    onDelete: () -> Unit,
) {
    DropdownMenu(expanded = true, onDismissRequest = onDismiss) {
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
