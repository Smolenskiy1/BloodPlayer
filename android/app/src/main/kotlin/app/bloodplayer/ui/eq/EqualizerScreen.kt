package app.bloodplayer.ui.eq

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import app.bloodplayer.audio.EQ_BAND_LABELS
import app.bloodplayer.audio.EQ_PRESETS
import app.bloodplayer.designsystem.BloodPalette

/** Экран 10-полосного эквалайзера: переключатель, кривая АЧХ, пресеты и слайдеры полос. */
@Composable
fun EqualizerScreen(
    onBack: () -> Unit,
    eqViewModel: EqualizerViewModel = viewModel(),
) {
    val enabled by eqViewModel.enabled.collectAsState()
    val preset by eqViewModel.preset.collectAsState()
    val bands by eqViewModel.bands.collectAsState()

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .verticalScroll(rememberScrollState()),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 4.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconButton(onClick = onBack) {
                Icon(Icons.Filled.ArrowBack, contentDescription = "Назад", tint = MaterialTheme.colorScheme.onSurface)
            }
            Text(
                text = "Эквалайзер",
                style = MaterialTheme.typography.headlineSmall,
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.weight(1f),
            )
            TextButton(onClick = { eqViewModel.resetFlat() }) {
                Text("Сброс")
            }
            Switch(
                checked = enabled,
                onCheckedChange = { eqViewModel.setEnabled(it) },
                modifier = Modifier.padding(end = 12.dp),
            )
        }

        // Кривая АЧХ
        EqCurveCanvas(
            bandsDb = bands,
            enabled = enabled,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 8.dp)
                .height(160.dp),
        )

        // Пресеты
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            EQ_PRESETS.forEachIndexed { idx, p ->
                FilterChip(
                    selected = preset == idx,
                    onClick = { eqViewModel.selectPreset(idx) },
                    label = { Text(p.name) },
                )
            }
        }

        Spacer(modifier = Modifier.height(8.dp))

        // 10 полос
        Column(modifier = Modifier.padding(horizontal = 16.dp)) {
            for (i in 0 until 10) {
                val db = bands.getOrNull(i) ?: 0f
                val dbText = if (db > 0.05f) "+%.1f дБ".format(db) else "%.1f дБ".format(db)
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = EQ_BAND_LABELS[i],
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.weight(0.18f),
                    )
                    Slider(
                        value = db,
                        onValueChange = { eqViewModel.setBand(i, it) },
                        valueRange = -12f..12f,
                        enabled = enabled,
                        modifier = Modifier.weight(0.60f),
                    )
                    Text(
                        text = dbText,
                        style = MaterialTheme.typography.labelMedium,
                        color = if (enabled) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.45f),
                        modifier = Modifier.weight(0.22f),
                    )
                }
            }
        }
        Spacer(modifier = Modifier.height(24.dp))
    }
}

@Composable
private fun EqCurveCanvas(
    bandsDb: List<Float>,
    enabled: Boolean,
    modifier: Modifier = Modifier,
) {
    val lineColor = if (enabled) BloodPalette.Bright else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.45f)
    val gridColor = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.12f)
    val surfaceColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f)

    Canvas(
        modifier = modifier
            .background(surfaceColor, RoundedCornerShape(16.dp))
            .padding(horizontal = 12.dp, vertical = 16.dp),
    ) {
        val w = size.width
        val h = size.height
        val midY = h / 2f

        for (step in listOf(-1f, -0.5f, 0f, 0.5f, 1f)) {
            val y = midY - step * (h * 0.44f)
            drawLine(
                color = if (step == 0f) gridColor.copy(alpha = 0.28f) else gridColor,
                start = Offset(0f, y),
                end = Offset(w, y),
                strokeWidth = 1.dp.toPx(),
            )
        }

        val pts = (0 until 10).map { i ->
            val x = (i / 9f) * w
            val db = (bandsDb.getOrNull(i) ?: 0f).coerceIn(-12f, 12f)
            val y = midY - (db / 12f) * (h * 0.44f)
            Offset(x, y)
        }

        val linePath = Path().apply {
            moveTo(pts.first().x, pts.first().y)
            for (i in 0 until pts.lastIndex) {
                val p0 = pts[i]
                val p1 = pts[i + 1]
                val cx = (p0.x + p1.x) / 2f
                cubicTo(cx, p0.y, cx, p1.y, p1.x, p1.y)
            }
        }

        val fillPath = Path().apply {
            addPath(linePath)
            lineTo(w, midY)
            lineTo(0f, midY)
            close()
        }

        drawPath(
            path = fillPath,
            brush = Brush.verticalGradient(
                colors = listOf(
                    BloodPalette.Blood.copy(alpha = if (enabled) 0.35f else 0.08f),
                    Color.Transparent,
                ),
            ),
        )
        drawPath(
            path = linePath,
            color = lineColor,
            style = Stroke(width = 3.dp.toPx(), cap = StrokeCap.Round),
        )
        pts.forEach { p ->
            drawCircle(color = lineColor, radius = 4.dp.toPx(), center = p)
        }
    }
}
