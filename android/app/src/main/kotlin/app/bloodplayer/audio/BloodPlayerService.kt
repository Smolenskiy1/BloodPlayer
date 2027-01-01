package app.bloodplayer.audio

import android.app.PendingIntent
import android.content.Intent
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.MainActivity
import app.bloodplayer.widget.BloodWidgetProvider
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch

/**
 * Фоновое воспроизведение (Этап 1 + 10-полосный EQ на Этапе 5):
 * Media3 (ExoPlayer) + MediaSessionService — уведомление, экран блокировки, гарнитура,
 * аудиофокус, автопауза при снятии наушников (ACTION_AUDIO_BECOMING_NOISY).
 */
@androidx.annotation.OptIn(UnstableApi::class)
class BloodPlayerService : MediaSessionService() {

    private var mediaSession: MediaSession? = null
    private val eqController = EqualizerController()
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    /** История сыгранных треков (инвариант очереди). */
    val playbackHistory = PlaybackHistory()

    override fun onCreate() {
        super.onCreate()

        val player = ExoPlayer.Builder(this)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                    .build(),
                /* handleAudioFocus = */ true
            )
            // Пауза при отключении наушников (инвариант из SPEC.md §6).
            .setHandleAudioBecomingNoisy(true)
            .build()

        player.addListener(object : Player.Listener {
            override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
                playbackHistory.record(mediaItem)
                syncWidget(player)
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                syncWidget(player)
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                syncWidget(player)
            }
        })

        player.addAnalyticsListener(object : AnalyticsListener {
            override fun onAudioSessionIdChanged(
                eventTime: AnalyticsListener.EventTime,
                audioSessionId: Int,
            ) {
                eqController.attach(audioSessionId)
            }
        })

        if (player.audioSessionId != C.AUDIO_SESSION_ID_UNSET && player.audioSessionId != 0) {
            eqController.attach(player.audioSessionId)
        }

        val settings = (application as BloodPlayerApplication).container.settingsRepository
        serviceScope.launch {
            combine(settings.eqEnabled, settings.eqBands) { enabled, bands ->
                enabled to bands
            }.collect { (enabled, bands) ->
                eqController.apply(enabled, bands)
            }
        }

        val sessionActivity = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE
        )

        @Suppress("DEPRECATION")
        mediaSession = MediaSession.Builder(this, player)
            .setSessionActivity(sessionActivity)
            .build()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val player = mediaSession?.player
        when (intent?.action) {
            BloodWidgetProvider.ACTION_PLAY_PAUSE -> player?.let {
                if (it.isPlaying) it.pause() else it.play()
                syncWidget(it)
            }
            BloodWidgetProvider.ACTION_NEXT -> player?.seekToNextMediaItem()
            BloodWidgetProvider.ACTION_PREV -> player?.seekToPreviousMediaItem()
        }
        return super.onStartCommand(intent, flags, startId)
    }

    private fun syncWidget(player: Player) {
        val item = player.currentMediaItem
        val title = item?.mediaMetadata?.title?.toString().orEmpty()
        val artist = item?.mediaMetadata?.artist?.toString().orEmpty()
        BloodWidgetProvider.updateAll(applicationContext, title, artist, player.isPlaying)
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = mediaSession

    override fun onTaskRemoved(rootIntent: Intent?) {
        val player = mediaSession?.player
        if (player == null || !player.playWhenReady || player.mediaItemCount == 0) {
            stopSelf()
        }
    }

    override fun onDestroy() {
        serviceScope.cancel()
        eqController.release()
        mediaSession?.run {
            player.release()
            release()
        }
        mediaSession = null
        super.onDestroy()
    }
}
