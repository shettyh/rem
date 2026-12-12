package com.shettyh.rem.ui.navigation

import android.content.Intent
import android.net.Uri
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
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
import com.shettyh.rem.contracts.PendingExternalAction
import com.shettyh.rem.contracts.PlainTextCardContentRenderer
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ffi.TodaySummaryModel
import com.shettyh.rem.ui.theme.RemTheme
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
class DeepLinkRouterTest {

    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun parsesRemTodayAndReviewDeepLinks() {
        val todayIntent = Intent(Intent.ACTION_VIEW, Uri.parse("rem://today"))
        assertEquals(PendingExternalAction.OpenToday, DeepLinkRouter.parseIntent(todayIntent))

        val reviewAllIntent = Intent(Intent.ACTION_VIEW, Uri.parse("rem://review"))
        assertEquals(
            PendingExternalAction.OpenReview(deckId = null),
            DeepLinkRouter.parseIntent(reviewAllIntent),
        )

        val reviewDeckIntent = Intent(Intent.ACTION_VIEW, Uri.parse("rem://review?deck=deck_jp_1"))
        assertEquals(
            PendingExternalAction.OpenReview(deckId = "deck_jp_1"),
            DeepLinkRouter.parseIntent(reviewDeckIntent),
        )
    }

    @Test
    fun ignoresOAuthCallbackAndUnsupportedSchemes() {
        val oauthIntent = Intent(
            Intent.ACTION_VIEW,
            Uri.parse("rem://auth/callback?code=abc&state=xyz"),
        )
        assertNull(DeepLinkRouter.parseIntent(oauthIntent))

        val oauthTrailingSlash = Intent(
            Intent.ACTION_VIEW,
            Uri.parse("rem://auth/callback/?code=abc&state=xyz"),
        )
        assertNull(DeepLinkRouter.parseIntent(oauthTrailingSlash))

        val unknownRemHost = Intent(Intent.ACTION_VIEW, Uri.parse("rem://settings"))
        assertNull(DeepLinkRouter.parseIntent(unknownRemHost))

        val httpIntent = Intent(Intent.ACTION_VIEW, Uri.parse("https://example.com/deck.apkg"))
        assertNull(DeepLinkRouter.parseIntent(httpIntent))

        val jsIntent = Intent(Intent.ACTION_VIEW, Uri.parse("javascript:alert(1)"))
        assertNull(DeepLinkRouter.parseIntent(jsIntent))

        val mainIntent = Intent(Intent.ACTION_MAIN, Uri.parse("rem://today"))
        assertNull(DeepLinkRouter.parseIntent(mainIntent))
    }

    @Test
    fun parsesOpaqueContentAndExtensionApkgIntents() {
        val opaqueMimeIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(
                Uri.parse("content://com.google.android.gm.sapi/attachment/999"),
                "application/apkg",
            )
        }
        val parsedOpaque = DeepLinkRouter.parseIntent(opaqueMimeIntent)
        assertTrue(parsedOpaque is PendingExternalAction.ImportApkgUri)
        assertEquals(
            Uri.parse("content://com.google.android.gm.sapi/attachment/999"),
            (parsedOpaque as PendingExternalAction.ImportApkgUri).uri,
        )

