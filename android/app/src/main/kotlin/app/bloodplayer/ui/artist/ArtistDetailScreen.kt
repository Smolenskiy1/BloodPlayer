package app.bloodplayer.ui.artist

import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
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
import androidx.compose.material3.SuggestionChip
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
fun ArtistDetailScreen(
    playerViewModel: PlayerViewModel,
    onBack: () -> Unit,
    onOpenAlbum: (title: String, artist: String, albumId: String?) -> Unit,
    onOpenArtist: (name: String, artistId: String?) -> Unit,
    detailViewModel: ArtistDetailViewModel = viewModel(),
) {
    val state by detailViewModel.uiState.collectAsState()
    val ymEnabled by detailViewModel.ymEnabled.collectAsState()
    val offlineMode by detailViewModel.offlineMode.collectAsState()
    val offlineIds by detailViewModel.offlineIds.collectAsState()
    val downloadingIds by detailViewModel.downloadingIds.collectAsState()
    var descExpanded by remember { mutableStateOf(false) }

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
                text = state.name.ifBlank { "Автор" },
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
                        seed = state.name,
                        size = 150.dp,
                        radius = 75.dp,
                    )
                    Spacer(modifier = Modifier.height(14.dp))
                    Text(
                        text = state.name.ifBlank { "Автор" },
                        style = MaterialTheme.typography.headlineSmall,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onSurface,
                        textAlign = TextAlign.Center,
                    )
                    val metaParts = buildList {
                        state.monthlyListeners?.takeIf { it > 0 }?.let {
                            add("${formatCount(it)} слушателей/мес")
                        }
                        if (state.likesCount > 0) {
                            add("${formatCount(state.likesCount)} лайков")
                        }
                    }
                    if (metaParts.isNotEmpty()) {
                        Spacer(modifier = Modifier.height(4.dp))
                        Text(
                            text = metaParts.joinToString(" · "),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center,
                        )
                    }
                    if (state.genres.isNotEmpty()) {
                        Spacer(modifier = Modifier.height(8.dp))
                        Row(
                            modifier = Modifier.horizontalScroll(rememberScrollState()),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            state.genres.take(6).forEach { genre ->
                                SuggestionChip(onClick = {}, label = { Text(genre) })
                            }
                        }
                    }
                    if (state.description.isNotBlank()) {
                        Spacer(modifier = Modifier.height(8.dp))
                        Text(
                            text = state.description,
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = if (descExpanded) Int.MAX_VALUE else 3,
                            overflow = TextOverflow.Ellipsis,
                            textAlign = TextAlign.Start,
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable { descExpanded = !descExpanded },
                        )
                        if (state.description.length > 140) {
                            TextButton(onClick = { descExpanded = !descExpanded }) {
                                Text(if (descExpanded) "Свернуть" else "Подробнее")
                            }
                        }
                    }
                    Spacer(modifier = Modifier.height(12.dp))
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
            }

            if (!state.error.isNullOrBlank() && state.tracks.isEmpty()) {
                item {
                    Text(
                        text = state.error!!,
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(24.dp),
                    )
                }
            }

            if (state.tracks.isNotEmpty()) {
                item {
                    Text(
                        text = "Популярные треки",
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.padding(start = 16.dp, top = 16.dp, bottom = 6.dp),
                    )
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

            if (state.albums.isNotEmpty()) {
                item {
                    Text(
                        text = "Альбомы",
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.padding(start = 16.dp, top = 20.dp, bottom = 10.dp),
                    )
                    LazyRow(contentPadding = PaddingValues(horizontal = 16.dp)) {
                        items(state.albums, key = { it.id }) { album ->
                            Column(
                                modifier = Modifier
                                    .padding(end = 12.dp)
                                    .width(136.dp)
                                    .clickable { onOpenAlbum(album.title, album.artist, album.id) },
                            ) {
                                CoverImage(
                                    coverRef = album.coverRef,
                                    seed = album.title,
                                    size = 136.dp,
                                    radius = 12.dp,
                                )
                                Spacer(modifier = Modifier.height(6.dp))
                                Text(
                                    text = album.title,
                                    style = MaterialTheme.typography.bodyMedium,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    color = MaterialTheme.colorScheme.onSurface,
                                )
                                album.year?.let { year ->
                                    Text(
                                        text = year.toString(),
                                        style = MaterialTheme.typography.labelMedium,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                        }
                    }
                }
            }

            if (state.similarArtists.isNotEmpty()) {
                item {
                    Text(
                        text = "Похожие авторы",
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.padding(start = 16.dp, top = 20.dp, bottom = 10.dp),
                    )
                    LazyRow(contentPadding = PaddingValues(horizontal = 16.dp)) {
                        items(state.similarArtists, key = { it.id }) { sim ->
                            Column(
                                modifier = Modifier
                                    .padding(end = 14.dp)
                                    .width(104.dp)
                                    .clickable { onOpenArtist(sim.artist, sim.ymArtistId) },
                                horizontalAlignment = Alignment.CenterHorizontally,
                            ) {
                                CoverImage(
                                    coverRef = sim.coverRef,
                                    seed = sim.artist,
                                    size = 104.dp,
                                    radius = 52.dp,
                                )
                                Spacer(modifier = Modifier.height(6.dp))
                                Text(
                                    text = sim.artist,
                                    style = MaterialTheme.typography.bodyMedium,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    textAlign = TextAlign.Center,
                                    color = MaterialTheme.colorScheme.onSurface,
                                    modifier = Modifier.fillMaxWidth(),
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

private fun formatCount(n: Int): String = when {
    n >= 1_000_000 -> "%.1f млн".format(n / 1_000_000f)
    n >= 1_000 -> "%.1f тыс".format(n / 1_000f)
    else -> n.toString()
}
