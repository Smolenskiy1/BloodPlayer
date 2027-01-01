package app.bloodplayer.data

import android.content.Context
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import app.bloodplayer.model.AppTheme
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map

private val Context.settingsDataStore by preferencesDataStore(name = "settings")

private val KEY_THEME = stringPreferencesKey("theme")
private val KEY_ENERGY_SAVING = booleanPreferencesKey("energy_saving")
private val KEY_YM_ENABLED = booleanPreferencesKey("ym_enabled")
private val KEY_OFFLINE_MODE = booleanPreferencesKey("offline_mode")

/** Настройки в DataStore (тема, экономия энергии/трафика — Этапы 2, 5). */
class SettingsRepository(private val context: Context) {

    val theme: Flow<AppTheme> = context.settingsDataStore.data.map { prefs ->
        val raw = prefs[KEY_THEME] ?: AppTheme.SYSTEM.name
        runCatching { AppTheme.valueOf(raw) }.getOrDefault(AppTheme.SYSTEM)
    }

    val energySaving: Flow<Boolean> =
        context.settingsDataStore.data.map { prefs -> prefs[KEY_ENERGY_SAVING] ?: false }

    /** Модуль Яндекс Музыки: при выключении UI ЯМ полностью скрывается (инвариант AGENTS.md). */
    val ymEnabled: Flow<Boolean> =
        context.settingsDataStore.data.map { prefs -> prefs[KEY_YM_ENABLED] ?: false }

    /** Офлайн-режим: играют только локальные и скачанные треки. */
    val offlineMode: Flow<Boolean> =
        context.settingsDataStore.data.map { prefs -> prefs[KEY_OFFLINE_MODE] ?: false }

    suspend fun setTheme(theme: AppTheme) {
        context.settingsDataStore.edit { it[KEY_THEME] = theme.name }
    }

    suspend fun setEnergySaving(enabled: Boolean) {
        context.settingsDataStore.edit { it[KEY_ENERGY_SAVING] = enabled }
    }

    suspend fun setYmEnabled(enabled: Boolean) {
        context.settingsDataStore.edit { it[KEY_YM_ENABLED] = enabled }
    }

    suspend fun setOfflineMode(enabled: Boolean) {
        context.settingsDataStore.edit { it[KEY_OFFLINE_MODE] = enabled }
    }
}
