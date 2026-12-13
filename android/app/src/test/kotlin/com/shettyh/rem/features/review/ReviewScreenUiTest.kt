package com.shettyh.rem.features.review

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.width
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
import com.shettyh.rem.ui.theme.CardTextSize
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemTheme
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import kotlin.math.abs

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
    fun compactReviewFlowStartRevealGradeUndoComplete() = reviewFlow()

    @Test
    @Config(qualifiers = "w320dp-h640dp")
    fun largeTextReviewKeepsGradesBelowUndoFeedback() = reviewFlow(largeText = true)

    private fun reviewFlow(largeText: Boolean = false) {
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
            val density = LocalDensity.current
            CompositionLocalProvider(
                LocalRemAppServices provides services,
                LocalDensity provides if (largeText) Density(density.density, 1.5f) else density,
            ) {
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

        if (largeText) {
            val toast = composeRule.onNodeWithText("Restored previous card")
                .assertIsDisplayed().getUnclippedBoundsInRoot()
            val grades = listOf("Again", "Hard", "Good", "Easy").map { label ->
                composeRule.onNodeWithTag("review.grade.$label").assertIsDisplayed().getUnclippedBoundsInRoot()
            }
            assertTrue(grades.all { it.top >= toast.bottom && it.width >= 48.dp && it.bottom - it.top >= 48.dp })
            assertTrue(grades[2].top >= grades[0].bottom)
        }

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
        composeRule.onNodeWithTag("review.complete.doneButton").assertIsDisplayed().performClick()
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

        // Single-action bottom dock is capped at compactActionMaxWidth (380.dp) on wide screens
        val showAnswerWidth = composeRule.onNodeWithTag("review.showAnswerButton")
            .assertIsDisplayed()
            .getUnclippedBoundsInRoot()
            .width
        assertTrue(
            "Expected Show Answer width ($showAnswerWidth) <= ${RemLayout.compactActionMaxWidth}",
            showAnswerWidth <= RemLayout.compactActionMaxWidth + 1.dp,
        )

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

    @Test
    @Config(qualifiers = "w390dp-h844dp")
    fun tapAnywhereOnCanvasRevealsAnswerAndShowsQuestionClozeAndOcclusionEyebrows() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val assetHash = "a".repeat(64)
        val occlusionFront = """
            Heart valves
            ```rem-occlusion
            {"v":1,"image":"asset:$assetHash","mode":"hide-all","masks":[{"id":1,"type":"rect","x":0.1,"y":0.1,"w":0.2,"h":0.2}]}
            ```
        """.trimIndent()
        val deckId = runBlocking {
            val deck = engine.createDeck("Biology", "#1e9b5e", "🧬", now)
            engine.createCardOrCloze(deck.id, "Powerhouse of the cell?", "Mitochondria", emptyList(), now)
            engine.createCardOrCloze(deck.id, "{{c1::DNA}} carries genetic info", "Nucleus", emptyList(), now)
            engine.createCardOrCloze(deck.id, occlusionFront, "Tricuspid valve", emptyList(), now)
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

        // Card 1: Basic question -> eyebrow shows QUESTION · NEW, tap canvas reveals ANSWER
        composeRule.onNodeWithTag("review.eyebrow")
            .assertIsDisplayed()
            .assertTextContains("QUESTION", substring = true)
            .assertTextContains("NEW", substring = true)
        composeRule.onNodeWithTag("review.cardSurface").performClick()
        composeRule.waitForIdle()

        composeRule.onNodeWithTag("review.answerEyebrow")
            .assertIsDisplayed()
            .assertTextContains("ANSWER")
        composeRule.onNodeWithTag("review.backContent").assertIsDisplayed()
        composeRule.onNodeWithText("Mitochondria").assertIsDisplayed()
        composeRule.onNodeWithTag("review.gradeBar").assertIsDisplayed()
        composeRule.onNodeWithTag("review.grade.Good").performClick()
        composeRule.waitForIdle()

        // Card 2: Cloze -> eyebrow shows CLOZE · c1
        composeRule.onNodeWithTag("review.eyebrow")
            .assertIsDisplayed()
            .assertTextContains("CLOZE", substring = true)
            .assertTextContains("c1", substring = true)
        composeRule.onNodeWithTag("review.cardSurface").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("review.answerEyebrow")
            .assertIsDisplayed()
            .assertTextContains("EXTRA")
        composeRule.onNodeWithTag("review.grade.Good").performClick()
        composeRule.waitForIdle()

        // Card 3: Image Occlusion -> eyebrow shows IMAGE OCCLUSION · #1
        composeRule.onNodeWithTag("review.eyebrow")
            .assertIsDisplayed()
            .assertTextContains("IMAGE OCCLUSION", substring = true)
            .assertTextContains("#1", substring = true)
    }

    @Test
    @Config(qualifiers = "w390dp-h844dp")
    fun overflowMenuRendersCompactSingleRowTextSizePickerAndUpdatesPreference() {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val deckId = runBlocking {
            val deck = engine.createDeck("Literature", "#5a47e8", "📚", now)
            engine.createCardOrCloze(deck.id, "Author of Odyssey?", "Homer", emptyList(), now)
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
        composeRule.onNodeWithTag("review.menuButton").performClick()
        composeRule.waitForIdle()

        composeRule.onNodeWithTag("review.menu.textSizeRow").assertIsDisplayed()
        val smallBounds = composeRule.onNodeWithTag("review.menu.textSize.compact")
            .assertIsDisplayed()
            .getUnclippedBoundsInRoot()
        val mediumBounds = composeRule.onNodeWithTag("review.menu.textSize.default")
            .assertIsDisplayed()
            .getUnclippedBoundsInRoot()
        val largeBounds = composeRule.onNodeWithTag("review.menu.textSize.large")
            .assertIsDisplayed()
            .getUnclippedBoundsInRoot()

        // S / M / L buttons are laid out horizontally in a single compact row
        assertTrue(abs(smallBounds.top.value - mediumBounds.top.value) < 4f)
        assertTrue(abs(mediumBounds.top.value - largeBounds.top.value) < 4f)
        assertTrue(smallBounds.left < mediumBounds.left && mediumBounds.left < largeBounds.left)

        composeRule.onNodeWithTag("review.menu.textSize.large").performClick()
        composeRule.waitForIdle()
        assertEquals(CardTextSize.Large, services.appPreferences.preferences.value.cardTextSize)
    }
}
