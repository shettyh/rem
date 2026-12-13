package com.shettyh.rem.features.decks

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertHeightIsAtLeast
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertWidthIsAtLeast
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.shettyh.rem.TestRemAppServices
import com.shettyh.rem.contracts.InMemoryAppPreferencesStore
import com.shettyh.rem.contracts.InMemoryImportHandoffQueue
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.NoOpBillingCoordinator
import com.shettyh.rem.contracts.NoOpReminderCoordinator
import com.shettyh.rem.contracts.NoOpSyncCoordinator
import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.contracts.PlainTextCardContentRenderer
import com.shettyh.rem.ffi.CustomStudyModeModel
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.GradeModel
import com.shettyh.rem.ffi.InsertionOrderModel
import com.shettyh.rem.ffi.LeechActionModel
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ui.theme.LocalShowRailNavigation
import com.shettyh.rem.ui.theme.RemTheme
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h891dp")
class DecksScreenUiTest {

    @get:Rule
    val composeRule = createComposeRule()

    private fun createServices(engine: FakeRemEngine): TestRemAppServices = TestRemAppServices(
        engine = engine,
        cardRenderer = PlainTextCardContentRenderer,
        syncCoordinator = NoOpSyncCoordinator(),
        billingCoordinator = NoOpBillingCoordinator(),
        widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
        reminderCoordinator = NoOpReminderCoordinator(),
        importHandoffQueue = InMemoryImportHandoffQueue(),
        appPreferences = InMemoryAppPreferencesStore(),
    )

    @Test
    fun customStudySheetSupportsAllFourModes() {
        var startedMode: CustomStudyModeModel? = null
        var startedAmount: UInt? = null

        composeRule.setContent {
            RemTheme {
                Box(modifier = Modifier.fillMaxSize()) {
                    CustomStudySheetContent(
                        deckName = "Languages::Japanese",
                        onDismiss = {},
                        onStart = { mode, amount ->
                            startedMode = mode
                            startedAmount = amount
                        },
                    )
                }
            }
        }

        composeRule.waitForIdle()
        composeRule.onNodeWithTag("customStudy.mode.StudyAhead").assertIsDisplayed()
        composeRule.onNodeWithTag("customStudy.mode.IncreaseNew").assertIsDisplayed()
        composeRule.onNodeWithTag("customStudy.mode.ReviewForgotten").assertIsDisplayed()
        composeRule.onNodeWithTag("customStudy.mode.PreviewNew").performScrollTo().performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("customStudy.increment").performScrollTo().performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("customStudy.startButton").performScrollTo().performClick()
        composeRule.waitForIdle()

        assertEquals(CustomStudyModeModel.PreviewNew, startedMode)
        assertEquals(2u, startedAmount)
    }

    @Test
    fun deckOptionsSheetSavesAllSettingsAndOptimizesResetsFsrs() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val deckId = runBlocking {
            val deck = engine.createDeck("Chemistry", "#5a47e8", "🧪", now)
            engine.createCardOrCloze(deck.id, "H2O", "Water", emptyList(), now)
            engine.createCardOrCloze(deck.id, "NaCl", "Salt", emptyList(), now)
            // Record 2 reviews so canOptimize == true
            val session = engine.startStudySession(deck.id, nowMs = now)
            session.reveal(now)
            session.grade(GradeModel.Good, now)
            session.reveal(now)
            session.grade(GradeModel.Good, now)
            session.close()
            deck.id
        }
        val services = createServices(engine)
        var savedCalled = false

        composeRule.setContent {
            RemTheme {
                Box(modifier = Modifier.fillMaxSize()) {
                    DeckOptionsSheetContent(
                        deckId = deckId,
                        allSummaries = runBlocking { engine.getTodaySummary(now).decks },
                        engine = engine,
                        syncCoordinator = services.syncCoordinator,
                        widgetRefreshTrigger = services.widgetRefreshTrigger,
                        onDismiss = {},
                        onSaved = { savedCalled = true },
                        onDeleted = {},
                        clock = { now },
                    )
                }
            }
        }

