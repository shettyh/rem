package com.shettyh.rem.features.review

import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.createSavedStateHandle
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.CreationExtras
import com.shettyh.rem.contracts.RemAppServices
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.contracts.WidgetRefreshTrigger
import com.shettyh.rem.ffi.CustomStudyModeModel
import com.shettyh.rem.ffi.GradeModel
import com.shettyh.rem.ffi.LeechNoticeModel
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ffi.StudySessionHandle
import com.shettyh.rem.ffi.StudyViewModelData
import com.shettyh.rem.ui.navigation.RemRoutes
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicLong

data class ReviewToastEvent(
    val id: Long,
    val message: String,
    val isError: Boolean = false,
)

data class ReviewLightboxRequest(
    val assetHash: String,
    val occlusionJson: String?,
    val isRevealed: Boolean,
)

data class ReviewUiState(
    val deckId: String? = null,
    val customMode: CustomStudyModeModel? = null,
    val customValue: UInt? = null,
    val isLoading: Boolean = true,
    val isMutating: Boolean = false,
    val loadError: String? = null,
    val view: StudyViewModelData? = null,
    val deckIcon: String? = null,
    val sessionPassedCount: UInt = 0u,
    val sessionStartedAtMs: Long = 0L,
    val sessionFinishedAtMs: Long? = null,
    val cardElapsedSeconds: Int = 0,
    val lifecyclePaused: Boolean = false,
    val showCardInfo: Boolean = false,
    val isEditingCard: Boolean = false,
    val lightboxRequest: ReviewLightboxRequest? = null,
    val activeLeechNotice: LeechNoticeModel? = null,
    val toast: ReviewToastEvent? = null,
) {
    val isTimerPaused: Boolean
        get() = lifecyclePaused || showCardInfo || isEditingCard || lightboxRequest != null

    val areShortcutsEnabled: Boolean
        get() = !isMutating && !showCardInfo && !isEditingCard && lightboxRequest == null

    val progressCurrentIndex: Int
        get() {
            val v = view ?: return 0
            val total = progressTotal
            return (v.reviewed.toInt() + if (v.current == null) 0 else 1).coerceAtMost(total)
        }

    val progressTotal: Int
        get() {
            val v = view ?: return 1
            return (v.reviewed.toInt() + v.remaining.toInt()).coerceAtLeast(1)
        }

    val progressFraction: Float
        get() {
            val v = view ?: return 0f
            return if (v.current == null) 1f else progressCurrentIndex.toFloat() / progressTotal.toFloat()
        }
}

