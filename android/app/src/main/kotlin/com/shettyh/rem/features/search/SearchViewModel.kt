package com.shettyh.rem.features.search

import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.createSavedStateHandle
import androidx.lifecycle.viewModelScope
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.ffi.CardSearchHitModel
import com.shettyh.rem.ffi.DeckSummaryModel
import com.shettyh.rem.ffi.RemEngine
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class SearchUiState(
    val query: String = "",
    val allDecks: List<DeckSummaryModel> = emptyList(),
    val matchingDecks: List<DeckSummaryModel> = emptyList(),
    val selectedDeckId: String? = null,
    val selectedTag: String? = null,
    val availableTags: List<String> = emptyList(),
    val allCardHits: List<CardSearchHitModel> = emptyList(),
    val isSearching: Boolean = false,
    val hasSearched: Boolean = false,
    val errorMessage: String? = null,
) {
    val trimmedQuery: String
        get() = query.trim()

    val selectedDeck: DeckSummaryModel?
        get() = selectedDeckId?.let { id -> allDecks.firstOrNull { it.id == id } }

    /**
     * Card hits filtered client-side by [selectedTag] when a tag filter chip is active.
     */
    val filteredCardHits: List<CardSearchHitModel>
        get() {
            val tag = selectedTag ?: return allCardHits
            return allCardHits.filter { hit ->
                hit.card.tags.any { it.equals(tag, ignoreCase = true) }
            }
        }

    /**
     * Matching decks displayed above matching cards (scoped to [selectedDeckId] when filtered).
     */
    val displayedDecks: List<DeckSummaryModel>
        get() {
            val scoped = if (selectedDeckId != null) {
                matchingDecks.filter { it.id == selectedDeckId }
            } else {
                matchingDecks
            }
            return scoped
        }

    val suggestedDecks: List<DeckSummaryModel>
        get() = allDecks.take(6)
}

/**
 * Global search ViewModel surfacing matching decks above matching FTS5 card hits.
 * Debounces `engine.searchCards(query, deckId, limit)` and cancels stale coroutines on
 * rapid typing or filter changes.
 */
