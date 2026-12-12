package com.shettyh.rem.features.stats

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.ffi.RemEngine
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.ZoneId

class StatsViewModel(
    private val engine: RemEngine,
    private val syncCoordinator: SyncCoordinator? = null,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    private val zoneId: ZoneId = ZoneId.systemDefault(),
) : ViewModel() {

    private val _uiState = MutableStateFlow(StatsUiState())
    val uiState: StateFlow<StatsUiState> = _uiState.asStateFlow()

    private var loadJob: Job? = null

    init {
        refresh()
        if (syncCoordinator != null) {
            viewModelScope.launch {
                syncCoordinator.dataVersion
                    .drop(1)
                    .collect {
                        refresh()
                    }
            }
        }
    }

    fun selectRange(range: StatsRange) {
        if (_uiState.value.range == range) return
        _uiState.update {
            it.copy(
                range = range,
                selectedActivityIndex = null,
                selectedForecastIndex = null,
            )
        }
        refresh()
    }

    fun selectDeck(deckId: String?) {
        if (_uiState.value.selectedDeckId == deckId) return
        _uiState.update {
            it.copy(
                selectedDeckId = deckId,
                selectedActivityIndex = null,
                selectedForecastIndex = null,
            )
        }
        refresh()
    }

    fun clearDeckFilter() {
        selectDeck(null)
    }

    fun selectActivityBar(index: Int?) {
        val bounded = index?.takeIf { it in _uiState.value.activityPoints.indices }
        _uiState.update { it.copy(selectedActivityIndex = bounded) }
    }

    fun selectForecastBar(index: Int?) {
        val bounded = index?.takeIf { it in _uiState.value.forecastPoints.indices }
        _uiState.update { it.copy(selectedForecastIndex = bounded) }
    }

    fun dismissError() {
        _uiState.update { it.copy(errorMessage = null) }
    }

    fun refresh() {
        loadJob?.cancel()
        val requestedRange = _uiState.value.range
        val requestedDeckId = _uiState.value.selectedDeckId
        _uiState.update { it.copy(isLoading = true, errorMessage = null) }

        loadJob = viewModelScope.launch {
            try {
                val nowMs = clockMs()
                val decks = engine.listDecks()
                val deckOptions = StatsFormatter.buildDeckFilterOptions(decks)
                val effectiveDeckId = requestedDeckId?.takeIf { id ->
                    deckOptions.any { it.id == id }
                }
                val stats = engine.getStats(
                    days = requestedRange.days,
                    deckId = effectiveDeckId,
                    nowMs = nowMs,
                )
                val today = Instant.ofEpochMilli(nowMs).atZone(zoneId).toLocalDate()
                val activityPoints = StatsFormatter.buildActivityPoints(stats.dailyActivity)
                val forecastPoints = StatsFormatter.buildForecastPoints(
                    entries = stats.upcoming7d,
                    today = today,
                    zoneId = zoneId,
                )
                val gradeDistribution = StatsFormatter.buildGradeDistribution(stats)

                _uiState.update { current ->
                    current.copy(
                        selectedDeckId = effectiveDeckId,
                        decks = deckOptions,
                        stats = stats,
                        activityPoints = activityPoints,
                        forecastPoints = forecastPoints,
                        gradeDistribution = gradeDistribution,
                        selectedActivityIndex = null,
                        selectedForecastIndex = null,
                        isLoading = false,
                        errorMessage = null,
                    )
                }
            } catch (e: Exception) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                _uiState.update { current ->
                    current.copy(
                        isLoading = false,
                        errorMessage = e.message?.takeIf { it.isNotBlank() }
                            ?: "Unable to load study statistics.",
                    )
                }
            }
        }
    }

    companion object {
        fun factory(
            engine: RemEngine,
            syncCoordinator: SyncCoordinator? = null,
            clockMs: () -> Long = { System.currentTimeMillis() },
            zoneId: ZoneId = ZoneId.systemDefault(),
        ): ViewModelProvider.Factory = object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(modelClass: Class<T>): T {
                require(modelClass.isAssignableFrom(StatsViewModel::class.java)) {
                    "Unknown ViewModel class: ${modelClass.name}"
                }
                return StatsViewModel(
                    engine = engine,
                    syncCoordinator = syncCoordinator,
                    clockMs = clockMs,
                    zoneId = zoneId,
                ) as T
            }
        }
    }
}
