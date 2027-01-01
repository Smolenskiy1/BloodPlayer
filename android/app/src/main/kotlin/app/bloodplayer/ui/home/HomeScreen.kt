package app.bloodplayer.ui.home

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import app.bloodplayer.designsystem.LocalWaveGradient
import app.bloodplayer.designsystem.YmWaveGradient
import app.bloodplayer.model.Song
import app.bloodplayer.player.PlayerViewModel
import app.bloodplayer.ui.common.CoverImage
import app.bloodplayer.ym.YmViewModel

/**
 * Главная: aurora-волна без рамок, «Моя волна» (Я.Музыка ↔ локальная),
 * «Недавнее» и «Альбомы».
 */
@Composable
fun HomeScreen(
    playerViewModel: PlayerViewModel,
    homeViewModel: HomeViewModel = viewModel(),
    ymViewModel: YmViewModel = viewModel(),
) {
    val recent by homeViewModel.recent.collectAsState()
    val albums by homeViewModel.albums.collectAsState()
    val songs by homeViewModel.songs.collectAsState()

    val ymEnabled by ymViewModel.moduleEnabled.collectAsState()
    val ymAccount by ymViewModel.account.collectAsState()
    val isYmWave = ymEnabled && ymAccount != null

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState()),
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(200.dp)
                .background(LocalWaveGradient)
                .padding(horizontal = 24.dp, vertical = 24.dp),
            contentAlignment = Alignment.BottomStart,
        ) {
            Text(
                text = "bloodPlayer",
                style = MaterialTheme.typography.displaySmall,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onBackground,
            )
        }

        WaveCard(
            isYmWave = isYmWave,
            onPlay = {
                if (isYmWave) ymViewModel.playWave(playerViewModel)
                else ymViewModel.playLocalWave(songs, playerViewModel)
            },
        )

        if (recent.isNotEmpty()) {
            SectionTitle("Недавнее")
            LazyRow(contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 16.dp)) {
                items(recent) { song ->
                    SongCard(song = song, onClick = { playerViewModel.playSong(song) })
                }
            }
        }

        if (albums.isNotEmpty()) {
            SectionTitle("Альбомы")
            LazyRow(contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 16.dp)) {
                items(albums) { album ->
                    AlbumCard(album = album, onClick = { playerViewModel.playSongs(album.songs) })
                }
            }
        }

        if (recent.isEmpty() && albums.isEmpty()) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(32.dp),
                contentAlignment = Alignment.Center,
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(
                        text = "В библиотеке пока пусто.\nДобавьте музыку на устройство и предоставьте доступ к аудио.",
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Spacer(modifier = Modifier.height(16.dp))
                    OutlinedButton(onClick = { playerViewModel.loadDemo() }) {
                        Text("Загрузить демо-очередь (тона)")
                    }
                }
            }
        }
        Spacer(modifier = Modifier.height(16.dp))
    }
}

/** Карточка «Моя волна»: Я.Музыка (жёлто-оранжевый) ↔ локальная (синий) — DESIGN_SYSTEM §2. */
@Composable
private fun WaveCard(isYmWave: Boolean, onPlay: () -> Unit) {
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 12.dp)
            .height(120.dp)
            .clip(RoundedCornerShape(24.dp))
            .background(if (isYmWave) YmWaveGradient else LocalWaveGradient)
            .clickable(onClick = onPlay)
            .padding(20.dp),
    ) {
        Row(modifier = Modifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = if (isYmWave) "Я.Музыка" else "Локальная волна",
                    style = MaterialTheme.typography.headlineSmall,
                    color = Color.White,
                )
                Text(
                    text = if (isYmWave) "Моя волна — свежая подборка" else "Локальные и скачанные треки",
                    style = MaterialTheme.typography.bodyMedium,
                    color = Color.White.copy(alpha = 0.8f),
                )
            }
            Icon(
                imageVector = Icons.Filled.PlayArrow,
                contentDescription = "Играть волну",
                tint = Color.White,
                modifier = Modifier.size(40.dp),
            )
        }
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.headlineSmall,
        color = MaterialTheme.colorScheme.onSurface,
        modifier = Modifier.padding(start = 16.dp, top = 20.dp, bottom = 8.dp),
    )
}

@Composable
private fun SongCard(song: Song, onClick: () -> Unit) {
    Column(
        modifier = Modifier
            .padding(end = 12.dp)
            .clickable(onClick = onClick)
            .width(140.dp),
    ) {
        CoverImage(
            coverRef = song.coverRef,
            ymId = song.ymId,
            seed = song.title,
            size = 140.dp,
            radius = 14.dp,
        )
        Spacer(modifier = Modifier.height(6.dp))
        Text(
            text = song.title,
            style = MaterialTheme.typography.bodyMedium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            color = MaterialTheme.colorScheme.onSurface,
        )
        Text(
            text = song.artist,
            style = MaterialTheme.typography.bodyMedium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun AlbumCard(album: Album, onClick: () -> Unit) {
    Column(
        modifier = Modifier
            .padding(end = 12.dp)
            .clickable(onClick = onClick)
            .width(140.dp),
    ) {
        val firstSong = album.songs.firstOrNull()
        CoverImage(
            coverRef = firstSong?.coverRef,
            ymId = firstSong?.ymId,
            seed = album.name,
            size = 140.dp,
            radius = 14.dp,
        )
        Spacer(modifier = Modifier.height(6.dp))
        Text(
            text = album.name,
            style = MaterialTheme.typography.bodyMedium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            color = MaterialTheme.colorScheme.onSurface,
        )
        Text(
            text = album.artist,
            style = MaterialTheme.typography.bodyMedium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}