        val suffixIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(
                Uri.parse("content://com.android.providers.downloads/document/Japanese.colpkg"),
                "*/*",
            )
        }
        val parsedSuffix = DeepLinkRouter.parseIntent(suffixIntent) as PendingExternalAction.ImportApkgUri
        assertEquals("Japanese.colpkg", parsedSuffix.displayName)

        val unrelatedTextFile = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(
                Uri.parse("content://com.example.provider/files/notes.txt"),
                "application/octet-stream",
            )
        }
        assertNull(DeepLinkRouter.parseIntent(unrelatedTextFile))
    }

    @Test
    fun enqueueFromIntentScrubsIntentAndRespectsModalCollisionQueueing() {
        val queue = InMemoryImportHandoffQueue()
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse("rem://review?deck=d1"))

        val enqueued = DeepLinkRouter.enqueueFromIntent(intent, queue)
        assertEquals(PendingExternalAction.OpenReview(deckId = "d1"), enqueued)
        assertNull(intent.data)
        assertEquals(Intent.ACTION_MAIN, intent.action)

        // Second call with scrubbed intent must not duplicate the queued action.
        assertNull(DeepLinkRouter.enqueueFromIntent(intent, queue))
        assertEquals(1, queue.pendingActions.value.size)

        // Blocked while a modal/confirmation dialog is active.
        assertNull(
            DeepLinkRouter.nextDispatchableAction(
                pendingActions = queue.pendingActions.value,
                isBlockedByModal = true,
            ),
        )

        // Dispatches cleanly once unblocked.
        val next = DeepLinkRouter.nextDispatchableAction(
            pendingActions = queue.pendingActions.value,
            isBlockedByModal = false,
        )
        assertEquals(PendingExternalAction.OpenReview(deckId = "d1"), next)
    }

    @Test
    fun resolveReviewDestinationHandlesDueZeroAndMissingDecks() = runTest {
        val engine = FakeRemEngine()
        assertEquals(
            ReviewDeepLinkResolution.AllCaughtUp(deckName = null),
            DeepLinkRouter.resolveReviewDestination(engine, deckId = null),
        )
        assertEquals(
            ReviewDeepLinkResolution.DeckNotFound,
            DeepLinkRouter.resolveReviewDestination(engine, deckId = "missing"),
        )

        val emptyDeck = engine.createDeck("Empty", "#5a47e8", null)
        assertEquals(
            ReviewDeepLinkResolution.AllCaughtUp(deckName = "Empty"),
            DeepLinkRouter.resolveReviewDestination(engine, deckId = emptyDeck.id),
        )

        val activeDeck = engine.createDeck("Languages::Japanese", "#5a47e8", "🇯🇵")
        engine.createCardOrCloze(activeDeck.id, "猫", "cat", emptyList())

        assertEquals(
            ReviewDeepLinkResolution.StartReview(deckId = null),
            DeepLinkRouter.resolveReviewDestination(engine, deckId = null),
        )
        assertEquals(
            ReviewDeepLinkResolution.StartReview(deckId = activeDeck.id),
            DeepLinkRouter.resolveReviewDestination(engine, deckId = activeDeck.id),
        )
    }

    @Test
    fun formatDueBadgeCapsAt99Plus() {
        assertNull(DeepLinkRouter.formatDueBadge(0u))
        assertEquals("1", DeepLinkRouter.formatDueBadge(1u))
        assertEquals("99", DeepLinkRouter.formatDueBadge(99u))
        assertEquals("99+", DeepLinkRouter.formatDueBadge(100u))
        assertEquals("99+", DeepLinkRouter.formatDueBadge(250u))
    }

    @Test
    @Config(qualifiers = "w390dp-h844dp")
    fun remNavHostUsesCompactNavigationBarWithCappedDueBadgeAndHardwareShortcuts() = runTest {
        val engine = FakeRemEngine()
        val deck = engine.createDeck("Vocab", "#5a47e8", null)
        repeat(105) { idx ->
            engine.createCardOrCloze(deck.id, "Q $idx", "A $idx", emptyList())
        }
        val services = TestRemAppServices(
            engine = engine,
            cardRenderer = PlainTextCardContentRenderer,
            syncCoordinator = NoOpSyncCoordinator(),
            billingCoordinator = NoOpBillingCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            reminderCoordinator = NoOpReminderCoordinator(),
            importHandoffQueue = InMemoryImportHandoffQueue(),
            appPreferences = InMemoryAppPreferencesStore(
                AppPreferences(hasCompletedOnboarding = true),
            ),
        )
        val shortcuts = MutableSharedFlow<AppHardwareShortcut>(extraBufferCapacity = 4)

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    RemNavHost(
                        hardwareShortcuts = shortcuts,
                        services = services,
                    )
                }
            }
        }

        composeRule.waitForIdle()
        composeRule.onNodeWithTag("nav.bottomBar").assertIsDisplayed()
        composeRule.onNodeWithTag("nav.todayDueBadge", useUnmergedTree = true).assertExists()
        composeRule.onNodeWithText("99+", useUnmergedTree = true).assertIsDisplayed()

        // Ctrl+K jumps directly to Search tab
        shortcuts.tryEmit(AppHardwareShortcut.GlobalSearch)
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("search.screen").assertIsDisplayed()

        // Ctrl+, opens Settings
        shortcuts.tryEmit(AppHardwareShortcut.OpenSettings)
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("settings.screen").assertIsDisplayed()
    }

    @Test
    @Config(qualifiers = "w900dp-h720dp")
    fun remNavHostUsesNavigationRailOnMediumExpandedWidths() {
        val engine = FakeRemEngine()
        val services = TestRemAppServices(
            engine = engine,
            cardRenderer = PlainTextCardContentRenderer,
            syncCoordinator = NoOpSyncCoordinator(),
            billingCoordinator = NoOpBillingCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            reminderCoordinator = NoOpReminderCoordinator(),
            importHandoffQueue = InMemoryImportHandoffQueue(),
            appPreferences = InMemoryAppPreferencesStore(
                AppPreferences(hasCompletedOnboarding = true),
            ),
        )

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    RemNavHost(services = services)
                }
            }
        }

        composeRule.waitForIdle()
        composeRule.onNodeWithTag("nav.rail").assertIsDisplayed()
        composeRule.onNodeWithTag("nav.railSettings").assertIsDisplayed()

        // LocalShowRailNavigation = true suppresses duplicate TopAppBar Settings icons on all 4 top-level tabs
        composeRule.onNodeWithTag("today.settingsButton").assertDoesNotExist()

        composeRule.onNodeWithTag("nav.tab.${RemRoutes.DECKS}").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("decks.settingsButton").assertDoesNotExist()

        composeRule.onNodeWithTag("nav.tab.${RemRoutes.STATS}").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("stats.settingsButton").assertDoesNotExist()

        composeRule.onNodeWithTag("nav.tab.${RemRoutes.SEARCH}").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("search.settingsButton").assertDoesNotExist()

        composeRule.onNodeWithTag("nav.railSettings").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("settings.screen").assertIsDisplayed()
    }

    @Test
    @Config(qualifiers = "w390dp-h844dp")
    fun coldStartAsyncOnboardingCompletionRedirectsOffOnboardingAndDispatchesQueuedDeepLink() = runTest {
        val backingEngine = FakeRemEngine()
        val deck = backingEngine.createDeck("Japanese", "#5a47e8", null)
        backingEngine.createCardOrCloze(deck.id, "猫", "cat", emptyList())

        // Hold getTodaySummary() until after DataStore emits hasCompletedOnboarding = true,
        // reproducing the exact cold-start race where DataStore finishes before lazy JNI/SQLite.
        val summaryGate = CompletableDeferred<Unit>()
        val gatedEngine = object : RemEngine by backingEngine {
            override suspend fun getTodaySummary(nowMs: Long): TodaySummaryModel {
                summaryGate.await()
                return backingEngine.getTodaySummary(nowMs)
            }
        }

        val prefs = InMemoryAppPreferencesStore(AppPreferences(hasCompletedOnboarding = false))
        val handoffQueue = InMemoryImportHandoffQueue()
        handoffQueue.enqueue(PendingExternalAction.OpenReview(deckId = deck.id))

        val services = TestRemAppServices(
            engine = gatedEngine,
            cardRenderer = PlainTextCardContentRenderer,
            syncCoordinator = NoOpSyncCoordinator(),
            billingCoordinator = NoOpBillingCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            reminderCoordinator = NoOpReminderCoordinator(),
            importHandoffQueue = handoffQueue,
            appPreferences = prefs,
        )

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
        // Frame 0 froze startDestination = ONBOARDING; queued deep link must remain blocked.
        assertEquals(RemRoutes.ONBOARDING, navController?.currentDestination?.route)
        assertEquals(1, handoffQueue.pendingActions.value.size)

        // Simulate DataStore emitting hasCompletedOnboarding = true while getTodaySummary() is still pending.
        prefs.setHasCompletedOnboarding(true)
        composeRule.waitForIdle()

        // Returning user is immediately redirected off ONBOARDING to TODAY; unblock summary so
        // review deep-link resolution can inspect due cards and dispatch.
        summaryGate.complete(Unit)
        composeRule.waitForIdle()

        assertTrue(handoffQueue.pendingActions.value.isEmpty())
        assertEquals(RemRoutes.REVIEW, navController?.currentDestination?.route)

        // Popping review returns cleanly to TODAY (never back to ONBOARDING).
        composeRule.runOnUiThread {
            assertTrue(navController?.popBackStack() == true)
        }
        composeRule.waitForIdle()
        assertEquals(RemRoutes.TODAY, navController?.currentDestination?.route)
        assertNull(navController?.previousBackStackEntry)
    }

    @Test
    @Config(qualifiers = "w390dp-h844dp")
    fun coldStartAsyncOnboardingCompletionRedirectsZeroDeckReturningUser() = runTest {
        val engine = FakeRemEngine() // 0 decks
        val prefs = InMemoryAppPreferencesStore(AppPreferences(hasCompletedOnboarding = false))
        val handoffQueue = InMemoryImportHandoffQueue()
        handoffQueue.enqueue(PendingExternalAction.OpenReview(deckId = null))

        val services = TestRemAppServices(
            engine = engine,
            cardRenderer = PlainTextCardContentRenderer,
            syncCoordinator = NoOpSyncCoordinator(),
            billingCoordinator = NoOpBillingCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            reminderCoordinator = NoOpReminderCoordinator(),
            importHandoffQueue = handoffQueue,
            appPreferences = prefs,
        )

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
        assertEquals(RemRoutes.ONBOARDING, navController?.currentDestination?.route)
        assertEquals(1, handoffQueue.pendingActions.value.size)

        // Returning user who skipped onboarding with 0 decks receives async DataStore emission.
        prefs.setHasCompletedOnboarding(true)
        composeRule.waitForIdle()

        assertEquals(RemRoutes.TODAY, navController?.currentDestination?.route)
        assertTrue(handoffQueue.pendingActions.value.isEmpty())
        composeRule.onNode(
            hasText("All caught up") and hasAnyAncestor(hasTestTag("nav.toastHost")),
            useUnmergedTree = true,
        ).assertIsDisplayed()
    }

    @Test
    @Config(qualifiers = "w390dp-h844dp")
    fun topLevelTabsAndTodayDeepLinkAnchorToTodayAfterOnboardingCompletion() = runTest {
        val engine = FakeRemEngine() // 0 decks so startDestination is ONBOARDING
        val prefs = InMemoryAppPreferencesStore(AppPreferences(hasCompletedOnboarding = false))
        val handoffQueue = InMemoryImportHandoffQueue()
        val services = TestRemAppServices(
            engine = engine,
            cardRenderer = PlainTextCardContentRenderer,
            syncCoordinator = NoOpSyncCoordinator(),
            billingCoordinator = NoOpBillingCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            reminderCoordinator = NoOpReminderCoordinator(),
            importHandoffQueue = handoffQueue,
            appPreferences = prefs,
        )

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
        assertEquals(RemRoutes.ONBOARDING, navController?.currentDestination?.route)

        // Complete onboarding via "Skip to Today"
        composeRule.onNodeWithTag("onboarding.skipToToday").performClick()
        composeRule.waitForIdle()
        assertEquals(RemRoutes.TODAY, navController?.currentDestination?.route)
        assertTrue(prefs.preferences.value.hasCompletedOnboarding)

        // Switch across multiple top-level tabs; stack must anchor to TODAY and never grow unbounded.
        composeRule.onNodeWithTag("nav.tab.${RemRoutes.DECKS}").performClick()
        composeRule.waitForIdle()
        assertEquals(RemRoutes.DECKS, navController?.currentDestination?.route)

        composeRule.onNodeWithTag("nav.tab.${RemRoutes.STATS}").performClick()
        composeRule.waitForIdle()
        assertEquals(RemRoutes.STATS, navController?.currentDestination?.route)

        composeRule.onNodeWithTag("nav.tab.${RemRoutes.SEARCH}").performClick()
        composeRule.waitForIdle()
        assertEquals(RemRoutes.SEARCH, navController?.currentDestination?.route)

        // Popping once from Search must land directly on TODAY (not Stats -> Decks).
        val controller = requireNotNull(navController)
        assertEquals(RemRoutes.TODAY, controller.previousBackStackEntry?.destination?.route)
        composeRule.runOnUiThread {
            assertTrue(controller.popBackStack())
        }
        composeRule.waitForIdle()
        assertEquals(RemRoutes.TODAY, controller.currentDestination?.route)
        assertNull(controller.previousBackStackEntry)

        // Tapping the Today tab from Search returns cleanly to the single TODAY root.
        composeRule.onNodeWithTag("nav.tab.${RemRoutes.SEARCH}").performClick()
        composeRule.waitForIdle()
        assertEquals(RemRoutes.SEARCH, controller.currentDestination?.route)
        assertEquals(RemRoutes.TODAY, controller.previousBackStackEntry?.destination?.route)

        composeRule.onNodeWithTag("nav.tab.${RemRoutes.TODAY}").performClick()
        composeRule.waitForIdle()
        assertEquals(RemRoutes.TODAY, controller.currentDestination?.route)
        assertNull(controller.previousBackStackEntry)

        // Navigating to Search and dispatching rem://today pops cleanly back to TODAY root.
        composeRule.onNodeWithTag("nav.tab.${RemRoutes.SEARCH}").performClick()
        composeRule.waitForIdle()
        assertEquals(RemRoutes.SEARCH, controller.currentDestination?.route)

        handoffQueue.enqueue(PendingExternalAction.OpenToday)
        composeRule.waitForIdle()
        assertEquals(RemRoutes.TODAY, controller.currentDestination?.route)
        assertNull(controller.previousBackStackEntry)
    }
}
