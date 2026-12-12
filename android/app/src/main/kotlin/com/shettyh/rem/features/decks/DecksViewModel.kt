package com.shettyh.rem.features.decks

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.shettyh.rem.contracts.RemAppServices
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.contracts.WidgetRefreshTrigger
import com.shettyh.rem.ffi.CardModel
import com.shettyh.rem.ffi.DeckIconPatch
import com.shettyh.rem.ffi.DeckModel
import com.shettyh.rem.ffi.DeckSummaryModel
import com.shettyh.rem.ffi.RemEngine
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class DecksUiState(
    val isLoading: Boolean = true,
    val summaries: List<DeckSummaryModel> = emptyList(),
    val decksById: Map<String, DeckModel> = emptyMap(),
    val roots: List<DeckTreeNode> = emptyList(),
    val collapsedPaths: Set<String> = emptySet(),
    val visibleNodes: List<DeckTreeNode> = emptyList(),
    val selectedDeckId: String? = null,
    val selectedDeckCards: List<CardModel> = emptyList(),
    val isLoadingCards: Boolean = false,
    val errorMessage: String? = null,
) {
    val selectedSummary: DeckSummaryModel?
        get() = selectedDeckId?.let { id -> summaries.firstOrNull { it.id == id } }

    val selectedDeck: DeckModel?
        get() = selectedDeckId?.let { decksById[it] }

    val selectedNode: DeckTreeNode?
        get() = selectedDeckId?.let { DeckTreeBuilder.findNode(it, roots) }
}

