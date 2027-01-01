package app.bloodplayer.ui.home

import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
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
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import app.bloodplayer.model.Playlist
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CloudOff
import androidx.compose.material.icons.filled.DownloadDone
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.viewmodel.compose.viewModel
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.designsystem.BloodPalette
import app.bloodplayer.model.Song
import app.bloodplayer.player.PlayerViewModel
import app.bloodplayer.ui.common.CoverImage
import app.bloodplayer.ym.YmViewModel
import java.util.Calendar
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.sin

/**
 * Главная страница (паритет с iOS HomeView):
 * - Приветствие по времени суток (без баннера «bloodPlayer»)
 * - Полноэкранный аврора-фон без рамок (адаптируется под светлую/тёмную тему и экономию энергии)
 * - Прозрачная центральная область «Моя волна» / «Локальная волна»
 * - Полки «Недавнее» и «Альбомы» ниже волны
 */
@Composable
fun HomeScreen(
    playerViewModel: PlayerViewModel,
    onOpenPlaylist: (String) -> Unit = {},
    onOpenAlbum: (title: String, artist: String) -> Unit = { _, _ -> },
    onOpenArtist: (name: String, artistId: String?) -> Unit = { _, _ -> },
    homeViewModel: HomeViewModel = viewModel(),
    ymViewModel: YmViewModel = viewModel(),
) {
    val app = LocalContext.current.applicationContext as BloodPlayerApplication
    val recent by homeViewModel.recent.collectAsState()
    val albums by homeViewModel.albums.collectAsState()
    val songs by homeViewModel.songs.collectAsState()
    val songsById by homeViewModel.songsById.collectAsState()
    val ymPlaylists by homeViewModel.ymPlaylists.collectAsState()
    val ymChart by homeViewModel.ymChart.collectAsState()
    val artists by homeViewModel.artists.collectAsState()

    val ymEnabled by ymViewModel.moduleEnabled.collectAsState()
    val ymAccount by ymViewModel.account.collectAsState()
    val offlineMode by app.container.settingsRepository.offlineMode.collectAsState(initial = false)
    val energySaving by app.container.settingsRepository.energySaving.collectAsState(initial = false)

    val isYmWave = ymEnabled && ymAccount != null && !offlineMode
    val isLight = MaterialTheme.colorScheme.background.luminance() > 0.5f

    val greeting = remember {
        val hour = Calendar.getInstance().get(Calendar.HOUR_OF_DAY)
        when {
            hour < 5 -> "Доброй ночи"
            hour < 12 -> "Доброе утро"
            hour < 18 -> "Добрый день"
            else -> "Добрый вечер"
        }
    }

    val scrollState = rememberScrollState()

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background),
    ) {
        // Полноэкранный аврора-фон без границ и рамок
        WaveAuroraBackground(
            isYmWave = isYmWave,
            isLight = isLight,
            animate = !energySaving,
            modifier = Modifier.fillMaxSize(),
        )

        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(scrollState),
        ) {
            // Приветствие по времени суток + бейдж офлайн-режима
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = greeting,
                    style = MaterialTheme.typography.displaySmall.copy(
                        fontSize = 34.sp,
                        fontWeight = FontWeight.Bold,
                    ),
                    color = MaterialTheme.colorScheme.onBackground,
                    modifier = Modifier.weight(1f),
                )
                if (offlineMode) {
                    OfflinePill(isLight = isLight)
                }
            }

            // Прозрачная центральная область «Моя волна»
            WaveHeroArea(
                isYmWave = isYmWave,
                isLight = isLight,
                localCount = songs.size,
                onPlay = {
                    if (isYmWave) ymViewModel.playWave(playerViewModel)
                    else ymViewModel.playLocalWave(songs, playerViewModel)
                },
            )

            // Полка «Недавнее» (выше альбомов)
            if (recent.isNotEmpty()) {
                SectionTitle("Недавние")
                LazyRow(contentPadding = PaddingValues(horizontal = 16.dp)) {
                    items(recent) { song ->
                        SongCard(song = song, onClick = { playerViewModel.playSong(song) })
                    }
                }
            }

            // Полка «Альбомы» (ниже недавних)
            if (albums.isNotEmpty()) {
                SectionTitle("Альбомы")
                LazyRow(contentPadding = PaddingValues(horizontal = 16.dp)) {
                    items(albums) { album ->
                        AlbumCard(album = album, onClick = { onOpenAlbum(album.name, album.artist) })
                    }
                }
            }

            // Полка «Яндекс Музыка · Плейлисты»
            if (ymEnabled && ymPlaylists.isNotEmpty()) {
                SectionTitle("Яндекс Музыка · Плейлисты")
                LazyRow(contentPadding = PaddingValues(horizontal = 16.dp)) {
                    items(ymPlaylists, key = { it.id }) { pl ->
                        val firstSong = pl.songIds.firstNotNullOfOrNull { songsById[it] }
                        PlaylistCard(
                            playlist = pl,
                            coverRef = pl.coverRef ?: firstSong?.coverRef,
                            ymId = firstSong?.ymId,
                            onClick = { onOpenPlaylist(pl.id) },
                        )
                    }
                }
            }

            // Полка «Новое и популярное» (чарт Яндекс Музыки)
            if (ymEnabled && ymChart.isNotEmpty()) {
                SectionTitle("Новое и популярное")
                LazyRow(contentPadding = PaddingValues(horizontal = 16.dp)) {
                    itemsIndexed(ymChart, key = { idx, s -> "${s.id}:$idx" }) { index, song ->
                        SongCard(
                            song = song,
                            onClick = { playerViewModel.playSongs(ymChart, startIndex = index) },
                        )
                    }
                }
            }

            // Полка «Авторы» (круглые аватарки)
            if (artists.isNotEmpty()) {
                SectionTitle("Авторы")
                LazyRow(contentPadding = PaddingValues(horizontal = 16.dp)) {
                    items(artists, key = { it.name.lowercase() }) { artist ->
                        ArtistCircleCard(
                            artist = artist,
                            onClick = { onOpenArtist(artist.name, artist.ymArtistId) },
                        )
                    }
                }
            }

            if (recent.isEmpty() && albums.isEmpty() && !(ymEnabled && ymPlaylists.isNotEmpty()) && !(ymEnabled && ymChart.isNotEmpty())) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 32.dp, vertical = 24.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(
                            text = "В библиотеке пока пусто.\nДобавьте музыку на устройство и предоставьте доступ к аудио.",
                            style = MaterialTheme.typography.bodyLarge,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center,
                        )
                        Spacer(modifier = Modifier.height(16.dp))
                        OutlinedButton(onClick = { playerViewModel.loadDemo() }) {
                            Text("Загрузить демо-очередь (тона)")
                        }
                    }
                }
            }

            Spacer(modifier = Modifier.height(24.dp))
        }
    }
}

