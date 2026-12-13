package com.shettyh.rem.features.review

import androidx.lifecycle.SavedStateHandle
import com.shettyh.rem.contracts.NoOpSyncCoordinator
import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.ffi.CustomStudyModeModel
import com.shettyh.rem.ffi.DeckSettingsPatch
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.GradeModel
import com.shettyh.rem.ffi.InsertionOrderModel
import com.shettyh.rem.ffi.LeechActionModel
import com.shettyh.rem.ffi.LeechNoticeModel
import com.shettyh.rem.ui.navigation.RemRoutes
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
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
class ReviewViewModelTest {

    private val testDispatcher = StandardTestDispatcher()

    @Before
    fun setUp() {
        Dispatchers.setMain(testDispatcher)
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    private suspend fun seedDeckWithCards(
        engine: FakeRemEngine,
        now: Long,
        showTimer: Boolean = false,
        count: Int = 3,
    ): String {
        val deck = engine.createDeck("Physics", "#5a47e8", "⚛️", now)
        if (showTimer) {
            engine.updateDeck(
                id = deck.id,
                name = null,
                color = null,
                icon = null,
                settings = DeckSettingsPatch(
                    newPerDay = 20u,
                    maxReviews = 200u,
                    learnSteps = "1m 10m",
                    insertionOrder = InsertionOrderModel.Sequential,
                    relearnSteps = "10m",
                    minimumInterval = 1u,
                    leechThreshold = 8u,
                    leechAction = LeechActionModel.Tag,
                    buryRelated = true,
                    showTimer = true,
                    desiredRetention = 0.90,
                    maximumInterval = 36500u,
                ),
                nowMs = now,
            )
        }
        repeat(count) { idx ->
            engine.createCardOrCloze(
                deckId = deck.id,
                front = "Question ${idx + 1}",
                back = "Answer ${idx + 1}",
                tags = listOf("physics"),
                nowMs = now,
            )
        }
        return deck.id
    }

    @Test
    fun persistsLaunchParamsInSavedStateHandleAndCompletesRevealGradeUndoFlow() = runTest {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val deckId = seedDeckWithCards(engine, now, count = 2)

        val handle = SavedStateHandle(
            mapOf(
                RemRoutes.REVIEW_ARG_DECK_ID to deckId,
            ),
        )
        val sync = NoOpSyncCoordinator()
        val widgets = NoOpWidgetRefreshTrigger()
        val vm = ReviewViewModel(handle, engine, sync, widgets, clock = { now })
        advanceUntilIdle()

        assertEquals(deckId, vm.uiState.value.deckId)
        assertEquals("Question 1", vm.uiState.value.view?.current?.front)
        assertFalse(vm.uiState.value.view?.revealed ?: true)

        // Reveal & grade Good
        vm.reveal()
        advanceUntilIdle()
        assertTrue(vm.uiState.value.view?.revealed == true)
        assertNotNull(vm.uiState.value.view?.intervals)

        vm.grade(GradeModel.Good)
        advanceUntilIdle()
        assertEquals(1u, vm.uiState.value.sessionPassedCount)
        assertEquals(1u, vm.uiState.value.view?.reviewed)
        assertEquals("Question 2", vm.uiState.value.view?.current?.front)
        assertTrue(vm.uiState.value.view?.canUndo == true)

        // Atomic Undo restores Question 1 and decrements pass count
        vm.undoLastGrade()
        advanceUntilIdle()
        assertEquals(0u, vm.uiState.value.sessionPassedCount)
        assertEquals(0u, vm.uiState.value.view?.reviewed)
        assertEquals("Question 1", vm.uiState.value.view?.current?.front)
        assertEquals("Restored previous card", vm.uiState.value.toast?.message)

        // Grade both cards to finish session
        vm.grade(GradeModel.Again)
        advanceUntilIdle()
        assertEquals(0u, vm.uiState.value.sessionPassedCount)

        vm.reveal()
        advanceUntilIdle()
        vm.grade(GradeModel.Easy)
        advanceUntilIdle()

        assertNull(vm.uiState.value.view?.current)
        assertEquals(2u, vm.uiState.value.view?.reviewed)
        assertEquals(1u, vm.uiState.value.sessionPassedCount)
        assertNotNull(vm.uiState.value.sessionFinishedAtMs)
        assertTrue(widgets.refreshCount >= 3)
    }

    @Test
    fun handlesConflictCardIdWithoutIncrementingPassCount() = runTest {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val deckId = seedDeckWithCards(engine, now, count = 2)
        val firstCardId = engine.listCards(deckId).first().id

        val vm = ReviewViewModel(
            savedStateHandle = SavedStateHandle(mapOf(RemRoutes.REVIEW_ARG_DECK_ID to deckId)),
            engine = engine,
            syncCoordinator = NoOpSyncCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            clock = { now },
        )
        advanceUntilIdle()

        vm.reveal()
        advanceUntilIdle()

        engine.nextGradeConflictCardId = firstCardId
        vm.grade(GradeModel.Good)
        advanceUntilIdle()

        assertEquals(0u, vm.uiState.value.sessionPassedCount)
        assertEquals("Skipped card edited elsewhere", vm.uiState.value.toast?.message)
        assertEquals("Question 2", vm.uiState.value.view?.current?.front)
    }

    @Test
    fun surfacesAndDismissesLeechNoticeBanner() = runTest {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val deckId = seedDeckWithCards(engine, now, count = 2)

        val vm = ReviewViewModel(
            savedStateHandle = SavedStateHandle(mapOf(RemRoutes.REVIEW_ARG_DECK_ID to deckId)),
            engine = engine,
            syncCoordinator = NoOpSyncCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            clock = { now },
        )
        advanceUntilIdle()

        vm.reveal()
        advanceUntilIdle()

        engine.nextGradeLeechNotice = LeechNoticeModel.Suspended
        vm.grade(GradeModel.Again)
        advanceUntilIdle()

        assertEquals(LeechNoticeModel.Suspended, vm.uiState.value.activeLeechNotice)

        vm.dismissLeechNotice()
        assertNull(vm.uiState.value.activeLeechNotice)
    }

    @Test
    fun suspendsAndReloadsEditedCard() = runTest {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val deckId = seedDeckWithCards(engine, now, count = 2)

        val vm = ReviewViewModel(
            savedStateHandle = SavedStateHandle(mapOf(RemRoutes.REVIEW_ARG_DECK_ID to deckId)),
            engine = engine,
            syncCoordinator = NoOpSyncCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            clock = { now },
        )
        advanceUntilIdle()

        // Edit first card in engine and reload
        val first = vm.uiState.value.view!!.current!!
        engine.updateCard(first.id, null, "Updated Question 1", null, null, null, now + 500)
        vm.reloadCurrent()
        advanceUntilIdle()
        assertEquals("Updated Question 1", vm.uiState.value.view?.current?.front)

        // Suspend first card -> advances to Question 2
        vm.suspendCurrent()
        advanceUntilIdle()
        assertEquals("Card suspended", vm.uiState.value.toast?.message)
        assertEquals("Question 2", vm.uiState.value.view?.current?.front)
        assertTrue(engine.getCard(first.id)!!.suspended)
    }

    @Test
    fun elapsedTimerPausesOnLifecyclePauseAndOverlaysAndResetsOnNextCard() = runTest {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val deckId = seedDeckWithCards(engine, now, showTimer = true, count = 2)

        val vm = ReviewViewModel(
            savedStateHandle = SavedStateHandle(mapOf(RemRoutes.REVIEW_ARG_DECK_ID to deckId)),
            engine = engine,
            syncCoordinator = NoOpSyncCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            clock = { now },
        )
        runCurrent()

        assertTrue(vm.uiState.value.view?.showTimer == true)
        assertEquals(0, vm.uiState.value.cardElapsedSeconds)

        advanceTimeBy(3_100L)
        runCurrent()
        assertEquals(3, vm.uiState.value.cardElapsedSeconds)

        // Pause via ON_PAUSE lifecycle
        vm.setLifecyclePaused(true)
        advanceTimeBy(5_000L)
        runCurrent()
        assertEquals(3, vm.uiState.value.cardElapsedSeconds)

        // Resume -> continues from 3
        vm.setLifecyclePaused(false)
        advanceTimeBy(2_100L)
        runCurrent()
        assertEquals(5, vm.uiState.value.cardElapsedSeconds)

        // Pause via Card Info overlay
        vm.setShowCardInfo(true)
        advanceTimeBy(4_000L)
        runCurrent()
        assertEquals(5, vm.uiState.value.cardElapsedSeconds)
        vm.setShowCardInfo(false)

        // Pause via Lightbox overlay
        vm.openLightbox("abc123", null, false)
        advanceTimeBy(4_000L)
        runCurrent()
        assertEquals(5, vm.uiState.value.cardElapsedSeconds)
        vm.closeLightbox()

        // Reveal stops timer at 5s
        vm.reveal()
        runCurrent()
        advanceTimeBy(3_000L)
        runCurrent()
        assertEquals(5, vm.uiState.value.cardElapsedSeconds)

        // Grading moves to next card and resets timer to 0
        vm.grade(GradeModel.Good)
        runCurrent()
        assertEquals(0, vm.uiState.value.cardElapsedSeconds)
        advanceTimeBy(1_100L)
        runCurrent()
        assertEquals(1, vm.uiState.value.cardElapsedSeconds)

        // Clean up running timer loop before runTest finishes
        vm.setLifecyclePaused(true)
    }

    @Test
    fun previewNewModeAdvancesWithoutRecordingReviews() = runTest {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val deckId = seedDeckWithCards(engine, now, count = 2)

        val handle = SavedStateHandle(
            mapOf(
                RemRoutes.REVIEW_ARG_DECK_ID to deckId,
                RemRoutes.REVIEW_ARG_CUSTOM_MODE to CustomStudyModeModel.PreviewNew.name,
                RemRoutes.REVIEW_ARG_CUSTOM_VALUE to 5,
            ),
        )
        val vm = ReviewViewModel(
            savedStateHandle = handle,
            engine = engine,
            syncCoordinator = NoOpSyncCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            clock = { now },
        )
        advanceUntilIdle()

        assertEquals(CustomStudyModeModel.PreviewNew, vm.uiState.value.customMode)
        assertEquals(5u, vm.uiState.value.customValue)
        assertTrue(vm.uiState.value.view?.preview == true)

        vm.reveal()
        advanceUntilIdle()
        vm.advancePreview()
        advanceUntilIdle()
        assertEquals("Question 2", vm.uiState.value.view?.current?.front)

        vm.reveal()
        advanceUntilIdle()
        vm.advancePreview()
        advanceUntilIdle()

        assertNull(vm.uiState.value.view?.current)
        assertEquals(0u, vm.uiState.value.view?.reviewed)
        assertNotNull(vm.uiState.value.sessionFinishedAtMs)
    }

    @Test
    fun buildsExpectedReviewEyebrowsAndTabularTimerStrings() = runTest {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val deck = engine.createDeck("Anatomy", null, null, now)
        val basic = engine.createCardOrCloze(deck.id, "Femur location?", "Thigh", emptyList(), now).first()
        val cloze = engine.createCardOrCloze(deck.id, "{{c1::Aorta}} and {{c2::Vena cava}}", "", emptyList(), now)
        val assetHash = "b".repeat(64)
        val occlusion = engine.createCardOrCloze(
            deck.id,
            """
            ```rem-occlusion
            {"v":1,"image":"asset:$assetHash","mode":"hide-all","masks":[{"id":1,"type":"rect","x":0.1,"y":0.1,"w":0.2,"h":0.2}]}
            ```
            """.trimIndent(),
            "",
            emptyList(),
            now,
        ).first()

        assertEquals("QUESTION · NEW", buildReviewEyebrowSpec(basic).fullText)
        assertEquals("QUESTION · LEARNING", buildReviewEyebrowSpec(basic.copy(state = 1u)).fullText)
        assertEquals("QUESTION · LEARNING", buildReviewEyebrowSpec(basic.copy(state = 3u)).fullText)
        assertEquals("QUESTION", buildReviewEyebrowSpec(basic.copy(state = 2u)).fullText)
        assertEquals("CLOZE · c2 · NEW", buildReviewEyebrowSpec(cloze[1]).fullText)
        assertEquals("IMAGE OCCLUSION · #1 · NEW", buildReviewEyebrowSpec(occlusion).fullText)

        assertEquals("0:00", formatElapsedTimer(0))
        assertEquals("0:05", formatElapsedTimer(5))
        assertEquals("1:05", formatElapsedTimer(65))
    }
}
