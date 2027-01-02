package app.bloodplayer.ui.playlist

import androidx.compose.foundation.layout.Arrangement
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
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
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
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import app.bloodplayer.designsystem.BloodPalette
import app.bloodplayer.player.PlayerViewModel
import app.bloodplayer.ui.common.SongRow

/** Экран плейлиста (в т.ч. «Скачанные треки»): состав, «Играть все», скачать/удалить офлайн, скрытые. */
@Composable
fun PlaylistDetailScreen(
    playerViewModel: PlayerViewModel,
    onBack: () -> Unit,
    detailViewModel: PlaylistDetailViewModel = viewModel(),
) {
    val playlist by detailViewModel.playlist.collectAsState()
    val songs by detailViewModel.songs.collectAsState()
    val offlineIds by detailViewModel.offlineIds.collectAsState()
    val downloadingIds by detailViewModel.downloadingIds.collectAsState()
    val offlineMode by detailViewModel.offlineMode.collectAsState()
    val isOfflinePlaylist = detailViewModel.isOfflinePlaylist

    var showMenu by remember { mutableStateOf(false) }
    var showRename by remember { mutableStateOf(false) }

    val ymSongs = songs.filter { !it.ymId.isNullOrBlank() }
    val ymTotal = ymSongs.size
    val ymDone = ymSongs.count { offlineIds.contains(it.ymId) }

    Column(modifier = Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 4.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onBack) {
                Icon(Icons.Filled.ArrowBack, contentDescription = "Назад")
            }
            Text(
                text = if (isOfflinePlaylist) "Скачанные треки" else playlist?.name ?: "Плейлист",
                style = MaterialTheme.typography.headlineSmall,
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            if (!isOfflinePlaylist) {
                IconButton(onClick = { showMenu = true }) {
                    Icon(Icons.Filled.MoreVert, contentDescription = "Действия")
                }
                DropdownMenu(expanded = showMenu, onDismissRequest = { showMenu = false }) {
                    DropdownMenuItem(
                        text = { Text(if (playlist?.isPinned == true) "Открепить" else "Закрепить") },
                        onClick = {
                            detailViewModel.setPinned(playlist?.isPinned != true)
                            showMenu = false
                        },
                    )
                    DropdownMenuItem(text = { Text("Переименовать") }, onClick = { showRename = true; showMenu = false })
                    DropdownMenuItem(
                        text = { Text(if (playlist?.isHidden == true) "Убрать из скрытых" else "Добавить в скрытые") },
                        onClick = {
                            detailViewModel.setHidden(playlist?.isHidden != true)
                            showMenu = false
                        },
                    )
                    DropdownMenuItem(
                        text = { Text("Удалить") },
                        onClick = {
                            detailViewModel.delete()
                            showMenu = false
                            onBack()
                        },
                    )
                }
            }
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Button(
                onClick = { playerViewModel.playSongs(songs) },
                enabled = songs.isNotEmpty(),
                modifier = Modifier.weight(1f),
            ) {
                Icon(Icons.Filled.PlayArrow, contentDescription = null)
                Spacer(modifier = Modifier.width(6.dp))
                Text("Играть все (${songs.size})")
            }

            if (isOfflinePlaylist && songs.isNotEmpty()) {
                OutlinedButton(onClick = { detailViewModel.clearAllOffline() }) {
                    Icon(Icons.Filled.Delete, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(modifier = Modifier.width(6.dp))
                    Text("Удалить все")
                }
            } else if (!isOfflinePlaylist && ymTotal > 0) {
                if (ymDone == ymTotal) {
                    OutlinedButton(onClick = {}, enabled = false) {
                        Icon(
                            Icons.Filled.CheckCircle,
                            contentDescription = null,
                            tint = BloodPalette.Success,
                            modifier = Modifier.size(18.dp),
                        )
                        Spacer(modifier = Modifier.width(6.dp))
                        Text("Скачано")
                    }
                } else if (!offlineMode) {
                    val label = if (ymDone > 0) "Скачать ($ymDone/$ymTotal)" else "Скачать"
                    OutlinedButton(onClick = { detailViewModel.downloadAll() }) {
                        Icon(Icons.Filled.Download, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(modifier = Modifier.width(6.dp))
                        Text(label)
                    }
                }
            }
        }

        LazyColumn(modifier = Modifier.fillMaxSize()) {
            if (songs.isEmpty()) {
                item {
                    Text(
                        text = if (isOfflinePlaylist) "Нет скачанных треков" else "В плейлисте пусто",
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(32.dp),
                    )
                }
            }
            items(songs, key = { it.id }) { song ->
                val ymId = song.ymId
                val isOffline = ymId != null && offlineIds.contains(ymId)
                val isDownloading = ymId != null && downloadingIds.contains(ymId)
                val dimmed = offlineMode && ymId != null && !isOffline
                SongRow(
                    song = song,
                    dimmed = dimmed,
                    onClick = {
                        val index = songs.indexOf(song)
                        playerViewModel.playSongs(songs, startIndex = index.coerceAtLeast(0))
                    },
                    trailing = {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            if (ymId != null) {
                                when {
                                    isDownloading -> CircularProgressIndicator(
                                        modifier = Modifier.size(20.dp),
                                        strokeWidth = 2.dp,
                                        color = BloodPalette.Blood,
                                    )
                                    isOffline -> IconButton(onClick = { detailViewModel.removeOffline(ymId) }) {
                                        Icon(
                                            if (isOfflinePlaylist) Icons.Filled.Delete else Icons.Filled.CheckCircle,
                                            contentDescription = "Удалить из скачанных",
                                            tint = if (isOfflinePlaylist) BloodPalette.Blood else BloodPalette.Success,
                                        )
                                    }
                                    !offlineMode -> IconButton(onClick = { detailViewModel.downloadSong(song) }) {
                                        Icon(
                                            Icons.Filled.Download,
                                            contentDescription = "Скачать офлайн",
                                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }
                                }
                            }
                            if (!isOfflinePlaylist) {
                                IconButton(onClick = { detailViewModel.removeSong(song.id) }) {
                                    Icon(Icons.Filled.Delete, contentDescription = "Убрать из плейлиста")
                                }
                            }
                        }
                    },
                )
            }
        }
    }

    if (showRename && playlist != null) {
        var name by remember(playlist) { mutableStateOf(playlist!!.name) }
        AlertDialog(
            onDismissRequest = { showRename = false },
            title = { Text("Переименовать плейлист") },
            text = {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    singleLine = true,
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    if (name.isNotBlank()) detailViewModel.rename(name.trim())
                    showRename = false
                }) { Text("Сохранить") }
            },
            dismissButton = { TextButton(onClick = { showRename = false }) { Text("Отмена") } },
        )
    }
}
