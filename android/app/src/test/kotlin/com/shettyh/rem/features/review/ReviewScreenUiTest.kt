package com.shettyh.rem.features.review

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.lifecycle.SavedStateHandle
import com.shettyh.rem.TestRemAppServices
import com.shettyh.rem.contracts.InMemoryAppPreferencesStore
import com.shettyh.rem.contracts.InMemoryImportHandoffQueue
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.NoOpBillingCoordinator
import com.shettyh.rem.contracts.NoOpReminderCoordinator
import com.shettyh.rem.contracts.NoOpSyncCoordinator
import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.contracts.PlainTextCardContentRenderer
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.LeechNoticeModel
import com.shettyh.rem.ui.navigation.RemRoutes
import com.shettyh.rem.ui.theme.RemTheme
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
class ReviewScreenUiTest {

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
    @Config(qualifiers = "w390dp-h844dp")
    fun compactReviewFlowStartRevealGradeUndoComplete() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val deckId = runBlocking {
            val deck = engine.createDeck("History", "#5a47e8", "🏛️", now)
            engine.createCardOrCloze(deck.id, "Capital of Japan?", "Tokyo", listOf("geo"), now)
            engine.createCardOrCloze(deck.id, "Year of Apollo 11?", "1969", listOf("space"), now)
            deck.id
        }
        val services = createServices(engine)
        val viewModel = ReviewViewModel(
            savedStateHandle = SavedStateHandle(mapOf(RemRoutes.REVIEW_ARG_DECK_ID to deckId)),
            engine = engine,
            syncCoordinator = services.syncCoordinator,
            widgetRefreshTrigger = services.widgetRefreshTrigger,
            clock = { now },
        )
        var closed = false

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    ReviewScreen(
                        onClose = { closed = true },
                        onEditCard = { _, _ -> },
                        deckId = deckId,
                        services = services,
                        viewModel = viewModel,
                    )
                }
            }
        }

        composeRule.waitForIdle()
        composeRule.onNodeWithText("Capital of Japan?").assertIsDisplayed()
        composeRule.onNodeWithTag("review.showAnswerButton").performClick()
        composeRule.waitForIdle()

        composeRule.onNodeWithText("Tokyo").assertIsDisplayed()
        composeRule.onNodeWithTag("review.grade.Good").performClick()
        composeRule.waitForIdle()

        // Advanced to card 2, Undo button visible
        composeRule.onNodeWithText("Year of Apollo 11?").assertIsDisplayed()
        composeRule.onNodeWithTag("review.undoButton").assertIsDisplayed().performClick()
        composeRule.waitForIdle()

        // Restored card 1 (revealed)
        composeRule.onNodeWithText("Capital of Japan?").assertIsDisplayed()
        composeRule.onNodeWithTag("review.grade.Good").performClick()
        composeRule.waitForIdle()

        // Complete card 2 with a leech notice
        composeRule.onNodeWithTag("review.showAnswerButton").performClick()
        composeRule.waitForIdle()
        engine.nextGradeLeechNotice = LeechNoticeModel.Tagged
        composeRule.onNodeWithTag("review.grade.Easy").performClick()
        composeRule.waitForIdle()

        composeRule.onNodeWithTag("review.sessionComplete").assertIsDisplayed()
        composeRule.onNodeWithText("Session Complete").assertIsDisplayed()
        composeRule.onNodeWithTag("review.complete.doneButton").performClick()
        assertTrue(closed)
    }

    @Test
    @Config(qualifiers = "w1024dp-h768dp")
    fun expandedTabletReviewFlowShowsCardInfoAndLeechBanner() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val deckId = runBlocking {
            val deck = engine.createDeck("Medicine::Anatomy", "#1e9b5e", "🩺", now)
            engine.createCardOrCloze(deck.id, "Largest organ?", "Skin", listOf("anatomy"), now)
            engine.createCardOrCloze(deck.id, "Heart chambers?", "Four", listOf("cardio"), now)
            deck.id
        }
        val services = createServices(engine)
        val viewModel = ReviewViewModel(
            savedStateHandle = SavedStateHandle(mapOf(RemRoutes.REVIEW_ARG_DECK_ID to deckId)),
            engine = engine,
            syncCoordinator = services.syncCoordinator,
            widgetRefreshTrigger = services.widgetRefreshTrigger,
            clock = { now },
        )

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    ReviewScreen(
                        onClose = {},
                        onEditCard = { _, _ -> },
                        deckId = deckId,
                        services = services,
                        viewModel = viewModel,
                    )
                }
            }
        }

        composeRule.waitForIdle()
        composeRule.onNodeWithText("Largest organ?").assertIsDisplayed()

        // Open menu -> Card Info provenance sheet
        composeRule.onNodeWithTag("review.menuButton").performClick()
        composeRule.onNodeWithTag("review.menu.cardInfo").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("review.cardInfoSheet").assertIsDisplayed()
        composeRule.onNodeWithTag("review.cardInfo.state").assertIsDisplayed()
        composeRule.onNodeWithTag("review.cardInfoDoneButton").performClick()
        composeRule.waitForIdle()

        // Reveal and grade Again with leech notice -> banner displayed on card 2
        composeRule.onNodeWithTag("review.showAnswerButton").performClick()
        composeRule.waitForIdle()
        engine.nextGradeLeechNotice = LeechNoticeModel.Tagged
        composeRule.onNodeWithTag("review.grade.Again").performClick()
        composeRule.waitForIdle()

        composeRule.onNodeWithTag("review.leechBanner").assertIsDisplayed()
        composeRule.onNodeWithText("Heart chambers?").assertIsDisplayed()
    }
}
