package app.bloodplayer.ui.settings

import android.Manifest
import android.annotation.SuppressLint
import android.os.Build
import android.webkit.CookieManager
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import app.bloodplayer.model.AppTheme
import app.bloodplayer.offline.OfflineManager
import app.bloodplayer.ym.YmSyncState
import app.bloodplayer.ym.YmViewModel

/**
 * Настройки: тема, экономия энергии, офлайн-режим, кэш и офлайн-треки, модуль Яндекс Музыки.
 */
@Composable
fun SettingsScreen(
    onOpenEqualizer: () -> Unit = {},
    settingsViewModel: SettingsViewModel = viewModel(),
    ymViewModel: YmViewModel = viewModel(),
) {
    val theme by settingsViewModel.theme.collectAsState()
    val energySaving by settingsViewModel.energySaving.collectAsState()
    val offlineMode by settingsViewModel.offlineMode.collectAsState()
    val lockScreenPlayer by settingsViewModel.lockScreenPlayer.collectAsState()
    val offlineIds by settingsViewModel.offlineIds.collectAsState()
    val offlineBytes by settingsViewModel.offlineBytes.collectAsState()
    val cacheBytes by settingsViewModel.cacheBytes.collectAsState()
    val localScanBusy by settingsViewModel.localScanBusy.collectAsState()
    val localScanStatus by settingsViewModel.localScanStatus.collectAsState()
    val updateChecking by settingsViewModel.updateChecking.collectAsState()
    val updateInstalling by settingsViewModel.updateInstalling.collectAsState()
    val availableUpdate by settingsViewModel.availableUpdate.collectAsState()
    val updateStatus by settingsViewModel.updateStatus.collectAsState()
    val context = LocalContext.current

    val audioPermissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        if (granted) {
            settingsViewModel.rescanMediaStore(context)
        }
    }
    val folderPickerLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenDocumentTree(),
    ) { uri ->
        if (uri != null) {
            settingsViewModel.importFolder(context, uri)
        }
    }
    val filesPickerLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments(),
    ) { uris ->
        if (uris.isNotEmpty()) {
            settingsViewModel.importAudioFiles(context, uris)
        }
    }

    val ymEnabled by ymViewModel.moduleEnabled.collectAsState()
    val account by ymViewModel.account.collectAsState()
    val syncState by ymViewModel.syncState.collectAsState()
    var showTokenDialog by remember { mutableStateOf(false) }
    var showOAuthWebView by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        settingsViewModel.refreshSizes()
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState()),
    ) {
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
                    "Отключает GLSL-визуализатор и снижает нагрузку",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Switch(checked = energySaving, onCheckedChange = { settingsViewModel.setEnergySaving(it) })
        }

        HorizontalDivider(modifier = Modifier.padding(vertical = 16.dp))

        SectionLabel("Звук")
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text("Эквалайзер", style = MaterialTheme.typography.bodyLarge)
                Text(
                    "10-полосный EQ, 12 пресетов и кривая АЧХ",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            OutlinedButton(onClick = onOpenEqualizer) {
                Text("Открыть")
            }
        }
        Spacer(modifier = Modifier.height(10.dp))
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text("Плеер на экране блокировки", style = MaterialTheme.typography.bodyLarge)
                Text(
                    if (lockScreenPlayer) "Показывать управление на экране блокировки" else "Скрыт на экране блокировки",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Switch(
                checked = lockScreenPlayer,
                onCheckedChange = { settingsViewModel.setLockScreenPlayer(it) },
            )
        }

        HorizontalDivider(modifier = Modifier.padding(vertical = 16.dp))

        SectionLabel("Локальная музыка")
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = localScanStatus ?: "Сканирование устройства, выбор папки или отдельных аудиофайлов",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(
                    onClick = {
                        val perm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            Manifest.permission.READ_MEDIA_AUDIO
                        } else {
                            Manifest.permission.READ_EXTERNAL_STORAGE
                        }
                        audioPermissionLauncher.launch(perm)
                    },
                    enabled = !localScanBusy,
                ) {
                    Text(if (localScanBusy) "Сканирую…" else "Сканировать")
                }
                OutlinedButton(
                    onClick = { folderPickerLauncher.launch(null) },
                    enabled = !localScanBusy,
                ) {
                    Text("Выбрать папку")
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(
                    onClick = { filesPickerLauncher.launch(arrayOf("audio/*")) },
                    enabled = !localScanBusy,
                ) {
                    Text("Добавить треки")
                }
            }
        }

        HorizontalDivider(modifier = Modifier.padding(vertical = 16.dp))

        SectionLabel("Яндекс Музыка")
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text("Модуль Яндекс Музыки", style = MaterialTheme.typography.bodyLarge)
                Text(
                    "При выключении UI ЯМ полностью скрывается",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Switch(checked = ymEnabled, onCheckedChange = { ymViewModel.setModuleEnabled(it) })
        }

        if (ymEnabled) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (account != null) {
                    Text(
                        text = "Вы вошли как ${account!!.displayName}",
                        style = MaterialTheme.typography.bodyLarge,
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(onClick = { ymViewModel.sync() }) {
                            Text(if (syncState is YmSyncState.Working) "Синхронизация…" else "Синхронизировать сейчас")
                        }
                        TextButton(onClick = { ymViewModel.logout() }) { Text("Выйти") }
                    }
                } else {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(onClick = { showOAuthWebView = true }) {
                            Text("Войти")
                        }
                        OutlinedButton(onClick = { showTokenDialog = true }) {
                            Text("Вставить токен")
                        }
                    }
                }
                when (val s = syncState) {
                    is YmSyncState.Message -> Text(
                        text = s.text,
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.primary,
                    )
                    else -> Unit
                }
            }
        }

        HorizontalDivider(modifier = Modifier.padding(vertical = 16.dp))

        SectionLabel("Офлайн-режим и кэш")
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text("Офлайн-режим", style = MaterialTheme.typography.bodyLarge)
                Text(
                    if (offlineMode) "Играют только локальные и скачанные треки" else "Доступны потоковые и локальные треки",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Switch(checked = offlineMode, onCheckedChange = { settingsViewModel.setOfflineMode(it) })
        }
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = "Кэш: ${OfflineManager.formatSize(cacheBytes)} · Офлайн: ${offlineIds.size} треков (${OfflineManager.formatSize(offlineBytes)})",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = { settingsViewModel.clearCache() }) {
                    Text("Очистить кэш")
                }
                if (offlineIds.isNotEmpty()) {
                    TextButton(onClick = { settingsViewModel.clearAllOffline() }) {
                        Text("Удалить скачанные")
                    }
                }
            }
        }

        HorizontalDivider(modifier = Modifier.padding(vertical = 16.dp))

        SectionLabel("Обновления")
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = updateStatus ?: "Текущая версия: ${settingsViewModel.currentVersionName(context)}",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(
                    onClick = { settingsViewModel.checkForUpdates(context) },
                    enabled = !updateChecking && !updateInstalling,
                ) {
                    Text(if (updateChecking) "Проверяю…" else "Проверить")
                }
                val u = availableUpdate
                if (u != null && !updateInstalling) {
                    if (u.isNewer) {
                        Button(onClick = { settingsViewModel.downloadAndInstallUpdate(context) }) {
                            Text(
                                if (u.isSameVersionRebuild) "Обновить сборку"
                                else "Установить v${u.version}",
                            )
                        }
                    } else {
                        TextButton(onClick = { settingsViewModel.downloadAndInstallUpdate(context) }) {
                            Text("Переустановить v${u.version}")
                        }
                    }
                }
            }
        }

        HorizontalDivider(modifier = Modifier.padding(vertical = 16.dp))

        SectionLabel("О приложении")
        Text(
            text = "bloodPlayer · Android · версия ${settingsViewModel.currentVersionName(context)}",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(start = 16.dp, end = 16.dp, bottom = 24.dp),
        )
    }

    if (showTokenDialog) {
        TokenDialog(
            onDismiss = { showTokenDialog = false },
            onSubmit = { token ->
                ymViewModel.saveToken(token)
                showTokenDialog = false
            },
        )
    }

    if (showOAuthWebView) {
        YandexOAuthWebViewDialog(
            onDismiss = { showOAuthWebView = false },
            onTokenReceived = { token ->
                showOAuthWebView = false
                ymViewModel.saveToken(token)
            },
        )
    }
}

