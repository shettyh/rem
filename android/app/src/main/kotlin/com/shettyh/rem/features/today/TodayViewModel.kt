package com.shettyh.rem.features.today

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.shettyh.rem.contracts.RemAppServices
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.contracts.SyncUiState
import com.shettyh.rem.contracts.WidgetRefreshTrigger
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ffi.TodaySummaryModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class TodayUiState(
    val summary: TodaySummaryModel? = null,
    val isLoading: Boolean = true,
    val isRefreshing: Boolean = false,
    val errorMessage: String? = null,
    val syncState: SyncUiState = SyncUiState(),
    val collapsedPaths: Set<String> = emptySet(),
)

class TodayViewModel(
    private val engine: RemEngine,
    private val syncCoordinator: SyncCoordinator,
    private val widgetRefreshTrigger: WidgetRefreshTrigger,
    private val clock: () -> Long = System::currentTimeMillis,
    autoLoad: Boolean = true,
) : ViewModel() {

    private val _uiState = MutableStateFlow(TodayUiState(syncState = syncCoordinator.state.value))
    val uiState: StateFlow<TodayUiState> = _uiState.asStateFlow()

    init {
        viewModelScope.launch {
            syncCoordinator.state.collect { syncState ->
                _uiState.update { it.copy(syncState = syncState) }
            }
        }
        viewModelScope.launch {
            syncCoordinator.dataVersion.drop(1).collect {
                refreshLocal()
            }
        }
        if (autoLoad) {
            refreshLocal()
        }
    }

    fun refreshLocal() {
        viewModelScope.launch {
            _uiState.update {
                it.copy(
                    isLoading = it.summary == null,
                    errorMessage = null,
                )
            }
            runCatching { engine.getTodaySummary(clock()) }
                .onSuccess { summary ->
                    _uiState.update {
                        it.copy(
                            summary = summary,
                            isLoading = false,
                            errorMessage = null,
                        )
                    }
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(
                            isLoading = false,
                            errorMessage = err.message ?: "Failed to load today's summary",
                        )
                    }
                }
        }
    }

    /**
     * Pull-to-refresh handler: triggers [SyncCoordinator.syncNow] when signed in,
     * refreshes local `TodaySummaryModel`, and notifies Glance widgets.
     */
    fun pullToRefresh() {
        if (_uiState.value.isRefreshing) return
        viewModelScope.launch {
            _uiState.update { it.copy(isRefreshing = true, errorMessage = null) }
            var syncError: String? = null
            val signedIn = syncCoordinator.state.value.status?.signedIn == true
            if (signedIn) {
                syncCoordinator.syncNow(reason = "pull_to_refresh")
                    .onFailure { err ->
                        syncError = err.message ?: "Sync failed"
                    }
            }
            runCatching { engine.getTodaySummary(clock()) }
                .onSuccess { summary ->
                    _uiState.update {
                        it.copy(
                            summary = summary,
                            isLoading = false,
                            isRefreshing = false,
                            errorMessage = syncError,
                        )
                    }
                    widgetRefreshTrigger.requestRefreshAsync()
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(
                            isLoading = false,
                            isRefreshing = false,
                            errorMessage = err.message ?: syncError ?: "Failed to refresh",
                        )
                    }
                }
        }
    }

    fun toggleCollapse(path: String) {
        _uiState.update { state ->
            val nextCollapsed = if (path in state.collapsedPaths) {
                state.collapsedPaths - path
            } else {
                state.collapsedPaths + path
            }
            state.copy(collapsedPaths = nextCollapsed)
        }
    }

    fun clearError() {
        _uiState.update { it.copy(errorMessage = null) }
    }

    companion object {
        fun factory(services: RemAppServices): ViewModelProvider.Factory =
            object : ViewModelProvider.Factory {
                @Suppress("UNCHECKED_CAST")
                override fun <T : ViewModel> create(modelClass: Class<T>): T {
                    return TodayViewModel(
                        engine = services.engine,
                        syncCoordinator = services.syncCoordinator,
                        widgetRefreshTrigger = services.widgetRefreshTrigger,
                    ) as T
                }
            }
    }
}
