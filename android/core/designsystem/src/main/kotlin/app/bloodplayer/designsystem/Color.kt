package app.bloodplayer.designsystem

import androidx.compose.ui.graphics.Color

/**
 * Токены дизайн-системы bloodPlayer.
 * Источник: docs/DESIGN_SYSTEM.md — «Blood Obsidian» (тёмная) / «Warm Porcelain» (светлая).
 */
object BloodPalette {

    // --- Базовые поверхности ---
    val DarkBackground = Color(0xFF0A0708)
    val LightBackground = Color(0xFFF7F4F5)

    val DarkSidebar = Color(0xFF070505)
    val LightSidebar = Color(0xFFEFEAEC)

    val DarkPlayerBar = Color(0xFF0E0A0B)
    val LightPlayerBar = Color(0xFFFBF9FA)

    val DarkRaised = Color(0xFF171213)
    val LightRaised = Color(0xFFFFFFFF)

    val DarkCoverPlaceholder = Color(0xFF1D1617)
    val LightCoverPlaceholder = Color(0xFFE9E2E4)

    // --- Текст ---
    val TextPrimary = Color(0xFFF6F0F0)
    val TextSecondary = Color(0xFFB5AAAC)
    val TextTertiary = Color(0xFF8B7F81)

    // --- Акценты и семантика ---
    val Blood = Color(0xFFE0122F)
    val Bright = Color(0xFFFF3550)
    val Pressed = Color(0xFFB80D24)
    val Success = Color(0xFF22C55E)

    val FlacBg = Color(0xFF16A34A)
    val FlacFg = Color(0xFFD8FFE6)

    val ExplicitBg = Color(0x3DFFFFFF) // white 24%

    // --- Специальные градиенты (DESIGN_SYSTEM §2) ---
    val LocalWaveStart = Color(0xFF2A6BFF)
    val LocalWaveEnd = Color(0xFF16123A)

    val YmWaveStart = Color(0xFFFF3B1F)
    val YmWaveEnd = Color(0xFFFFB800)

    val LikedLocalStart = Color(0xFFFF3550)
    val LikedLocalEnd = Color(0xFF4A0612)

    val LikedYmStart = Color(0xFFFFD426)
    val LikedYmEnd = Color(0xFF6E4700)

    val DownloadedStart = Color(0xFF16A34A)
    val DownloadedEnd = Color(0xFF064E3B)

    // --- Разделители / hairline (white 7–8%) ---
    val Hairline = Color(0x12FFFFFF)
}