private const val YM_OAUTH_URL =
    "https://oauth.yandex.ru/authorize?response_type=token&client_id=23cabbbdc6cd418abb4b39c32c41195d"

@SuppressLint("SetJavaScriptEnabled")
@Composable
private fun YandexOAuthWebViewDialog(
    onDismiss: () -> Unit,
    onTokenReceived: (String) -> Unit,
) {
    var handled by remember { mutableStateOf(false) }

    fun checkUrl(url: String?): Boolean {
        if (handled || url.isNullOrBlank()) return false
        if (!url.contains("access_token=")) return false
        val token = app.bloodplayer.network.YandexMusicApi.normalizeToken(url)
        if (token.isNotBlank()) {
            handled = true
            onTokenReceived(token)
            return true
        }
        return false
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Surface(
            modifier = Modifier.fillMaxSize(),
            color = MaterialTheme.colorScheme.background,
        ) {
            Column(modifier = Modifier.fillMaxSize()) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 8.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = "Вход в Яндекс Музыку",
                        style = MaterialTheme.typography.titleMedium,
                        modifier = Modifier
                            .weight(1f)
                            .padding(start = 8.dp),
                    )
                    IconButton(onClick = onDismiss) {
                        Icon(Icons.Filled.Close, contentDescription = "Закрыть")
                    }
                }
                AndroidView(
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f),
                    factory = { ctx ->
                        WebView(ctx).apply {
                            CookieManager.getInstance().setAcceptCookie(true)
                            settings.javaScriptEnabled = true
                            settings.domStorageEnabled = true
                            webViewClient = object : WebViewClient() {
                                override fun shouldOverrideUrlLoading(
                                    view: WebView?,
                                    request: WebResourceRequest?,
                                ): Boolean {
                                    return checkUrl(request?.url?.toString())
                                }

                                override fun onPageStarted(
                                    view: WebView?,
                                    url: String?,
                                    favicon: android.graphics.Bitmap?,
                                ) {
                                    checkUrl(url)
                                }

                                override fun onPageFinished(view: WebView?, url: String?) {
                                    checkUrl(url)
                                }
                            }
                            loadUrl(YM_OAUTH_URL)
                        }
                    },
                )
            }
        }
    }
}

