package com.shettyh.rem.features.capture

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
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
import com.shettyh.rem.features.search.SearchScreen
import com.shettyh.rem.features.search.SearchViewModel
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ui.theme.RemTheme
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h915dp")
class CaptureAndSearchUiTest {

    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun createCardThenSearchFindsMatchingDeckAboveMatchingCard() {
        val engine = FakeRemEngine()
        val deck = runBlocking {
            engine.createDeck("Neuroscience", "#5a47e8", "🧠", 1_000L)
        }
        val sync = NoOpSyncCoordinator()
        val services = TestRemAppServices(
            engine = engine,
            cardRenderer = PlainTextCardContentRenderer,
            syncCoordinator = sync,
            billingCoordinator = NoOpBillingCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            reminderCoordinator = NoOpReminderCoordinator(),
            importHandoffQueue = InMemoryImportHandoffQueue(),
            appPreferences = InMemoryAppPreferencesStore(),
        )

        var showCapture by mutableStateOf(true)
        var editedCardId: String? = null
        val captureVm = CardEditorViewModel(
            savedStateHandle = SavedStateHandle(),
            engine = engine,
            syncCoordinator = sync,
            widgetRefreshTrigger = services.widgetRefreshTrigger,
            appPreferences = services.appPreferences,
            initialDeckId = deck.id,
        )
        val searchVm = SearchViewModel(
            engine = engine,
            syncCoordinator = sync,
            debounceMs = 0L,
        )

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    if (showCapture) {
                        QuickCaptureScreen(
                            initialDeckId = deck.id,
                            onDismiss = { showCapture = false },
                            viewModel = captureVm,
                        )
                    } else {
                        SearchScreen(
                            onOpenDeck = {},
                            onEditCard = { editedCardId = it },
                            viewModel = searchVm,
                        )
                    }
                }
            }
        }

        // 1. Author a card in QuickCaptureScreen (including tag & preview toggle)
        composeRule.onNodeWithTag("capture.frontInput").performTextInput("Neuroscience synapse neurotransmitter")
        composeRule.onNodeWithTag("capture.backInput").performTextInput("Acetylcholine")
        composeRule.onNodeWithTag("capture.tagInput").performTextInput("synapse,")

        // Toggle Write -> Preview -> Write on compact width
        composeRule.onNodeWithTag("capture.previewToggle").performClick()
        composeRule.onNodeWithTag("capture.previewPane").assertIsDisplayed()
        composeRule.onNodeWithTag("capture.previewToggle").performClick()

        // Save card -> transitions to SearchScreen
        composeRule.onNodeWithTag("capture.saveButton").performClick()
        composeRule.waitUntil(timeoutMillis = 3_000L) { !showCapture }

        val createdCards = runBlocking { engine.listCards(deck.id) }
        assertEquals(1, createdCards.size)
        val createdCard = createdCards.first()

        // 2. Search for "Neuroscience" -> both deck and card match
        composeRule.onNodeWithTag("search.input").performTextInput("Neuroscience")
        composeRule.waitForIdle()

        val decksHeaderBounds = composeRule.onNodeWithTag("search.decksHeader")
            .assertIsDisplayed()
            .fetchSemanticsNode().boundsInRoot
        val cardsHeaderBounds = composeRule.onNodeWithTag("search.cardsHeader")
            .assertIsDisplayed()
            .fetchSemanticsNode().boundsInRoot

        assertTrue(
            "Matching Decks section must appear above Matching Cards section",
            decksHeaderBounds.top < cardsHeaderBounds.top,
        )

        composeRule.onNodeWithTag("search.deckRow.${deck.id}").assertIsDisplayed()
        composeRule.onNodeWithTag("search.resultsList")
            .performScrollToNode(hasTestTag("search.cardRow.${createdCard.id}"))
        composeRule.onNodeWithTag("search.cardRow.${createdCard.id}").assertIsDisplayed()
        composeRule.onNodeWithTag("search.cardStateBadge.new", useUnmergedTree = true).assertIsDisplayed()

        // 3. Apply client-side tag filter chip
        composeRule.onNodeWithTag("search.tagChip.synapse").assertIsDisplayed().performClick()
        composeRule.onNodeWithTag("search.cardRow.${createdCard.id}").assertIsDisplayed()

        // 4. Tap card row -> preview sheet -> tap Edit Card
        composeRule.onNodeWithTag("search.cardRow.${createdCard.id}").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("search.previewEditCardButton")
            .assertIsDisplayed()
            .performSemanticsAction(SemanticsActions.OnClick)
        composeRule.waitForIdle()
        assertEquals(createdCard.id, editedCardId)
    }

    @Test
    fun formattingBarAutoNumbersClozesAndSaveAndAddAnotherResetsEditor() {
        val engine = FakeRemEngine()
        val deck = runBlocking {
            engine.createDeck("History", "#1e9b5e", null, 1_000L)
        }
        val sync = NoOpSyncCoordinator()
        val services = TestRemAppServices(
            engine = engine,
            cardRenderer = PlainTextCardContentRenderer,
            syncCoordinator = sync,
            billingCoordinator = NoOpBillingCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            reminderCoordinator = NoOpReminderCoordinator(),
            importHandoffQueue = InMemoryImportHandoffQueue(),
            appPreferences = InMemoryAppPreferencesStore(),
        )

        val captureVm = CardEditorViewModel(
            savedStateHandle = SavedStateHandle(),
            engine = engine,
            syncCoordinator = sync,
            widgetRefreshTrigger = services.widgetRefreshTrigger,
            appPreferences = services.appPreferences,
            initialDeckId = deck.id,
        )

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    QuickCaptureScreen(
                        initialDeckId = deck.id,
                        onDismiss = {},
                        viewModel = captureVm,
                    )
                }
            }
        }

        // Cloze toolbar button starts at {{c1}} and increments to {{c2}} after insertion
        composeRule.onNodeWithTag("capture.format.cloze").assertTextContains("{{c1}}")
        composeRule.onNodeWithTag("capture.format.cloze").performClick()
        composeRule.onNodeWithTag("capture.frontInput").performTextInput("1776")
        composeRule.onNodeWithTag("capture.format.cloze").assertTextContains("{{c2}}")

        // Save & Add Another creates the cloze card and resets the form
        composeRule.onNodeWithTag("capture.saveAndAddAnotherButton")
            .performScrollTo()
            .performClick()
        composeRule.waitUntil(timeoutMillis = 3_000L) {
            captureVm.uiState.value.sessionSavedCount >= 1
        }
        composeRule.onNodeWithText("1 saved").assertIsDisplayed()
        assertEquals("", captureVm.uiState.value.front)
    }

    @Test
    fun occlusionEditorScreenTogglesModeAndLinksSharedGroupIds() {
        val engine = FakeRemEngine()
        val hash = "b".repeat(64)
        var committed = false
        var snapshot by mutableStateOf(
            OcclusionEditorSnapshot.fromBlock(
                block = OcclusionBlock(
                    v = 1,
                    image = "asset:$hash",
                    mode = OcclusionMode.HideAll,
                    masks = listOf(
                        OcclusionMask(id = 1, type = OcclusionShapeType.Rect, x = 0.1, y = 0.1, w = 0.3, h = 0.2),
                        OcclusionMask(id = 2, type = OcclusionShapeType.Ellipse, x = 0.5, y = 0.5, w = 0.3, h = 0.2),
                    ),
                ),
            ).selectMask(1),
        )

        composeRule.setContent {
            RemTheme {
                OcclusionEditorScreen(
                    snapshot = snapshot,
                    engine = engine,
                    onUpdateSnapshot = { transform -> snapshot = transform(snapshot) },
                    onCommit = { committed = true },
                    onCancel = {},
                )
            }
        }

        // Toggle Hide All -> Hide One
        composeRule.onNodeWithTag("occlusion.mode.hideOne").performClick()
        composeRule.waitForIdle()
        assertEquals(OcclusionMode.HideOne, snapshot.mode)

        // Link second shape (index 1) to shared group #1
        composeRule.onNodeWithTag("occlusion.groupChip.1").performClick()
        composeRule.waitForIdle()
        assertEquals(listOf(1), snapshot.distinctGroupIds)

        // Commit produces valid v1 JSON with hide-one and shared group id 1
        composeRule.onNodeWithTag("occlusion.doneButton").performClick()
        composeRule.waitForIdle()
        assertTrue(committed)
        val md = snapshot.toComposedMarkdown()
        assertTrue(md.contains("\"mode\":\"hide-one\""))
        assertEquals(listOf(1), OcclusionCodec.extractOcclusionIndices(md))
    }

    @Test
    fun quickCaptureFormatsDeckPathViaDeckTreeBuilderAndShowsFrontBackEyebrows() {
        val engine = FakeRemEngine()
        val (firstDeck, secondDeck) = runBlocking {
            val d1 = engine.createDeck("Languages :: Japanese :: Kanji", "#5a47e8", "🈯", 1_000L)
            val d2 = engine.createDeck("Medicine::Cardiology::ECG", "#1e9b5e", "🩺", 1_000L)
            d1 to d2
        }
        val sync = NoOpSyncCoordinator()
        val services = TestRemAppServices(
            engine = engine,
            cardRenderer = PlainTextCardContentRenderer,
            syncCoordinator = sync,
            billingCoordinator = NoOpBillingCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            reminderCoordinator = NoOpReminderCoordinator(),
            importHandoffQueue = InMemoryImportHandoffQueue(),
            appPreferences = InMemoryAppPreferencesStore(),
        )
        val captureVm = CardEditorViewModel(
            savedStateHandle = SavedStateHandle(),
            engine = engine,
            syncCoordinator = sync,
            widgetRefreshTrigger = services.widgetRefreshTrigger,
            appPreferences = services.appPreferences,
            initialDeckId = firstDeck.id,
        )

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme {
                    QuickCaptureScreen(
                        initialDeckId = firstDeck.id,
                        onDismiss = {},
                        viewModel = captureVm,
                    )
                }
            }
        }

        composeRule.waitForIdle()

        // DeckTreeBuilder.displayPath trims segment whitespace around "::"
        composeRule.onNodeWithTag("capture.deckSelector")
            .assertIsDisplayed()
            .assertTextContains("Languages / Japanese / Kanji", substring = true)

        // Quiet Paper FRONT / BACK uppercase eyebrows are displayed
        composeRule.onNodeWithTag("capture.frontEyebrow")
            .assertIsDisplayed()
            .assertTextContains("FRONT")
        composeRule.onNodeWithTag("capture.backEyebrow")
            .assertIsDisplayed()
            .assertTextContains("BACK")

        // Open deck picker sheet and verify nested path formatting & selection
        composeRule.onNodeWithTag("capture.deckSelector").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithText("Medicine / Cardiology / ECG").assertIsDisplayed()
        composeRule.onNodeWithTag("capture.deckPickerItem.${secondDeck.id}")
            .assertIsDisplayed()
            .performSemanticsAction(SemanticsActions.OnClick)
        composeRule.waitForIdle()

        assertEquals(secondDeck.id, captureVm.uiState.value.selectedDeckId)
        composeRule.onNodeWithTag("capture.deckSelector")
            .assertTextContains("Medicine / Cardiology / ECG", substring = true)
    }
}
