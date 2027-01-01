package app.bloodplayer.designsystem

import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Brush

/** Локальная волна: `#2A6BFF → #16123A` (DESIGN_SYSTEM §2). */
val LocalWaveGradient: Brush
    @Composable get() = Brush.linearGradient(
        colors = listOf(BloodPalette.LocalWaveStart, BloodPalette.LocalWaveEnd)
    )

/** Яндекс Волна: `#FF3B1F → #FFB800` (DESIGN_SYSTEM §2). */
val YmWaveGradient: Brush
    @Composable get() = Brush.linearGradient(
        colors = listOf(BloodPalette.YmWaveStart, BloodPalette.YmWaveEnd)
    )

/** «Мне нравится» (локальные): `#FF3550 → #4A0612`. */
val LikedLocalGradient: Brush
    @Composable get() = Brush.linearGradient(
        colors = listOf(BloodPalette.LikedLocalStart, BloodPalette.LikedLocalEnd)
    )

/** «Мне нравится» (Яндекс): `#FFD426 → #6E4700`. */
val LikedYmGradient: Brush
    @Composable get() = Brush.linearGradient(
        colors = listOf(BloodPalette.LikedYmStart, BloodPalette.LikedYmEnd)
    )

/** Скачанные треки: `#16A34A → #064E3B`. */
val DownloadedGradient: Brush
    @Composable get() = Brush.linearGradient(
        colors = listOf(BloodPalette.DownloadedStart, BloodPalette.DownloadedEnd)
    )
