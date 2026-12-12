package com.shettyh.rem.features.capture

import android.graphics.Bitmap
import androidx.lifecycle.SavedStateHandle
import com.shettyh.rem.contracts.InMemoryAppPreferencesStore
import com.shettyh.rem.contracts.NoOpSyncCoordinator
import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.media.ImageDownscaler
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
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.ByteArrayOutputStream

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class CardEditorViewModelTest {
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
    fun savedStateHandleRestoresDraftFieldsAcrossProcessDeath() = runTest(testDispatcher) {
        val engine = FakeRemEngine()
        val deckA = engine.createDeck("Biology", null, null, 1_000L)
        val deckB = engine.createDeck("Chemistry", null, null, 1_000L)
        val sync = NoOpSyncCoordinator()
        val widgets = NoOpWidgetRefreshTrigger()
        val prefs = InMemoryAppPreferencesStore()

        val savedState = SavedStateHandle()
        val firstVm = CardEditorViewModel(
            savedStateHandle = savedState,
            engine = engine,
            syncCoordinator = sync,
            widgetRefreshTrigger = widgets,
            appPreferences = prefs,
            initialDeckId = deckA.id,
            ioDispatcher = testDispatcher,
        )
        advanceUntilIdle()

        firstVm.onSelectDeck(deckB.id)
        firstVm.onFrontChanged("What is ATP?")
        firstVm.onBackChanged("Adenosine triphosphate")
        firstVm.addTag("biochem")
        firstVm.addTag("energy")
        advanceUntilIdle()

        // Simulate process death by constructing a fresh ViewModel with the same SavedStateHandle
        val restoredVm = CardEditorViewModel(
            savedStateHandle = savedState,
            engine = engine,
            syncCoordinator = sync,
            widgetRefreshTrigger = widgets,
            appPreferences = prefs,
            initialDeckId = deckA.id,
            ioDispatcher = testDispatcher,
        )
        advanceUntilIdle()

        val state = restoredVm.uiState.value
        assertEquals(deckB.id, state.selectedDeckId)
        assertEquals("What is ATP?", state.front)
        assertEquals("Adenosine triphosphate", state.back)
        assertEquals(listOf("biochem", "energy"), state.tags)
        assertTrue(state.hasUnsavedChanges)
    }

    @Test
    fun tagAutocompleteLoadsFromListCardsAndExcludesLeechAndExistingTags() = runTest(testDispatcher) {
        val engine = FakeRemEngine()
        val deck = engine.createDeck("Medicine", null, null, 1_000L)
        engine.createCardOrCloze(deck.id, "Q1", "A1", listOf("cardiology", "anatomy", "leech"), 1_000L)
        engine.createCardOrCloze(deck.id, "Q2", "A2", listOf("pharmacology", "cardiology"), 1_000L)

        val vm = CardEditorViewModel(
            savedStateHandle = SavedStateHandle(),
            engine = engine,
            syncCoordinator = NoOpSyncCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            appPreferences = InMemoryAppPreferencesStore(),
            initialDeckId = deck.id,
            ioDispatcher = testDispatcher,
        )
        advanceUntilIdle()

        assertEquals(listOf("anatomy", "cardiology", "pharmacology"), vm.uiState.value.suggestedTags)

        vm.onTagInputChanged("card")
        assertEquals(listOf("cardiology"), vm.uiState.value.suggestedTags)

        vm.addTag("cardiology")
        vm.onTagInputChanged("")
        assertEquals(listOf("anatomy", "pharmacology"), vm.uiState.value.suggestedTags)
    }

    @Test
    fun saveAndAddAnotherCreatesCardsAndResetsDraftWhileKeepingDeck() = runTest(testDispatcher) {
        val engine = FakeRemEngine()
        val deck = engine.createDeck("Spanish", null, null, 1_000L)
        val sync = NoOpSyncCoordinator()
        val widgets = NoOpWidgetRefreshTrigger()

        val vm = CardEditorViewModel(
            savedStateHandle = SavedStateHandle(),
            engine = engine,
            syncCoordinator = sync,
            widgetRefreshTrigger = widgets,
            appPreferences = InMemoryAppPreferencesStore(),
            initialDeckId = deck.id,
            ioDispatcher = testDispatcher,
        )
        advanceUntilIdle()

        vm.onFrontChanged("hola")
        vm.onBackChanged("hello")
        vm.addTag("greetings")
        val outcome = vm.saveSuspending(addAnother = true)
        advanceUntilIdle()

        assertEquals(CardEditorSaveOutcome.SavedAndReset, outcome)
        assertEquals(1, engine.listCards(deck.id).size)
        assertEquals(deck.id, vm.uiState.value.selectedDeckId)
        assertEquals("", vm.uiState.value.front)
        assertEquals("", vm.uiState.value.back)
        assertTrue(vm.uiState.value.tags.isEmpty())
        assertEquals(1, vm.uiState.value.sessionSavedCount)
        assertFalse(vm.uiState.value.hasUnsavedChanges)
        assertTrue(widgets.refreshCount >= 1)
    }

    @Test
    fun dispatchesUpdateClozeNoteForClozeCardsAndUpdateCardForBasicCards() = runTest(testDispatcher) {
        val engine = FakeRemEngine()
        val deck = engine.createDeck("CS", null, null, 1_000L)
        val basic = engine.createCardOrCloze(deck.id, "Basic Front", "Basic Back", listOf("basics"), 1_000L).first()
        val clozeCards = engine.createCardOrCloze(
            deck.id,
            "{{c1::TCP}} is {{c2::reliable}}",
            "Transport layer",
            listOf("net"),
            1_000L,
        )
        assertEquals(2, clozeCards.size)

        // Edit basic card -> updateCard
        val basicVm = CardEditorViewModel(
            savedStateHandle = SavedStateHandle(),
            engine = engine,
            syncCoordinator = NoOpSyncCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            appPreferences = InMemoryAppPreferencesStore(),
            initialEditingCardId = basic.id,
            ioDispatcher = testDispatcher,
        )
        advanceUntilIdle()
        basicVm.onFrontChanged("Updated Basic Front")
        assertEquals(CardEditorSaveOutcome.Dismiss, basicVm.saveSuspending())
        assertEquals("Updated Basic Front", engine.getCard(basic.id)?.front)

        // Edit cloze note -> updateClozeNote updates all siblings and adds c3
        val clozeVm = CardEditorViewModel(
            savedStateHandle = SavedStateHandle(),
            engine = engine,
            syncCoordinator = NoOpSyncCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            appPreferences = InMemoryAppPreferencesStore(),
            initialEditingCardId = clozeCards.first().id,
            ioDispatcher = testDispatcher,
        )
        advanceUntilIdle()
        clozeVm.onFrontChanged("{{c1::TCP}} is {{c2::reliable}} and {{c3::ordered}}")
        assertEquals(CardEditorSaveOutcome.Dismiss, clozeVm.saveSuspending())

        val siblings = engine.listCards(deck.id).filter { it.siblingGroupId == clozeCards.first().siblingGroupId }
        assertEquals(3, siblings.size)
        assertTrue(siblings.all { it.front.contains("{{c3::ordered}}") })
    }

    @Test
    fun enforcesTenMegabyteCapAndDownscalesImagesAndSweepsOrphansOnDiscard() = runTest(testDispatcher) {
        val engine = FakeRemEngine()
        val deck = engine.createDeck("Media", null, null, 1_000L)

        val vm = CardEditorViewModel(
            savedStateHandle = SavedStateHandle(),
            engine = engine,
            syncCoordinator = NoOpSyncCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            appPreferences = InMemoryAppPreferencesStore(),
            initialDeckId = deck.id,
            ioDispatcher = testDispatcher,
        )
        advanceUntilIdle()

        // Oversized audio (> 10 MiB) is rejected BEFORE putAsset
        val oversizedAudio = ByteArray(ImageDownscaler.MAX_MEDIA_BYTES + 1)
        val audioResult = vm.attachAudioBytes(oversizedAudio, "audio/mpeg", "lecture.mp3")
        assertTrue(audioResult.isFailure)
        assertEquals(0uL, engine.getStorageSummary().assetCount)

        // Oversized GIF (> 10 MiB) is rejected BEFORE putAsset
        val oversizedGif = ByteArray(ImageDownscaler.MAX_MEDIA_BYTES + 1)
        val gifResult = vm.attachImageBytes(oversizedGif, "image/gif")
        assertTrue(gifResult.isFailure)
        assertEquals(0uL, engine.getStorageSummary().assetCount)

        // Valid oversized bitmap (2000x1000) is downscaled <= 1600px and stored via putAsset
        val bmp = Bitmap.createBitmap(2000, 1000, Bitmap.Config.ARGB_8888)
        val pngBytes = ByteArrayOutputStream().use { out ->
            bmp.compress(Bitmap.CompressFormat.PNG, 100, out)
            out.toByteArray()
        }
        bmp.recycle()

        val imageResult = vm.attachImageBytes(pngBytes, "image/png", CardEditorField.Front)
        assertTrue(imageResult.isSuccess)
        val hash = imageResult.getOrThrow()
        assertNotNull(engine.getAsset(hash))
        assertTrue(vm.uiState.value.front.contains("![](asset:$hash)"))
        assertTrue(vm.uiState.value.hasUnsavedChanges)

        // Request dismiss triggers confirmation because draft is dirty
        var dismissed = false
        vm.requestDismiss { dismissed = true }
        assertFalse(dismissed)
        assertTrue(vm.uiState.value.showDiscardConfirm)

        // Confirm discard sweeps the newly uploaded orphan draft asset
        vm.confirmDiscard { dismissed = true }
        advanceUntilIdle()
        assertTrue(dismissed)
        assertEquals(1, engine.sweepOrphanAssetsCalls)
        assertEquals(0uL, engine.getStorageSummary().assetCount)
    }

    @Test
    fun createQuickDeckFormatsNestedDeckToastWithDeckTreeBuilderDisplayPath() = runTest(testDispatcher) {
        val engine = FakeRemEngine()
        val vm = CardEditorViewModel(
            savedStateHandle = SavedStateHandle(),
            engine = engine,
            syncCoordinator = NoOpSyncCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            appPreferences = InMemoryAppPreferencesStore(),
            ioDispatcher = testDispatcher,
        )
        advanceUntilIdle()

        vm.createQuickDeck("  Medicine :: Anatomy  ")
        advanceUntilIdle()

        assertEquals("Created deck \"Medicine / Anatomy\"", vm.uiState.value.toastMessage)
        assertEquals("Medicine :: Anatomy", vm.uiState.value.selectedDeck?.name)
    }
}
