package app.bloodplayer.ui.settings

import android.app.Application
import android.content.Context
import android.content.Intent
import androidx.core.content.FileProvider
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.model.AppTheme
import app.bloodplayer.network.AppUpdateInfo
import java.io.File
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

/** Настройки: тема, экономия энергии, офлайн-режим, кэш, автообновление APK. */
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

    private val _updateChecking = MutableStateFlow(false)
    val updateChecking: StateFlow<Boolean> = _updateChecking.asStateFlow()

    private val _updateInstalling = MutableStateFlow(false)
    val updateInstalling: StateFlow<Boolean> = _updateInstalling.asStateFlow()

    private val _availableUpdate = MutableStateFlow<AppUpdateInfo?>(null)
    val availableUpdate: StateFlow<AppUpdateInfo?> = _availableUpdate.asStateFlow()

    private val _updateStatus = MutableStateFlow<String?>(null)
    val updateStatus: StateFlow<String?> = _updateStatus.asStateFlow()

    fun currentVersionName(context: Context): String = runCatching {
        context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: "0.6.0"
    }.getOrDefault("0.6.0")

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

    fun checkForUpdates(context: Context) {
        if (_updateChecking.value) return
        viewModelScope.launch {
            _updateChecking.value = true
            _updateStatus.value = "Проверяю обновления на GitHub…"
            val current = currentVersionName(context)
            container.updateChecker.checkLatest(current)
                .onSuccess { info ->
                    _availableUpdate.value = info
                    _updateStatus.value = if (info != null) {
                        "Доступна версия v${info.version} (сейчас $current)"
                    } else {
                        "Установлена актуальная версия ($current)"
                    }
                }
                .onFailure { e ->
                    _updateStatus.value = e.message ?: "Не удалось проверить обновления"
                }
            _updateChecking.value = false
        }
    }

    fun downloadAndInstallUpdate(context: Context) {
        val info = _availableUpdate.value ?: return
        if (_updateInstalling.value) return
        viewModelScope.launch {
            _updateInstalling.value = true
            _updateStatus.value = "Скачиваю bloodPlayer v${info.version}…"
            val dest = File(context.filesDir, "updates/bloodPlayer-${info.version}.apk")
            container.updateChecker.downloadApk(info.downloadUrl, dest)
                .onSuccess { apkFile ->
                    runCatching {
                        val uri = FileProvider.getUriForFile(
                            context,
                            "${context.packageName}.fileprovider",
                            apkFile,
                        )
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        context.startActivity(intent)
                        _updateStatus.value = "APK скачан, запускаю установку…"
                    }.onFailure { e ->
                        _updateStatus.value = e.message ?: "Не удалось открыть установщик"
                    }
                }
                .onFailure { e ->
                    _updateStatus.value = e.message ?: "Ошибка скачивания обновления"
                }
            _updateInstalling.value = false
        }
    }
}