class SearchViewModel(
    private val engine: RemEngine,
    private val syncCoordinator: SyncCoordinator,
    private val savedStateHandle: SavedStateHandle = SavedStateHandle(),
    private val debounceMs: Long = DEFAULT_DEBOUNCE_MS,
    private val cardSearchLimit: UInt = DEFAULT_CARD_LIMIT,
) : ViewModel() {

    private var searchJob: Job? = null
    private var searchGeneration: Long = 0L

    private val _uiState = MutableStateFlow(
        SearchUiState(
            query = savedStateHandle.get<String>(KEY_QUERY).orEmpty(),
            selectedDeckId = savedStateHandle.get<String>(KEY_SELECTED_DECK_ID),
            selectedTag = savedStateHandle.get<String>(KEY_SELECTED_TAG),
        ),
    )
    val uiState: StateFlow<SearchUiState> = _uiState.asStateFlow()

    init {
        viewModelScope.launch {
            refreshDecks()
            if (_uiState.value.trimmedQuery.isNotEmpty()) {
                scheduleCardSearch(immediate = true)
            }
        }
        viewModelScope.launch {
            syncCoordinator.dataVersion.drop(1).collect {
                refreshDecks()
                if (_uiState.value.trimmedQuery.isNotEmpty()) {
                    scheduleCardSearch(immediate = true)
                }
            }
        }
    }

    suspend fun refreshDecks() {
        val decks = runCatching { engine.getTodaySummary().decks }
            .getOrElse {
                runCatching {
                    engine.listDecks().map { d ->
                        DeckSummaryModel(
                            id = d.id,
                            name = d.name,
                            color = d.color,
                            icon = d.icon,
                            totalCards = 0u,
                            dueCount = 0u,
                            newDueCount = 0u,
                            masteredRatio = 0.0,
                            desiredRetention = d.desiredRetention,
                        )
                    }
                }.getOrDefault(emptyList())
            }
            .sortedWith(
                compareByDescending<DeckSummaryModel> { it.dueCount }
                    .thenBy { it.name.lowercase() },
            )

        _uiState.update { state ->
            val validSelectedDeckId = state.selectedDeckId?.takeIf { id -> decks.any { it.id == id } }
            val matching = filterDecks(decks, state.trimmedQuery)
            state.copy(
                allDecks = decks,
                selectedDeckId = validSelectedDeckId,
                matchingDecks = matching,
            )
        }
    }

    fun onQueryChanged(nextQuery: String) {
        savedStateHandle[KEY_QUERY] = nextQuery
        val trimmed = nextQuery.trim()
        _uiState.update { state ->
            state.copy(
                query = nextQuery,
                matchingDecks = filterDecks(state.allDecks, trimmed),
                errorMessage = null,
            )
        }
        if (trimmed.isEmpty()) {
            cancelPendingSearch()
            savedStateHandle.remove<String>(KEY_SELECTED_TAG)
            _uiState.update {
                it.copy(
                    allCardHits = emptyList(),
                    availableTags = emptyList(),
                    selectedTag = null,
                    isSearching = false,
                    hasSearched = false,
                    errorMessage = null,
                )
            }
        } else {
            scheduleCardSearch(immediate = false)
        }
    }

    fun clearQuery() {
        onQueryChanged("")
    }

    fun submitImmediateSearch() {
        if (_uiState.value.trimmedQuery.isNotEmpty()) {
            scheduleCardSearch(immediate = true)
        }
    }

    fun onSelectDeckFilter(deckId: String?) {
        val nextDeckId = deckId?.takeIf { it.isNotBlank() }
        if (nextDeckId == _uiState.value.selectedDeckId) return
        if (nextDeckId == null) {
            savedStateHandle.remove<String>(KEY_SELECTED_DECK_ID)
        } else {
            savedStateHandle[KEY_SELECTED_DECK_ID] = nextDeckId
        }
        _uiState.update { it.copy(selectedDeckId = nextDeckId, errorMessage = null) }
        if (_uiState.value.trimmedQuery.isNotEmpty()) {
            scheduleCardSearch(immediate = true)
        }
    }

    /**
     * Client-side tag filter chip toggle over current FTS5 hits (does not re-query Rust).
     */
    fun onSelectTagFilter(tag: String?) {
        val nextTag = if (tag != null && tag.equals(_uiState.value.selectedTag, ignoreCase = true)) {
            null
        } else {
            tag?.takeIf { it.isNotBlank() }
        }
        if (nextTag == null) {
            savedStateHandle.remove<String>(KEY_SELECTED_TAG)
        } else {
            savedStateHandle[KEY_SELECTED_TAG] = nextTag
        }
        _uiState.update { it.copy(selectedTag = nextTag) }
    }

    fun retrySearch() {
        if (_uiState.value.trimmedQuery.isNotEmpty()) {
            scheduleCardSearch(immediate = true)
        }
    }

    private fun cancelPendingSearch() {
        searchGeneration++
        searchJob?.cancel()
        searchJob = null
    }

    private fun scheduleCardSearch(immediate: Boolean) {
        searchJob?.cancel()
        val generation = ++searchGeneration
        val query = _uiState.value.trimmedQuery
        val deckId = _uiState.value.selectedDeckId

        _uiState.update { it.copy(isSearching = true, errorMessage = null) }

        searchJob = viewModelScope.launch {
            try {
                if (!immediate && debounceMs > 0L) {
                    delay(debounceMs)
                }
                ensureActive()
                val hits = engine.searchCards(
                    query = query,
                    deckId = deckId,
                    limit = cardSearchLimit,
                )
                ensureActive()
                if (generation != searchGeneration) return@launch

                val tags = hits
                    .asSequence()
                    .flatMap { it.card.tags.asSequence() }
                    .map { it.trim() }
                    .filter { it.isNotEmpty() }
                    .distinctBy { it.lowercase() }
                    .sortedBy { it.lowercase() }
                    .toList()

                _uiState.update { state ->
                    if (generation != searchGeneration) return@update state
                    val activeTag = state.selectedTag?.takeIf { sel ->
                        tags.any { it.equals(sel, ignoreCase = true) }
                    }
                    state.copy(
                        allCardHits = hits,
                        availableTags = tags,
                        selectedTag = activeTag,
                        isSearching = false,
                        hasSearched = true,
                        errorMessage = null,
                    )
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (e: Exception) {
                if (generation != searchGeneration) return@launch
                _uiState.update { state ->
                    state.copy(
                        isSearching = false,
                        hasSearched = true,
                        errorMessage = e.message ?: "Search failed",
                    )
                }
            }
        }
    }

    private fun filterDecks(
        decks: List<DeckSummaryModel>,
        trimmedQuery: String,
    ): List<DeckSummaryModel> {
        if (trimmedQuery.isEmpty()) return emptyList()
        return decks.filter { SearchSupport.matchesDeck(it.name, trimmedQuery) }
    }

    companion object {
        const val DEFAULT_DEBOUNCE_MS = 180L
        const val DEFAULT_CARD_LIMIT: UInt = 100u

        const val KEY_QUERY = "search_query"
        const val KEY_SELECTED_DECK_ID = "search_selected_deck_id"
        const val KEY_SELECTED_TAG = "search_selected_tag"

        fun factory(
            engine: RemEngine,
            syncCoordinator: SyncCoordinator,
            debounceMs: Long = DEFAULT_DEBOUNCE_MS,
        ): ViewModelProvider.Factory = object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(
                modelClass: Class<T>,
                extras: androidx.lifecycle.viewmodel.CreationExtras,
            ): T {
                return SearchViewModel(
                    engine = engine,
                    syncCoordinator = syncCoordinator,
                    savedStateHandle = extras.createSavedStateHandle(),
                    debounceMs = debounceMs,
                ) as T
            }
        }
    }
}
