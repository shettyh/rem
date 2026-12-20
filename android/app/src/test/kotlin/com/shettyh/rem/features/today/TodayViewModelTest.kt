package com.shettyh.rem.features.today

import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.contracts.SyncUiState
import com.shettyh.rem.ffi.AccountProfileModel
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.GradeModel
import com.shettyh.rem.ffi.RemEngineException
import com.shettyh.rem.ffi.SyncModeModel
import com.shettyh.rem.ffi.SyncReportModel
import com.shettyh.rem.ffi.SyncStatusModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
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
class TodayViewModelTest {

    private val testDispatcher = StandardTestDispatcher()

    @Before
    fun setUp() {
        Dispatchers.setMain(testDispatcher)
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    private class RecordingSyncCoordinator(signedIn: Boolean) : SyncCoordinator {
        private val _state = MutableStateFlow(
            SyncUiState(
                status = SyncStatusModel(
                    mode = if (signedIn) SyncModeModel.Cloud else SyncModeModel.Local,
                    signedIn = signedIn,
                    serverUrl = if (signedIn) "https://rem-sync.shettyh.fyi" else null,
                    defaultServerUrl = "https://rem-sync.shettyh.fyi",
                    accountId = if (signedIn) "usr_1" else null,
                    email = if (signedIn) "user@example.com" else null,
                    provider = if (signedIn) "google" else null,
                    pendingOutboxCount = 0uL,
                    lastSeq = 1uL,
                ),
            ),
        )
        override val state: StateFlow<SyncUiState> = _state.asStateFlow()

        private val _dataVersion = MutableStateFlow(0L)
        override val dataVersion: StateFlow<Long> = _dataVersion.asStateFlow()

        val syncReasons = mutableListOf<String>()
        var nextSyncResult: Result<SyncReportModel> = Result.success(
            SyncReportModel(0u, 1u, 0u, 0u, 0u, 2uL),
        )

        override suspend fun refreshStatus() = Unit
        override suspend fun syncNow(reason: String): Result<SyncReportModel> {
            syncReasons.add(reason)
            return nextSyncResult
        }

        override fun scheduleDebouncedSync(reason: String) = Unit
        override suspend fun refreshAccount(): Result<AccountProfileModel> =
            Result.failure(IllegalStateException("unused"))

        override suspend fun startTrial(): Result<AccountProfileModel> =
            Result.failure(IllegalStateException("unused"))

        override suspend fun signOut(): Result<Unit> = Result.success(Unit)
        override suspend fun deleteCloudAccount(): Result<Unit> = Result.success(Unit)
        override fun notifyLocalMutation() {
            _dataVersion.value += 1L
        }
    }

    @Test
    fun loadsTodaySummaryMetricsAndReactsToMutations() = runTest {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        val deck = engine.createDeck("Biology", "#1e9b5e", "🧬", now)
        engine.createCardOrCloze(deck.id, "Q1", "A1", listOf("cell"), now)
        engine.createCardOrCloze(deck.id, "Q2", "A2", emptyList(), now)

        val sync = RecordingSyncCoordinator(signedIn = false)
        val widgets = NoOpWidgetRefreshTrigger()
        val vm = TodayViewModel(engine, sync, widgets, clock = { now })
        advanceUntilIdle()

        val summary = vm.uiState.value.summary
        assertNotNull(summary)
        assertEquals(2u, summary!!.totalDue)
        assertEquals(2u, summary.newDue)
        assertEquals(0u, summary.reviewDue)
        assertTrue(summary.estimatedMinutes >= 1u)
        assertEquals(0u, summary.reviewedToday)
        assertNull(summary.recallTodayPercent)
        assertEquals(0u, summary.currentStreakDays)
        assertEquals(1, summary.decks.size)

        // Grade one card via engine and emit a dataVersion bump
        val session = engine.startStudySession(deck.id, nowMs = now)
        session.reveal(now)
        session.grade(GradeModel.Good, now)
        session.close()
        sync.notifyLocalMutation()
        advanceUntilIdle()

        val refreshed = vm.uiState.value.summary!!
        assertEquals(1u, refreshed.totalDue)
        assertEquals(1u, refreshed.reviewedToday)
        assertEquals(100u, refreshed.recallTodayPercent)
        assertEquals(1u, refreshed.currentStreakDays)
    }

    @Test
    fun pullToRefreshTriggersSyncWhenSignedInAndSkipsWhenLocal() = runTest {
        val now = 1_700_000_000_000L
        val engine = FakeRemEngine()
        engine.createDeck("Math", "#5a47e8", "📐", now)

        val signedInSync = RecordingSyncCoordinator(signedIn = true)
        val widgets = NoOpWidgetRefreshTrigger()
        val vmSignedIn = TodayViewModel(engine, signedInSync, widgets, clock = { now })
        advanceUntilIdle()

        vmSignedIn.pullToRefresh()
        advanceUntilIdle()

        assertEquals(listOf("pull_to_refresh"), signedInSync.syncReasons)
        assertFalse(vmSignedIn.uiState.value.isRefreshing)
        assertEquals(1, widgets.refreshCount)

        val localSync = RecordingSyncCoordinator(signedIn = false)
        val vmLocal = TodayViewModel(engine, localSync, widgets, clock = { now })
        advanceUntilIdle()

        vmLocal.pullToRefresh()
        advanceUntilIdle()

        assertTrue(localSync.syncReasons.isEmpty())
        assertEquals(2, widgets.refreshCount)
    }

    @Test
    fun surfacesAndClearsLoadErrors() = runTest {
        val engine = FakeRemEngine().apply {
            nextError = RemEngineException.Storage("Database busy")
        }
        val sync = RecordingSyncCoordinator(signedIn = false)
        val vm = TodayViewModel(engine, sync, NoOpWidgetRefreshTrigger())
        advanceUntilIdle()

        assertEquals("Database busy", vm.uiState.value.errorMessage)
        vm.clearError()
        assertNull(vm.uiState.value.errorMessage)
    }

    @Test
    fun togglesDeckTreeCollapseState() = runTest {
        val engine = FakeRemEngine()
        val sync = RecordingSyncCoordinator(signedIn = false)
        val vm = TodayViewModel(engine, sync, NoOpWidgetRefreshTrigger(), autoLoad = false)

        assertTrue(vm.uiState.value.collapsedPaths.isEmpty())
        vm.toggleCollapse("Languages")
        assertEquals(setOf("Languages"), vm.uiState.value.collapsedPaths)
        vm.toggleCollapse("Languages")
        assertTrue(vm.uiState.value.collapsedPaths.isEmpty())
    }
}
