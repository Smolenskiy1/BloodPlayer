package app.bloodplayer.ui.search

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.bloodplayer.BloodPlayerApplication
import app.bloodplayer.model.Song
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

/**
 * Глобальный поиск (Этап 3): локальная библиотека + живой API `/search` ЯМ.
 * Без подсказки «вставьте ссылку» (SPEC §6) — ссылки добавляются отдельной кнопкой.
 */
class SearchViewModel(app: Application) : AndroidViewModel(app) {

    private val container = (app as BloodPlayerApplication).container

    val localSongs: StateFlow<List<Song>> = container.songRepository.songs
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    private val _ymResults = MutableStateFlow<List<Song>>(emptyList())
    val ymResults: StateFlow<List<Song>> = _ymResults.asStateFlow()

    private var searchJob: Job? = null

    /** Дебаунс 400 мс; пустой запрос очищает результаты. */
    fun search(query: String) {
        searchJob?.cancel()
        val trimmed = query.trim()
        if (trimmed.isEmpty()) {
            _ymResults.value = emptyList()
            return
        }
        searchJob = viewModelScope.launch {
            delay(400)
            _ymResults.value = container.ymRepository.searchTracks(trimmed)
        }
    }
}