        composeRule.waitForIdle()

        // Optimize FSRS weights, then verify Reset appears
        composeRule.onNodeWithTag("deckOptions.optimizeFsrsButton")
            .performScrollTo()
            .performClick()
        composeRule.waitForIdle()
        assertTrue(runBlocking { engine.getDeckFsrsStatus(deckId).hasPersonalizedWeights })

        composeRule.onNodeWithTag("deckOptions.resetFsrsButton")
            .performScrollTo()
            .assertIsDisplayed()
            .performClick()
        composeRule.waitForIdle()
        assertFalse(runBlocking { engine.getDeckFsrsStatus(deckId).hasPersonalizedWeights })

        // Edit fields across sections
        composeRule.onNodeWithTag("deckOptions.newPerDayField")
            .performScrollTo()
            .performTextClearance()
        composeRule.onNodeWithTag("deckOptions.newPerDayField").performTextInput("35")

        composeRule.onNodeWithTag("deckOptions.insertionOrder.Random")
            .performScrollTo()
            .performClick()
        composeRule.onNodeWithTag("deckOptions.leechAction.Suspend")
            .performScrollTo()
            .performClick()
        composeRule.onNodeWithTag("deckOptions.showTimerSwitch")
            .performScrollTo()
            .performClick()

        composeRule.onNodeWithTag("deckOptions.saveButton")
            .performScrollTo()
            .performClick()
        composeRule.waitForIdle()