@Composable
private fun OfflinePill(isLight: Boolean) {
    Row(
        modifier = Modifier
            .clip(RoundedCornerShape(50))
            .background(BloodPalette.Blood.copy(alpha = if (isLight) 0.14f else 0.24f))
            .padding(horizontal = 10.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Icon(
            imageVector = Icons.Filled.CloudOff,
            contentDescription = null,
            tint = if (isLight) BloodPalette.Blood else BloodPalette.Bright,
            modifier = Modifier.size(14.dp),
        )
        Text(
            text = "Офлайн",
            style = MaterialTheme.typography.labelMedium,
            fontWeight = FontWeight.SemiBold,
            color = if (isLight) BloodPalette.Blood else BloodPalette.Bright,
        )
    }
}

@Composable
private fun WaveAuroraBackground(
    isYmWave: Boolean,
    isLight: Boolean,
    animate: Boolean,
    modifier: Modifier = Modifier,
) {
    val phase = if (animate) {
        val transition = rememberInfiniteTransition(label = "waveAurora")
        val value by transition.animateFloat(
            initialValue = 0f,
            targetValue = 1f,
            animationSpec = infiniteRepeatable(
                animation = tween(durationMillis = 6800, easing = FastOutSlowInEasing),
                repeatMode = RepeatMode.Reverse,
            ),
            label = "wavePhase",
        )
        value
    } else {
        0.5f
    }

    val c1 = if (isYmWave) Color(0xFFE11D74) else Color(0xFF7C3AED)
    val c2 = if (isYmWave) Color(0xFFFFD426) else Color(0xFF2563EB)
    val c3 = if (isYmWave) Color(0xFFFF5A1F) else Color(0xFF38BDF8)

    val a1 = if (isLight) 0.22f else 0.48f
    val a2 = if (isLight) 0.24f else 0.52f
    val a3 = if (isLight) 0.16f else 0.36f
    val rayAlpha = if (isLight) 0.08f else 0.16f

    Canvas(modifier = modifier) {
        val w = size.width
        val h = size.height
        val cx = w * 0.5f
        val cy = (210.dp.toPx()).coerceAtMost(h * 0.35f)
        val driftX = (phase - 0.5f) * 56.dp.toPx()
        val driftY = (phase - 0.5f) * 28.dp.toPx()
        val rBase = max(w * 0.58f, 240.dp.toPx())

        // Три мягких радиальных орба без границ
        drawCircle(
            brush = Brush.radialGradient(
                colors = listOf(c1.copy(alpha = a1), c1.copy(alpha = a1 * 0.35f), Color.Transparent),
                center = Offset(cx - w * 0.18f + driftX, cy - 10.dp.toPx() + driftY),
                radius = rBase,
            ),
            radius = rBase,
            center = Offset(cx - w * 0.18f + driftX, cy - 10.dp.toPx() + driftY),
        )
        drawCircle(
            brush = Brush.radialGradient(
                colors = listOf(c2.copy(alpha = a2), c2.copy(alpha = a2 * 0.35f), Color.Transparent),
                center = Offset(cx + w * 0.16f - driftX * 0.8f, cy - 16.dp.toPx() - driftY * 0.7f),
                radius = rBase * 0.92f,
            ),
            radius = rBase * 0.92f,
            center = Offset(cx + w * 0.16f - driftX * 0.8f, cy - 16.dp.toPx() - driftY * 0.7f),
        )
        drawCircle(
            brush = Brush.radialGradient(
                colors = listOf(c3.copy(alpha = a3), c3.copy(alpha = a3 * 0.3f), Color.Transparent),
                center = Offset(cx + driftX * 0.5f, cy + 56.dp.toPx() + driftY * 0.5f),
                radius = rBase * 0.8f,
            ),
            radius = rBase * 0.8f,
            center = Offset(cx + driftX * 0.5f, cy + 56.dp.toPx() + driftY * 0.5f),
        )

        // Восемь мягких расходящихся лучей
        val rayLen = max(w * 0.78f, 300.dp.toPx())
        val rotOffset = (phase - 0.5f) * 0.16f
        for (i in 0 until 8) {
            val ang = (i.toFloat() / 8f) * (2f * PI.toFloat()) + rotOffset
            val half = 0.085f
            val len = if (i % 2 == 0) rayLen else rayLen * 0.78f
            val col = if (i % 2 == 0) c2 else c1
            val p0 = Offset(cx + cos(ang - half) * len, cy + sin(ang - half) * len * 0.65f)
            val p1 = Offset(cx + cos(ang + half) * len, cy + sin(ang + half) * len * 0.65f)
            val path = Path().apply {
                moveTo(cx, cy)
                lineTo(p0.x, p0.y)
                lineTo(p1.x, p1.y)
                close()
            }
            drawPath(
                path = path,
                brush = Brush.radialGradient(
                    colors = listOf(col.copy(alpha = rayAlpha), Color.Transparent),
                    center = Offset(cx, cy),
                    radius = len,
                ),
            )
        }
    }
}

@Composable
private fun WaveHeroArea(
    isYmWave: Boolean,
    isLight: Boolean,
    localCount: Int,
    onPlay: () -> Unit,
) {
    val btnColor = if (isYmWave) Color(0xFFFFE033) else Color(0xFF6366F1)
    val btnIconColor = if (isYmWave) Color(0xFF111111) else Color.White
    val badgeBg = if (isLight) Color(0xFF161113).copy(alpha = 0.10f) else Color.Black.copy(alpha = 0.30f)
    val badgeFg = if (isLight) MaterialTheme.colorScheme.onBackground else Color.White.copy(alpha = 0.94f)
    val subtitleColor = if (isLight) MaterialTheme.colorScheme.onSurfaceVariant else Color.White.copy(alpha = 0.86f)

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .height(256.dp)
            .padding(horizontal = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Row(
            modifier = Modifier
                .clip(RoundedCornerShape(50))
                .background(badgeBg)
                .padding(horizontal = 12.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Icon(
                imageVector = if (isYmWave) Icons.Filled.GraphicEq else Icons.Filled.DownloadDone,
                contentDescription = null,
                tint = badgeFg,
                modifier = Modifier.size(13.dp),
            )
            Text(
                text = if (isYmWave) "Я.Музыка" else "Офлайн",
                style = MaterialTheme.typography.labelMedium,
                fontWeight = FontWeight.SemiBold,
                color = badgeFg,
            )
        }

        Spacer(modifier = Modifier.height(12.dp))

        Text(
            text = if (isYmWave) "Моя волна" else "Локальная волна",
            style = MaterialTheme.typography.displaySmall.copy(
                fontSize = 34.sp,
                fontWeight = FontWeight.ExtraBold,
            ),
            color = MaterialTheme.colorScheme.onBackground,
            textAlign = TextAlign.Center,
        )

        Spacer(modifier = Modifier.height(16.dp))

        Box(
            modifier = Modifier
                .size(76.dp)
                .shadow(
                    elevation = 16.dp,
                    shape = CircleShape,
                    ambientColor = btnColor,
                    spotColor = btnColor,
                )
                .clip(CircleShape)
                .background(btnColor)
                .clickable(onClick = onPlay),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = Icons.Filled.PlayArrow,
                contentDescription = "Запустить волну",
                tint = btnIconColor,
                modifier = Modifier.size(38.dp),
            )
        }

        Spacer(modifier = Modifier.height(14.dp))

        Text(
            text = when {
                isYmWave -> "Подстраивается под ваш вкус"
                localCount > 0 -> "$localCount треков · локальные и скачанные"
                else -> "Добавьте музыку или скачайте треки"
            },
            style = MaterialTheme.typography.bodyMedium,
            fontWeight = FontWeight.Medium,
            color = subtitleColor,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.headlineSmall,
        fontWeight = FontWeight.SemiBold,
        color = MaterialTheme.colorScheme.onSurface,
        modifier = Modifier.padding(start = 16.dp, top = 20.dp, bottom = 10.dp),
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

@Composable
private fun PlaylistCard(
    playlist: Playlist,
    coverRef: String?,
    ymId: String?,
    onClick: () -> Unit,
) {
    Column(
        modifier = Modifier
            .padding(end = 12.dp)
            .clickable(onClick = onClick)
            .width(140.dp),
    ) {
        CoverImage(
            coverRef = coverRef,
            ymId = ymId,
            seed = playlist.name,
            size = 140.dp,
            radius = 14.dp,
        )
        Spacer(modifier = Modifier.height(6.dp))
        Text(
            text = playlist.name,
            style = MaterialTheme.typography.bodyMedium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            color = MaterialTheme.colorScheme.onSurface,
        )
        Text(
            text = "${playlist.songIds.size} треков",
            style = MaterialTheme.typography.bodyMedium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun ArtistCircleCard(
    artist: HomeArtist,
    onClick: () -> Unit,
) {
    Column(
        modifier = Modifier
            .padding(end = 14.dp)
            .clickable(onClick = onClick)
            .width(110.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        CoverImage(
            coverRef = artist.coverRef,
            ymId = artist.ymId,
            seed = artist.name,
            size = 110.dp,
            radius = 55.dp,
        )
        Spacer(modifier = Modifier.height(6.dp))
        Text(
            text = artist.name,
            style = MaterialTheme.typography.bodyMedium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            textAlign = TextAlign.Center,
            color = MaterialTheme.colorScheme.onSurface,
            modifier = Modifier.fillMaxWidth(),
        )
    }
}
