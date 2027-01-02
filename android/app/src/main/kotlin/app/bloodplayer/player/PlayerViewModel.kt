package app.bloodplayer.player

import android.app.Application
import android.content.ComponentName
import android.net.Uri
import android.os.Bundle
import androidx.core.content.ContextCompat
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.audio.BloodPlayerService
import app.bloodplayer.model.Song
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

data class PlayerUiState(
    val connected: Boolean = false,
    val title: String = "",
    val artist: String = "",
    val artworkUri: String? = null,
    val isPlaying: Boolean = false,
    val positionMs: Long = 0,
    val durationMs: Long = 0,
    val shuffle: Boolean = false,
    val repeat: Int = Player.REPEAT_MODE_OFF,
    val queueSize: Int = 0,
    val errorMessage: String? = null,
    val isExplicit: Boolean = false,
    val isLossless: Boolean = false,
    val ymId: String? = null,
)

/**
 * Мост UI ↔ MediaSessionService (аналог PlayerStore.swift + NowPlayingBridge).
 * Управляет ExoPlayer через MediaController и публикует состояние в StateFlow.
 * «Недавнее» фиксируется при каждом переключении трека.
 */
class PlayerViewModel(app: Application) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    private val _state = MutableStateFlow(PlayerUiState())
    val state: StateFlow<PlayerUiState> = _state.asStateFlow()

    private var controller: MediaController? = null

    init {
        val context = getApplication<Application>()
        val token = SessionToken(context, ComponentName(context, BloodPlayerService::class.java))
        val future = MediaController.Builder(context, token).buildAsync()
        future.addListener(
            {
                val c = future.get()
                controller = c
                c.addListener(playerListener)
                refresh(c)
            },
            ContextCompat.getMainExecutor(context)
        )
        viewModelScope.launch {
            container.settingsRepository.ymEnabled.collect { enabled ->
                if (!enabled) {
                    val c = controller
                    val mediaId = c?.currentMediaItem?.mediaId
                    if (mediaId != null && mediaId.startsWith("ym:")) {
                        val ymId = mediaId.removePrefix("ym:")
                        val hasLocal = container.offlineManager.localFileFor(ymId) != null
                        if (!hasLocal) {
                            c.stop()
                            c.clearMediaItems()
                            refresh(c)
                        }
                    }
                }
            }
        }
    }

    private val playerListener = object : Player.Listener {
        override fun onIsPlayingChanged(isPlaying: Boolean) = refresh()
        override fun onPlaybackStateChanged(playbackState: Int) = refresh()
        override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
            refresh()
            mediaItem?.mediaId?.let { id ->
                viewModelScope.launch { container.recentRepository.record(id) }
            }
        }
        override fun onShuffleModeEnabledChanged(shuffleModeEnabled: Boolean) = refresh()
        override fun onRepeatModeChanged(repeatMode: Int) = refresh()
        override fun onPlaybackSuppressionReasonChanged(playbackSuppressionReason: Int) = refresh()
    }

    /** Тикер прогресса: вызывается из UI каждые ~500 мс, пока идёт воспроизведение. */
    fun tick() = refresh()

    private fun refresh(c: MediaController? = controller) {
        c ?: return
        _state.value = _state.value.copy(
            connected = true,
            title = c.currentMediaItem?.mediaMetadata?.title?.toString().orEmpty(),
            artist = c.currentMediaItem?.mediaMetadata?.artist?.toString().orEmpty(),
            artworkUri = c.currentMediaItem?.mediaMetadata?.artworkUri?.toString(),
            isPlaying = c.isPlaying,
            positionMs = c.currentPosition,
            durationMs = c.duration.coerceAtLeast(0),
            shuffle = c.shuffleModeEnabled,
            repeat = c.repeatMode,
            queueSize = c.mediaItemCount,
            isExplicit = c.currentMediaItem?.mediaMetadata?.extras?.getBoolean("isExplicit", false) ?: false,
            isLossless = c.currentMediaItem?.mediaMetadata?.extras?.getBoolean("isLossless", false) ?: false,
            ymId = c.currentMediaItem?.mediaMetadata?.extras?.getString("ymId")?.takeIf { it.isNotBlank() },
        )
    }

    fun clearError() {
        _state.value = _state.value.copy(errorMessage = null)
    }

    fun playPause() {
        val c = controller ?: return
        if (c.isPlaying) c.pause() else c.play()
    }

    fun next() {
        controller?.seekToNextMediaItem()
    }

    fun previous() {
        controller?.seekToPreviousMediaItem()
    }

    fun toggleShuffle() {
        val c = controller ?: return
        c.shuffleModeEnabled = !c.shuffleModeEnabled
    }

    fun cycleRepeat() {
        val c = controller ?: return
        c.repeatMode = when (c.repeatMode) {
            Player.REPEAT_MODE_OFF -> Player.REPEAT_MODE_ALL
            Player.REPEAT_MODE_ALL -> Player.REPEAT_MODE_ONE
            else -> Player.REPEAT_MODE_OFF
        }
    }

    fun seekTo(positionMs: Long) {
        controller?.seekTo(positionMs)
    }

    /** Резолвер URL для воспроизведения ym:-треков (стрим + анти-цензура). */
    private val ymResolver: suspend (Song) -> String? = container.ymPlaybackUrlResolver

    /** Воспроизведение библиотеки: трек или список (плейлист/альбом) с указанной позиции. */
    fun playSongs(songs: List<Song>, startIndex: Int = 0) {
        if (songs.isEmpty()) return
        viewModelScope.launch {
            val offlineOn = container.settingsRepository.offlineMode.first()
            val ymOn = container.settingsRepository.ymEnabled.first()
            val targetSong = songs.getOrNull(startIndex) ?: songs.first()
            val targetIsYm = targetSong.uri.startsWith("ym:") || !targetSong.ymId.isNullOrBlank()
            val targetOfflineAvailable = container.offlineManager.isOfflineAvailable(targetSong)
            if (!ymOn && targetIsYm && !targetOfflineAvailable) {
                controller?.pause()
                _state.value = _state.value.copy(
                    errorMessage = "Модуль Яндекс Музыки отключён",
                )
                return@launch
            }
            if (offlineOn && !targetOfflineAvailable) {
                controller?.pause()
                _state.value = _state.value.copy(
                    errorMessage = "Трек «${targetSong.title}» недоступен в офлайн-режиме",
                )
                return@launch
            }
            val items = songs.mapNotNull { song ->
                withContext(Dispatchers.IO) { song.toPlayableMediaItem(offlineOn, ymOn) }
            }
            if (items.isEmpty()) {
                controller?.pause()
                _state.value = _state.value.copy(errorMessage = "Нет доступных треков для воспроизведения")
                return@launch
            }
            val safeIndex = startIndex.coerceIn(0, items.lastIndex)
            val c = controller ?: return@launch
            _state.value = _state.value.copy(errorMessage = null)
            c.setMediaItems(items, safeIndex, 0)
            c.prepare()
            c.play()
        }
    }

    fun playSong(song: Song) = playSongs(listOf(song), 0)

    /** Для ym:-треков проверяется модуль ЯМ, локальный офлайн-файл, иначе — стрим-URL; для yt:-треков — StreamExtractorClient. */
    private suspend fun Song.toPlayableMediaItem(offlineOn: Boolean, ymOn: Boolean): MediaItem? {
        val localCover = ymId?.takeIf { it.isNotBlank() }?.let { container.offlineManager.localCoverFor(it) }
        var resolvedArtwork = localCover?.let { Uri.fromFile(it) } ?: coverRef?.let { Uri.parse(it) }
        var effectiveLossless = this.isLossless
        val resolvedUri = when {
            uri.startsWith("ym:") -> {
                val localFile = ymId?.takeIf { it.isNotBlank() }?.let { container.offlineManager.localFileFor(it) }
                if (localFile != null) {
                    if (localFile.extension.lowercase() in setOf("flac", "alac", "wav", "aiff", "aif")) {
                        effectiveLossless = true
                        container.songRepository.markLossless(id)
                    }
                    Uri.fromFile(localFile).toString()
                } else if (!ymOn || offlineOn) {
                    return null
                } else {
                    val url = ymResolver(this) ?: return null
                    if (!effectiveLossless && container.songRepository.isLossless(id)) {
                        effectiveLossless = true
                    }
                    url
                }
            }
            uri.startsWith("yt:") -> {
                if (offlineOn) return null
                val rawUrl = uri.removePrefix("yt:")
                val extracted = container.streamExtractor.extract(rawUrl).getOrNull() ?: return null
                if (resolvedArtwork == null && !extracted.coverRef.isNullOrBlank()) {
                    resolvedArtwork = Uri.parse(extracted.coverRef)
                }
                extracted.audioUrl
            }
            else -> uri
        }
        val extras = Bundle().apply {
            putBoolean("isExplicit", isExplicit)
            putBoolean("isLossless", effectiveLossless)
            ymId?.let { putString("ymId", it) }
        }
        return MediaItem.Builder()
            .setMediaId(id)
            .setUri(resolvedUri)
            .setMediaMetadata(
                MediaMetadata.Builder()
                    .setTitle(title)
                    .setArtist(artist)
                    .setAlbumTitle(album)
                    .setExtras(extras)
                    .apply { resolvedArtwork?.let { setArtworkUri(it) } }
                    .build()
            )
            .build()
    }

    /** Снимок текущей очереди для экрана «Очередь». */
    fun queueSnapshot(): List<MediaItem> = controller?.let { c ->
        (0 until c.mediaItemCount).map { c.getMediaItemAt(it) }
    } ?: emptyList()

    /** Демо-очередь (встроенные тоны, Этап 1) — остаётся до Этапа 4 как фоллбэк. */
    fun loadDemo() {
        val c = controller ?: return
        c.setMediaItems(DemoTracks.demoItems(), 0, 0)
        c.prepare()
        c.play()
    }

    override fun onCleared() {
        controller?.release()
        controller = null
        super.onCleared()
    }
}
