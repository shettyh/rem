package com.shettyh.rem.ux

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.navigation.NavHostController
import androidx.navigation.compose.rememberNavController
import com.shettyh.rem.TestRemAppServices
import com.shettyh.rem.contracts.AppPreferences
import com.shettyh.rem.contracts.InMemoryAppPreferencesStore
import com.shettyh.rem.contracts.InMemoryImportHandoffQueue
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.NoOpBillingCoordinator
import com.shettyh.rem.contracts.NoOpReminderCoordinator
import com.shettyh.rem.contracts.NoOpSyncCoordinator
import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.contracts.PlainTextCardContentRenderer
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ui.navigation.AppHardwareShortcut
import com.shettyh.rem.ui.navigation.RemNavHost
import com.shettyh.rem.ui.navigation.RemRoutes
import com.shettyh.rem.ui.theme.AppAppearance
import com.shettyh.rem.ui.theme.RemTheme
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Android counterpart to `ios/RemAppUITests/UXSweepUITests.swift`.
 *
 * Verifies end-to-end user flows under Robolectric Compose:
 * 1. Large collection (25+ decks, 120+ cards) 4-tab navigation with `99+` due badge cap.
 * 2. Create deck + emoji + Deck Options update & icon clear.
 * 3. Card editor Write -> Preview (reveal) -> Save & Add Another -> Discard unsaved guard.
 * 4. Review tap-to-reveal + grade + undo + session completion + populated Stats.
 * 5. Tablet NavigationRail + master-detail + hardware keyboard shortcuts (`Ctrl+N`, `Ctrl+K`, `Ctrl+,`).
 */
@RunWith(RobolectricTestRunner::class)
class AndroidUXFlowSweepTest {

    @get:Rule
    val composeRule = createComposeRule()

    private fun createServices(
        engine: FakeRemEngine,
        appearance: AppAppearance = AppAppearance.Light,
    ): TestRemAppServices = TestRemAppServices(
        engine = engine,
        cardRenderer = PlainTextCardContentRenderer,
        syncCoordinator = NoOpSyncCoordinator(),
        billingCoordinator = NoOpBillingCoordinator(),
        widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
        reminderCoordinator = NoOpReminderCoordinator(),
        importHandoffQueue = InMemoryImportHandoffQueue(),
        appPreferences = InMemoryAppPreferencesStore(
            AppPreferences(
                hasCompletedOnboarding = true,
                appearance = appearance,
            ),
        ),
    )

    // MARK: - 1. Large Collection (25+ Decks, 120+ Cards) & 99+ Due Badge Cap

    @Test
    @Config(qualifiers = "w393dp-h852dp")
    fun largeCollectionFourTabNavigationWith99PlusDueBadgeCap() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val categories = listOf("Languages", "Medicine", "Systems", "History", "Science")
        var totalDecks = 0
        var totalCards = 0

        runBlocking {
            // Seed 26 decks (5 parents + 20 nested subdecks + 1 standalone) and 130 cards
            for ((catIdx, category) in categories.withIndex()) {
                val parent = engine.createDeck(category, "#5a47e8", "📚", now - 10_000 + catIdx)
                totalDecks += 1
                repeat(5) { cardIdx ->
                    engine.createCardOrCloze(
                        parent.id,
                        "$category overview question #$cardIdx",
                        "$category overview answer #$cardIdx",
                        listOf(category.lowercase()),
                        now - 5_000 + cardIdx,
                    )
                    totalCards += 1
                }
                repeat(4) { subIdx ->
                    val child = engine.createDeck(
                        "$category::Unit ${subIdx + 1}",
                        "#1e9b5e",
                        null,
                        now - 9_000 + catIdx * 10 + subIdx,
                    )
                    totalDecks += 1
                    repeat(5) { cardIdx ->
                        engine.createCardOrCloze(
                            child.id,
                            "$category Unit ${subIdx + 1} question #$cardIdx",
                            "$category Unit ${subIdx + 1} answer #$cardIdx",
                            listOf(category.lowercase(), "unit${subIdx + 1}"),
                            now - 4_000 + cardIdx,
                        )
                        totalCards += 1
                    }
                }
            }
            val standalone = engine.createDeck("Algorithms", "#d97914", "⚡", now - 100)
            totalDecks += 1
            repeat(5) { cardIdx ->
                engine.createCardOrCloze(
                    standalone.id,
                    "Big-O of quicksort variant #$cardIdx?",
                    "O(n log n) average",
                    listOf("algorithms"),
                    now - 50 + cardIdx,
                )
                totalCards += 1
            }
        }

