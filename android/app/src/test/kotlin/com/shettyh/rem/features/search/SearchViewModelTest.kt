package com.shettyh.rem.features.search

import androidx.lifecycle.SavedStateHandle
import com.shettyh.rem.contracts.NoOpSyncCoordinator
import com.shettyh.rem.ffi.CardModel
import com.shettyh.rem.ffi.CardSearchHitModel
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ui.theme.RemLightColors
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class SearchViewModelTest {
    private val testDispatcher = StandardTestDispatcher()

    @Before
    fun setUp() {
        Dispatchers.setMain(testDispatcher)
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    @Test
    fun debouncesAndCancelsStaleSearchCoroutines() = runTest(testDispatcher) {
        val backing = FakeRemEngine()
        val deck = backing.createDeck("Physics", null, null, 1_000L)
        backing.createCardOrCloze(deck.id, "Newton's first law", "Inertia", listOf("mechanics"), 1_000L)
        backing.createCardOrCloze(deck.id, "Quantum tunneling", "Wavefunction barrier", listOf("quantum"), 1_000L)

        val slowGate = CompletableDeferred<Unit>()
        val queriesInvoked = mutableListOf<String>()

        val gatedEngine = object : RemEngine by backing {
            override suspend fun searchCards(
                query: String,
                deckId: String?,
                limit: UInt,
            ): List<CardSearchHitModel> {
                queriesInvoked.add(query)
                if (query == "New") {
                    slowGate.await()
                }
                return backing.searchCards(query, deckId, limit)
            }
        }

        val vm = SearchViewModel(
            engine = gatedEngine,
            syncCoordinator = NoOpSyncCoordinator(),
            savedStateHandle = SavedStateHandle(),
            debounceMs = 200L,
        )
        advanceUntilIdle()

        // Rapid typing within debounce window cancels earlier pending jobs
        vm.onQueryChanged("N")
        advanceTimeBy(100L)
        vm.onQueryChanged("Ne")
        advanceTimeBy(100L)
        vm.onQueryChanged("New")
        advanceTimeBy(250L) // Fires "New" and suspends on slowGate
        assertEquals(listOf("New"), queriesInvoked)

        // User changes query to "Quantum" before "New" completes -> cancels "New"
        vm.onQueryChanged("Quantum")
        advanceTimeBy(250L)
        slowGate.complete(Unit)
        advanceUntilIdle()

        assertEquals(listOf("New", "Quantum"), queriesInvoked)
        assertEquals(1, vm.uiState.value.filteredCardHits.size)
        assertEquals("Quantum tunneling", vm.uiState.value.filteredCardHits.first().card.front)
        assertFalse(vm.uiState.value.isSearching)
    }

    @Test
    fun supportsDeckFilterAndClientSideTagFilterChips() = runTest(testDispatcher) {
        val engine = FakeRemEngine()
        val bio = engine.createDeck("Science::Biology", null, null, 1_000L)
        val chem = engine.createDeck("Science::Chemistry", null, null, 1_000L)
        engine.createCardOrCloze(bio.id, "Cell energy molecule", "ATP", listOf("cell", "exam"), 1_000L)
        engine.createCardOrCloze(bio.id, "Cell wall polymer", "Cellulose", listOf("plant"), 1_000L)
        engine.createCardOrCloze(chem.id, "Galvanic cell potential", "Volts", listOf("electrochem"), 1_000L)

        val vm = SearchViewModel(
            engine = engine,
            syncCoordinator = NoOpSyncCoordinator(),
            debounceMs = 0L,
        )
        advanceUntilIdle()

        vm.onQueryChanged("cell")
        advanceUntilIdle()
        assertEquals(3, vm.uiState.value.allCardHits.size)
        assertEquals(listOf("cell", "electrochem", "exam", "plant"), vm.uiState.value.availableTags)

        // Client-side tag filter narrows hits without dropping availableTags
        vm.onSelectTagFilter("exam")
        assertEquals(1, vm.uiState.value.filteredCardHits.size)
        assertEquals("ATP", vm.uiState.value.filteredCardHits.first().card.back)

        // Clearing tag restores all 3 hits
        vm.onSelectTagFilter("exam")
        assertEquals(3, vm.uiState.value.filteredCardHits.size)

        // Deck filter queries searchCards scoped to bio deck
        vm.onSelectDeckFilter(bio.id)
        advanceUntilIdle()
        assertEquals(2, vm.uiState.value.allCardHits.size)
        assertTrue(vm.uiState.value.allCardHits.all { it.card.deckId == bio.id })
    }

    @Test
    fun highlightsMatchesAndComputesCardStateBadges() {
        val terms = SearchSupport.searchTerms("Newton's law")
        val text = "Newton\u2019s second law is F = ma"
        val highlighted = SearchSupport.buildHighlightedText(
            text = text,
            terms = terms,
            highlightTextColor = RemLightColors.searchHighlightText,
            highlightBgColor = RemLightColors.accentTint,
        )
        assertEquals(text, highlighted.text)
        assertEquals(2, highlighted.spanStyles.size)
        assertEquals(RemLightColors.searchHighlightText, highlighted.spanStyles[0].item.color)
        assertEquals(RemLightColors.accentTint, highlighted.spanStyles[0].item.background)

        fun cardWithState(state: UByte, suspended: Boolean = false) = CardModel(
            id = "c",
            deckId = "d",
            front = "f",
            back = "b",
            tags = emptyList(),
            suspended = suspended,
            createdAt = 0L,
            updatedAt = 0L,
            due = 0L,
            state = state,
            reps = 0u,
            lapses = 0u,
            assetHashes = emptyList(),
            rationale = null,
            sources = emptyList(),
            proposedBy = null,
            siblingGroupId = null,
            clozeIndex = null,
        )

        assertEquals(CardStateBadge.New, CardStateBadge.fromCard(cardWithState(0u)))
        assertEquals(CardStateBadge.Learning, CardStateBadge.fromCard(cardWithState(1u)))
        assertEquals(CardStateBadge.Review, CardStateBadge.fromCard(cardWithState(2u)))
        assertEquals(CardStateBadge.Relearning, CardStateBadge.fromCard(cardWithState(3u)))
        assertEquals(CardStateBadge.Suspended, CardStateBadge.fromCard(cardWithState(2u, suspended = true)))
    }
}
