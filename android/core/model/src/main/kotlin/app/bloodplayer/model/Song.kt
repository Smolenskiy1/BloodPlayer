package app.bloodplayer.model

/**
 * Трек bloodPlayer. Минимальные поля — по docs/SPEC.md §2,
 * опциональные (ymId, метки качества) — backward-compatible.
 *
 * URI-схемы (SPEC §1):
 * - `content://media/external/audio/media/<id>` — локальный трек Android
 * - `yt:<url>` — поток по ссылке (Этап 6)
 * - `ym:<trackId>` — трек Яндекс Музыки (Этап 3)
 */
data class Song(
    val id: String,
    val uri: String,
    val title: String,
    val artist: String,
    val album: String,
    val durationMs: Long,
    val coverRef: String? = null,
    val addedAt: Long,
    // Опциональные поля — никогда не ломать сохранённые данные (SPEC §2)
    val ymId: String? = null,
    val isExplicit: Boolean = false,
    val isLossless: Boolean = false,
    val version: String? = null,
    val ymArtistId: String? = null,
)
