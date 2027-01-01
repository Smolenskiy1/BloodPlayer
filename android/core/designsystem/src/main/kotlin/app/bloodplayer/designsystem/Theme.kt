package app.bloodplayer.designsystem

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

private val DarkColors = darkColorScheme(
    primary = BloodPalette.Blood,
    onPrimary = Color.White,
    primaryContainer = BloodPalette.Pressed,
    onPrimaryContainer = Color.White,
    secondary = BloodPalette.Bright,
    onSecondary = Color.White,
    background = BloodPalette.DarkBackground,
    onBackground = BloodPalette.TextPrimary,
    surface = BloodPalette.DarkPlayerBar,
    onSurface = BloodPalette.TextPrimary,
    surfaceVariant = BloodPalette.DarkCoverPlaceholder,
    onSurfaceVariant = BloodPalette.TextSecondary,
    surfaceContainer = BloodPalette.DarkRaised,
    surfaceContainerHigh = BloodPalette.DarkRaised,
    surfaceContainerHighest = BloodPalette.DarkRaised,
    outline = BloodPalette.Hairline,
    error = BloodPalette.Bright
)

private val LightColors = lightColorScheme(
    primary = BloodPalette.Blood,
    onPrimary = Color.White,
    primaryContainer = BloodPalette.Pressed,
    onPrimaryContainer = Color.White,
    secondary = BloodPalette.Bright,
    onSecondary = Color.White,
    background = BloodPalette.LightBackground,
    onBackground = Color(0xFF1A1516),
    surface = BloodPalette.LightPlayerBar,
    onSurface = Color(0xFF1A1516),
    surfaceVariant = BloodPalette.LightCoverPlaceholder,
    onSurfaceVariant = Color(0xFF6E6264),
    surfaceContainer = BloodPalette.LightRaised,
    surfaceContainerHigh = BloodPalette.LightRaised,
    surfaceContainerHighest = BloodPalette.LightRaised,
    outline = Color(0x14000000),
    error = BloodPalette.Bright
)

/**
 * Тема bloodPlayer: Адаптивная (по системе) / Тёмная / Светлая.
 * Переключатель появится в Настройках на Этапе 2; пока тема следует за системой.
 */
@Composable
fun BloodTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit
) {
    MaterialTheme(
        colorScheme = if (darkTheme) DarkColors else LightColors,
        typography = BloodTypography,
        content = content
    )
}
