package com.shettyh.rem.sync

import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import com.shettyh.rem.contracts.AccountMismatchInfo
import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.contracts.SyncUiState
import com.shettyh.rem.contracts.WidgetRefreshTrigger
import com.shettyh.rem.ffi.AccountProfileModel
import com.shettyh.rem.ffi.EntitlementStateModel
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ffi.RemEngineException
import com.shettyh.rem.ffi.SyncReportModel
import com.shettyh.rem.ffi.SyncStatusModel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Production implementation of [SyncCoordinator] coordinating FFI sync, foreground-only
 * WebSocket pokes ([SyncPokeClient]), debounced post-mutation sync, and reactive UI state.
 */
class SyncController(
    private val engine: RemEngine,
    val pokeClient: SyncPokeClient = SyncPokeClient(),
    private val widgetRefreshTrigger: WidgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    private val clock: () -> Long = { System.currentTimeMillis() },
    private val debounceDelayMs: Long = DEFAULT_DEBOUNCE_DELAY_MS,
    private val onSignedOutCallback: (() -> Unit)? = null,
    private val onForegroundResumeCallback: (suspend () -> Unit)? = null,
) : SyncCoordinator, DefaultLifecycleObserver {

    private val _state = MutableStateFlow(SyncUiState())
    override val state: StateFlow<SyncUiState> = _state.asStateFlow()

    private val _dataVersion = MutableStateFlow(0L)
    override val dataVersion: StateFlow<Long> = _dataVersion.asStateFlow()

    val isPokeConnected: StateFlow<Boolean> = pokeClient.isConnected

    private val syncMutex = Mutex()
    private val resyncRequested = AtomicBoolean(false)
    private val debounceLock = Any()
    private var debounceJob: Job? = null
    private var attachedLifecycle: Lifecycle? = null

    @Volatile
    private var pokeConfigured: Boolean = false

    @Volatile
    private var onSignedOutListener: (() -> Unit)? = onSignedOutCallback

    @Volatile
    private var onForegroundResumeListener: (suspend () -> Unit)? = onForegroundResumeCallback

    fun setOnSignedOutListener(listener: (() -> Unit)?) {
        onSignedOutListener = listener
    }

    fun setOnForegroundResumeListener(listener: (suspend () -> Unit)?) {
        onForegroundResumeListener = listener
    }

    /**
     * Attach both [SyncController] and [SyncPokeClient] to `ProcessLifecycleOwner.get().lifecycle`
     * (or a test [Lifecycle]) so pokes connect strictly in foreground and foreground transitions
     * trigger status refresh + sync.
     */
    fun attachToLifecycle(lifecycle: Lifecycle) {
        attachedLifecycle?.removeObserver(this)
        attachedLifecycle = lifecycle
        pokeClient.attachToLifecycle(lifecycle)
        lifecycle.addObserver(this)
    }

    fun detachFromLifecycle() {
        attachedLifecycle?.removeObserver(this)
        attachedLifecycle = null
        pokeClient.detachFromLifecycle()
    }

    override fun onStart(owner: LifecycleOwner) {
        scope.launch {
            onAppForegrounded()
        }
    }

    override fun onStop(owner: LifecycleOwner) {
        // SyncPokeClient also observes the same lifecycle and closes the socket immediately.
        // Cancel any pending debounced sync job while backgrounded so we don't fire in background.
        cancelDebouncedSync()
    }

    /**
     * Run foreground sync flow: refresh sync status, ensure poke client is running, sync if
     * signed in, and run optional foreground resume hooks (e.g., Play Billing verification).
     */
    suspend fun onAppForegrounded() {
        refreshStatus()
        val currentStatus = _state.value.status
        if (currentStatus?.signedIn == true) {
            if (_state.value.account == null) {
                refreshAccount()
            }
            if (!_state.value.subscriptionRequired) {
                syncNow(reason = "foreground")
            }
            runCatching { onForegroundResumeListener?.invoke() }
        }
    }

    override suspend fun refreshStatus() {
        val status = try {
            engine.syncStatus()
        } catch (ce: CancellationException) {
            throw ce
        } catch (err: Throwable) {
            _state.update { it.copy(lastError = err.message ?: "Unable to read sync status") }
            return
        }

        _state.update { current ->
            current.copy(
                status = status,
                account = if (status.signedIn) current.account else null,
                subscriptionRequired = if (status.signedIn) current.subscriptionRequired else false,
            )
        }
        reconcilePokeClient(status, subscriptionRequired = _state.value.subscriptionRequired)
    }

    override suspend fun syncNow(reason: String): Result<SyncReportModel> {
        if (syncMutex.isLocked) {
            resyncRequested.set(true)
        }

        return syncMutex.withLock {
            var lastResult: Result<SyncReportModel>
            do {
                resyncRequested.set(false)
                lastResult = executeSingleSync()
            } while (resyncRequested.getAndSet(false) && lastResult.isSuccess)
            lastResult
        }
    }

    private suspend fun executeSingleSync(): Result<SyncReportModel> {
        val status = _state.value.status ?: runCatching { engine.syncStatus() }.getOrNull()
        if (status == null || !status.signedIn) {
            _state.update {
                it.copy(
                    status = status,
                    isSyncing = false,
                )
            }
            stopPokeClient()
            return Result.failure(RemEngineException.NotAuthenticated("Not signed in"))
        }

        _state.update {
            it.copy(
                status = status,
                isSyncing = true,
                lastError = null,
            )
        }

        return try {
            val report = engine.syncNow(clock())
            val updatedStatus = runCatching { engine.syncStatus() }.getOrDefault(
                status.copy(pendingOutboxCount = 0uL, lastSeq = report.latestSeq),
            )
            _state.update {
                it.copy(
                    status = updatedStatus,
                    isSyncing = false,
                    isOffline = false,
                    lastSyncedAtMs = clock(),
                    lastError = null,
                    subscriptionRequired = false,
                )
            }
            reconcilePokeClient(updatedStatus, subscriptionRequired = false)

            if (report.appliedOps > 0u || report.pulledOps > 0u) {
                _dataVersion.value += 1L
                widgetRefreshTrigger.requestRefreshAsync()
            }
            Result.success(report)
        } catch (ce: CancellationException) {
            _state.update { it.copy(isSyncing = false) }
            throw ce
        } catch (e: RemEngineException.SubscriptionRequired) {
            // Strictly ignore e.upgradeUrl on Android (Google Play Payments policy).
            _state.update {
                it.copy(
                    isSyncing = false,
                    isOffline = false,
                    subscriptionRequired = true,
                    lastError = null,
                )
            }
            stopPokeClient()
            Result.failure(e)
        } catch (e: RemEngineException.NotAuthenticated) {
            val refreshed = runCatching { engine.syncStatus() }.getOrNull()
            _state.update {
                it.copy(
                    status = refreshed ?: it.status,
                    isSyncing = false,
                    isOffline = false,
                    lastError = "Session expired. Please sign in again.",
                )
            }
            stopPokeClient()
            Result.failure(e)
        } catch (e: RemEngineException.Network) {
            _state.update {
                it.copy(
                    isSyncing = false,
                    isOffline = true,
                    lastError = e.message,
                )
            }
            Result.failure(e)
        } catch (e: Throwable) {
            _state.update {
                it.copy(
                    isSyncing = false,
                    lastError = e.message ?: "Sync failed",
                )
            }
            Result.failure(e)
        }
    }

    override fun scheduleDebouncedSync(reason: String) {
        synchronized(debounceLock) {
            debounceJob?.cancel()
            debounceJob = scope.launch {
                delay(debounceDelayMs)
                val status = _state.value.status ?: runCatching { engine.syncStatus() }.getOrNull()
                if (status?.signedIn == true && !_state.value.subscriptionRequired) {
                    syncNow(reason)
                }
            }
        }
    }

    private fun cancelDebouncedSync() {
        synchronized(debounceLock) {
            debounceJob?.cancel()
            debounceJob = null
        }
    }

    override suspend fun refreshAccount(): Result<AccountProfileModel> {
        return try {
            val profile = engine.fetchAccount(clock())
            applyAccountProfile(profile)
            Result.success(profile)
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Throwable) {
            if (e is RemEngineException.NotAuthenticated) {
                stopPokeClient()
            }
            Result.failure(e)
        }
    }

    /**
     * Called by [com.shettyh.rem.billing.GooglePlayBillingManager] after verifying a Play
     * subscription so sync status, poke client, and queued local mutations resume immediately.
     */
    fun onAccountProfileUpdated(profile: AccountProfileModel) {
        applyAccountProfile(profile)
        val status = _state.value.status
        if (profile.syncEnabled && status?.signedIn == true) {
            reconcilePokeClient(status, subscriptionRequired = false)
            scope.launch {
                syncNow(reason = "entitlement_updated")
            }
        }
    }

    private fun applyAccountProfile(profile: AccountProfileModel) {
        val entitlementState = profile.entitlement?.state
        val requiresSub = !profile.syncEnabled &&
            (entitlementState == EntitlementStateModel.None ||
                entitlementState == EntitlementStateModel.Expired ||
                entitlementState == EntitlementStateModel.PastDue)
        _state.update {
            it.copy(
                account = profile,
                subscriptionRequired = requiresSub,
            )
        }
    }

    override suspend fun startTrial(): Result<AccountProfileModel> {
        return try {
            val profile = engine.startTrial(clock())
            applyAccountProfile(profile)
            _state.update { it.copy(subscriptionRequired = false, lastError = null) }
            val status = _state.value.status ?: runCatching { engine.syncStatus() }.getOrNull()
            if (status?.signedIn == true) {
                reconcilePokeClient(status, subscriptionRequired = false)
                syncNow(reason = "trial_started")
            }
            Result.success(profile)
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Throwable) {
            _state.update { it.copy(lastError = e.message ?: "Failed to start trial") }
            Result.failure(e)
        }
    }

    /**
     * Called by [OAuthManager] after `finishOAuth` or `connectDevToken` succeeds.
     */
    suspend fun onSignedIn() {
        _state.update { it.copy(pendingAccountMismatch = null, lastError = null) }
        refreshStatus()
        refreshAccount()
        if (!_state.value.subscriptionRequired) {
            syncNow(reason = "sign_in")
        }
    }

    fun setPendingAccountMismatch(info: AccountMismatchInfo?) {
        _state.update { it.copy(pendingAccountMismatch = info) }
    }

    override suspend fun signOut(): Result<Unit> {
        cancelDebouncedSync()
        stopPokeClient()
        return try {
            engine.signOut(clock())
            val status = runCatching { engine.syncStatus() }.getOrNull()
            _state.update {
                SyncUiState(
                    status = status,
                    account = null,
                    isSyncing = false,
                    isOffline = false,
                    lastSyncedAtMs = null,
                    lastError = null,
                    subscriptionRequired = false,
                    pendingAccountMismatch = null,
                )
            }
            onSignedOutListener?.invoke()
            Result.success(Unit)
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Throwable) {
            _state.update { it.copy(lastError = e.message ?: "Sign out failed") }
            Result.failure(e)
        }
    }

    override suspend fun deleteCloudAccount(): Result<Unit> {
        cancelDebouncedSync()
        stopPokeClient()
        return try {
            engine.deleteCloudAccount(clock())
            val status = runCatching { engine.syncStatus() }.getOrNull()
            _state.update {
                SyncUiState(
                    status = status,
                    account = null,
                    isSyncing = false,
                    isOffline = false,
                    lastSyncedAtMs = null,
                    lastError = null,
                    subscriptionRequired = false,
                    pendingAccountMismatch = null,
                )
            }
            onSignedOutListener?.invoke()
            Result.success(Unit)
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Throwable) {
            _state.update { it.copy(lastError = e.message ?: "Failed to delete cloud account") }
            Result.failure(e)
        }
    }

    override fun notifyLocalMutation() {
        _dataVersion.value += 1L
        widgetRefreshTrigger.requestRefreshAsync()
        scope.launch {
            runCatching { engine.syncStatus() }.onSuccess { updated ->
                _state.update { it.copy(status = updated) }
            }
        }
        scheduleDebouncedSync(reason = "mutation")
    }

    private fun reconcilePokeClient(status: SyncStatusModel, subscriptionRequired: Boolean) {
        if (!status.signedIn || subscriptionRequired) {
            stopPokeClient()
            return
        }
        if (pokeConfigured) return
        pokeConfigured = true
        pokeClient.start(
            authProvider = { forceRefresh ->
                engine.preparePokeAuth(nowMs = clock(), forceRefresh = forceRefresh)
            },
            onPoke = { latestSeq ->
                val localLastSeq = _state.value.status?.lastSeq ?: 0uL
                if (SyncPokeClient.shouldTriggerSync(latestSeq, localLastSeq)) {
                    scope.launch {
                        syncNow(reason = "poke")
                    }
                }
            },
            onSubscriptionRequired = {
                pokeConfigured = false
                _state.update { it.copy(subscriptionRequired = true, lastError = null) }
                scope.launch { refreshAccount() }
            },
            onAccountClosed = {
                pokeConfigured = false
                _state.update {
                    it.copy(lastError = "Your cloud account is no longer active.")
                }
                scope.launch { refreshStatus() }
            },
            onAuthExpired = {
                pokeConfigured = false
                _state.update {
                    it.copy(lastError = "Session expired. Please sign in again.")
                }
                scope.launch { refreshStatus() }
            },
            onSessionRevoked = {
                scope.launch { refreshAccount() }
            },
        )
    }

    private fun stopPokeClient() {
        pokeConfigured = false
        pokeClient.stop()
    }

    companion object {
        const val DEFAULT_DEBOUNCE_DELAY_MS = 2_000L
    }
}
