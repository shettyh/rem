package com.shettyh.rem.sync

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.ffi.AccountProfileModel
import com.shettyh.rem.ffi.EntitlementInfoModel
import com.shettyh.rem.ffi.EntitlementStateModel
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.RemEngineException
import com.shettyh.rem.ffi.SyncModeModel
import com.shettyh.rem.ffi.SyncReportModel
import com.shettyh.rem.ffi.SyncStatusModel
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class SyncControllerTest {

    private class TestLifecycleOwner : LifecycleOwner {
        val registry = LifecycleRegistry(this)
        override val lifecycle: Lifecycle get() = registry
    }

    private fun signedInEngine(lastSeq: ULong = 5uL): FakeRemEngine = FakeRemEngine().apply {
        syncState = SyncStatusModel(
            mode = SyncModeModel.Cloud,
            signedIn = true,
            serverUrl = "https://rem-sync.shettyh.fyi",
            defaultServerUrl = "https://rem-sync.shettyh.fyi",
            accountId = "usr_test123",
            email = "test@example.com",
            provider = "google",
            pendingOutboxCount = 2uL,
            lastSeq = lastSeq,
        )
        accountProfile = AccountProfileModel(
            id = "usr_test123",
            email = "test@example.com",
            providers = listOf("google"),
            authMethod = "google",
            syncEnabled = true,
            entitlement = EntitlementInfoModel(
                state = EntitlementStateModel.Active,
                syncEnabled = true,
                provider = "google_play",
                plan = "yearly",
                expiresAt = 2_000_000_000_000L,
                cancelAtPeriodEnd = false,
                canStartTrial = false,
                trialDays = 30u,
                priceDisplay = "$4.99/year",
                canSubscribePolar = false,
                canManageBilling = true,
            ),
        )
    }

    @Test
    fun foregroundSyncAndPoke_triggersOnlyWhenPokeSeqExceedsLocalSeq() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val engine = signedInEngine(lastSeq = 5uL)
        engine.nextSyncReport = SyncReportModel(0u, 1u, 2u, 2u, 0u, 6uL)

        var capturedOnPoke: ((ULong) -> Unit)? = null
        val pokeBlocker = CompletableDeferred<SyncPokeClient.DisconnectOutcome>()
        val pokeClient = SyncPokeClient(
            scope = scope,
            sleepHandler = {},
            connectionHandler = SyncPokeClient.ConnectionHandler { _, onOpen, onPoke ->
                onOpen()
                capturedOnPoke = onPoke
                pokeBlocker.await()
            },
        )
        val widgets = NoOpWidgetRefreshTrigger()
        val controller = SyncController(
            engine = engine,
            pokeClient = pokeClient,
            widgetRefreshTrigger = widgets,
            scope = scope,
            clock = { 1_700_000_000_000L },
        )

        val owner = TestLifecycleOwner()
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_CREATE)
        controller.attachToLifecycle(owner.lifecycle)

        // Foreground ON_START -> refreshes status, runs foreground sync, connects poke socket.
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)
        scope.advanceUntilIdle()

        assertEquals(1, engine.syncNowCalls)
        assertEquals(6uL, controller.state.value.status?.lastSeq)
        assertEquals(1L, controller.dataVersion.value)
        assertEquals(1, widgets.refreshCount)
        assertTrue(pokeClient.isConnected.value)
        assertNotNull(capturedOnPoke)

        // Stale poke (seq == 6) -> ignored, no sync.
        capturedOnPoke!!.invoke(6uL)
        scope.advanceUntilIdle()
        assertEquals(1, engine.syncNowCalls)

        // Newer poke (seq == 9 > 6) -> triggers sync!
        engine.nextSyncReport = SyncReportModel(0u, 0u, 3u, 3u, 0u, 9uL)
        capturedOnPoke!!.invoke(9uL)
        scope.advanceUntilIdle()
        assertEquals(2, engine.syncNowCalls)
        assertEquals(9uL, controller.state.value.status?.lastSeq)
        assertEquals(2L, controller.dataVersion.value)

        // Background ON_STOP -> disconnects poke socket immediately.
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_STOP)
        scope.advanceUntilIdle()
        assertFalse(pokeClient.isConnected.value)

        controller.detachFromLifecycle()
    }

    @Test
    fun debouncedMutationSync_coalescesRapidMutationsIntoSingleSync() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val engine = signedInEngine()
        val widgets = NoOpWidgetRefreshTrigger()
        val pokeClient = SyncPokeClient(
            scope = scope,
            sleepHandler = {},
            connectionHandler = SyncPokeClient.ConnectionHandler { _, _, _ ->
                CompletableDeferred<SyncPokeClient.DisconnectOutcome>().await()
            },
        )
        val controller = SyncController(
            engine = engine,
            pokeClient = pokeClient,
            widgetRefreshTrigger = widgets,
            scope = scope,
            debounceDelayMs = 1_500L,
        )
        controller.refreshStatus()

        controller.notifyLocalMutation()
        scope.advanceTimeBy(500L)
        controller.notifyLocalMutation()
        scope.advanceTimeBy(500L)
        controller.notifyLocalMutation()

        // Debounce timer keeps resetting -> no sync yet.
        assertEquals(0, engine.syncNowCalls)
        assertEquals(3L, controller.dataVersion.value)
        assertEquals(3, widgets.refreshCount)

        // Advance past debounce delay -> exactly one sync runs.
        scope.advanceTimeBy(1_600L)
        scope.advanceUntilIdle()
        assertEquals(1, engine.syncNowCalls)

        pokeClient.stop()
    }

    @Test
    fun subscriptionRequiredAndStartTrial_updatesStateAndResumesSync() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val engine = signedInEngine()
        val pokeClient = SyncPokeClient(
            scope = scope,
            sleepHandler = {},
            connectionHandler = SyncPokeClient.ConnectionHandler { _, _, _ ->
                CompletableDeferred<SyncPokeClient.DisconnectOutcome>().await()
            },
        )
        val controller = SyncController(
            engine = engine,
            pokeClient = pokeClient,
            scope = scope,
        )
        controller.refreshStatus()

        engine.nextError = RemEngineException.SubscriptionRequired(
            message = "Subscription required",
            upgradeUrl = "https://rem-sync.shettyh.fyi/premium",
        )
        val result = controller.syncNow("manual")
        assertTrue(result.isFailure)
        assertTrue(controller.state.value.subscriptionRequired)
        assertNull(controller.state.value.lastError) // Never leaks Polar upgradeUrl into error text.
        assertFalse(pokeClient.isRunning)

        // Starting trial clears subscriptionRequired and syncs immediately.
        val trialResult = controller.startTrial()
        assertTrue(trialResult.isSuccess)
        assertFalse(controller.state.value.subscriptionRequired)
        assertEquals(EntitlementStateModel.Trialing, controller.state.value.account?.entitlement?.state)
        assertEquals(1, engine.syncNowCalls)

        pokeClient.stop()
    }

    @Test
    fun networkFailureSetsOfflineAndSignOutClearsStateAndNotifiesListener() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val engine = signedInEngine()
        var signedOutNotified = 0
        val pokeClient = SyncPokeClient(
            scope = scope,
            sleepHandler = {},
            connectionHandler = SyncPokeClient.ConnectionHandler { _, _, _ ->
                CompletableDeferred<SyncPokeClient.DisconnectOutcome>().await()
            },
        )
        val controller = SyncController(
            engine = engine,
            pokeClient = pokeClient,
            scope = scope,
            onSignedOutCallback = { signedOutNotified++ },
        )
        controller.refreshStatus()

        engine.nextError = RemEngineException.Network("Offline")
        val failed = controller.syncNow("manual")
        assertTrue(failed.isFailure)
        assertTrue(controller.state.value.isOffline)
        assertEquals("Offline", controller.state.value.lastError)

        val signOutResult = controller.signOut()
        assertTrue(signOutResult.isSuccess)
        assertEquals(1, signedOutNotified)
        assertNull(controller.state.value.account)
        assertFalse(controller.state.value.status?.signedIn ?: true)
        assertFalse(pokeClient.isRunning)
    }
}