class ReviewViewModel(
    private val savedStateHandle: SavedStateHandle,
    private val engine: RemEngine,
    private val syncCoordinator: SyncCoordinator,
    private val widgetRefreshTrigger: WidgetRefreshTrigger,
    private val clock: () -> Long = System::currentTimeMillis,
    autoStart: Boolean = true,
) : ViewModel() {

    private val toastIds = AtomicLong(1L)
    private var session: StudySessionHandle? = null
    private var lastGradedPassed: Boolean? = null
    private var timerJob: Job? = null
    private var deckIconsById: Map<String, String?> = emptyMap()

    private val _uiState = MutableStateFlow(
        ReviewUiState(
            deckId = readDeckId(),
            customMode = readCustomMode(),
            customValue = readCustomValue(),
        ),
    )
    val uiState: StateFlow<ReviewUiState> = _uiState.asStateFlow()

    init {
        if (autoStart) {
            startSession()
        }
    }

    private fun readDeckId(): String? =
        savedStateHandle.get<String>(RemRoutes.REVIEW_ARG_DECK_ID)?.takeIf { it.isNotBlank() }

    private fun readCustomMode(): CustomStudyModeModel? {
        val raw = savedStateHandle.get<String>(RemRoutes.REVIEW_ARG_CUSTOM_MODE) ?: return null
        return CustomStudyModeModel.entries.firstOrNull {
            it.name.equals(raw, ignoreCase = true)
        }
    }

    private fun readCustomValue(): UInt? {
        val raw: Any? = savedStateHandle.get<Any>(RemRoutes.REVIEW_ARG_CUSTOM_VALUE)
        return when (raw) {
            is Int -> raw.takeIf { it > 0 }?.toUInt()
            is Long -> raw.takeIf { it > 0L }?.toUInt()
            is String -> raw.toUIntOrNull()?.takeIf { it > 0u }
            else -> null
        }
    }

    /**
     * Allows direct callers (outside NavGraph back-stack args) to persist launch params into
     * [SavedStateHandle] before starting the session.
     */
    fun configureLaunchParams(
        deckId: String?,
        customMode: CustomStudyModeModel? = null,
        customValue: UInt? = null,
    ) {
        if (deckId != null) {
            savedStateHandle[RemRoutes.REVIEW_ARG_DECK_ID] = deckId
        } else {
            savedStateHandle.remove<String>(RemRoutes.REVIEW_ARG_DECK_ID)
        }
        if (customMode != null) {
            savedStateHandle[RemRoutes.REVIEW_ARG_CUSTOM_MODE] = customMode.name
        } else {
            savedStateHandle.remove<String>(RemRoutes.REVIEW_ARG_CUSTOM_MODE)
        }
        if (customValue != null) {
            savedStateHandle[RemRoutes.REVIEW_ARG_CUSTOM_VALUE] = customValue.toInt()
        } else {
            savedStateHandle.remove<Any>(RemRoutes.REVIEW_ARG_CUSTOM_VALUE)
        }
        _uiState.update {
            it.copy(
                deckId = deckId,
                customMode = customMode,
                customValue = customValue,
            )
        }
    }

    fun startSession() {
        viewModelScope.launch {
            val deckId = readDeckId()
            val customMode = readCustomMode()
            val customValue = readCustomValue()

            _uiState.update {
                it.copy(
                    deckId = deckId,
                    customMode = customMode,
                    customValue = customValue,
                    isLoading = true,
                    loadError = null,
                )
            }

            runCatching {
                val now = clock()
                deckIconsById = runCatching {
                    engine.listDecks().associate { it.id to it.icon }
                }.getOrDefault(emptyMap())

                session?.close()
                val handle = engine.startStudySession(
                    deckId = deckId,
                    customMode = customMode,
                    customValue = customValue,
                    nowMs = now,
                )
                session = handle
                val initial = handle.currentView(now)
                now to initial
            }.onSuccess { (startedAt, initial) ->
                lastGradedPassed = null
                val icon = initial.current?.deckId?.let { deckIconsById[it] }
                _uiState.update {
                    it.copy(
                        isLoading = false,
                        loadError = null,
                        view = initial,
                        deckIcon = icon,
                        sessionPassedCount = 0u,
                        sessionStartedAtMs = startedAt,
                        sessionFinishedAtMs = if (initial.current == null) startedAt else null,
                        cardElapsedSeconds = 0,
                        activeLeechNotice = initial.leechNotice,
                    )
                }
                syncTimerLoop()
            }.onFailure { err ->
                _uiState.update {
                    it.copy(
                        isLoading = false,
                        loadError = err.message ?: "Could not start study session",
                    )
                }
                stopTimerLoop()
            }
        }
    }

    fun reveal() {
        val handle = session ?: return
        if (_uiState.value.isMutating || _uiState.value.view?.revealed == true) return
        viewModelScope.launch {
            _uiState.update { it.copy(isMutating = true) }
            runCatching { handle.reveal(clock()) }
                .onSuccess { next ->
                    _uiState.update {
                        it.copy(
                            isMutating = false,
                            view = next,
                        )
                    }
                    syncTimerLoop()
                }
                .onFailure { err ->
                    _uiState.update { it.copy(isMutating = false) }
                    emitToast(err.message ?: "Failed to reveal card", isError = true)
                }
        }
    }

    fun grade(grade: GradeModel) {
        val handle = session ?: return
        val currentState = _uiState.value
        if (currentState.isMutating || currentState.view?.current == null) return

        viewModelScope.launch {
            _uiState.update { it.copy(isMutating = true) }
            val now = clock()
            runCatching { handle.grade(grade, now) }
                .onSuccess { outcome ->
                    var nextPassed = _uiState.value.sessionPassedCount
                    if (outcome.conflictCardId != null) {
                        lastGradedPassed = null
                        emitToast("Skipped card edited elsewhere")
                    } else {
                        val passed = grade != GradeModel.Again
                        lastGradedPassed = passed
                        if (passed) {
                            nextPassed += 1u
                        }
                    }
                    val nextIcon = outcome.view.current?.deckId?.let { deckIconsById[it] }
                    _uiState.update {
                        it.copy(
                            isMutating = false,
                            view = outcome.view,
                            deckIcon = nextIcon,
                            sessionPassedCount = nextPassed,
                            sessionFinishedAtMs = if (outcome.view.current == null) now else null,
                            cardElapsedSeconds = 0,
                            activeLeechNotice = outcome.view.leechNotice,
                        )
                    }
                    syncTimerLoop()
                    notifyCollectionChanged("review_grade")
                }
                .onFailure { err ->
                    _uiState.update { it.copy(isMutating = false) }
                    emitToast(err.message ?: "Could not record grade", isError = true)
                }
        }
    }

    fun undoLastGrade() {
        val handle = session ?: return
        if (_uiState.value.isMutating || _uiState.value.view?.canUndo != true) return

        viewModelScope.launch {
            _uiState.update { it.copy(isMutating = true) }
            runCatching { handle.undoLastGrade(clock()) }
                .onSuccess { restored ->
                    var nextPassed = _uiState.value.sessionPassedCount
                    if (lastGradedPassed == true && nextPassed > 0u) {
                        nextPassed -= 1u
                    }
                    lastGradedPassed = null
                    if (nextPassed > restored.reviewed) {
                        nextPassed = restored.reviewed
                    }
                    val nextIcon = restored.current?.deckId?.let { deckIconsById[it] }
                    _uiState.update {
                        it.copy(
                            isMutating = false,
                            view = restored,
                            deckIcon = nextIcon,
                            sessionPassedCount = nextPassed,
                            sessionFinishedAtMs = null,
                            cardElapsedSeconds = 0,
                            activeLeechNotice = null,
                        )
                    }
                    syncTimerLoop()
                    emitToast("Restored previous card")
                    notifyCollectionChanged("review_undo")
                }
                .onFailure { err ->
                    lastGradedPassed = null
                    val refreshed = runCatching { handle.currentView(clock()) }.getOrNull()
                    _uiState.update {
                        it.copy(
                            isMutating = false,
                            view = refreshed ?: it.view,
                        )
                    }
                    syncTimerLoop()
                    emitToast(err.message ?: "Could not undo last grade", isError = true)
                }
        }
    }

    fun suspendCurrent() {
        val handle = session ?: return
        val view = _uiState.value.view ?: return
        if (_uiState.value.isMutating || view.current == null || view.preview) return

        viewModelScope.launch {
            _uiState.update { it.copy(isMutating = true) }
            val now = clock()
            runCatching { handle.suspendCurrent(now) }
                .onSuccess { next ->
                    lastGradedPassed = null
                    val nextIcon = next.current?.deckId?.let { deckIconsById[it] }
                    _uiState.update {
                        it.copy(
                            isMutating = false,
                            view = next,
                            deckIcon = nextIcon,
                            sessionFinishedAtMs = if (next.current == null) now else null,
                            cardElapsedSeconds = 0,
                            activeLeechNotice = null,
                        )
                    }
                    syncTimerLoop()
                    emitToast("Card suspended")
                    notifyCollectionChanged("review_suspend")
                }
                .onFailure { err ->
                    val reloaded = runCatching { handle.reloadCurrent(clock()) }.getOrNull()
                    _uiState.update {
                        it.copy(
                            isMutating = false,
                            view = reloaded ?: it.view,
                            sessionFinishedAtMs = if (reloaded?.current == null && reloaded != null) now else it.sessionFinishedAtMs,
                        )
                    }
                    syncTimerLoop()
                    emitToast(err.message ?: "Could not suspend card", isError = true)
                }
        }
    }

    fun advancePreview() {
        val handle = session ?: return
        val view = _uiState.value.view ?: return
        if (_uiState.value.isMutating || view.current == null || !view.preview) return

        viewModelScope.launch {
            _uiState.update { it.copy(isMutating = true) }
            val now = clock()
            runCatching { handle.advancePreview(now) }
                .onSuccess { next ->
                    val nextIcon = next.current?.deckId?.let { deckIconsById[it] }
                    _uiState.update {
                        it.copy(
                            isMutating = false,
                            view = next,
                            deckIcon = nextIcon,
                            sessionFinishedAtMs = if (next.current == null) now else null,
                            cardElapsedSeconds = 0,
                        )
                    }
                    syncTimerLoop()
                }
                .onFailure { err ->
                    _uiState.update { it.copy(isMutating = false) }
                    emitToast(err.message ?: "Could not advance preview", isError = true)
                }
        }
    }

    fun reloadCurrent() {
        val handle = session ?: return
        if (_uiState.value.isMutating) return

        viewModelScope.launch {
            _uiState.update { it.copy(isMutating = true) }
            val now = clock()
            runCatching { handle.reloadCurrent(now) }
                .onSuccess { reloaded ->
                    val nextIcon = reloaded.current?.deckId?.let { deckIconsById[it] }
                    _uiState.update {
                        it.copy(
                            isMutating = false,
                            view = reloaded,
                            deckIcon = nextIcon,
                            sessionFinishedAtMs = if (reloaded.current == null) now else null,
                        )
                    }
                    syncTimerLoop()
                }
                .onFailure { err ->
                    _uiState.update { it.copy(isMutating = false) }
                    emitToast(err.message ?: "Could not reload card", isError = true)
                }
        }
    }

    fun setLifecyclePaused(paused: Boolean) {
        if (_uiState.value.lifecyclePaused == paused) return
        _uiState.update { it.copy(lifecyclePaused = paused) }
        syncTimerLoop()
    }

    fun setShowCardInfo(show: Boolean) {
        if (_uiState.value.showCardInfo == show) return
        _uiState.update { it.copy(showCardInfo = show) }
        syncTimerLoop()
    }

    fun setEditingCard(editing: Boolean) {
        if (_uiState.value.isEditingCard == editing) return
        _uiState.update { it.copy(isEditingCard = editing) }
        syncTimerLoop()
    }

    fun openLightbox(assetHash: String, occlusionJson: String?, isRevealed: Boolean) {
        _uiState.update {
            it.copy(
                lightboxRequest = ReviewLightboxRequest(
                    assetHash = assetHash,
                    occlusionJson = occlusionJson,
                    isRevealed = isRevealed,
                ),
            )
        }
        syncTimerLoop()
    }

    fun closeLightbox() {
        if (_uiState.value.lightboxRequest == null) return
        _uiState.update { it.copy(lightboxRequest = null) }
        syncTimerLoop()
    }

    fun dismissLeechNotice() {
        _uiState.update { it.copy(activeLeechNotice = null) }
    }

    fun consumeToast(id: Long) {
        _uiState.update { state ->
            if (state.toast?.id == id) state.copy(toast = null) else state
        }
    }

    private fun emitToast(message: String, isError: Boolean = false) {
        _uiState.update {
            it.copy(
                toast = ReviewToastEvent(
                    id = toastIds.getAndIncrement(),
                    message = message,
                    isError = isError,
                ),
            )
        }
    }

    private fun notifyCollectionChanged(reason: String) {
        syncCoordinator.notifyLocalMutation()
        syncCoordinator.scheduleDebouncedSync(reason)
        widgetRefreshTrigger.requestRefreshAsync()
    }

    private fun syncTimerLoop() {
        val state = _uiState.value
        val view = state.view
        val shouldTick = view?.current != null &&
            view.showTimer &&
            !view.revealed &&
            !state.isTimerPaused

        if (!shouldTick) {
            stopTimerLoop()
            return
        }
        if (timerJob?.isActive == true) return
        timerJob = viewModelScope.launch {
            while (isActive) {
                delay(1_000L)
                _uiState.update { it.copy(cardElapsedSeconds = it.cardElapsedSeconds + 1) }
            }
        }
    }

    private fun stopTimerLoop() {
        timerJob?.cancel()
        timerJob = null
    }

    override fun onCleared() {
        stopTimerLoop()
        session?.close()
        session = null
        super.onCleared()
    }

    companion object {
        fun factory(
            services: RemAppServices,
            deckId: String? = null,
            customMode: CustomStudyModeModel? = null,
            customValue: UInt? = null,
        ): ViewModelProvider.Factory = object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(
                modelClass: Class<T>,
                extras: CreationExtras,
            ): T {
                val handle = extras.createSavedStateHandle()
                if (deckId != null && !handle.contains(RemRoutes.REVIEW_ARG_DECK_ID)) {
                    handle[RemRoutes.REVIEW_ARG_DECK_ID] = deckId
                }
                if (customMode != null && !handle.contains(RemRoutes.REVIEW_ARG_CUSTOM_MODE)) {
                    handle[RemRoutes.REVIEW_ARG_CUSTOM_MODE] = customMode.name
                }
                if (customValue != null && !handle.contains(RemRoutes.REVIEW_ARG_CUSTOM_VALUE)) {
                    handle[RemRoutes.REVIEW_ARG_CUSTOM_VALUE] = customValue.toInt()
                }
                return ReviewViewModel(
                    savedStateHandle = handle,
                    engine = services.engine,
                    syncCoordinator = services.syncCoordinator,
                    widgetRefreshTrigger = services.widgetRefreshTrigger,
                ) as T
            }
        }
    }
}
