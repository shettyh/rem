package com.shettyh.rem.features.settings

import android.app.Activity
import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.shettyh.rem.billing.GooglePlayBillingManager
import com.shettyh.rem.contracts.AppPreferences
import com.shettyh.rem.contracts.AppPreferencesStore
import com.shettyh.rem.contracts.BillingCoordinator
import com.shettyh.rem.contracts.BillingUiState
import com.shettyh.rem.contracts.RemAppServices
import com.shettyh.rem.contracts.ReminderCoordinator
import com.shettyh.rem.contracts.ReminderPreferences
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.contracts.SyncUiState
import com.shettyh.rem.ffi.AccountProfileModel
import com.shettyh.rem.ffi.EntitlementInfoModel
import com.shettyh.rem.ffi.OAuthProviderModel
import com.shettyh.rem.ffi.PendingOAuthState
import com.shettyh.rem.ffi.PendingOAuthStore
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ffi.StorageSummaryModel
import com.shettyh.rem.sync.OAuthManager
import com.shettyh.rem.sync.OAuthUiState
import com.shettyh.rem.sync.SyncController
import com.shettyh.rem.ui.theme.AppAppearance
import com.shettyh.rem.ui.theme.CardTextSize
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.util.Locale

data class SettingsMessageEvent(
    val text: String,
    val isError: Boolean = false,
)

enum class DeleteAccountStep {
    None,
    Warning,
    ConfirmPhrase,
}

data class SettingsUiState(
    val preferences: AppPreferences = AppPreferences(),
    val reminderPreferences: ReminderPreferences = ReminderPreferences(),
    val syncState: SyncUiState = SyncUiState(),
    val oauthState: OAuthUiState = OAuthUiState(),
    val billingState: BillingUiState = BillingUiState(),
    val storageSummary: StorageSummaryModel? = null,
    val isLoadingStorage: Boolean = true,
    val isSweepingOrphans: Boolean = false,
    val customServerUrlInput: String = "",
    val useCustomServer: Boolean = false,
    val devTokenInput: String = "",
    val isStartingTrial: Boolean = false,
    val isRestoringPurchases: Boolean = false,
    val isSigningOut: Boolean = false,
    val isDeletingAccount: Boolean = false,
    val deleteAccountStep: DeleteAccountStep = DeleteAccountStep.None,
    val deleteConfirmInput: String = "",
    val showSignOutDialog: Boolean = false,
    val notificationPermissionDenied: Boolean = false,
) {
    val isSignedIn: Boolean
        get() = syncState.status?.signedIn == true

    val entitlement: EntitlementInfoModel?
        get() = syncState.account?.entitlement

    val providerDisplayLabel: String?
        get() = GooglePlayBillingManager.providerDisplayLabel(entitlement?.provider)

    /**
     * Play Payments policy compliant plain status notice for web/Apple plans
     * (`"Managed on web"` / `"Managed on Apple"`), never surfacing Polar URLs.
     */
    val externalBillingNotice: String?
        get() = GooglePlayBillingManager.externalBillingNotice(entitlement)

    val canManageInGooglePlay: Boolean
        get() = GooglePlayBillingManager.canManageInGooglePlay(entitlement)

    val canPurchaseInGooglePlay: Boolean
        get() = isSignedIn && GooglePlayBillingManager.canPurchaseInGooglePlay(entitlement)

    val canStartTrial: Boolean
        get() = isSignedIn && entitlement?.canStartTrial == true

    val canConfirmAccountDeletion: Boolean
        get() = deleteConfirmInput.trim().equals(DELETE_CONFIRM_KEYWORD, ignoreCase = true) &&
            !isDeletingAccount

    companion object {
        const val DELETE_CONFIRM_KEYWORD = "DELETE"
    }
}

