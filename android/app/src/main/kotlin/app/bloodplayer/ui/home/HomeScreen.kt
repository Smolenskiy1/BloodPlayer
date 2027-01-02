package app.bloodplayer.ui.home

import androidx.compose.animation.animateContentSize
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
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.graphics.drawscope.Stroke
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
    val waveLoading by ymViewModel.waveLoading.collectAsState()
    val offlineMode by app.container.settingsRepository.offlineMode.collectAsState(initial = false)
    val energySaving by app.container.settingsRepository.energySaving.collectAsState(initial = false)

    val isYmWave = ymEnabled && (ymAccount != null || ymViewModel.isLoggedIn) && !offlineMode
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
                .verticalScroll(scrollState)
                .animateContentSize(animationSpec = tween(260)),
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
                isLoading = waveLoading,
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
                    Text(
                        text = "В библиотеке пока пусто.\nДобавьте музыку в Настройках или подключите Яндекс Музыку.",
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                    )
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
    var timeSec by remember { mutableFloatStateOf(0f) }

    // Непрерывный 60fps таймер, чтобы волна гарантированно двигалась на Android (даже при системном Animator scale = 0)
    LaunchedEffect(animate) {
        if (!animate) return@LaunchedEffect
        val startNanos = withFrameNanos { it }
        while (true) {
            withFrameNanos { now ->
                timeSec = ((now - startNanos) / 1_000_000_000.0).toFloat()
            }
        }
    }

    val c1 = if (isYmWave) Color(0xFFE11D74) else Color(0xFF7C3AED)
    val c2 = if (isYmWave) Color(0xFFFFD426) else Color(0xFF2563EB)
    val c3 = if (isYmWave) Color(0xFFFF5A1F) else Color(0xFF38BDF8)

    val a1 = if (isLight) 0.26f else 0.55f
    val a2 = if (isLight) 0.28f else 0.58f
    val a3 = if (isLight) 0.20f else 0.42f
    val rayAlphaBase = if (isLight) 0.10f else 0.20f

    Canvas(modifier = modifier) {
        val w = size.width
        val h = size.height
        val cx = w * 0.5f
        val cy = (210.dp.toPx()).coerceAtMost(h * 0.35f)
        val t = timeSec

        val rBase = max(w * 0.56f, 230.dp.toPx())
        val r1 = rBase * (0.94f + 0.12f * sin(t * 0.9f))
        val r2 = rBase * (0.90f + 0.14f * cos(t * 0.72f))
        val r3 = rBase * (0.78f + 0.16f * sin(t * 1.15f + 1.2f))

        val p1 = Offset(cx + sin(t * 0.65f) * w * 0.26f, cy + cos(t * 0.48f) * 64.dp.toPx())
        val p2 = Offset(cx + cos(t * 0.58f + 1.5f) * w * 0.24f, cy + sin(t * 0.62f) * 58.dp.toPx())
        val p3 = Offset(cx + sin(t * 0.82f + 2.8f) * w * 0.20f, cy + 48.dp.toPx() + cos(t * 0.7f) * 52.dp.toPx())

        drawCircle(
            brush = Brush.radialGradient(
                colors = listOf(c1.copy(alpha = a1), c1.copy(alpha = a1 * 0.35f), Color.Transparent),
                center = p1,
                radius = r1,
            ),
            radius = r1,
            center = p1,
        )
        drawCircle(
            brush = Brush.radialGradient(
                colors = listOf(c2.copy(alpha = a2), c2.copy(alpha = a2 * 0.35f), Color.Transparent),
                center = p2,
                radius = r2,
            ),
            radius = r2,
            center = p2,
        )
        drawCircle(
            brush = Brush.radialGradient(
                colors = listOf(c3.copy(alpha = a3), c3.copy(alpha = a3 * 0.3f), Color.Transparent),
                center = p3,
                radius = r3,
            ),
            radius = r3,
            center = p3,
        )

        // 10 вращающихся мягких лучей
        val rayLen = max(w * 0.85f, 320.dp.toPx())
        val rotOffset = t * 0.28f
        for (i in 0 until 10) {
            val ang = (i.toFloat() / 10f) * (2f * PI.toFloat()) + rotOffset
            val half = 0.08f
            val len = if (i % 2 == 0) rayLen else rayLen * 0.78f
            val col = if (i % 2 == 0) c2 else c1
            val pulse = 0.65f + 0.35f * sin(t * 1.4f + i * 0.9f)
            val o0 = Offset(cx + cos(ang - half) * len, cy + sin(ang - half) * len * 0.7f)
            val o1 = Offset(cx + cos(ang + half) * len, cy + sin(ang + half) * len * 0.7f)
            val path = Path().apply {
                moveTo(cx, cy)
                lineTo(o0.x, o0.y)
                lineTo(o1.x, o1.y)
                close()
            }
            drawPath(
                path = path,
                brush = Brush.radialGradient(
                    colors = listOf(col.copy(alpha = rayAlphaBase * pulse), Color.Transparent),
                    center = Offset(cx, cy),
                    radius = len,
                ),
            )
        }

        // 3 расширяющихся кольца-волны от центра кнопки
        val maxRingRadius = max(w * 0.46f, 180.dp.toPx())
        val ringBaseColor = if (isYmWave) Color(0xFFFFE033) else Color(0xFF818CF8)
        for (i in 0 until 3) {
            val prog = ((t * 0.38f + i / 3f) % 1f)
            val ringRadius = 38.dp.toPx() + prog * (maxRingRadius - 38.dp.toPx())
            val ringAlpha = (1f - prog) * (1f - prog) * (if (isLight) 0.32f else 0.45f)
            drawCircle(
                color = ringBaseColor.copy(alpha = ringAlpha),
                radius = ringRadius,
                center = Offset(cx, cy),
                style = Stroke(width = (3f - prog * 1.6f).dp.toPx()),
            )
        }
    }
}

@Composable
private fun WaveHeroArea(
    isYmWave: Boolean,
    isLight: Boolean,
    localCount: Int,
    isLoading: Boolean = false,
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
            if (isLoading) {
                CircularProgressIndicator(
                    modifier = Modifier.size(30.dp),
                    strokeWidth = 3.dp,
                    color = btnIconColor,
                )
            } else {
                Icon(
                    imageVector = Icons.Filled.PlayArrow,
                    contentDescription = "Запустить волну",
                    tint = btnIconColor,
                    modifier = Modifier.size(38.dp),
                )
            }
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
            coverRef = album.coverRef ?: firstSong?.coverRef,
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
