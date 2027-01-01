package app.bloodplayer.ui.eq

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.audio.EQ_PRESETS
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

/** ViewModel для 10-полосного эквалайзера (настройки применяются в BloodPlayerService). */
class EqualizerViewModel(app: Application) : AndroidViewModel(app) {

    private val settings = (app as BloodPlayerApplication).container.settingsRepository

    val enabled: StateFlow<Boolean> = settings.eqEnabled
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    val preset: StateFlow<Int> = settings.eqPreset
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), 0)

    val bands: StateFlow<List<Float>> = settings.eqBands
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), List(10) { 0f })

    fun setEnabled(on: Boolean) {
        viewModelScope.launch { settings.setEqEnabled(on) }
    }

    fun selectPreset(index: Int) {
        val p = EQ_PRESETS.getOrNull(index) ?: return
        viewModelScope.launch {
            settings.setEqPreset(index)
            settings.setEqBands(p.bandsDb)
            if (!enabled.value) settings.setEqEnabled(true)
        }
    }

    fun setBand(index: Int, db: Float) {
        if (index !in 0..9) return
        val updated = bands.value.toMutableList()
        while (updated.size < 10) updated.add(0f)
        updated[index] = db.coerceIn(-12f, 12f)
        viewModelScope.launch {
            settings.setEqPreset(-1) // пользовательская кривая
            settings.setEqBands(updated)
        }
    }

    fun resetFlat() {
        selectPreset(0)
    }
}