        assertTrue("Expected >= 25 seeded decks (got $totalDecks)", totalDecks >= 25)
        assertTrue("Expected >= 120 seeded cards (got $totalCards)", totalCards >= 120)

        val services = createServices(engine)
        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    RemNavHost(services = services)
                }
            }
        }

        composeRule.waitForIdle()

        // 4 static tabs + 99+ due badge cap on Today tab
        composeRule.onNodeWithTag("nav.bottomBar").assertIsDisplayed()
        composeRule.onNodeWithTag("nav.tab.${RemRoutes.TODAY}").assertIsDisplayed()
        composeRule.onNodeWithTag("nav.tab.${RemRoutes.DECKS}").assertIsDisplayed()
        composeRule.onNodeWithTag("nav.tab.${RemRoutes.STATS}").assertIsDisplayed()
        composeRule.onNodeWithTag("nav.tab.${RemRoutes.SEARCH}").assertIsDisplayed()
        composeRule.onNodeWithTag("nav.todayDueBadge", useUnmergedTree = true).assertExists()
        composeRule.onNodeWithText("99+", useUnmergedTree = true).assertIsDisplayed()
        composeRule.onNodeWithTag("today.heroCard").assertIsDisplayed()
        composeRule.onNodeWithTag("today.totalDue").assertTextContains(totalCards.toString())

        // Navigate across all 4 tabs cleanly
        composeRule.onNodeWithTag("nav.tab.${RemRoutes.DECKS}").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("decks.scaffold").assertIsDisplayed()
        composeRule.onNodeWithTag("decks.list").assertIsDisplayed()

        composeRule.onNodeWithTag("nav.tab.${RemRoutes.STATS}").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("stats.screen").assertIsDisplayed()

        composeRule.onNodeWithTag("nav.tab.${RemRoutes.SEARCH}").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("search.screen").assertIsDisplayed()
        composeRule.onNodeWithTag("search.input").performTextInput("Algorithms")
        composeRule.waitUntil(timeoutMillis = 3_000L) {
            runCatching {
                composeRule.onNodeWithTag("search.decksHeader").assertIsDisplayed()
                true
            }.getOrDefault(false)
        }
        composeRule.onNodeWithTag("search.decksHeader").assertIsDisplayed()

        // Return to Today tab
        composeRule.onNodeWithTag("nav.tab.${RemRoutes.TODAY}").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("today.heroCard").assertIsDisplayed()
    }

    // MARK: - 2. Create Deck + Emoji + Deck Options Flow

    @Test
    @Config(qualifiers = "w393dp-h852dp")
    fun createDeckWithEmojiAndUpdateDeckOptionsFlow() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val services = createServices(engine)

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    RemNavHost(services = services)
                }
            }
        }

        composeRule.waitForIdle()

        // Switch to Decks tab & tap New Deck
        composeRule.onNodeWithTag("nav.tab.${RemRoutes.DECKS}").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("decks.newDeckButton").performClick()
        composeRule.waitForIdle()

        // Fill name, select emoji preset & color, save
        composeRule.onNodeWithTag("deckEditor.nameField").performTextInput("Algorithms")
        composeRule.onNodeWithTag("deckEditor.emoji.💻")
            .performSemanticsAction(SemanticsActions.OnClick)
        composeRule.onNodeWithTag("deckColor.#1e9b5e")
            .performSemanticsAction(SemanticsActions.OnClick)
        composeRule.onNodeWithTag("deckEditor.saveButton")
            .performSemanticsAction(SemanticsActions.OnClick)
        composeRule.waitUntil(timeoutMillis = 3_000L) {
            runBlocking { engine.listDecks().any { it.name == "Algorithms" } }
        }
        composeRule.waitForIdle()

        val createdDeck = runBlocking {
            engine.listDecks().firstOrNull { it.name == "Algorithms" }
        }
        assertTrue("Expected 'Algorithms' deck to be created", createdDeck != null)
        assertEquals("💻", createdDeck!!.icon)
        assertEquals("#1e9b5e", createdDeck.color)

        // Open created deck -> overflow menu -> Deck Options -> rename, clear emoji & update newPerDay
        composeRule.onNodeWithTag("decks.row.${createdDeck.id}").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("deckDetail.root").assertIsDisplayed()

        composeRule.onNodeWithTag("deckDetail.overflowButton").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("deckDetail.menu.options").performClick()
        composeRule.waitForIdle()

        composeRule.onNodeWithTag("deckOptions.nameField")
            .performScrollTo()
            .performTextClearance()
        composeRule.onNodeWithTag("deckOptions.nameField").performTextInput("Algorithms Core")
        composeRule.onNodeWithTag("deckOptions.clearIconButton")
            .performSemanticsAction(SemanticsActions.OnClick)
        composeRule.onNodeWithTag("deckOptions.newPerDayField")
            .performScrollTo()
            .performTextClearance()
        composeRule.onNodeWithTag("deckOptions.newPerDayField").performTextInput("30")
        composeRule.onNodeWithTag("deckOptions.saveButton")
            .performSemanticsAction(SemanticsActions.OnClick)
        composeRule.waitUntil(timeoutMillis = 3_000L) {
            runBlocking { engine.getDeck(createdDeck.id)?.name == "Algorithms Core" }
        }
        composeRule.waitForIdle()

        val updatedDeck = runBlocking { engine.getDeck(createdDeck.id) }
        assertTrue("Expected updated deck to exist", updatedDeck != null)
        assertEquals("Algorithms Core", updatedDeck!!.name)
        assertNull("Expected cleared emoji icon to persist as null", updatedDeck.icon)
        assertEquals(30u, updatedDeck.settings.newPerDay)
    }

    // MARK: - 3. Card Editor Write -> Preview -> Save & Add Another -> Discard Guard

    @Test
    @Config(qualifiers = "w393dp-h852dp")
    fun cardEditorWritePreviewSaveAndAddAnotherAndDiscardGuardFlow() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val deck = runBlocking {
            engine.createDeck("Systems::Rust", "#5a47e8", "🦀", now)
        }
        val services = createServices(engine)
        var navController: NavHostController? = null

        composeRule.setContent {
            val controller = rememberNavController()
            navController = controller
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    RemNavHost(
                        navController = controller,
                        services = services,
                    )
                }
            }
        }

        composeRule.waitForIdle()

        // Open QuickCapture from Today '+' menu -> New Card
        composeRule.onNodeWithTag("today.addMenu").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("today.quickCaptureButton").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("capture.screen").assertIsDisplayed()

        // Write front + cloze + back
        composeRule.onNodeWithTag("capture.format.cloze").performClick()
        composeRule.onNodeWithTag("capture.frontInput").performTextInput("RAII")
        composeRule.onNodeWithTag("capture.backInput")
            .performTextInput("Resource Acquisition Is Initialization")

        // Switch to Preview mode and verify answer reveal
        composeRule.onNodeWithTag("capture.previewToggle").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("capture.previewPane").assertIsDisplayed()
        composeRule.onNodeWithTag("capture.previewRevealButton").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText("Resource Acquisition Is Initialization", substring = true)
            .assertIsDisplayed()

        // Return to Write mode
        composeRule.onNodeWithTag("capture.previewToggle").performClick()
        composeRule.waitForIdle()

        // Tap Save & Add Another -> persists card, increments saved count, clears inputs, keeps editor open
        composeRule.onNodeWithTag("capture.saveAndAddAnotherButton")
            .performScrollTo()
            .performClick()
        composeRule.waitUntil(timeoutMillis = 3_000L) {
            runBlocking { engine.listCards(deck.id).size == 1 }
        }
        composeRule.waitForIdle()
        composeRule.onNodeWithText("1 saved").assertIsDisplayed()
        composeRule.onNodeWithTag("capture.screen").assertIsDisplayed()

        // Type unsaved draft and tap close -> Discard guard appears -> Discard returns to Today without saving
        composeRule.onNodeWithTag("capture.frontInput").performTextInput("Unsaved draft question")
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("capture.closeButton").performClick()
        composeRule.waitForIdle()

        composeRule.onNodeWithText("Discard unsaved changes?").assertIsDisplayed()
        composeRule.onNodeWithText("Discard").performClick()
        composeRule.waitForIdle()

        assertEquals(RemRoutes.TODAY, navController?.currentDestination?.route)
        val persistedCards = runBlocking { engine.listCards(deck.id) }
        assertEquals("Only the saved card (not discarded draft) should persist", 1, persistedCards.size)
        assertTrue(persistedCards.single().front.contains("RAII"))
    }

    // MARK: - 4. Review Tap-to-Reveal + Grade + Undo + Populated Stats

    @Test
    @Config(qualifiers = "w393dp-h852dp")
    fun reviewTapToRevealGradeUndoAndPopulatedStatsFlow() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        runBlocking {
            val deck = engine.createDeck("Medicine::Cardiology", "#dc2a2f", "🩺", now)
            engine.createCardOrCloze(
                deck.id,
                "Primary pacemaker of the heart?",
                "Sinoatrial (SA) node",
                listOf("cardio"),
                now,
            )
            engine.createCardOrCloze(
                deck.id,
                "Normal resting heart rate is {{c1::60-100 bpm}}",
                "Adult sinus rhythm",
                listOf("cardio"),
                now,
            )
        }
        val services = createServices(engine)

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    RemNavHost(services = services)
                }
            }
        }

        composeRule.waitForIdle()

        // Launch Review from Today Hero CTA
        composeRule.onNodeWithTag("today.studyAllButton").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("review.root").assertIsDisplayed()

        // Card 1: tap anywhere on canvas to reveal -> grade Good -> advances to Card 2 (Cloze)
        composeRule.onNodeWithTag("review.eyebrow").assertTextContains("QUESTION", substring = true)
        composeRule.onNodeWithTag("review.cardSurface").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("review.backContent").assertIsDisplayed()
        composeRule.onNodeWithText("Sinoatrial (SA) node").assertIsDisplayed()
        composeRule.onNodeWithTag("review.grade.Good").performClick()
        composeRule.waitForIdle()

        // Card 2 visible -> tap Undo -> restores Card 1
        composeRule.onNodeWithTag("review.eyebrow").assertTextContains("CLOZE", substring = true)
        composeRule.onNodeWithTag("review.undoButton").assertIsDisplayed().performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText("Primary pacemaker of the heart?").assertIsDisplayed()

        // Re-grade Card 1 Good, tap-to-reveal Card 2, grade Card 2 Easy -> Session Complete
        composeRule.onNodeWithTag("review.grade.Good").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("review.cardSurface").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("review.grade.Easy").performClick()
        composeRule.waitForIdle()

        composeRule.onNodeWithTag("review.sessionComplete").assertIsDisplayed()
        composeRule.onNodeWithTag("review.complete.doneButton").performClick()
        composeRule.waitForIdle()

        // Returned to Today (caught up), then verify Stats shows 2 reviews
        composeRule.onNodeWithText("All caught up for today").assertIsDisplayed()
        composeRule.onNodeWithTag("nav.tab.${RemRoutes.STATS}").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("stats.kpi.reviews")
            .assertIsDisplayed()
            .assertTextContains("2")
    }

    // MARK: - 5. Tablet NavigationRail + Master-Detail + Hardware Keyboard Shortcuts

    @Test
    @Config(qualifiers = "w1024dp-h768dp")
    fun tabletNavigationRailMasterDetailAndHardwareKeyboardShortcutsFlow() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val (rustId, cardioId) = runBlocking {
            val rust = engine.createDeck("Systems::Rust", "#5a47e8", "🦀", now - 200)
            val cardio = engine.createDeck("Medicine::Cardiology", "#dc2a2f", "🩺", now - 100)
            engine.createCardOrCloze(rust.id, "What does Pin<P> guarantee?", "Pointee will not move.", emptyList(), now)
            engine.createCardOrCloze(cardio.id, "Primary pacemaker?", "SA node.", emptyList(), now)
            rust.id to cardio.id
        }
        val services = createServices(engine)
        val shortcuts = MutableSharedFlow<AppHardwareShortcut>(extraBufferCapacity = 8)
        var navController: NavHostController? = null

        composeRule.setContent {
            val controller = rememberNavController()
            navController = controller
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    RemNavHost(
                        navController = controller,
                        hardwareShortcuts = shortcuts,
                        services = services,
                    )
                }
            }
        }

        composeRule.waitForIdle()

        // Tablet shows leading NavigationRail with persistent Settings anchor and suppresses duplicate TopAppBar Settings icon
        composeRule.onNodeWithTag("nav.rail").assertIsDisplayed()
        composeRule.onNodeWithTag("nav.railSettings").assertIsDisplayed()
        composeRule.onNodeWithTag("nav.bottomBar").assertDoesNotExist()
        composeRule.onNodeWithTag("today.settingsButton").assertDoesNotExist()

        // Decks master-detail side-by-side browsing on tablet
        composeRule.onNodeWithTag("nav.tab.${RemRoutes.DECKS}").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("decks.settingsButton").assertDoesNotExist()
        composeRule.onNodeWithTag("decks.row.$rustId").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("deckDetail.root").assertIsDisplayed()
        composeRule.onNodeWithText("What does Pin<P> guarantee?").assertIsDisplayed()

        // Switch selected deck to Cardiology in master column -> detail column updates
        composeRule.onNodeWithTag("decks.row.$cardioId").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText("Primary pacemaker?").assertIsDisplayed()

        // Ctrl+K -> Global Search
        shortcuts.tryEmit(AppHardwareShortcut.GlobalSearch)
        composeRule.waitForIdle()
        assertEquals(RemRoutes.SEARCH, navController?.currentDestination?.route)
        composeRule.onNodeWithTag("search.screen").assertIsDisplayed()
        composeRule.onNodeWithTag("search.settingsButton").assertDoesNotExist()

        // Ctrl+, -> Settings
        shortcuts.tryEmit(AppHardwareShortcut.OpenSettings)
        composeRule.waitForIdle()
        assertEquals(RemRoutes.SETTINGS, navController?.currentDestination?.route)
        composeRule.onNodeWithTag("settings.screen").assertIsDisplayed()

        // Navigate back to Search, then Ctrl+N -> Quick Capture
        composeRule.runOnUiThread {
            assertTrue(navController?.popBackStack() == true)
        }
        composeRule.waitForIdle()
        shortcuts.tryEmit(AppHardwareShortcut.QuickCapture)
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("capture.screen").assertIsDisplayed()

        // Close Quick Capture cleanly
        composeRule.onNodeWithTag("capture.closeButton")
            .performSemanticsAction(SemanticsActions.OnClick)
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("search.screen").assertIsDisplayed()
    }
}
