package app.bloodplayer.model

/**
 * Плейлист. id по схеме SPEC §1: `bloodplayer:<name>` / `pl:<uuid>`.
 * Скрытые плейлисты (ymHidden/скрытые вручную) не возвращаются после синка ЯМ (Этап 4).
 */
data class Playlist(
    val id: String,
    val name: String,
    val isHidden: Boolean = false,
    val isPinned: Boolean = false,
    val createdAt: Long,
    val songIds: List<String> = emptyList(),
    val coverRef: String? = null,
)