class DecksViewModel(
    private val engine: RemEngine,
    private val syncCoordinator: SyncCoordinator,
    private val widgetRefreshTrigger: WidgetRefreshTrigger,
    private val clock: () -> Long = System::currentTimeMillis,
    autoLoad: Boolean = true,
) : ViewModel() {

    private val _uiState = MutableStateFlow(DecksUiState())
    val uiState: StateFlow<DecksUiState> = _uiState.asStateFlow()

    init {
        viewModelScope.launch {
            syncCoordinator.dataVersion.drop(1).collect {
                refresh()
            }
        }
        if (autoLoad) {
            refresh()
        }
    }

    fun refresh() {
        viewModelScope.launch {
            _uiState.update { it.copy(isLoading = it.summaries.isEmpty(), errorMessage = null) }
            runCatching {
                val summary = engine.getTodaySummary(clock())
                val fullDecks = engine.listDecks().associateBy { it.id }
                summary.decks to fullDecks
            }.onSuccess { (deckSummaries, decksById) ->
                val roots = DeckTreeBuilder.build(deckSummaries)
                val currentSelected = _uiState.value.selectedDeckId
                val validSelected = currentSelected?.takeIf { id -> deckSummaries.any { it.id == id } }
                val collapsed = _uiState.value.collapsedPaths
                _uiState.update {
                    it.copy(
                        isLoading = false,
                        summaries = deckSummaries,
                        decksById = decksById,
                        roots = roots,
                        visibleNodes = DeckTreeBuilder.flatten(roots, collapsed),
                        selectedDeckId = validSelected,
                        selectedDeckCards = if (validSelected == null) emptyList() else it.selectedDeckCards,
                        errorMessage = null,
                    )
                }
                if (validSelected != null) {
                    loadCardsForDeck(validSelected)
                }
            }.onFailure { err ->
                _uiState.update {
                    it.copy(
                        isLoading = false,
                        errorMessage = err.message ?: "Could not load decks",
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
            state.copy(
                collapsedPaths = nextCollapsed,
                visibleNodes = DeckTreeBuilder.flatten(state.roots, nextCollapsed),
            )
        }
    }

    fun selectDeck(deckId: String?) {
        _uiState.update {
            val changed = it.selectedDeckId != deckId
            it.copy(
                selectedDeckId = deckId,
                selectedDeckCards = if (deckId == null || changed) emptyList() else it.selectedDeckCards,
                isLoadingCards = deckId != null && changed,
            )
        }
        if (deckId != null) {
            loadCardsForDeck(deckId)
        }
    }

    fun loadCardsForDeck(deckId: String) {
        viewModelScope.launch {
            _uiState.update { it.copy(isLoadingCards = true) }
            runCatching { engine.listCards(deckId) }
                .onSuccess { cards ->
                    if (_uiState.value.selectedDeckId == deckId) {
                        _uiState.update {
                            it.copy(
                                selectedDeckCards = cards.sortedByDescending { c -> c.updatedAt },
                                isLoadingCards = false,
                            )
                        }
                    }
                }
                .onFailure { err ->
                    _uiState.update {
                        it.copy(
                            isLoadingCards = false,
                            errorMessage = err.message ?: "Could not load cards",
                        )
                    }
                }
        }
    }

    suspend fun createDeck(
        name: String,
        parentPath: String?,
        color: String,
        icon: String?,
    ): Result<DeckModel> {
        val leaf = name.trim()
        val fullName = if (!parentPath.isNullOrBlank()) {
            "${parentPath.trim()}${DeckTreeBuilder.SEPARATOR}$leaf"
        } else {
            leaf
        }
        return runCatching {
            engine.createDeck(
                name = fullName,
                color = color,
                icon = icon?.trim()?.takeIf { it.isNotEmpty() },
                nowMs = clock(),
            )
        }.onSuccess { created ->
            syncCoordinator.notifyLocalMutation()
            syncCoordinator.scheduleDebouncedSync("create_deck")
            widgetRefreshTrigger.requestRefreshAsync()
            refresh()
            selectDeck(created.id)
        }
    }

    suspend fun updateDeckMeta(
        deckId: String,
        name: String,
        color: String,
        iconPatch: DeckIconPatch,
    ): Result<DeckModel> = runCatching {
        engine.updateDeck(
            id = deckId,
            name = name.trim(),
            color = color,
            icon = iconPatch,
            settings = null,
            nowMs = clock(),
        )
    }.onSuccess {
        syncCoordinator.notifyLocalMutation()
        syncCoordinator.scheduleDebouncedSync("update_deck")
        widgetRefreshTrigger.requestRefreshAsync()
        refresh()
    }

    suspend fun deleteDeckOrTree(node: DeckTreeNode): Result<Unit> = runCatching {
        val now = clock()
        if (node.deck == null || node.subdeckCount > 0) {
            engine.deleteDeckTree(node.path, now)
        } else {
            engine.deleteDeck(node.deck.id, now)
        }
        val deletedIds = node.subtreeDeckIds.toSet()
        _uiState.update { state ->
            val pruned = DeckTreeBuilder.pruneCollapsedPaths(state.collapsedPaths, listOf(node.path))
            state.copy(
                collapsedPaths = pruned,
                selectedDeckId = state.selectedDeckId?.takeUnless { it in deletedIds },
            )
        }
    }.onSuccess {
        syncCoordinator.notifyLocalMutation()
        syncCoordinator.scheduleDebouncedSync("delete_deck")
        widgetRefreshTrigger.requestRefreshAsync()
        refresh()
    }

    suspend fun deleteDeckById(deckId: String): Result<Unit> = runCatching {
        val summaries = _uiState.value.summaries
        val target = summaries.firstOrNull { it.id == deckId }
            ?: engine.getDeck(deckId)?.let {
                DeckSummaryModel(
                    id = it.id,
                    name = it.name,
                    color = it.color,
                    icon = it.icon,
                    totalCards = 0u,
                    dueCount = 0u,
                    newDueCount = 0u,
                    masteredRatio = 0.0,
                    desiredRetention = it.desiredRetention,
                )
            }
        val now = clock()
        val hasDescendants = target != null && summaries.any {
            it.id != deckId && DeckTreeBuilder.isStrictDescendant(it.name, target.name)
        }
        if (target != null && hasDescendants) {
            engine.deleteDeckTree(target.name, now)
            _uiState.update { state ->
                state.copy(
                    collapsedPaths = DeckTreeBuilder.pruneCollapsedPaths(
                        state.collapsedPaths,
                        listOf(target.name),
                    ),
                )
            }
        } else {
            engine.deleteDeck(deckId, now)
        }
        if (_uiState.value.selectedDeckId == deckId) {
            _uiState.update { it.copy(selectedDeckId = null, selectedDeckCards = emptyList()) }
        }
    }.onSuccess {
        syncCoordinator.notifyLocalMutation()
        syncCoordinator.scheduleDebouncedSync("delete_deck")
        widgetRefreshTrigger.requestRefreshAsync()
        refresh()
    }

    suspend fun deleteCard(cardId: String): Result<Unit> = runCatching {
        engine.deleteCard(cardId, clock())
    }.onSuccess {
        syncCoordinator.notifyLocalMutation()
        syncCoordinator.scheduleDebouncedSync("delete_card")
        widgetRefreshTrigger.requestRefreshAsync()
        refresh()
    }

    suspend fun toggleCardSuspended(card: CardModel): Result<CardModel> = runCatching {
        engine.updateCard(
            id = card.id,
            deckId = null,
            front = null,
            back = null,
            tags = null,
            suspended = !card.suspended,
            nowMs = clock(),
        )
    }.onSuccess {
        syncCoordinator.notifyLocalMutation()
        syncCoordinator.scheduleDebouncedSync("suspend_card")
        widgetRefreshTrigger.requestRefreshAsync()
        refresh()
    }

    fun clearError() {
        _uiState.update { it.copy(errorMessage = null) }
    }

    companion object {
        fun factory(services: RemAppServices): ViewModelProvider.Factory =
            object : ViewModelProvider.Factory {
                @Suppress("UNCHECKED_CAST")
                override fun <T : ViewModel> create(modelClass: Class<T>): T {
                    return DecksViewModel(
                        engine = services.engine,
                        syncCoordinator = services.syncCoordinator,
                        widgetRefreshTrigger = services.widgetRefreshTrigger,
                    ) as T
                }
            }
    }
}
