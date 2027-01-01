package app.bloodplayer.security

import android.content.Context
import android.content.SharedPreferences
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey

/**
 * Защищённое хранилище секретов (аналог KeychainStore.swift).
 * Инвариант AGENTS.md: токен ЯМ — только здесь (Android Keystore), никогда в Room/Git/логах.
 *
 * Держит in-memory копию и использует `commit()`, чтобы немедленный вызов `syncLibrary()`
 * сразу после `saveToken()` не попадал в гонку с записью в EncryptedSharedPreferences (401).
 */
class TokenStore(context: Context) {

    private val prefs: SharedPreferences = run {
        val masterKey = MasterKey.Builder(context)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build()
        EncryptedSharedPreferences.create(
            context,
            "bloodplayer_secure",
            masterKey,
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
        )
    }

    @Volatile
    private var cachedToken: String? = runCatching {
        prefs.getString(KEY_YM_TOKEN, null)?.trim()?.takeIf { it.isNotEmpty() }
    }.getOrNull()

    var yandexMusicToken: String?
        get() = cachedToken ?: runCatching {
            prefs.getString(KEY_YM_TOKEN, null)?.trim()?.takeIf { it.isNotEmpty() }
        }.getOrNull().also { cachedToken = it }
        set(value) {
            val clean = value?.trim()?.takeIf { it.isNotEmpty() }
            cachedToken = clean
            if (clean == null) {
                prefs.edit().remove(KEY_YM_TOKEN).commit()
            } else {
                prefs.edit().putString(KEY_YM_TOKEN, clean).commit()
            }
        }

    fun hasToken(): Boolean = !yandexMusicToken.isNullOrBlank()

    fun clear() {
        cachedToken = null
        prefs.edit().clear().commit()
    }

    private companion object {
        const val KEY_YM_TOKEN = "ym_token"
    }
}
