package app.bloodplayer.ui.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import app.bloodplayer.model.AppTheme

/**
 * Настройки (Этап 2): тема (Адаптивная/Тёмная/Светлая), экономия энергии.
 * Кэш/офлайн/обновления — Этапы 4–6.
 */
@Composable
fun SettingsScreen(settingsViewModel: SettingsViewModel = viewModel()) {
    val theme by settingsViewModel.theme.collectAsState()
    val energySaving by settingsViewModel.energySaving.collectAsState()

    Column(modifier = Modifier.fillMaxSize()) {
        Text(
            text = "Настройки",
            style = MaterialTheme.typography.headlineSmall,
            color = MaterialTheme.colorScheme.onSurface,
            modifier = Modifier.padding(start = 16.dp, top = 16.dp, bottom = 8.dp),
        )

        SectionLabel("Тема")
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            AppTheme.entries.forEach { t ->
                FilterChip(
                    selected = theme == t,
                    onClick = { settingsViewModel.setTheme(t) },
                    label = {
                        Text(
                            when (t) {
                                AppTheme.SYSTEM -> "Адаптивная"
                                AppTheme.DARK -> "Тёмная"
                                AppTheme.LIGHT -> "Светлая"
                            }
                        )
                    },
                )
            }
        }

        HorizontalDivider(modifier = Modifier.padding(vertical = 16.dp))

        SectionLabel("Экономия энергии")
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text("Экономить энергию в фоне", style = MaterialTheme.typography.bodyLarge)
                Text(
                    "Снижать нагрузку визуализатора и сети (Этап 5)",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Switch(checked = energySaving, onCheckedChange = { settingsViewModel.setEnergySaving(it) })
        }

        HorizontalDivider(modifier = Modifier.padding(vertical = 16.dp))

        SectionLabel("О приложении")
        Text(
            text = "bloodPlayer · Android · версия 0.2.0",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(horizontal = 16.dp),
        )
    }
}

@Composable
private fun SectionLabel(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.labelMedium,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(start = 16.dp, bottom = 8.dp),
    )
}
