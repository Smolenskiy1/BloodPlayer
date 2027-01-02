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
private val KEY_LOCK_SCREEN_PLAYER = booleanPreferencesKey("lock_screen_player")
private val KEY_EQ_ENABLED = booleanPreferencesKey("eq_enabled")
private val KEY_EQ_PRESET = stringPreferencesKey("eq_preset")
private val KEY_EQ_BANDS = stringPreferencesKey("eq_bands")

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

    /** Показывать ли плеер и управление на экране блокировки. */
    val lockScreenPlayer: Flow<Boolean> =
        context.settingsDataStore.data.map { prefs -> prefs[KEY_LOCK_SCREEN_PLAYER] ?: true }

    /** Состояние 10-полосного эквалайзера (Этап 5). */
    val eqEnabled: Flow<Boolean> =
        context.settingsDataStore.data.map { prefs -> prefs[KEY_EQ_ENABLED] ?: false }

    val eqPreset: Flow<Int> =
        context.settingsDataStore.data.map { prefs -> prefs[KEY_EQ_PRESET]?.toIntOrNull() ?: 0 }

    val eqBands: Flow<List<Float>> =
        context.settingsDataStore.data.map { prefs ->
            val raw = prefs[KEY_EQ_BANDS]
            if (raw.isNullOrBlank()) {
                List(10) { 0f }
            } else {
                val parsed = raw.split(",").mapNotNull { it.toFloatOrNull() }
                if (parsed.size == 10) parsed else List(10) { 0f }
            }
        }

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

    suspend fun setLockScreenPlayer(enabled: Boolean) {
        context.settingsDataStore.edit { it[KEY_LOCK_SCREEN_PLAYER] = enabled }
    }

    suspend fun setEqEnabled(enabled: Boolean) {
        context.settingsDataStore.edit { it[KEY_EQ_ENABLED] = enabled }
    }

    suspend fun setEqPreset(preset: Int) {
        context.settingsDataStore.edit { it[KEY_EQ_PRESET] = preset.toString() }
    }

    suspend fun setEqBands(bands: List<Float>) {
        val clamped = (0 until 10).map { i -> (bands.getOrNull(i) ?: 0f).coerceIn(-12f, 12f) }
        context.settingsDataStore.edit { it[KEY_EQ_BANDS] = clamped.joinToString(",") }
    }
}
