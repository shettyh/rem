package com.shettyh.rem.features.decks

import com.shettyh.rem.contracts.NoOpSyncCoordinator
import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.ffi.DeckIconPatch
import com.shettyh.rem.ffi.DeckSummaryModel
import com.shettyh.rem.ffi.FakeRemEngine
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class DeckTreeTest {

    private val testDispatcher = StandardTestDispatcher()

    @Before
    fun setUp() {
        Dispatchers.setMain(testDispatcher)
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    private fun summary(
        id: String,
        name: String,
        totalCards: UInt = 10u,
        dueCount: UInt = 3u,
        newDueCount: UInt = 1u,
    ) = DeckSummaryModel(
        id = id,
        name = name,
        color = "#5a47e8",
        icon = null,
        totalCards = totalCards,
        dueCount = dueCount,
        newDueCount = newDueCount,
        masteredRatio = 0.5,
        desiredRetention = 0.90,
    )

    @Test
    fun buildsHierarchyAndRollsUpCountsAcrossRealAndVirtualFolders() {
        val summaries = listOf(
            summary("d1", "Languages::Japanese::Vocab", totalCards = 100u, dueCount = 12u, newDueCount = 4u),
            summary("d2", "Languages::Japanese::Kanji", totalCards = 50u, dueCount = 8u, newDueCount = 2u),
            summary("d3", "Languages", totalCards = 5u, dueCount = 1u, newDueCount = 0u),
            summary("d4", "Medicine::Cardiology", totalCards = 30u, dueCount = 5u, newDueCount = 3u),
        )

        val roots = DeckTreeBuilder.build(summaries)
        assertEquals(2, roots.size)

        val languages = roots.first { it.path == "Languages" }
        assertNotNull(languages.deck)
        assertEquals(155u, languages.totalCards)
        assertEquals(21u, languages.dueCount)
        assertEquals(6u, languages.newDueCount)
        assertEquals(3, languages.subtreeDeckCount)
        assertEquals(2, languages.subdeckCount)
        assertEquals(listOf("d3", "d1", "d2"), languages.subtreeDeckIds)

        // Intermediate virtual node "Languages::Japanese"
        val japanese = languages.children.single()
        assertNull(japanese.deck)
        assertEquals("group:Languages::Japanese", japanese.id)
        assertEquals(150u, japanese.totalCards)
        assertEquals(20u, japanese.dueCount)
        assertEquals(6u, japanese.newDueCount)
        assertEquals(2, japanese.subtreeDeckCount)
        assertEquals(2, japanese.subdeckCount)

        // Navigable children promotes real decks past the virtual intermediate folder
        val navigable = DeckTreeBuilder.navigableChildren(languages)
        assertEquals(2, navigable.size)
        assertEquals("Japanese / Vocab", navigable[0].displayLabel)
        assertEquals("Japanese / Kanji", navigable[1].displayLabel)

        // Virtual root "Medicine"
        val medicine = roots.first { it.path == "Medicine" }
        assertNull(medicine.deck)
        assertEquals(30u, medicine.totalCards)
        assertEquals(5u, medicine.dueCount)
        assertEquals(1, medicine.subtreeDeckCount)
    }

    @Test
    fun flattensAndPrunesCollapsedPaths() {
        val roots = DeckTreeBuilder.build(
            listOf(
                summary("d1", "A::B::C"),
                summary("d2", "A::D"),
                summary("d3", "Z"),
            ),
        )

        val expanded = DeckTreeBuilder.flatten(roots, emptySet())
        assertEquals(listOf("A", "A::B", "A::B::C", "A::D", "Z"), expanded.map { it.path })

        val collapsedA = DeckTreeBuilder.flatten(roots, setOf("A"))
        assertEquals(listOf("A", "Z"), collapsedA.map { it.path })

        val pruned = DeckTreeBuilder.pruneCollapsedPaths(
            collapsed = setOf("A", "A::B", "Z"),
            removedPaths = listOf("A"),
        )
        assertEquals(setOf("Z"), pruned)
    }

    @Test
    fun describesDeleteCopyForVirtualFolderSubtreeAndLeafDecks() {
        val summaries = listOf(
            summary("d1", "Science::Physics", totalCards = 10u, dueCount = 2u),
            summary("d2", "Science::Chemistry", totalCards = 5u, dueCount = 1u),
            summary("d3", "EmptyDeck", totalCards = 0u, dueCount = 0u),
            summary("d4", "Solo", totalCards = 1u, dueCount = 1u),
        )
        val roots = DeckTreeBuilder.build(summaries)

        val virtualCopy = DeckTreeBuilder.describeDelete(roots.first { it.path == "Science" })
        assertEquals("Delete \"Science\"?", virtualCopy.title)
        assertEquals("Delete all", virtualCopy.confirmLabel)
        assertTrue(virtualCopy.message.contains("2 subdecks"))
        assertTrue(virtualCopy.message.contains("15 cards"))

        val emptyCopy = DeckTreeBuilder.describeDelete(roots.first { it.path == "EmptyDeck" })
        assertEquals("Delete", emptyCopy.confirmLabel)
        assertTrue(emptyCopy.message.contains("empty deck"))

        val soloCopy = DeckTreeBuilder.describeDelete("d4", "Solo", summaries)
        assertEquals("Delete \"Solo\"?", soloCopy.title)
        assertTrue(soloCopy.message.contains("1 card"))
    }

    @Test
    fun stepParserValidatesUnitsAndNumbers() {
        assertEquals(listOf("1m", "10m", "1d"), DeckStepParser.parseTokens("  1m   10m 1d "))
        assertTrue(DeckStepParser.isValidToken("30s"))
        assertTrue(DeckStepParser.isValidToken("10m"))
        assertTrue(DeckStepParser.isValidToken("2h"))
        assertTrue(DeckStepParser.isValidToken("1d"))
        assertTrue(DeckStepParser.isValidToken("15"))
        assertFalse(DeckStepParser.isValidToken(""))
        assertFalse(DeckStepParser.isValidToken("m"))
        assertFalse(DeckStepParser.isValidToken("10x"))
        assertFalse(DeckStepParser.isValidToken("-5m"))
        assertEquals(listOf("bad"), DeckStepParser.invalidTokens("1m bad 10m"))
    }

    @Test
    fun decksViewModelHandlesCrudCollapseAndTreeDeletion() = runTest {
        val engine = FakeRemEngine()
        val sync = NoOpSyncCoordinator()
        val widgets = NoOpWidgetRefreshTrigger()
        val vm = DecksViewModel(engine, sync, widgets, clock = { 1_000_000L })
        advanceUntilIdle()

        val parent = vm.createDeck("Languages", null, "#5a47e8", "🌍").getOrThrow()
        advanceUntilIdle()
        val child = vm.createDeck("Japanese", "Languages", "#1e9b5e", "🇯🇵").getOrThrow()
        advanceUntilIdle()

        assertEquals("Languages::Japanese", child.name)
        assertEquals(2, vm.uiState.value.visibleNodes.size)

        // Collapse Languages
        vm.toggleCollapse("Languages")
        assertEquals(1, vm.uiState.value.visibleNodes.size)
        vm.toggleCollapse("Languages")
        assertEquals(2, vm.uiState.value.visibleNodes.size)

        // Update deck metadata including clearing icon
        val updated = vm.updateDeckMeta(parent.id, "Languages", "#d97914", DeckIconPatch.Clear).getOrThrow()
        advanceUntilIdle()
        assertNull(updated.icon)
        assertEquals("#d97914", updated.color)

        // Delete entire subtree from root node
        val rootNode = vm.uiState.value.roots.single()
        vm.deleteDeckOrTree(rootNode).getOrThrow()
        advanceUntilIdle()

        assertTrue(vm.uiState.value.summaries.isEmpty())
        assertTrue(widgets.refreshCount >= 3)
    }
}
