package app.bloodplayer.ym

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.model.Song
import app.bloodplayer.network.YMUser
import app.bloodplayer.player.PlayerViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

sealed interface YmSyncState {
    data object Idle : YmSyncState
    data object Working : YmSyncState
    data class Message(val text: String) : YmSyncState
}

/** Состояние модуля Яндекс Музыки: вход, синхронизация, волна. */
class YmViewModel(app: Application) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    val moduleEnabled: StateFlow<Boolean> = container.settingsRepository.ymEnabled
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    val account: StateFlow<YMUser?> = container.ymRepository.account
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), null)

    private val _syncState = MutableStateFlow<YmSyncState>(YmSyncState.Idle)
    val syncState: StateFlow<YmSyncState> = _syncState.asStateFlow()

    init {
        viewModelScope.launch {
            if (container.settingsRepository.ymEnabled.first() && container.ymRepository.isLoggedIn()) {
                container.ymRepository.refreshAccount()
            }
        }
    }

    fun setModuleEnabled(enabled: Boolean) {
        viewModelScope.launch {
            container.ymRepository.setModuleEnabled(enabled)
            if (enabled) container.ymRepository.refreshAccount()
        }
    }

    fun saveToken(token: String) {
        viewModelScope.launch {
            _syncState.value = YmSyncState.Working
            val result = container.ymRepository.saveToken(token)
            if (result.isSuccess) {
                syncNow()
            } else {
                val msg = result.exceptionOrNull()?.message.orEmpty()
                _syncState.value = YmSyncState.Message(
                    if (msg.contains("401")) {
                        "Ошибка 401: токен недействителен или скопирован не полностью. Попробуйте вход через браузер."
                    } else {
                        msg.ifBlank { "Не удалось войти" }
                    },
                )
            }
        }
    }

    fun logout() {
        viewModelScope.launch { container.ymRepository.logout() }
    }

    fun sync() {
        if (!moduleEnabled.value) return
        viewModelScope.launch { syncNow() }
    }

    private suspend fun syncNow() {
        _syncState.value = YmSyncState.Working
        val result = container.ymRepository.syncLibrary()
        _syncState.value = if (result.isSuccess) {
            YmSyncState.Message("Синхронизировано")
        } else {
            YmSyncState.Message(result.exceptionOrNull()?.message ?: "Ошибка синхронизации")
        }
    }

    /** «Моя волна»: свежая пачка, дедупликация ymWaveSeen внутри сессии. */
    fun playWave(player: PlayerViewModel) {
        if (!moduleEnabled.value) return
        viewModelScope.launch {
            val wave = container.ymRepository.fetchWave()
            if (wave.isNotEmpty()) player.playSongs(wave)
        }
    }

    /** Локальная волна: скачанные/локальные треки вперемешку. */
    fun playLocalWave(localSongs: List<Song>, player: PlayerViewModel) {
        if (localSongs.isNotEmpty()) player.playSongs(localSongs.shuffled())
    }
}
