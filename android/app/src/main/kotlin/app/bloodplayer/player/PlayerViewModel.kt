package app.bloodplayer.player

import android.app.Application
import android.content.ComponentName
import android.net.Uri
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
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

data class PlayerUiState(
    val connected: Boolean = false,
    val title: String = "",
    val artist: String = "",
    val isPlaying: Boolean = false,
    val positionMs: Long = 0,
    val durationMs: Long = 0,
    val shuffle: Boolean = false,
    val repeat: Int = Player.REPEAT_MODE_OFF,
    val queueSize: Int = 0,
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
        _state.value = PlayerUiState(
            connected = true,
            title = c.currentMediaItem?.mediaMetadata?.title?.toString().orEmpty(),
            artist = c.currentMediaItem?.mediaMetadata?.artist?.toString().orEmpty(),
            isPlaying = c.isPlaying,
            positionMs = c.currentPosition,
            durationMs = c.duration.coerceAtLeast(0),
            shuffle = c.shuffleModeEnabled,
            repeat = c.repeatMode,
            queueSize = c.mediaItemCount,
        )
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
        viewModelScope.launch {
            val items = songs.map { song ->
                withContext(Dispatchers.IO) { song.toPlayableMediaItem() }
            }
            val c = controller ?: return@launch
            c.setMediaItems(items, startIndex, 0)
            c.prepare()
            c.play()
        }
    }

    fun playSong(song: Song) = playSongs(listOf(song), 0)

    /** Для ym:-треков URI заменяется на реальный URL стрима. */
    private suspend fun Song.toPlayableMediaItem(): MediaItem {
        val streamUrl = if (uri.startsWith("ym:")) ymResolver(this) else null
        return MediaItem.Builder()
            .setMediaId(id)
            .setUri(streamUrl ?: uri)
            .setMediaMetadata(
                MediaMetadata.Builder()
                    .setTitle(title)
                    .setArtist(artist)
                    .setAlbumTitle(album)
                    .apply { coverRef?.let { setArtworkUri(Uri.parse(it)) } }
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
