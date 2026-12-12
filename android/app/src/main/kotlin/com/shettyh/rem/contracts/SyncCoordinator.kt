package com.shettyh.rem.contracts

import com.shettyh.rem.ffi.AccountProfileModel
import com.shettyh.rem.ffi.SyncReportModel
import com.shettyh.rem.ffi.SyncStatusModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class AccountMismatchInfo(
    val boundServerUrl: String,
    val boundAccountId: String,
    val incomingServerUrl: String,
    val incomingAccountId: String,
)

data class SyncUiState(
    val status: SyncStatusModel? = null,
    val account: AccountProfileModel? = null,
    val isSyncing: Boolean = false,
    val isOffline: Boolean = false,
    val lastSyncedAtMs: Long? = null,
    val lastError: String? = null,
    val subscriptionRequired: Boolean = false,
    val pendingAccountMismatch: AccountMismatchInfo? = null,
)

interface SyncCoordinator {
    val state: StateFlow<SyncUiState>

    /**
     * Monotonically incremented whenever a sync applies remote ops or local data mutates,
     * allowing Today, Decks, and Stats screens to refresh cleanly.
     */
    val dataVersion: StateFlow<Long>

    suspend fun refreshStatus()
    suspend fun syncNow(reason: String = "manual"): Result<SyncReportModel>
    fun scheduleDebouncedSync(reason: String = "mutation")
    suspend fun refreshAccount(): Result<AccountProfileModel>
    suspend fun startTrial(): Result<AccountProfileModel>
    suspend fun signOut(): Result<Unit>
    suspend fun deleteCloudAccount(): Result<Unit>
    fun notifyLocalMutation()
}

class NoOpSyncCoordinator : SyncCoordinator {
    private val _state = MutableStateFlow(SyncUiState())
    override val state: StateFlow<SyncUiState> = _state.asStateFlow()

    private val _dataVersion = MutableStateFlow(0L)
    override val dataVersion: StateFlow<Long> = _dataVersion.asStateFlow()

    override suspend fun refreshStatus() = Unit

    override suspend fun syncNow(reason: String): Result<SyncReportModel> =
        Result.success(SyncReportModel(0u, 0u, 0u, 0u, 0u, 0uL))

    override fun scheduleDebouncedSync(reason: String) = Unit

    override suspend fun refreshAccount(): Result<AccountProfileModel> =
        Result.failure(IllegalStateException("Sync unavailable"))

    override suspend fun startTrial(): Result<AccountProfileModel> =
        Result.failure(IllegalStateException("Sync unavailable"))

    override suspend fun signOut(): Result<Unit> = Result.success(Unit)

    override suspend fun deleteCloudAccount(): Result<Unit> = Result.success(Unit)

    override fun notifyLocalMutation() {
        _dataVersion.value += 1L
    }
}