@Composable
private fun TokenDialog(onDismiss: () -> Unit, onSubmit: (String) -> Unit) {
    var token by remember { mutableStateOf("") }
    val clipboard = LocalClipboardManager.current
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Вход в Яндекс Музыку") },
        text = {
            Column {
                Text(
                    "Вставьте OAuth-токен или полную ссылку после авторизации (с access_token=...). Токен хранится только в защищённом хранилище.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(modifier = Modifier.height(8.dp))
                OutlinedTextField(
                    value = token,
                    onValueChange = { token = it },
                    singleLine = true,
                    placeholder = { Text("Токен или ссылка...") },
                    trailingIcon = {
                        IconButton(onClick = {
                            clipboard.getText()?.let { token = it.text }
                        }) {
                            Icon(Icons.Filled.ContentPaste, contentDescription = "Вставить из буфера")
                        }
                    },
                    modifier = Modifier.fillMaxWidth(),
                )
                val looksLikeUrl = token.contains("://") || token.contains("access_token", ignoreCase = true)
                val extracted = if (looksLikeUrl) app.bloodplayer.network.YandexMusicApi.normalizeToken(token) else ""
                if (extracted.isNotEmpty()) {
                    Spacer(modifier = Modifier.height(6.dp))
                    Text(
                        text = "Токен распознан из ссылки (${extracted.take(6)}…)",
                        style = MaterialTheme.typography.labelMedium,
                        color = app.bloodplayer.designsystem.BloodPalette.Success,
                    )
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { if (token.isNotBlank()) onSubmit(token.trim()) }, enabled = token.isNotBlank()) {
                Text("Войти")
            }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Отмена") } },
    )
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
