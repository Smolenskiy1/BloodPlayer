package app.bloodplayer.ui.settings

import android.app.Application
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.BuildConfig
import app.bloodplayer.model.AppTheme
import app.bloodplayer.network.AppUpdateInfo
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

/** Настройки: тема, экономия энергии, локальная музыка, офлайн-режим, кэш, автообновление APK. */
class SettingsViewModel(app: Application) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    val theme: StateFlow<AppTheme> = container.settingsRepository.theme
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), AppTheme.SYSTEM)

    val energySaving: StateFlow<Boolean> = container.settingsRepository.energySaving
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    val offlineMode: StateFlow<Boolean> = container.settingsRepository.offlineMode
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    val lockScreenPlayer: StateFlow<Boolean> = container.settingsRepository.lockScreenPlayer
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), true)

    val offlineIds: StateFlow<Set<String>> = container.offlineManager.offlineIds
    val offlineBytes: StateFlow<Long> = container.offlineManager.offlineBytes
    val cacheBytes: StateFlow<Long> = container.offlineManager.cacheBytes

    private val _localScanBusy = MutableStateFlow(false)
    val localScanBusy: StateFlow<Boolean> = _localScanBusy.asStateFlow()

    private val _localScanStatus = MutableStateFlow<String?>(null)
    val localScanStatus: StateFlow<String?> = _localScanStatus.asStateFlow()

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

    fun setLockScreenPlayer(enabled: Boolean) {
        viewModelScope.launch { container.settingsRepository.setLockScreenPlayer(enabled) }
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

    fun rescanMediaStore(context: Context) {
        if (_localScanBusy.value) return
        viewModelScope.launch {
            _localScanBusy.value = true
            _localScanStatus.value = "Сканирую устройство…"
            runCatching { container.songRepository.scanFromMediaStore(context) }
                .onSuccess { count ->
                    _localScanStatus.value = if (count > 0) "Найдено треков: $count" else "Локальные треки не найдены"
                }
                .onFailure { e ->
                    _localScanStatus.value = e.message ?: "Ошибка сканирования"
                }
            _localScanBusy.value = false
        }
    }

    fun importFolder(context: Context, treeUri: Uri) {
        if (_localScanBusy.value) return
        viewModelScope.launch {
            _localScanBusy.value = true
            _localScanStatus.value = "Импортирую папку…"
            runCatching { container.songRepository.scanFolderTree(context, treeUri) }
                .onSuccess { count ->
                    _localScanStatus.value = if (count > 0) "Добавлено треков: $count" else "В папке не найдено аудиофайлов"
                }
                .onFailure { e ->
                    _localScanStatus.value = e.message ?: "Не удалось прочитать папку"
                }
            _localScanBusy.value = false
        }
    }

    fun importAudioFiles(context: Context, uris: List<Uri>) {
        if (uris.isEmpty() || _localScanBusy.value) return
        viewModelScope.launch {
            _localScanBusy.value = true
            _localScanStatus.value = "Добавляю треки…"
            runCatching { container.songRepository.importAudioUris(context, uris) }
                .onSuccess { count ->
                    _localScanStatus.value = if (count > 0) "Добавлено треков: $count" else "Не удалось импортировать файлы"
                }
                .onFailure { e ->
                    _localScanStatus.value = e.message ?: "Ошибка импорта файлов"
                }
            _localScanBusy.value = false
        }
    }

    fun checkForUpdates(context: Context) {
        if (_updateChecking.value) return
        viewModelScope.launch {
            _updateChecking.value = true
            _updateStatus.value = "Проверяю обновления на GitHub…"
            val current = currentVersionName(context)
            container.updateChecker.checkLatest(current, BuildConfig.BUILD_TIME_MS)
                .onSuccess { info ->
                    _availableUpdate.value = info
                    _updateStatus.value = when {
                        info == null -> "Установлена актуальная версия ($current)"
                        info.isNewer && !info.isSameVersionRebuild ->
                            "Доступна версия v${info.version} (сейчас $current)"
                        info.isNewer && info.isSameVersionRebuild -> {
                            val formatted = formatBuildTime(info.assetUpdatedAtMs)
                            "Доступна новая сборка v${info.version} (от $formatted)"
                        }
                        else -> "Установлена актуальная сборка v$current"
                    }
                }
                .onFailure { e ->
                    _updateStatus.value = e.message ?: "Не удалось проверить обновления"
                }
            _updateChecking.value = false
        }
    }

    private fun formatBuildTime(ms: Long): String {
        if (ms <= 0L) return "недавно"
        return runCatching {
            SimpleDateFormat("dd.MM HH:mm", Locale.getDefault()).format(Date(ms))
        }.getOrDefault("недавно")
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
