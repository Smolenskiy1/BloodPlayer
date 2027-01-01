package app.bloodplayer.security

import android.content.Context
import android.content.SharedPreferences
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey

/**
 * Защищённое хранилище секретов (аналог KeychainStore.swift).
 * Инвариант AGENTS.md: токен ЯМ — только здесь (Android Keystore), никогда в Room/Git/логах.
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

    var yandexMusicToken: String?
        get() = prefs.getString(KEY_YM_TOKEN, null)
        set(value) {
            if (value.isNullOrBlank()) {
                prefs.edit().remove(KEY_YM_TOKEN).apply()
            } else {
                prefs.edit().putString(KEY_YM_TOKEN, value.trim()).apply()
            }
        }

    fun hasToken(): Boolean = !yandexMusicToken.isNullOrBlank()

    fun clear() {
        prefs.edit().clear().apply()
    }

    private companion object {
        const val KEY_YM_TOKEN = "ym_token"
    }
}