        assertTrue(savedCalled)
        val updated = runBlocking { engine.getDeck(deckId)!! }
        assertEquals(35u, updated.settings.newPerDay)
        assertEquals(InsertionOrderModel.Random, updated.settings.insertionOrder)
        assertEquals(LeechActionModel.Suspend, updated.settings.leechAction)
        assertTrue(updated.settings.showTimer)
    }

    @Test
    @Config(qualifiers = "w320dp-h640dp")
    fun compactNestedDeckKeepsDisclosureStudyAndMenuIndependentAtLargeText() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val childId = runBlocking {
            engine.createDeck("Science", "#5a47e8", "🔬", now)
            val child = engine.createDeck("Science::Molecular and cellular biology", "#1e9b5e", "🧬", now)
            engine.createCardOrCloze(child.id, "Question", "Answer", emptyList(), now)
            child.id
        }
        val services = createServices(engine)
        val viewModel = DecksViewModel(engine, services.syncCoordinator, services.widgetRefreshTrigger, clock = { now })
        val started = mutableListOf<String>()
        composeRule.setContent {
            CompositionLocalProvider(
                LocalRemAppServices provides services,
                LocalDensity provides Density(LocalDensity.current.density, fontScale = 1.5f),
            ) {
                RemTheme {
                    DecksScreen(
                        onStartStudy = { id, _, _ -> started.add(id) },
                        onAddCard = {},
                        onEditCard = { _, _ -> },
                        onImportApkg = {},
                        onOpenSettings = {},
                        services = services,
                        viewModel = viewModel,
                    )
                }
            }
        }

        val toggle = composeRule.onNodeWithTag("decks.toggle.Science")
        toggle.assertWidthIsAtLeast(48.dp).assertHeightIsAtLeast(48.dp).performClick()
        composeRule.onNodeWithTag("decks.row.$childId").assertDoesNotExist()
        toggle.performClick()
        composeRule.onNodeWithText("Molecular and cellular biology").assertIsDisplayed()
        composeRule.onNodeWithTag("decks.study.$childId").performScrollTo()
            .assertWidthIsAtLeast(48.dp).assertHeightIsAtLeast(48.dp).performClick()
        composeRule.onNodeWithTag("decks.menu.$childId").performScrollTo()
            .assertWidthIsAtLeast(48.dp).assertHeightIsAtLeast(48.dp).performClick()
        composeRule.onNodeWithText("New Subdeck").assertIsDisplayed()
        assertEquals(listOf(childId), started)
    }

    @Test
    @Config(qualifiers = "w360dp-h800dp")
    fun deepDeckReservesTextWidthForLargeCountsAndScaledType() {
        val now = 1_700_000_000_000L
        val name = "Molecular and cellular biology"
        val path = "Science::Biology::Cells::Topics::$name"
        val engine = FakeRemEngine()
        val deck = runBlocking {
            val parent = engine.createDeck(path, "#5a47e8", null, now)
            engine.createDeck("$path::Membranes", "#5a47e8", null, now)
            parent
        }
        val populated = object : RemEngine by engine {
            override suspend fun getTodaySummary(nowMs: Long) = engine.getTodaySummary(nowMs).let { summary ->
                summary.copy(decks = summary.decks.map {
                    if (it.id == deck.id) it.copy(totalCards = 5678u, dueCount = 1234u, newDueCount = 1000u) else it
                })
            }
        }
        val services = createServices(engine)
        val viewModel = DecksViewModel(populated, services.syncCoordinator, services.widgetRefreshTrigger, clock = { now })
        composeRule.setContent {
            CompositionLocalProvider(
                LocalRemAppServices provides services,
                LocalDensity provides Density(LocalDensity.current.density, fontScale = 1.3f),
            ) {
                RemTheme {
                    DecksScreen(
                        onStartStudy = { _, _, _ -> },
                        onAddCard = {},
                        onEditCard = { _, _ -> },
                        onImportApkg = {},
                        onOpenSettings = {},
                        services = services,
                        viewModel = viewModel,
                    )
                }
            }
        }

        composeRule.onNodeWithTag("decks.row.${deck.id}").performScrollTo()
        // Host glyphs can be narrower than Android's. Check the actual layout constraints,
        // not the width of the rendered string or the merged clickable row.
        val subtitle = "1 subdeck · 5678 cards · 1000 new"
        for (text in listOf(name, subtitle)) {
            val results = mutableListOf<TextLayoutResult>()
            composeRule.onNodeWithText(text, useUnmergedTree = true)
                .performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(results) }
            val layout = results.single().layoutInput
            val available = with(layout.density) { layout.constraints.maxWidth.toDp() }
            assertTrue("$text has only $available", available >= 136.dp)
        }
        val counts = composeRule.onNodeWithText(subtitle, useUnmergedTree = true).fetchSemanticsNode()
        val study = composeRule.onNodeWithTag("decks.study.${deck.id}").fetchSemanticsNode()
        assertTrue(study.boundsInRoot.top >= counts.boundsInRoot.bottom)
        for (tag in listOf("decks.toggle.$path", "decks.study.${deck.id}", "decks.menu.${deck.id}")) {
            composeRule.onNodeWithTag(tag).assertIsDisplayed().assertWidthIsAtLeast(48.dp).assertHeightIsAtLeast(48.dp)
        }
    }

    @Test
    @Config(qualifiers = "w1024dp-h768dp")
    fun decksScreenDisplaysHierarchyAndDetailPaneOnExpandedWidth() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val childDeckId = runBlocking {
            engine.createDeck("Science", "#5a47e8", "🔬", now)
            val child = engine.createDeck("Science::Biology", "#1e9b5e", "🧬", now)
            engine.createCardOrCloze(child.id, "Powerhouse of the cell?", "Mitochondria", listOf("bio"), now)
            child.id
        }
        val services = createServices(engine)
        val viewModel = DecksViewModel(engine, services.syncCoordinator, services.widgetRefreshTrigger, clock = { now })

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    DecksScreen(
                        onStartStudy = { _, _, _ -> },
                        onAddCard = {},
                        onEditCard = { _, _ -> },
                        onImportApkg = {},
                        onOpenSettings = {},
                        services = services,
                        viewModel = viewModel,
                    )
                }
            }
        }

        composeRule.waitForIdle()
        composeRule.onNodeWithText("Science").assertIsDisplayed()
        composeRule.onNodeWithText("Biology").assertIsDisplayed()

        // Tap Biology -> opens DeckDetailPane side-by-side showing its card
        composeRule.onNodeWithTag("decks.row.$childDeckId").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("deckDetail.root").assertIsDisplayed()
        composeRule.onNodeWithText("Powerhouse of the cell?").assertIsDisplayed()
    }

    @Test
    fun decksScreenReloadsParentCardsWhenNavigatingBackFromSubdeck() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val (parentDeckId, childDeckId) = runBlocking {
            val parent = engine.createDeck("Science", "#5a47e8", "🔬", now)
            engine.createCardOrCloze(parent.id, "What is the scientific method?", "Observe, hypothesize, test", emptyList(), now)
            val child = engine.createDeck("Science::Biology", "#1e9b5e", "🧬", now)
            engine.createCardOrCloze(child.id, "Powerhouse of the cell?", "Mitochondria", listOf("bio"), now)
            parent.id to child.id
        }
        val services = createServices(engine)
        val viewModel = DecksViewModel(engine, services.syncCoordinator, services.widgetRefreshTrigger, clock = { now })

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    DecksScreen(
                        onStartStudy = { _, _, _ -> },
                        onAddCard = {},
                        onEditCard = { _, _ -> },
                        onImportApkg = {},
                        onOpenSettings = {},
                        services = services,
                        viewModel = viewModel,
                    )
                }
            }
        }

        composeRule.waitForIdle()

        // Open parent deck -> verify parent's card is shown
        composeRule.onNodeWithTag("decks.row.$parentDeckId").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText("What is the scientific method?").assertIsDisplayed()

        // Navigate into subdeck from DeckDetailPane -> verify child's card is shown
        composeRule.onNodeWithTag("deckDetail.subdeck.$childDeckId").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText("Powerhouse of the cell?").assertIsDisplayed()

        // Navigate Back to parent deck -> verify parent's card reloads and is shown again
        composeRule.onNodeWithTag("deckDetail.backButton").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText("Cards in this deck").assertIsDisplayed()
        composeRule.onNodeWithText("What is the scientific method?").assertIsDisplayed()

        // Navigate Back again -> returns to the Decks list pane
        composeRule.onNodeWithTag("deckDetail.backButton").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("decks.list").assertIsDisplayed()
    }

    @Test
    fun deckDetailSupportsAncestorBreadcrumbsInlineSearchTagFiltersAndSingleOptionsMenu() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val (parentDeckId, childDeckId) = runBlocking {
            val parent = engine.createDeck("Science", "#5a47e8", "🔬", now)
            val child = engine.createDeck("Science::Biology", "#1e9b5e", "🧬", now)
            engine.createCardOrCloze(
                child.id,
                "Powerhouse of the cell?",
                "Mitochondria",
                listOf("cell", "organelle"),
                now,
            )
            val dnaCard = engine.createCardOrCloze(
                child.id,
                "What does DNA stand for?",
                "Deoxyribonucleic acid",
                listOf("genetics"),
                now,
            ).single()
            engine.updateCard(
                id = dnaCard.id,
                deckId = null,
                front = null,
                back = null,
                tags = null,
                suspended = true,
                nowMs = now,
            )
            parent.id to child.id
        }
        val services = createServices(engine)
        val viewModel = DecksViewModel(engine, services.syncCoordinator, services.widgetRefreshTrigger, clock = { now })
        var navigatedDeckId: String? = null

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    DeckDetailScreen(
                        deckId = childDeckId,
                        onBack = {},
                        onStartStudy = { _, _, _ -> },
                        onOpenSubdeck = { navigatedDeckId = it },
                        onAddCard = {},
                        onEditCard = { _, _ -> },
                        services = services,
                        viewModel = viewModel,
                    )
                }
            }
        }

        composeRule.waitForIdle()

        // No duplicate TopAppBar Deck Options button; Deck Options lives cleanly inside overflow menu
        composeRule.onNodeWithTag("deckDetail.optionsButton").assertDoesNotExist()
        composeRule.onNodeWithTag("deckDetail.overflowButton").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("deckDetail.menu.options").assertIsDisplayed()
        composeRule.onNodeWithTag("deckDetail.menu.customStudy").assertIsDisplayed()
        // Dismiss overflow menu by clicking Deck Options and verifying it opens, or just press back/cancel
        composeRule.onNodeWithTag("deckDetail.menu.options").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("deckOptions.saveButton").assertExists()
        composeRule.onNodeWithText("Cancel").performClick()
        composeRule.waitForIdle()

        // Ancestor breadcrumb renders for nested Science::Biology and navigates to parent
        composeRule.onNodeWithTag("deckDetail.breadcrumbs").assertIsDisplayed()
        composeRule.onNodeWithTag("deckDetail.breadcrumb.$parentDeckId").performClick()
        assertEquals(parentDeckId, navigatedDeckId)

        // Both cards visible initially
        composeRule.onNodeWithText("Powerhouse of the cell?").assertIsDisplayed()
        composeRule.onNodeWithText("What does DNA stand for?").assertIsDisplayed()

        // Inline search filters cards by query
        composeRule.onNodeWithTag("deckDetail.searchField").performTextInput("Mitochondria")
        composeRule.waitForIdle()
        composeRule.onNodeWithText("Powerhouse of the cell?").assertIsDisplayed()
        composeRule.onNodeWithText("What does DNA stand for?").assertDoesNotExist()
        composeRule.onNodeWithTag("deckDetail.searchClear").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText("What does DNA stand for?").assertIsDisplayed()

        // Tag filter chip filters cards by tag
        composeRule.onNodeWithTag("deckDetail.tag.genetics").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText("What does DNA stand for?").assertIsDisplayed()
        composeRule.onNodeWithText("Powerhouse of the cell?").assertDoesNotExist()
        composeRule.onNodeWithTag("deckDetail.tag.all").performClick()
        composeRule.waitForIdle()

        // Suspended filter isolates suspended card
        composeRule.onNodeWithTag("deckDetail.filter.Suspended").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText("What does DNA stand for?").assertIsDisplayed()
        composeRule.onNodeWithText("Powerhouse of the cell?").assertDoesNotExist()
    }

    @Test
    fun decksScreenSuppressesSettingsButtonWhenRailNavigationIsActive() {
        val engine = FakeRemEngine()
        val services = createServices(engine)
        val viewModel = DecksViewModel(engine, services.syncCoordinator, services.widgetRefreshTrigger)

        composeRule.setContent {
            CompositionLocalProvider(
                LocalRemAppServices provides services,
                LocalShowRailNavigation provides true,
            ) {
                RemTheme {
                    DecksScreen(
                        onStartStudy = { _, _, _ -> },
                        onAddCard = {},
                        onEditCard = { _, _ -> },
                        onImportApkg = {},
                        onOpenSettings = {},
                        services = services,
                        viewModel = viewModel,
                    )
                }
            }
        }

        composeRule.waitForIdle()
        composeRule.onNodeWithTag("decks.settingsButton").assertDoesNotExist()
    }

    @Test
    fun customStudySheetAllowsClearingAndRetypingAmount() {
        var startedAmount: UInt? = null

        composeRule.setContent {
            RemTheme {
                Box(modifier = Modifier.fillMaxSize()) {
                    CustomStudySheetContent(
                        deckName = "Science",
                        onDismiss = {},
                        onStart = { _, amount -> startedAmount = amount },
                    )
                }
            }
        }

        composeRule.waitForIdle()
        composeRule.onNodeWithTag("customStudy.amountField")
            .performScrollTo()
            .performTextClearance()
        composeRule.onNodeWithTag("customStudy.amountField").performTextInput("14")
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("customStudy.startButton").performScrollTo().performClick()
        composeRule.waitForIdle()

        assertEquals(14u, startedAmount)
    }
}
