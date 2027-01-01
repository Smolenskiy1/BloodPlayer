package app.bloodplayer.ui.playlist

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.AlertDialog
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
import app.bloodplayer.model.Song
import app.bloodplayer.player.PlayerViewModel
import app.bloodplayer.ui.common.SongRow

/** Экран плейлиста: состав, «Играть все», удаление треков, редактирование. */
@Composable
fun PlaylistDetailScreen(
    playerViewModel: PlayerViewModel,
    onBack: () -> Unit,
    detailViewModel: PlaylistDetailViewModel = viewModel(),
) {
    val playlist by detailViewModel.playlist.collectAsState()
    val songs by detailViewModel.songs.collectAsState()
    var showMenu by remember { mutableStateOf(false) }
    var showRename by remember { mutableStateOf(false) }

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
                text = playlist?.name ?: "Плейлист",
                style = MaterialTheme.typography.headlineSmall,
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            IconButton(onClick = { showMenu = true }) {
                Icon(Icons.Filled.MoreVert, contentDescription = "Действия")
            }
            DropdownMenu(expanded = showMenu, onDismissRequest = { showMenu = false }) {
                DropdownMenuItem(text = { Text("Переименовать") }, onClick = { showRename = true; showMenu = false })
                DropdownMenuItem(
                    text = { Text(if (playlist?.isHidden == true) "Показать" else "Скрыть") },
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

        Button(
            onClick = { playerViewModel.playSongs(songs) },
            enabled = songs.isNotEmpty(),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
        ) {
            Icon(Icons.Filled.PlayArrow, contentDescription = null)
            Spacer(modifier = Modifier.width(8.dp))
            Text("Играть все (${songs.size})")
        }

        LazyColumn(modifier = Modifier.fillMaxSize()) {
            if (songs.isEmpty()) {
                item {
                    Text(
                        text = "В плейлисте пусто",
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(32.dp),
                    )
                }
            }
            items(songs) { song ->
                SongRow(
                    song = song,
                    onClick = {
                        val index = songs.indexOf(song)
                        playerViewModel.playSongs(songs, startIndex = index.coerceAtLeast(0))
                    },
                    trailing = {
                        IconButton(onClick = { detailViewModel.removeSong(song.id) }) {
                            Icon(Icons.Filled.Delete, contentDescription = "Убрать из плейлиста")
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
