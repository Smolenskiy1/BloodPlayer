package app.bloodplayer.ui.settings

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.model.AppTheme
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

/** Настройки: тема (Адаптивная/Тёмная/Светлая), экономия энергии. */
class SettingsViewModel(app: Application) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    val theme: StateFlow<AppTheme> = container.settingsRepository.theme
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), AppTheme.SYSTEM)

    val energySaving: StateFlow<Boolean> = container.settingsRepository.energySaving
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    fun setTheme(theme: AppTheme) {
        viewModelScope.launch { container.settingsRepository.setTheme(theme) }
    }

    fun setEnergySaving(enabled: Boolean) {
        viewModelScope.launch { container.settingsRepository.setEnergySaving(enabled) }
    }
}
