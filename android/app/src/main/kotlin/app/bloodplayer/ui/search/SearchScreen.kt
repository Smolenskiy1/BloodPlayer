package app.bloodplayer.ui.search

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import app.bloodplayer.model.Song
import app.bloodplayer.player.PlayerViewModel
import app.bloodplayer.ui.common.SongRow

/**
 * Глобальный поиск (Этап 3): локальная библиотека + Яндекс Музыка.
 * Без подсказки «вставьте ссылку» (SPEC §6).
 */
@Composable
fun SearchScreen(
    playerViewModel: PlayerViewModel,
    searchViewModel: SearchViewModel = viewModel(),
) {
    var query by remember { mutableStateOf("") }
    val localSongs by searchViewModel.localSongs.collectAsState()
    val ymResults by searchViewModel.ymResults.collectAsState()

    val q = query.trim()
    val localMatches = if (q.isEmpty()) emptyList() else localSongs.filter {
        it.title.contains(q, ignoreCase = true) ||
            it.artist.contains(q, ignoreCase = true) ||
            it.album.contains(q, ignoreCase = true)
    }

    Column(modifier = Modifier.fillMaxSize()) {
        Text(
            text = "Поиск",
            style = MaterialTheme.typography.headlineSmall,
            color = MaterialTheme.colorScheme.onSurface,
            modifier = Modifier.padding(start = 16.dp, top = 16.dp, bottom = 8.dp),
        )
        OutlinedTextField(
            value = query,
            onValueChange = {
                query = it
                searchViewModel.search(it)
            },
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            singleLine = true,
            placeholder = { Text("Треки, альбомы, исполнители") },
            leadingIcon = { Icon(Icons.Filled.Search, contentDescription = null) },
        )

        LazyColumn(modifier = Modifier.fillMaxSize()) {
            if (localMatches.isNotEmpty()) {
                item { ResultHeader("Локальная библиотека") }
                items(count = localMatches.size) { i ->
                    SongRow(song = localMatches[i], onClick = { playerViewModel.playSong(localMatches[i]) })
                }
            }
            if (ymResults.isNotEmpty()) {
                item { ResultHeader("Яндекс Музыка") }
                items(count = ymResults.size) { i ->
                    SongRow(song = ymResults[i], onClick = { playerViewModel.playSong(ymResults[i]) })
                }
            }
            if (q.isNotEmpty() && localMatches.isEmpty() && ymResults.isEmpty()) {
                item {
                    Text(
                        text = "Ничего не найдено",
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(24.dp),
                    )
                }
            }
            if (q.isEmpty()) {
                item {
                    Text(
                        text = "Ищите по локальной библиотеке и всему каталогу Яндекс Музыки",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(24.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun ResultHeader(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.labelMedium,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(start = 16.dp, top = 12.dp, bottom = 4.dp),
    )
}
