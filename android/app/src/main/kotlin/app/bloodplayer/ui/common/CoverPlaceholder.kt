package app.bloodplayer.ui.common

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.bloodplayer.BloodPlayerApplication
import coil3.compose.AsyncImage

/**
 * Заглушка обложки (Cover Placeholder `#1D1617` из DESIGN_SYSTEM) с лёгким градиентом,
 * зависящим от названия.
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

/**
 * Реальная обложка (Coil 3) поверх CoverPlaceholder.
 * Приоритет: локальная офлайн-обложка `offline_covers/ym_<id>.jpg` -> сетевой URL `coverRef`.
 */
@Composable
fun CoverImage(
    coverRef: String?,
    seed: String,
    modifier: Modifier = Modifier,
    ymId: String? = null,
    size: Dp = 48.dp,
    radius: Dp = 8.dp,
) {
    val app = LocalContext.current.applicationContext as BloodPlayerApplication
    val model = app.container.offlineManager.resolveCoverModel(coverRef, ymId)
    Box(
        modifier = modifier
            .size(size)
            .clip(RoundedCornerShape(radius)),
    ) {
        CoverPlaceholder(seed = seed, size = size, radius = radius)
        if (model != null) {
            AsyncImage(
                model = model,
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
            )
        }
    }
}
