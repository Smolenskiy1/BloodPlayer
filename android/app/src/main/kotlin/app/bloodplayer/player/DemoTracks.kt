package app.bloodplayer.player

import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata

/**
 * Демо-очередь для Этапа 1: три встроенных WAV-тона, чтобы плеер был тестируем без сети.
 * На Этапе 2 будет заменена реальной медиатекой (MediaStore/SAF).
 */
object DemoTracks {

    private data class Demo(
        val uri: String,
        val mediaId: String,
        val title: String,
        val artist: String,
    )

    private val tracks = listOf(
        Demo("asset:///demo/01.wav", "demo/01", "Demo Track 1", "440 Hz · bloodPlayer"),
        Demo("asset:///demo/02.wav", "demo/02", "Demo Track 2", "523 Hz · bloodPlayer"),
        Demo("asset:///demo/03.wav", "demo/03", "Demo Track 3", "659 Hz · bloodPlayer"),
    )

    fun demoItems(): List<MediaItem> = tracks.map { t ->
        MediaItem.Builder()
            .setMediaId(t.mediaId)
            .setUri(t.uri)
            .setMediaMetadata(
                MediaMetadata.Builder()
                    .setTitle(t.title)
                    .setArtist(t.artist)
                    .build()
            )
            .build()
    }
}
