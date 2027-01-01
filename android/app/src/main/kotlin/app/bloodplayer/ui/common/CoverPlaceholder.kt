package app.bloodplayer.ui.common

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * Заглушка обложки (Cover Placeholder `#1D1617` из DESIGN_SYSTEM) с лёгким градиентом,
 * зависящим от названия. Настоящие обложки (Coil) появятся на Этапе 4.
 */
@Composable
fun CoverPlaceholder(
    seed: String,
    modifier: Modifier = Modifier,
    size: Dp = 48.dp,
    radius: Dp = 8.dp,
) {
    val hue = (seed.hashCode().mod(360)).let { if (it < 0) it + 360 else it }.toFloat()
    val colors = listOf(
        Color.hsv(hue, 0.35f, 0.30f),
        Color.hsv((hue + 45) % 360f, 0.50f, 0.18f),
    )
    Box(
        modifier = modifier
            .size(size)
            .clip(RoundedCornerShape(radius))
            .background(Brush.linearGradient(colors))
    )
}
