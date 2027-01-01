package app.bloodplayer.audio

import androidx.media3.common.MediaItem
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * История воспроизведения (аналог истории очереди на iOS).
 * Держит последние сыгранные треки без дубликатов подряд — максимум [maxSize].
 * Обновляется сервисом на каждом переключении трека (onMediaItemTransition).
 */
class PlaybackHistory(private val maxSize: Int = 50) {

    private val _items = MutableStateFlow<List<MediaItem>>(emptyList())
    val items: StateFlow<List<MediaItem>> = _items.asStateFlow()

    fun record(item: MediaItem?) {
        val mediaId = item?.mediaId ?: return
        _items.value = listOf(item) + _items.value
            .filter { it.mediaId != mediaId }
            .take(maxSize - 1)
    }

    fun clear() {
        _items.value = emptyList()
    }
}
