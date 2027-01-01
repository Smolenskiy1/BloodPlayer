package app.bloodplayer.ui.album

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import app.bloodplayer.designsystem.BloodPalette
import app.bloodplayer.player.PlayerViewModel
import app.bloodplayer.ui.common.CoverImage
import app.bloodplayer.ui.common.SongRow

@Composable
fun AlbumDetailScreen(
    playerViewModel: PlayerViewModel,
    onBack: () -> Unit,
    onOpenArtist: (name: String, artistId: String?) -> Unit,
    detailViewModel: AlbumDetailViewModel = viewModel(),
) {
    val state by detailViewModel.uiState.collectAsState()
    val ymEnabled by detailViewModel.ymEnabled.collectAsState()
    val offlineMode by detailViewModel.offlineMode.collectAsState()
    val offlineIds by detailViewModel.offlineIds.collectAsState()
    val downloadingIds by detailViewModel.downloadingIds.collectAsState()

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
                text = state.title.ifBlank { "Альбом" },
                style = MaterialTheme.typography.titleLarge,
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
        }

        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(bottom = 28.dp),
        ) {
            item {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 20.dp, vertical = 8.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    CoverImage(
                        coverRef = state.coverRef,
                        seed = state.title,
                        size = 200.dp,
                        radius = 18.dp,
                    )
                    Spacer(modifier = Modifier.height(14.dp))
                    Text(
                        text = state.title.ifBlank { "Альбом" },
                        style = MaterialTheme.typography.headlineSmall,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onSurface,
                        textAlign = TextAlign.Center,
                    )
                    if (state.artist.isNotBlank()) {
                        Spacer(modifier = Modifier.height(4.dp))
                        Text(
                            text = state.artist,
                            style = MaterialTheme.typography.titleMedium,
                            color = BloodPalette.Bright,
                            textAlign = TextAlign.Center,
                            modifier = Modifier.clickable { onOpenArtist(state.artist, state.artistId) },
                        )
                    }
                    val metaParts = buildList {
                        state.year?.let { add(it.toString()) }
                        if (state.tracks.isNotEmpty()) add("${state.tracks.size} треков")
                    }
                    if (metaParts.isNotEmpty()) {
                        Spacer(modifier = Modifier.height(4.dp))
                        Text(
                            text = metaParts.joinToString(" · "),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Spacer(modifier = Modifier.height(14.dp))
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Button(
                            onClick = { playerViewModel.playSongs(state.tracks) },
                            enabled = state.tracks.isNotEmpty(),
                            modifier = Modifier.weight(1f),
                        ) {
                            Icon(Icons.Filled.PlayArrow, contentDescription = null)
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("Играть")
                        }
                        OutlinedButton(
                            onClick = { playerViewModel.playSongs(state.tracks.shuffled()) },
                            enabled = state.tracks.isNotEmpty(),
                            modifier = Modifier.weight(1f),
                        ) {
                            Icon(Icons.Filled.Shuffle, contentDescription = null)
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("Перемешать")
                        }
                    }
                }
            }

            if (state.loading && state.tracks.isEmpty()) {
                item {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(32.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        CircularProgressIndicator(color = BloodPalette.Blood)
                    }
                }
            } else if (!state.loading && state.tracks.isEmpty()) {
                item {
                    Text(
                        text = state.error ?: "В альбоме нет треков",
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(32.dp),
                    )
                }
            }

            itemsIndexed(state.tracks, key = { idx, s -> "${s.id}:$idx" }) { index, song ->
                val ymId = song.ymId
                val isOffline = ymId != null && offlineIds.contains(ymId)
                val isDownloading = ymId != null && downloadingIds.contains(ymId)
                val dimmed = offlineMode && ymId != null && !isOffline
                SongRow(
                    song = song,
                    dimmed = dimmed,
                    onClick = { playerViewModel.playSongs(state.tracks, startIndex = index) },
                    trailing = {
                        if (ymEnabled && ymId != null) {
                            when {
                                isDownloading -> CircularProgressIndicator(
                                    modifier = Modifier.size(20.dp),
                                    strokeWidth = 2.dp,
                                    color = BloodPalette.Blood,
                                )
                                isOffline -> IconButton(onClick = { detailViewModel.removeOffline(ymId) }) {
                                    Icon(
                                        Icons.Filled.CheckCircle,
                                        contentDescription = "Удалить из скачанных",
                                        tint = BloodPalette.Success,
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
                    },
                )
            }
        }
    }
}
