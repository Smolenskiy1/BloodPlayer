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

/** Настройки: тема (Адаптивная/Тёмная/Светлая), экономия энергии, офлайн-режим, кэш. */
class SettingsViewModel(app: Application) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    val theme: StateFlow<AppTheme> = container.settingsRepository.theme
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), AppTheme.SYSTEM)

    val energySaving: StateFlow<Boolean> = container.settingsRepository.energySaving
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    val offlineMode: StateFlow<Boolean> = container.settingsRepository.offlineMode
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    val offlineIds: StateFlow<Set<String>> = container.offlineManager.offlineIds
    val offlineBytes: StateFlow<Long> = container.offlineManager.offlineBytes
    val cacheBytes: StateFlow<Long> = container.offlineManager.cacheBytes

    fun setTheme(theme: AppTheme) {
        viewModelScope.launch { container.settingsRepository.setTheme(theme) }
    }

    fun setEnergySaving(enabled: Boolean) {
        viewModelScope.launch { container.settingsRepository.setEnergySaving(enabled) }
    }

    fun setOfflineMode(enabled: Boolean) {
        viewModelScope.launch { container.settingsRepository.setOfflineMode(enabled) }
    }

    fun clearCache() {
        viewModelScope.launch { container.offlineManager.clearCache() }
    }

    fun clearAllOffline() {
        viewModelScope.launch { container.offlineManager.clearAllOffline() }
    }

    fun refreshSizes() {
        container.offlineManager.refreshSizes()
    }
}
