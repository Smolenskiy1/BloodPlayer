package app.bloodplayer.ui.player

import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Equalizer
import androidx.compose.material.icons.filled.FormatQuote
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.QueueMusic
import androidx.compose.material.icons.filled.Repeat
import androidx.compose.material.icons.filled.RepeatOne
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.SkipPrevious
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.designsystem.BloodPalette
import app.bloodplayer.network.LyricsResult
import app.bloodplayer.player.PlayerViewModel
import app.bloodplayer.ui.common.CoverImage
import app.bloodplayer.visualizers.VisualizerMode
import app.bloodplayer.visualizers.VisualizerView
import kotlinx.coroutines.delay

private fun formatMs(ms: Long): String = "%d:%02d".format(ms / 60000, (ms % 60000) / 1000)

/**
 * Полноэкранный плеер (Этапы 2 + 5):
 * обложка или GLSL ES 3.0 визуализатор (отключается при экономии энергии),
 * прогресс, управление, тексты LRCLIB (подгружаются только при открытии панели),
 * эквалайзер и очередь.
 */
@Composable
fun PlayerScreen(
    viewModel: PlayerViewModel,
    onBack: () -> Unit,
    onOpenEqualizer: () -> Unit = {},
) {
    val app = LocalContext.current.applicationContext as BloodPlayerApplication
    val state by viewModel.state.collectAsState()
    val energySaving by app.container.settingsRepository.energySaving.collectAsState(initial = false)
    val offlineMode by app.container.settingsRepository.offlineMode.collectAsState(initial = false)
    val ymEnabled by app.container.settingsRepository.ymEnabled.collectAsState(initial = false)

    var showQueue by remember { mutableStateOf(false) }
    var showLyrics by remember { mutableStateOf(false) }
    var showVisualizer by remember { mutableStateOf(true) }
    var visualizerMode by remember { mutableStateOf(VisualizerMode.CIRCULAR_HALO) }

    val density = LocalDensity.current
    val dismissThresholdPx = with(density) { 140.dp.toPx() }
    var dragOffsetY by remember { mutableFloatStateOf(0f) }
    val animatedDragY by animateFloatAsState(
        targetValue = dragOffsetY,
        animationSpec = spring(dampingRatio = 0.85f, stiffness = Spring.StiffnessMediumLow),
        label = "playerDismissY",
    )
    val coverScale by animateFloatAsState(
        targetValue = if (state.isPlaying) 1f else 0.92f,
        animationSpec = spring(dampingRatio = 0.72f, stiffness = Spring.StiffnessLow),
        label = "coverScale",
    )

    val visualizerActive = showVisualizer && !energySaving
    val fgPrimary = if (visualizerActive) Color.White else MaterialTheme.colorScheme.onSurface
    val fgSecondary = if (visualizerActive) Color.White.copy(alpha = 0.78f) else MaterialTheme.colorScheme.onSurfaceVariant

    LaunchedEffect(state.connected, state.isPlaying) {
        while (state.connected && state.isPlaying) {
            viewModel.tick()
            delay(500)
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .graphicsLayer {
                translationY = animatedDragY
                alpha = (1f - animatedDragY / 1200f).coerceIn(0.65f, 1f)
            }
            .pointerInput(dismissThresholdPx) {
                detectVerticalDragGestures(
                    onVerticalDrag = { change, dragAmount ->
                        val next = (dragOffsetY + dragAmount).coerceAtLeast(0f)
                        if (next > 0f || dragAmount > 0f) {
                            change.consume()
                            dragOffsetY = next
                        }
                    },
                    onDragEnd = {
                        if (dragOffsetY >= dismissThresholdPx) {
                            onBack()
                        }
                        dragOffsetY = 0f
                    },
                    onDragCancel = {
                        dragOffsetY = 0f
                    },
                )
            },
    ) {
        // Слой 1: полноэкранный фон с эффектами позади обложки
        if (visualizerActive) {
            VisualizerView(
                mode = visualizerMode,
                isPlaying = state.isPlaying,
                modifier = Modifier.fillMaxSize(),
            )
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(
                        Brush.verticalGradient(
                            colors = listOf(
                                Color.Black.copy(alpha = 0.45f),
                                Color.Black.copy(alpha = 0.16f),
                                Color.Black.copy(alpha = 0.62f),
                            ),
                        ),
                    ),
            )
        } else {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(MaterialTheme.colorScheme.background)
                    .background(
                        Brush.radialGradient(
                            colors = listOf(
                                BloodPalette.Blood.copy(alpha = 0.18f),
                                Color.Transparent,
                            ),
                            radius = 900f,
                        ),
                    ),
            )
        }

        // Слой 2: элементы плеера поверх эффектов
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(horizontal = 24.dp),
        ) {
            Spacer(modifier = Modifier.height(8.dp))
            Box(
                modifier = Modifier
                    .align(Alignment.CenterHorizontally)
                    .size(width = 36.dp, height = 4.dp)
                    .clip(RoundedCornerShape(50))
                    .background(fgSecondary.copy(alpha = 0.45f)),
            )
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                IconButton(onClick = onBack) {
                    Icon(Icons.Filled.ArrowBack, contentDescription = "Назад", tint = fgPrimary)
                }
                Spacer(modifier = Modifier.weight(1f))
                IconButton(
                    onClick = { showVisualizer = !showVisualizer },
                    enabled = !energySaving,
                ) {
                    Icon(
                        Icons.Filled.AutoAwesome,
                        contentDescription = "Визуализатор",
                        tint = if (visualizerActive) BloodPalette.Bright else fgSecondary,
                    )
                }
                IconButton(onClick = { showLyrics = true }, enabled = state.title.isNotBlank()) {
                    Icon(
                        Icons.Filled.FormatQuote,
                        contentDescription = "Текст песни",
                        tint = if (showLyrics) BloodPalette.Bright else fgPrimary,
                    )
                }
                IconButton(onClick = onOpenEqualizer) {
                    Icon(Icons.Filled.Equalizer, contentDescription = "Эквалайзер", tint = fgPrimary)
                }
                IconButton(onClick = { showQueue = true }) {
                    Icon(Icons.Filled.QueueMusic, contentDescription = "Очередь", tint = fgPrimary)
                }
            }

            Spacer(modifier = Modifier.weight(1f))

            CoverImage(
                coverRef = state.artworkUri,
                seed = state.title,
                size = 280.dp,
                radius = 28.dp,
                modifier = Modifier
                    .align(Alignment.CenterHorizontally)
                    .graphicsLayer {
                        scaleX = coverScale
                        scaleY = coverScale
                    }
                    .shadow(24.dp, RoundedCornerShape(28.dp)),
            )

            if (visualizerActive) {
                Spacer(modifier = Modifier.height(14.dp))
                Text(
                    text = visualizerMode.title,
                    style = MaterialTheme.typography.labelMedium,
                    color = Color.White.copy(alpha = 0.92f),
                    modifier = Modifier
                        .align(Alignment.CenterHorizontally)
                        .clip(RoundedCornerShape(50))
                        .background(Color.Black.copy(alpha = 0.38f))
                        .clickable { visualizerMode = visualizerMode.next() }
                        .padding(horizontal = 14.dp, vertical = 5.dp),
                )
            }

            Spacer(modifier = Modifier.size(24.dp))

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = state.title.ifBlank { "Ничего не играет" },
                    style = MaterialTheme.typography.displaySmall,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    color = fgPrimary,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.weight(1f, fill = false),
                )
                if (state.isExplicit) {
                    Spacer(modifier = Modifier.size(8.dp))
                    Text(
                        text = "E",
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.Bold,
                        color = fgSecondary,
                        modifier = Modifier
                            .background(BloodPalette.ExplicitBg.copy(alpha = 0.28f), RoundedCornerShape(4.dp))
                            .padding(horizontal = 5.dp, vertical = 1.dp),
                    )
                }
                if (state.isLossless) {
                    Spacer(modifier = Modifier.size(6.dp))
                    Text(
                        text = "FLAC",
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.Bold,
                        color = BloodPalette.FlacFg,
                        modifier = Modifier
                            .background(BloodPalette.FlacBg.copy(alpha = 0.85f), RoundedCornerShape(4.dp))
                            .padding(horizontal = 5.dp, vertical = 1.dp),
                    )
                }
            }
            Text(
                text = state.artist,
                style = MaterialTheme.typography.bodyLarge,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                color = fgSecondary,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )

            Spacer(modifier = Modifier.weight(1f))

            Slider(
                value = state.positionMs.toFloat(),
                onValueChange = { viewModel.seekTo(it.toLong()) },
                valueRange = 0f..state.durationMs.coerceAtLeast(1).toFloat(),
                enabled = state.durationMs > 0,
            )
            Row(modifier = Modifier.fillMaxWidth()) {
                Text(
                    text = formatMs(state.positionMs),
                    style = MaterialTheme.typography.labelMedium,
                    color = fgSecondary,
                )
                Spacer(modifier = Modifier.weight(1f))
                Text(
                    text = formatMs(state.durationMs),
                    style = MaterialTheme.typography.labelMedium,
                    color = fgSecondary,
                )
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 16.dp),
                horizontalArrangement = Arrangement.SpaceEvenly,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                IconButton(onClick = { viewModel.toggleShuffle() }, enabled = state.queueSize > 1) {
                    Icon(
                        Icons.Filled.Shuffle,
                        contentDescription = "Перемешать",
                        tint = if (state.shuffle) BloodPalette.Bright else fgSecondary,
                    )
                }
                IconButton(onClick = { viewModel.previous() }, enabled = state.queueSize > 0) {
                    Icon(Icons.Filled.SkipPrevious, contentDescription = "Предыдущий", tint = fgPrimary)
                }
                FilledIconButton(
                    onClick = { viewModel.playPause() },
                    enabled = state.queueSize > 0,
                    modifier = Modifier.size(72.dp),
                    colors = IconButtonDefaults.filledIconButtonColors(
                        containerColor = BloodPalette.Blood,
                        contentColor = Color.White,
                    ),
                ) {
                    Icon(
                        imageVector = if (state.isPlaying) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                        contentDescription = if (state.isPlaying) "Пауза" else "Играть",
                        modifier = Modifier.size(36.dp),
                    )
                }
                IconButton(onClick = { viewModel.next() }, enabled = state.queueSize > 0) {
                    Icon(Icons.Filled.SkipNext, contentDescription = "Следующий", tint = fgPrimary)
                }
                IconButton(onClick = { viewModel.cycleRepeat() }, enabled = state.queueSize > 0) {
                    Icon(
                        imageVector = if (state.repeat == 2) Icons.Filled.RepeatOne else Icons.Filled.Repeat,
                        contentDescription = "Повтор",
                        tint = if (state.repeat != 0) BloodPalette.Bright else fgSecondary,
                    )
                }
            }

            Spacer(modifier = Modifier.size(16.dp))
        }
    }

    if (showQueue) {
        QueueSheet(viewModel = viewModel, onDismiss = { showQueue = false })
    }

    if (showLyrics) {
        LyricsSheet(
            title = state.title,
            artist = state.artist,
            ymId = state.ymId,
            ymEnabled = ymEnabled,
            positionMs = state.positionMs,
            offlineOnly = offlineMode,
            onSeek = { viewModel.seekTo(it) },
            onDismiss = { showLyrics = false },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun LyricsSheet(
    title: String,
    artist: String,
    ymId: String?,
    ymEnabled: Boolean,
    positionMs: Long,
    offlineOnly: Boolean,
    onSeek: (Long) -> Unit,
    onDismiss: () -> Unit,
) {
    val app = LocalContext.current.applicationContext as BloodPlayerApplication
    var loading by remember(title, artist, ymId) { mutableStateOf(true) }
    var result by remember(title, artist, ymId) { mutableStateOf<LyricsResult?>(null) }

    // Загрузка выполняется ТОЛЬКО при открытии панели текста (инвариант)
    LaunchedEffect(title, artist, ymId, ymEnabled, offlineOnly) {
        loading = true
        val ymProvider: (suspend () -> String?)? = if (ymEnabled && !offlineOnly && !ymId.isNullOrBlank()) {
            { app.container.yandexMusicApi.fetchTrackLyrics(ymId) }
        } else {
            null
        }
        result = app.container.lyricsClient.fetchLyrics(
            rawTitle = title,
            rawArtist = artist,
            offlineOnly = offlineOnly,
            ymLyricsProvider = ymProvider,
        )
        loading = false
    }

    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 240.dp, max = 520.dp)
                .padding(horizontal = 24.dp),
        ) {
            Text(
                text = "Текст песни",
                style = MaterialTheme.typography.headlineSmall,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Text(
                text = "$artist — $title",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Spacer(modifier = Modifier.height(16.dp))

            when {
                loading -> Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(220.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    CircularProgressIndicator(color = BloodPalette.Blood)
                }

                result?.hasSynced == true -> {
                    val lines = result!!.syncedLines
                    val activeIndex = lines.indexOfLast { it.timeMs <= positionMs + 250L }.coerceAtLeast(0)
                    val listState = rememberLazyListState()
                    LaunchedEffect(activeIndex) {
                        if (activeIndex >= 0 && activeIndex < lines.size) {
                            listState.animateScrollToItem((activeIndex - 2).coerceAtLeast(0))
                        }
                    }
                    LazyColumn(
                        state = listState,
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(bottom = 24.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        itemsIndexed(lines) { idx, line ->
                            val isCurrent = idx == activeIndex
                            Text(
                                text = line.text.ifBlank { "♪" },
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = if (isCurrent) FontWeight.Bold else FontWeight.Normal,
                                color = if (isCurrent) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.55f),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(8.dp))
                                    .clickable { onSeek(line.timeMs) }
                                    .padding(vertical = 4.dp, horizontal = 4.dp),
                            )
                        }
                    }
                }

                !result?.plainText.isNullOrBlank() -> Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .verticalScroll(rememberScrollState())
                        .padding(bottom = 24.dp),
                ) {
                    Text(
                        text = result!!.plainText!!,
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                }

                else -> Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(180.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = if (offlineOnly) "Текст не найден в офлайн-кэше" else "Нет текста для этого трека",
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun QueueSheet(viewModel: PlayerViewModel, onDismiss: () -> Unit) {
    val items = remember(viewModel) { viewModel.queueSnapshot() }
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Text(
            text = "Очередь",
            style = MaterialTheme.typography.headlineSmall,
            modifier = Modifier.padding(horizontal = 24.dp, vertical = 8.dp),
        )
        LazyColumn(modifier = Modifier.heightIn(max = 400.dp)) {
            items(count = items.size) { index ->
                val item = items[index]
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 24.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    CoverImage(
                        coverRef = item.mediaMetadata.artworkUri?.toString(),
                        seed = item.mediaId,
                        size = 40.dp,
                        radius = 8.dp,
                    )
                    Spacer(modifier = Modifier.size(12.dp))
                    Column {
                        Text(
                            text = item.mediaMetadata.title?.toString() ?: item.mediaId,
                            style = MaterialTheme.typography.bodyLarge,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            text = item.mediaMetadata.artist?.toString().orEmpty(),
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
}
