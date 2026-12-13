package com.shettyh.rem.features.settings

import com.shettyh.rem.billing.GooglePlayBillingManager
import com.shettyh.rem.billing.PlayBillingGateway
import com.shettyh.rem.billing.PlayProductQueryResult
import com.shettyh.rem.billing.PlayPurchaseFlowResult
import com.shettyh.rem.billing.PlayPurchaseRecord
import com.shettyh.rem.billing.PlayPurchasesQueryResult
import com.shettyh.rem.contracts.BillingProductInfo
import com.shettyh.rem.contracts.InMemoryAppPreferencesStore
import com.shettyh.rem.contracts.NoOpReminderCoordinator
import com.shettyh.rem.ffi.AccountProfileModel
import com.shettyh.rem.ffi.AuthProvidersModel
import com.shettyh.rem.ffi.EntitlementInfoModel
import com.shettyh.rem.ffi.EntitlementStateModel
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.PendingOAuthState
import com.shettyh.rem.ffi.PendingOAuthStore
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.sync.OAuthManager
import com.shettyh.rem.sync.SyncController
import com.shettyh.rem.ui.theme.AppAppearance
import com.shettyh.rem.ui.theme.CardTextSize
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class SettingsViewModelTest {

    private val testDispatcher = StandardTestDispatcher()

    @Before
    fun setUp() {
        Dispatchers.setMain(testDispatcher)
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    private class InMemoryPendingStore : PendingOAuthStore {
        private var current: PendingOAuthState? = null
        override fun savePendingOAuth(pending: PendingOAuthState) {
            current = pending
        }

        override fun loadPendingOAuth(nowMs: Long): PendingOAuthState? = current
        override fun clearPendingOAuth() {
            current = null
        }
    }

    private class FakeGateway : PlayBillingGateway {
        var productQueryCount: Int = 0
            private set

        override fun setExternalPurchasesListener(listener: ((List<PlayPurchaseRecord>) -> Unit)?) = Unit

        override suspend fun querySubscriptionProduct(
            productId: String,
            basePlanId: String,
        ): PlayProductQueryResult {
            productQueryCount += 1
            return PlayProductQueryResult(
                isAvailable = true,
                product = BillingProductInfo(
                    productId = productId,
                    basePlanId = basePlanId,
                    formattedPrice = "$4.99",
                    billingPeriodLabel = "year",
                    offerToken = "offer_yearly_token",
                ),
            )
        }

        override suspend fun launchSubscriptionBillingFlow(
            activity: android.app.Activity,
            productId: String,
            basePlanId: String,
            offerToken: String,
            obfuscatedAccountId: String,
        ): PlayPurchaseFlowResult = PlayPurchaseFlowResult.Cancelled

        override suspend fun querySubscriptionPurchases(): PlayPurchasesQueryResult =
            PlayPurchasesQueryResult(isSuccess = true, purchases = emptyList())

        override fun endConnection() = Unit
    }

    private class CustomAccountEngine(
        val delegate: FakeRemEngine = FakeRemEngine(),
        var accountOverride: AccountProfileModel? = null,
        var providersOverride: AuthProvidersModel? = null,
    ) : RemEngine by delegate {
        override suspend fun fetchAccount(nowMs: Long): AccountProfileModel =
            accountOverride ?: delegate.fetchAccount(nowMs)

        override suspend fun fetchAuthProviders(serverUrl: String): AuthProvidersModel =
            providersOverride ?: delegate.fetchAuthProviders(serverUrl)
    }

    private fun buildSubject(
        engine: RemEngine,
        testScope: TestScope,
    ): Triple<SettingsViewModel, InMemoryAppPreferencesStore, NoOpReminderCoordinator> {
        val prefs = InMemoryAppPreferencesStore()
        val reminders = NoOpReminderCoordinator()
        val syncController = SyncController(engine = engine, scope = testScope)
        val billingManager = GooglePlayBillingManager(
            engine = engine,
            gateway = FakeGateway(),
            syncController = syncController,
            scope = testScope,
        )
        val oauthManager = OAuthManager(
            engine = engine,
            pendingOAuthStore = InMemoryPendingStore(),
            syncController = syncController,
            scope = testScope,
        )
        val vm = SettingsViewModel(
            engine = engine,
            appPreferences = prefs,
            syncCoordinator = syncController,
            billingCoordinator = billingManager,
            reminderCoordinator = reminders,
            oauthManager = oauthManager,
        )
        return Triple(vm, prefs, reminders)
    }

    @Test
    fun appearanceCardTextSizeAndRemindersUpdateStores() = runTest(testDispatcher) {
        val engine = FakeRemEngine()
        val (vm, prefs, reminders) = buildSubject(engine, this)
        advanceUntilIdle()

        vm.setAppearance(AppAppearance.Dark)
        vm.setCardTextSize(CardTextSize.Large)
        vm.setRemindersEnabled(true)
        vm.setReminderTime(hour = 20, minute = 15)
        advanceUntilIdle()

        assertEquals(AppAppearance.Dark, prefs.preferences.value.appearance)
        assertEquals(CardTextSize.Large, prefs.preferences.value.cardTextSize)
        assertTrue(reminders.preferences.value.enabled)
        assertEquals(20, reminders.preferences.value.hour)
        assertEquals(15, reminders.preferences.value.minute)

        // Denied permission resets reminders cleanly without crashing.
        vm.onNotificationPermissionResult(granted = false)
        advanceUntilIdle()
        assertFalse(reminders.preferences.value.enabled)
        assertTrue(vm.uiState.value.notificationPermissionDenied)
    }

    @Test
    fun storageSummaryLoadsAndOrphanSweepCleansUnusedAssets() = runTest(testDispatcher) {
        val engine = FakeRemEngine()
        val deck = engine.createDeck("Biology", "#5a47e8", null)
        val usedHash = engine.putAsset(byteArrayOf(1, 2, 3, 4), "image/png")
        engine.putAsset(byteArrayOf(5, 6, 7, 8, 9), "image/png") // orphan
        engine.createCardOrCloze(deck.id, "![cell](asset:$usedHash)", "Cell diagram", emptyList())

        val (vm, _, _) = buildSubject(engine, this)
        advanceUntilIdle()

        assertEquals(2uL, vm.uiState.value.storageSummary?.assetCount)
        assertEquals(1u, vm.uiState.value.storageSummary?.totalDecks)
        assertEquals(1u, vm.uiState.value.storageSummary?.totalCards)

        vm.sweepOrphanAssets()
        advanceUntilIdle()

        assertEquals(1uL, vm.uiState.value.storageSummary?.assetCount)
        assertEquals(4uL, vm.uiState.value.storageSummary?.assetBytes)
    }

    @Test
    fun devTokenSignInSignOutAndDoubleConfirmationDeleteCloudAccount() = runTest(testDispatcher) {
        val engine = CustomAccountEngine(
            providersOverride = AuthProvidersModel(
                google = false,
                apple = false,
                devToken = true,
                subscriptionRequired = false,
                upgradeUrl = null,
            ),
        )
        val (vm, _, _) = buildSubject(engine, this)
        advanceUntilIdle()

        assertTrue(vm.uiState.value.oauthState.providers?.devToken == true)
        vm.setUseCustomServer(true)
        vm.updateCustomServerUrl("https://sync.example.com")
        vm.updateDevTokenInput("secret-dev-token")
        vm.connectWithDevToken()
        advanceUntilIdle()

        assertTrue(vm.uiState.value.isSignedIn)
        assertEquals("", vm.uiState.value.devTokenInput)

        // Double confirmation gate for Delete Cloud Account
        vm.startDeleteCloudAccount()
        assertEquals(DeleteAccountStep.Warning, vm.uiState.value.deleteAccountStep)
        assertFalse(vm.uiState.value.canConfirmAccountDeletion)

        vm.advanceDeleteCloudAccountToConfirm()
        assertEquals(DeleteAccountStep.ConfirmPhrase, vm.uiState.value.deleteAccountStep)
        vm.updateDeleteConfirmInput("wrong")
        assertFalse(vm.uiState.value.canConfirmAccountDeletion)

        vm.updateDeleteConfirmInput("DELETE")
        assertTrue(vm.uiState.value.canConfirmAccountDeletion)

        vm.confirmDeleteCloudAccount()
        advanceUntilIdle()

        assertFalse(vm.uiState.value.isSignedIn)
        assertEquals(DeleteAccountStep.None, vm.uiState.value.deleteAccountStep)
    }

    @Test
    fun playPaymentsPolicyShowsPlainExternalNoticeForPolarAndAppleAndManageForGooglePlay() = runTest(testDispatcher) {
        val engine = CustomAccountEngine()
        engine.connectDevToken("https://rem-sync.shettyh.fyi", "tok", resetExistingBinding = false)

        // 1. Polar active subscription -> plain "Managed on web", no Google Play purchase/manage button
        engine.accountOverride = AccountProfileModel(
            id = "usr_polar",
            email = "web@example.com",
            providers = listOf("google"),
            authMethod = "oauth",
            syncEnabled = true,
            entitlement = EntitlementInfoModel(
                state = EntitlementStateModel.Active,
                syncEnabled = true,
                provider = "polar",
                plan = "yearly",
                expiresAt = 1_900_000_000_000L,
                cancelAtPeriodEnd = false,
                canStartTrial = false,
                trialDays = 30u,
                priceDisplay = "$4.99/year",
                canSubscribePolar = true, // Must be ignored on Android
                canManageBilling = true, // Must be ignored on Android for Polar
            ),
        )

        val (vm, _, _) = buildSubject(engine, this)
        advanceUntilIdle()

        assertEquals("Managed on web", vm.uiState.value.externalBillingNotice)
        assertEquals("Web", vm.uiState.value.providerDisplayLabel)
        assertFalse(vm.uiState.value.canManageInGooglePlay)
        assertFalse(vm.uiState.value.canPurchaseInGooglePlay)

        // 2. Apple active subscription -> plain "Managed on Apple"
        engine.accountOverride = engine.accountOverride!!.copy(
            entitlement = engine.accountOverride!!.entitlement!!.copy(provider = "apple"),
        )
        vm.refreshAccountAndBilling()
        advanceUntilIdle()
        assertEquals("Managed on Apple", vm.uiState.value.externalBillingNotice)
        assertEquals("Apple App Store", vm.uiState.value.providerDisplayLabel)
        assertFalse(vm.uiState.value.canManageInGooglePlay)

        // 3. Google Play active subscription -> manage in Google Play enabled, no external notice
        engine.accountOverride = engine.accountOverride!!.copy(
            entitlement = engine.accountOverride!!.entitlement!!.copy(provider = "google_play"),
        )
        vm.refreshAccountAndBilling()
        advanceUntilIdle()
        assertNull(vm.uiState.value.externalBillingNotice)
        assertEquals("Google Play", vm.uiState.value.providerDisplayLabel)
        assertTrue(vm.uiState.value.canManageInGooglePlay)
        assertFalse(vm.uiState.value.canPurchaseInGooglePlay)

        // 4. Expired / None -> trial + Google Play purchase available
        engine.accountOverride = engine.accountOverride!!.copy(
            syncEnabled = false,
            entitlement = engine.accountOverride!!.entitlement!!.copy(
                state = EntitlementStateModel.None,
                syncEnabled = false,
                provider = null,
                canStartTrial = true,
            ),
        )
        vm.refreshAccountAndBilling()
        advanceUntilIdle()
        assertTrue(vm.uiState.value.canStartTrial)
        assertTrue(vm.uiState.value.canPurchaseInGooglePlay)
        assertFalse(vm.uiState.value.canManageInGooglePlay)
    }

    @Test
    fun formatsBytesAndReminderTimeCleanly() {
        assertEquals("512 B", SettingsViewModel.formatBytes(512uL))
        assertEquals("2.0 KB", SettingsViewModel.formatBytes(2048uL))
        assertEquals("1.5 MB", SettingsViewModel.formatBytes((1536L * 1024L).toULong()))
        assertEquals("12:05 AM", SettingsViewModel.formatReminderTime(0, 5))
        assertEquals("9:00 AM", SettingsViewModel.formatReminderTime(9, 0))
        assertEquals("12:30 PM", SettingsViewModel.formatReminderTime(12, 30))
        assertEquals("8:15 PM", SettingsViewModel.formatReminderTime(20, 15))
    }

    @Test
    fun oauthSignInTransitionRefreshesPlayBillingProducts() = runTest(testDispatcher) {
        val engine = FakeRemEngine()
        val prefs = InMemoryAppPreferencesStore()
        val reminders = NoOpReminderCoordinator()
        val syncController = SyncController(engine = engine, scope = this)
        val gateway = FakeGateway()
        val billingManager = GooglePlayBillingManager(
            engine = engine,
            gateway = gateway,
            syncController = syncController,
            scope = this,
        )
        val oauthManager = OAuthManager(
            engine = engine,
            pendingOAuthStore = InMemoryPendingStore(),
            syncController = syncController,
            scope = this,
        )
        val vm = SettingsViewModel(
            engine = engine,
            appPreferences = prefs,
            syncCoordinator = syncController,
            billingCoordinator = billingManager,
            reminderCoordinator = reminders,
            oauthManager = oauthManager,
        )
        advanceUntilIdle()

        assertFalse(vm.uiState.value.isSignedIn)
        assertEquals(0, gateway.productQueryCount)

        // Simulate external OAuth sign-in completing while SettingsScreen is open.
        engine.connectDevToken("https://rem-sync.shettyh.fyi", "oauth_tok", resetExistingBinding = false)
        syncController.refreshStatus()
        advanceUntilIdle()

        assertTrue(vm.uiState.value.isSignedIn)
        assertTrue(gateway.productQueryCount >= 1)
        assertEquals("$4.99", vm.uiState.value.billingState.product?.formattedPrice)
    }
}