class SettingsViewModel(
    private val engine: RemEngine,
    private val appPreferences: AppPreferencesStore,
    private val syncCoordinator: SyncCoordinator,
    private val billingCoordinator: BillingCoordinator,
    private val reminderCoordinator: ReminderCoordinator,
    private val oauthManager: OAuthManager,
) : ViewModel() {

    private val _uiState = MutableStateFlow(SettingsUiState())
    val uiState: StateFlow<SettingsUiState> = _uiState.asStateFlow()

    private val _events = MutableSharedFlow<SettingsMessageEvent>(extraBufferCapacity = 16)
    val events: SharedFlow<SettingsMessageEvent> = _events.asSharedFlow()

    init {
        observeCoordinatorFlows()
        initializeSettings()
    }

    private fun observeCoordinatorFlows() {
        var wasSignedIn = syncCoordinator.state.value.status?.signedIn == true
        viewModelScope.launch {
            combine(
                appPreferences.preferences,
                reminderCoordinator.preferences,
                syncCoordinator.state,
                oauthManager.state,
                billingCoordinator.state,
            ) { prefs, reminderPrefs, syncState, oauthState, billingState ->
                CoordinatorSnapshot(
                    preferences = prefs,
                    reminderPreferences = reminderPrefs,
                    syncState = syncState,
                    oauthState = oauthState,
                    billingState = billingState,
                )
            }.collect { snap ->
                val isNowSignedIn = snap.syncState.status?.signedIn == true
                val transitionedToSignedIn = !wasSignedIn && isNowSignedIn
                wasSignedIn = isNowSignedIn
                _uiState.update { current ->
                    val defaultUrl = snap.oauthState.defaultServerUrl
                    val seededCustomUrl = if (current.customServerUrlInput.isBlank()) {
                        snap.syncState.status?.serverUrl
                            ?.takeIf { it.isNotBlank() && it != defaultUrl }
                            ?: snap.oauthState.serverUrl
                            ?: defaultUrl
                    } else {
                        current.customServerUrlInput
                    }
                    current.copy(
                        preferences = snap.preferences,
                        reminderPreferences = snap.reminderPreferences,
                        syncState = snap.syncState,
                        oauthState = snap.oauthState,
                        billingState = snap.billingState,
                        customServerUrlInput = seededCustomUrl,
                    )
                }
                if (transitionedToSignedIn) {
                    launch { runCatching { billingCoordinator.refreshProducts() } }
                }
            }
        }

        viewModelScope.launch {
            syncCoordinator.dataVersion.collect {
                refreshStorageSummary()
            }
        }
    }

    private fun initializeSettings() {
        viewModelScope.launch {
            refreshStorageSummary()
            runCatching { syncCoordinator.refreshStatus() }
            val defaultUrl = runCatching { oauthManager.loadDefaultServerUrl() }.getOrDefault("")
            val status = syncCoordinator.state.value.status
            if (status?.signedIn == true) {
                runCatching { syncCoordinator.refreshAccount() }
                runCatching { billingCoordinator.refreshProducts() }
            } else {
                val activeUrl = status?.serverUrl?.takeIf { it.isNotBlank() } ?: defaultUrl
                if (activeUrl.isNotBlank()) {
                    _uiState.update {
                        it.copy(
                            customServerUrlInput = activeUrl,
                            useCustomServer = activeUrl != defaultUrl && defaultUrl.isNotBlank(),
                        )
                    }
                    runCatching { oauthManager.fetchAuthProviders(activeUrl) }
                }
            }
        }
    }

    fun setAppearance(appearance: AppAppearance) {
        viewModelScope.launch {
            appPreferences.setAppearance(appearance)
        }
    }

    fun setCardTextSize(size: CardTextSize) {
        viewModelScope.launch {
            appPreferences.setCardTextSize(size)
        }
    }

    fun setUseCustomServer(enabled: Boolean) {
        _uiState.update { current ->
            val defaultUrl = current.oauthState.defaultServerUrl
            current.copy(
                useCustomServer = enabled,
                customServerUrlInput = if (!enabled && defaultUrl.isNotBlank()) {
                    defaultUrl
                } else {
                    current.customServerUrlInput
                },
            )
        }
        if (!enabled) {
            val defaultUrl = _uiState.value.oauthState.defaultServerUrl
            if (defaultUrl.isNotBlank()) {
                checkServerProviders(defaultUrl)
            }
        }
    }

    fun updateCustomServerUrl(url: String) {
        _uiState.update { it.copy(customServerUrlInput = url) }
    }

    fun updateDevTokenInput(token: String) {
        _uiState.update { it.copy(devTokenInput = token) }
    }

    fun checkServerProviders(overrideUrl: String? = null) {
        val target = overrideUrl ?: activeServerUrl()
        viewModelScope.launch {
            oauthManager.fetchAuthProviders(target).onFailure { err ->
                emitMessage(err.message ?: "Could not reach sync server.", isError = true)
            }
        }
    }

    fun signInWithOAuth(context: Context, provider: OAuthProviderModel) {
        val target = activeServerUrl()
        viewModelScope.launch {
            oauthManager.beginOAuth(
                context = context,
                provider = provider,
                customServerUrl = target,
            ).onFailure { err ->
                emitMessage(err.message ?: "Failed to start sign-in.", isError = true)
            }
        }
    }

    fun connectWithDevToken() {
        val token = _uiState.value.devTokenInput
        val target = activeServerUrl()
        viewModelScope.launch {
            oauthManager.connectDevToken(
                token = token,
                customServerUrl = target,
            ).onSuccess {
                _uiState.update { it.copy(devTokenInput = "") }
                runCatching { billingCoordinator.refreshProducts() }
                emitMessage("Connected to sync server")
            }.onFailure { err ->
                // AccountMismatch is surfaced via dialog; avoid duplicate error toast.
                if (_uiState.value.oauthState.pendingAccountSwitch == null) {
                    emitMessage(err.message ?: "Failed to connect with token.", isError = true)
                }
            }
        }
    }

    fun confirmAccountSwitch(context: Context) {
        viewModelScope.launch {
            oauthManager.confirmAccountSwitch(context)
                .onSuccess {
                    if (syncCoordinator.state.value.status?.signedIn == true) {
                        _uiState.update { it.copy(devTokenInput = "") }
                        runCatching { billingCoordinator.refreshProducts() }
                        emitMessage("Switched cloud account")
                    }
                }
                .onFailure { err ->
                    emitMessage(err.message ?: "Could not switch account.", isError = true)
                }
        }
    }

    fun dismissAccountSwitch() {
        oauthManager.dismissAccountSwitch()
    }

    fun syncNow() {
        viewModelScope.launch {
            syncCoordinator.syncNow(reason = "manual")
                .onSuccess { report ->
                    val summary = if (report.appliedOps > 0u || report.pushedOps > 0u) {
                        "Synced (${report.pushedOps} pushed, ${report.appliedOps} applied)"
                    } else {
                        "Already up to date"
                    }
                    emitMessage(summary)
                }
                .onFailure { err ->
                    if (!syncCoordinator.state.value.subscriptionRequired) {
                        emitMessage(err.message ?: "Sync failed", isError = true)
                    }
                }
        }
    }

    fun refreshAccountAndBilling() {
        viewModelScope.launch {
            syncCoordinator.refreshAccount()
            billingCoordinator.refreshProducts()
        }
    }

    fun startFreeTrial() {
        if (_uiState.value.isStartingTrial) return
        viewModelScope.launch {
            _uiState.update { it.copy(isStartingTrial = true) }
            try {
                syncCoordinator.startTrial()
                    .onSuccess {
                        emitMessage("30-day free trial activated")
                    }
                    .onFailure { err ->
                        emitMessage(err.message ?: "Could not start free trial.", isError = true)
                    }
            } finally {
                _uiState.update { it.copy(isStartingTrial = false) }
            }
        }
    }

    fun launchGooglePlayPurchase(activity: Activity) {
        val accountId = _uiState.value.syncState.account?.id
            ?: _uiState.value.syncState.status?.accountId
        if (accountId.isNullOrBlank()) {
            emitMessage("Sign in before subscribing.", isError = true)
            return
        }
        viewModelScope.launch {
            billingCoordinator.launchSubscriptionPurchase(activity, accountId)
                .onSuccess { profile ->
                    if (profile != null) {
                        emitMessage("rem Premium is active")
                    } else if (_uiState.value.billingState.isPendingPurchase) {
                        emitMessage("Purchase pending confirmation from Google Play")
                    }
                }
                .onFailure { err ->
                    emitMessage(err.message ?: "Google Play purchase failed.", isError = true)
                }
        }
    }

    fun restoreGooglePlayPurchases() {
        if (_uiState.value.isRestoringPurchases) return
        viewModelScope.launch {
            _uiState.update { it.copy(isRestoringPurchases = true) }
            try {
                billingCoordinator.restorePurchases(forceVerify = true)
                    .onSuccess { profile ->
                        if (profile != null) {
                            emitMessage("Google Play subscription restored")
                        } else {
                            emitMessage("No active Google Play purchases found")
                        }
                    }
                    .onFailure { err ->
                        emitMessage(err.message ?: "Could not restore purchases.", isError = true)
                    }
            } finally {
                _uiState.update { it.copy(isRestoringPurchases = false) }
            }
        }
    }

    fun openManageGooglePlaySubscriptions(context: Context) {
        val opened = GooglePlayBillingManager.openManageSubscriptions(context)
        if (!opened) {
            emitMessage("Could not open Google Play subscriptions.", isError = true)
        }
    }

    fun refreshStorageSummary() {
        viewModelScope.launch {
            _uiState.update { it.copy(isLoadingStorage = it.storageSummary == null) }
            try {
                val summary = engine.getStorageSummary()
                _uiState.update {
                    it.copy(
                        storageSummary = summary,
                        isLoadingStorage = false,
                    )
                }
            } catch (ce: CancellationException) {
                throw ce
            } catch (_: Throwable) {
                _uiState.update { it.copy(isLoadingStorage = false) }
            }
        }
    }

    fun sweepOrphanAssets() {
        if (_uiState.value.isSweepingOrphans) return
        viewModelScope.launch {
            _uiState.update { it.copy(isSweepingOrphans = true) }
            try {
                val swept = engine.sweepOrphanAssets()
                val updated = engine.getStorageSummary()
                _uiState.update {
                    it.copy(
                        storageSummary = updated,
                        isSweepingOrphans = false,
                    )
                }
                val msg = if (swept == 0u) {
                    "No unused media files found"
                } else {
                    "Removed $swept unused media ${if (swept == 1u) "file" else "files"}"
                }
                emitMessage(msg)
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: Throwable) {
                _uiState.update { it.copy(isSweepingOrphans = false) }
                emitMessage(e.message ?: "Failed to clean up media.", isError = true)
            }
        }
    }

    fun setRemindersEnabled(enabled: Boolean) {
        viewModelScope.launch {
            if (enabled) {
                _uiState.update { it.copy(notificationPermissionDenied = false) }
            }
            reminderCoordinator.setEnabled(enabled)
        }
    }

    fun onNotificationPermissionResult(granted: Boolean) {
        if (granted) {
            _uiState.update { it.copy(notificationPermissionDenied = false) }
            setRemindersEnabled(true)
        } else {
            _uiState.update { it.copy(notificationPermissionDenied = true) }
            setRemindersEnabled(false)
            emitMessage(
                "Notifications are disabled. Allow notifications in Android Settings to enable daily study reminders.",
                isError = true,
            )
        }
    }

    fun setReminderTime(hour: Int, minute: Int) {
        viewModelScope.launch {
            reminderCoordinator.setTime(hour, minute)
        }
    }

    fun requestSignOut() {
        _uiState.update { it.copy(showSignOutDialog = true) }
    }

    fun dismissSignOut() {
        _uiState.update { it.copy(showSignOutDialog = false) }
    }

    fun confirmSignOut() {
        if (_uiState.value.isSigningOut) return
        _uiState.update { it.copy(showSignOutDialog = false, isSigningOut = true) }
        viewModelScope.launch {
            try {
                oauthManager.signOut()
                    .onSuccess {
                        emitMessage("Signed out. Your local decks remain on this device.")
                        val defaultUrl = oauthManager.loadDefaultServerUrl()
                        if (defaultUrl.isNotBlank()) {
                            oauthManager.fetchAuthProviders(defaultUrl)
                        }
                    }
                    .onFailure { err ->
                        emitMessage(err.message ?: "Sign out failed.", isError = true)
                    }
            } finally {
                _uiState.update { it.copy(isSigningOut = false) }
            }
        }
    }

    fun startDeleteCloudAccount() {
        _uiState.update {
            it.copy(
                deleteAccountStep = DeleteAccountStep.Warning,
                deleteConfirmInput = "",
            )
        }
    }

    fun advanceDeleteCloudAccountToConfirm() {
        _uiState.update {
            it.copy(
                deleteAccountStep = DeleteAccountStep.ConfirmPhrase,
                deleteConfirmInput = "",
            )
        }
    }

    fun updateDeleteConfirmInput(value: String) {
        _uiState.update { it.copy(deleteConfirmInput = value) }
    }

    fun dismissDeleteCloudAccount() {
        if (_uiState.value.isDeletingAccount) return
        _uiState.update {
            it.copy(
                deleteAccountStep = DeleteAccountStep.None,
                deleteConfirmInput = "",
            )
        }
    }

    fun confirmDeleteCloudAccount() {
        if (!_uiState.value.canConfirmAccountDeletion) return
        viewModelScope.launch {
            _uiState.update { it.copy(isDeletingAccount = true) }
            try {
                oauthManager.deleteCloudAccount()
                    .onSuccess {
                        _uiState.update {
                            it.copy(
                                deleteAccountStep = DeleteAccountStep.None,
                                deleteConfirmInput = "",
                            )
                        }
                        emitMessage("Cloud account permanently deleted. Local cards stay on this device.")
                    }
                    .onFailure { err ->
                        emitMessage(err.message ?: "Could not delete cloud account.", isError = true)
                    }
            } finally {
                _uiState.update { it.copy(isDeletingAccount = false) }
            }
        }
    }

    private fun activeServerUrl(): String {
        val state = _uiState.value
        return if (state.useCustomServer) {
            state.customServerUrlInput.trim()
        } else {
            state.oauthState.defaultServerUrl.ifBlank { state.customServerUrlInput.trim() }
        }
    }

    private fun emitMessage(text: String, isError: Boolean = false) {
        _events.tryEmit(SettingsMessageEvent(text = text, isError = isError))
    }

    private data class CoordinatorSnapshot(
        val preferences: AppPreferences,
        val reminderPreferences: ReminderPreferences,
        val syncState: SyncUiState,
        val oauthState: OAuthUiState,
        val billingState: BillingUiState,
    )

    companion object {
        fun formatBytes(bytes: ULong): String {
            val b = bytes.toDouble()
            return when {
                b < 1024.0 -> "${bytes} B"
                b < 1024.0 * 1024.0 -> String.format(Locale.US, "%.1f KB", b / 1024.0)
                b < 1024.0 * 1024.0 * 1024.0 -> String.format(Locale.US, "%.1f MB", b / (1024.0 * 1024.0))
                else -> String.format(Locale.US, "%.2f GB", b / (1024.0 * 1024.0 * 1024.0))
            }
        }

        fun formatReminderTime(hour: Int, minute: Int): String {
            val safeHour = hour.coerceIn(0, 23)
            val safeMinute = minute.coerceIn(0, 59)
            val amPm = if (safeHour < 12) "AM" else "PM"
            val hour12 = when {
                safeHour == 0 -> 12
                safeHour > 12 -> safeHour - 12
                else -> safeHour
            }
            return String.format(Locale.US, "%d:%02d %s", hour12, safeMinute, amPm)
        }

        fun fallbackOAuthManager(services: RemAppServices): OAuthManager = OAuthManager(
            engine = services.engine,
            pendingOAuthStore = EphemeralPendingOAuthStore(),
            syncController = services.syncCoordinator as? SyncController,
        )

        fun factory(
            services: RemAppServices,
            oauthManager: OAuthManager,
        ): ViewModelProvider.Factory = object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(modelClass: Class<T>): T {
                require(modelClass.isAssignableFrom(SettingsViewModel::class.java))
                return SettingsViewModel(
                    engine = services.engine,
                    appPreferences = services.appPreferences,
                    syncCoordinator = services.syncCoordinator,
                    billingCoordinator = services.billingCoordinator,
                    reminderCoordinator = services.reminderCoordinator,
                    oauthManager = oauthManager,
                ) as T
            }
        }
    }
}

private class EphemeralPendingOAuthStore : PendingOAuthStore {
    @Volatile
    private var state: PendingOAuthState? = null

    override fun savePendingOAuth(pending: PendingOAuthState) {
        state = pending
    }

    override fun loadPendingOAuth(nowMs: Long): PendingOAuthState? =
        state?.takeIf { nowMs < it.expiresAtMs }

    override fun clearPendingOAuth() {
        state = null
    }
}
