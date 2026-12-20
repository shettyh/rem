package com.shettyh.rem.billing

import android.app.Activity
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import com.shettyh.rem.contracts.BillingCoordinator
import com.shettyh.rem.contracts.BillingProductInfo
import com.shettyh.rem.ffi.AccountProfileModel
import com.shettyh.rem.ffi.EntitlementInfoModel
import com.shettyh.rem.ffi.EntitlementStateModel
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.RemEngineException
import com.shettyh.rem.ffi.SyncModeModel
import com.shettyh.rem.ffi.SyncStatusModel
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class GooglePlayBillingManagerTest {

    private class TestLifecycleOwner : LifecycleOwner {
        val registry = LifecycleRegistry(this)
        override val lifecycle: Lifecycle get() = registry
    }

    private class FakePlayBillingGateway : PlayBillingGateway {
        data class LaunchCall(
            val productId: String,
            val basePlanId: String,
            val offerToken: String,
            val obfuscatedAccountId: String,
        )

        var productResult: PlayProductQueryResult = PlayProductQueryResult(
            isAvailable = true,
            product = BillingProductInfo(
                productId = BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY,
                basePlanId = BillingCoordinator.BASE_PLAN_YEARLY,
                formattedPrice = "$4.99",
                billingPeriodLabel = "year",
                offerToken = "offer_token_yearly_v1",
            ),
        )
        var launchResult: PlayPurchaseFlowResult = PlayPurchaseFlowResult.Cancelled
        var purchasesResult: PlayPurchasesQueryResult = PlayPurchasesQueryResult(
            isSuccess = true,
            purchases = emptyList(),
        )

        val launchCalls = mutableListOf<LaunchCall>()
        var queryPurchasesCount = 0
            private set

        private var externalListener: ((List<PlayPurchaseRecord>) -> Unit)? = null

        override fun setExternalPurchasesListener(listener: ((List<PlayPurchaseRecord>) -> Unit)?) {
            externalListener = listener
        }

        fun emitExternalPurchases(purchases: List<PlayPurchaseRecord>) {
            externalListener?.invoke(purchases)
        }

        override suspend fun querySubscriptionProduct(
            productId: String,
            basePlanId: String,
        ): PlayProductQueryResult = productResult

        override suspend fun launchSubscriptionBillingFlow(
            activity: Activity,
            productId: String,
            basePlanId: String,
            offerToken: String,
            obfuscatedAccountId: String,
        ): PlayPurchaseFlowResult {
            launchCalls.add(LaunchCall(productId, basePlanId, offerToken, obfuscatedAccountId))
            return launchResult
        }

        override suspend fun querySubscriptionPurchases(): PlayPurchasesQueryResult {
            queryPurchasesCount++
            return purchasesResult
        }

        override fun endConnection() = Unit
    }

    private fun makeAccount(
        accountId: String = "usr_alice_123",
        state: EntitlementStateModel = EntitlementStateModel.None,
        provider: String? = null,
        syncEnabled: Boolean = state == EntitlementStateModel.Active || state == EntitlementStateModel.Trialing,
    ): AccountProfileModel = AccountProfileModel(
        id = accountId,
        email = "alice@example.com",
        providers = listOf("google"),
        authMethod = "google",
        syncEnabled = syncEnabled,
        entitlement = EntitlementInfoModel(
            state = state,
            syncEnabled = syncEnabled,
            provider = provider,
            plan = if (provider != null) "yearly" else null,
            expiresAt = if (syncEnabled) 2_000_000_000_000L else null,
            cancelAtPeriodEnd = false,
            canStartTrial = state == EntitlementStateModel.None,
            trialDays = 30u,
            priceDisplay = "$4.99/year",
            canSubscribePolar = true, // Android MUST ignore this flag!
            canManageBilling = provider == "polar" || provider == "google_play",
        ),
    )

    private fun makeSignedInStatus(accountId: String = "usr_alice_123"): SyncStatusModel =
        SyncStatusModel(
            mode = SyncModeModel.Cloud,
            signedIn = true,
            serverUrl = "https://rem-sync.shettyh.fyi",
            defaultServerUrl = "https://rem-sync.shettyh.fyi",
            accountId = accountId,
            email = "alice@example.com",
            provider = "google",
            pendingOutboxCount = 0uL,
            lastSeq = 1uL,
        )

    @Test
    fun launchSubscriptionPurchase_passesExplicitOfferTokenAndObfuscatedAccountIdAndVerifies() =
        runTest {
            val engine = FakeRemEngine().apply {
                syncState = makeSignedInStatus("usr_alice_123")
                accountProfile = makeAccount("usr_alice_123", EntitlementStateModel.None)
            }
            val gateway = FakePlayBillingGateway().apply {
                launchResult = PlayPurchaseFlowResult.Purchases(
                    listOf(
                        PlayPurchaseRecord(
                            purchaseToken = "tok_new_purchase_1",
                            products = listOf(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                            purchaseState = PlayPurchaseState.Purchased,
                            isAcknowledged = false,
                            obfuscatedAccountId = "usr_alice_123",
                        ),
                    ),
                )
            }
            var verifiedCallbackProfile: AccountProfileModel? = null
            val manager = GooglePlayBillingManager(
                engine = engine,
                gateway = gateway,
                cachedAccountProvider = { engine.accountProfile },
                onAccountVerified = { verifiedCallbackProfile = it },
            )

            val activity = Robolectric.buildActivity(Activity::class.java).create().get()
            val result = manager.launchSubscriptionPurchase(activity, "usr_alice_123")

            assertTrue(result.isSuccess)
            assertEquals(1, gateway.launchCalls.size)
            assertEquals(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY, gateway.launchCalls[0].productId)
            assertEquals(BillingCoordinator.BASE_PLAN_YEARLY, gateway.launchCalls[0].basePlanId)
            assertEquals("offer_token_yearly_v1", gateway.launchCalls[0].offerToken)
            assertEquals("usr_alice_123", gateway.launchCalls[0].obfuscatedAccountId)

            assertEquals(
                listOf("tok_new_purchase_1" to BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                engine.verifyGooglePurchaseCalls,
            )
            assertNotNull(verifiedCallbackProfile)
            assertEquals("google_play", verifiedCallbackProfile!!.entitlement?.provider)
            assertFalse(manager.state.value.isPurchasing)
            assertFalse(manager.state.value.isPendingPurchase)
            assertNull(manager.state.value.lastError)
        }

    @Test
    fun pendingPurchase_setsPendingUiStateWithoutVerifyingOrErroring() = runTest {
        val engine = FakeRemEngine().apply {
            syncState = makeSignedInStatus("usr_alice_123")
            accountProfile = makeAccount("usr_alice_123", EntitlementStateModel.None)
        }
        val gateway = FakePlayBillingGateway().apply {
            launchResult = PlayPurchaseFlowResult.Purchases(
                listOf(
                    PlayPurchaseRecord(
                        purchaseToken = "tok_pending_1",
                        products = listOf(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                        purchaseState = PlayPurchaseState.Pending,
                        isAcknowledged = false,
                    ),
                ),
            )
        }
        val manager = GooglePlayBillingManager(
            engine = engine,
            gateway = gateway,
            cachedAccountProvider = { engine.accountProfile },
        )

        val activity = Robolectric.buildActivity(Activity::class.java).create().get()
        val result = manager.launchSubscriptionPurchase(activity, "usr_alice_123")

        assertTrue(result.isSuccess)
        assertNull(result.getOrNull())
        assertTrue(manager.state.value.isPendingPurchase)
        assertFalse(manager.state.value.isPurchasing)
        assertNull(manager.state.value.lastError)
        // Must NEVER call verify_google_purchase for PENDING purchases!
        assertTrue(engine.verifyGooglePurchaseCalls.isEmpty())
    }

    @Test
    fun gatedResumeVerification_skipsWhenSignedOutOrPendingOrAlreadyAcknowledgedActiveGooglePlay() =
        runTest {
            val engine = FakeRemEngine()
            val gateway = FakePlayBillingGateway()
            val manager = GooglePlayBillingManager(
                engine = engine,
                gateway = gateway,
                cachedAccountProvider = { engine.accountProfile },
            )

            // 1. Signed out -> must NOT query Play Billing or call server.
            gateway.purchasesResult = PlayPurchasesQueryResult(
                isSuccess = true,
                purchases = listOf(
                    PlayPurchaseRecord(
                        purchaseToken = "tok_1",
                        products = listOf(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                        purchaseState = PlayPurchaseState.Purchased,
                        isAcknowledged = false,
                    ),
                ),
            )
            manager.verifyUnacknowledgedOnForeground()
            assertEquals(0, gateway.queryPurchasesCount)
            assertTrue(engine.verifyGooglePurchaseCalls.isEmpty())

            // 2. Signed in, active Google Play, purchase already acknowledged -> SKIP server call!
            engine.syncState = makeSignedInStatus("usr_alice")
            engine.accountProfile = makeAccount(
                accountId = "usr_alice",
                state = EntitlementStateModel.Active,
                provider = "google_play",
                syncEnabled = true,
            )
            gateway.purchasesResult = PlayPurchasesQueryResult(
                isSuccess = true,
                purchases = listOf(
                    PlayPurchaseRecord(
                        purchaseToken = "tok_ack_active",
                        products = listOf(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                        purchaseState = PlayPurchaseState.Purchased,
                        isAcknowledged = true,
                    ),
                ),
            )
            manager.verifyUnacknowledgedOnForeground()
            assertEquals(1, gateway.queryPurchasesCount)
            assertTrue(engine.verifyGooglePurchaseCalls.isEmpty())

            // 3. Signed in, in-grace PastDue (syncEnabled = true) Google Play, already acknowledged -> SKIP!
            engine.accountProfile = makeAccount(
                accountId = "usr_alice",
                state = EntitlementStateModel.PastDue,
                provider = "google_play",
                syncEnabled = true,
            )
            manager.verifyUnacknowledgedOnForeground()
            assertTrue(engine.verifyGooglePurchaseCalls.isEmpty())

            // 4. Signed in, PENDING purchase -> sets pending banner, NEVER calls server!
            gateway.purchasesResult = PlayPurchasesQueryResult(
                isSuccess = true,
                purchases = listOf(
                    PlayPurchaseRecord(
                        purchaseToken = "tok_pending",
                        products = listOf(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                        purchaseState = PlayPurchaseState.Pending,
                        isAcknowledged = false,
                    ),
                ),
            )
            manager.verifyUnacknowledgedOnForeground()
            assertTrue(manager.state.value.isPendingPurchase)
            assertTrue(engine.verifyGooglePurchaseCalls.isEmpty())

            // 5. Signed in, active Google Play, but purchase NOT acknowledged yet -> MUST verify!
            engine.accountProfile = makeAccount(
                accountId = "usr_alice",
                state = EntitlementStateModel.Active,
                provider = "google_play",
                syncEnabled = true,
            )
            gateway.purchasesResult = PlayPurchasesQueryResult(
                isSuccess = true,
                purchases = listOf(
                    PlayPurchaseRecord(
                        purchaseToken = "tok_unack",
                        products = listOf(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                        purchaseState = PlayPurchaseState.Purchased,
                        isAcknowledged = false,
                    ),
                ),
            )
            manager.verifyUnacknowledgedOnForeground()
            assertEquals(1, engine.verifyGooglePurchaseCalls.size)
            assertEquals("tok_unack", engine.verifyGooglePurchaseCalls[0].first)
            assertFalse(manager.state.value.isPendingPurchase)

            // 6. Signed in, purchase acknowledged, but cached entitlement is Expired -> MUST verify!
            engine.accountProfile = makeAccount(
                accountId = "usr_alice",
                state = EntitlementStateModel.Expired,
                provider = "google_play",
                syncEnabled = false,
            )
            gateway.purchasesResult = PlayPurchasesQueryResult(
                isSuccess = true,
                purchases = listOf(
                    PlayPurchaseRecord(
                        purchaseToken = "tok_renewed",
                        products = listOf(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                        purchaseState = PlayPurchaseState.Purchased,
                        isAcknowledged = true,
                    ),
                ),
            )
            manager.verifyUnacknowledgedOnForeground()
            assertEquals(2, engine.verifyGooglePurchaseCalls.size)
            assertEquals("tok_renewed", engine.verifyGooglePurchaseCalls[1].first)
        }

    @Test
    fun terminalErrors400_403_409_memoizedPerAccountAndTokenAndBypassedByManualRestore() = runTest {
        val engine = FakeRemEngine().apply {
            syncState = makeSignedInStatus("usr_alice")
            accountProfile = makeAccount("usr_alice", EntitlementStateModel.None)
        }
        val gateway = FakePlayBillingGateway().apply {
            purchasesResult = PlayPurchasesQueryResult(
                isSuccess = true,
                purchases = listOf(
                    PlayPurchaseRecord(
                        purchaseToken = "tok_revoked_403",
                        products = listOf(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                        purchaseState = PlayPurchaseState.Purchased,
                        isAcknowledged = false,
                    ),
                ),
            )
        }
        val manager = GooglePlayBillingManager(
            engine = engine,
            gateway = gateway,
            cachedAccountProvider = { engine.accountProfile },
        )

        // Inject terminal 403 purchase_revoked
        engine.onVerifyGooglePurchase = { _, _ ->
            throw RemEngineException.Sync("sync server returned HTTP 403 [purchase_revoked]")
        }

        // First foreground check hits server and memoizes (usr_alice, tok_revoked_403)
        manager.verifyUnacknowledgedOnForeground()
        assertEquals(1, engine.verifyGooglePurchaseCalls.size)
        assertTrue(manager.isTerminalRejectedForSession("usr_alice", "tok_revoked_403"))

        // Second & third foreground checks for same (accountId, token) -> 0 additional server calls!
        manager.verifyUnacknowledgedOnForeground()
        manager.verifyUnacknowledgedOnForeground()
        assertEquals(1, engine.verifyGooglePurchaseCalls.size)

        // Switching to a different accountId -> NOT blocked by usr_alice's memoization!
        engine.syncState = makeSignedInStatus("usr_bob")
        engine.accountProfile = makeAccount("usr_bob", EntitlementStateModel.None)
        engine.onVerifyGooglePurchase = { _, _ ->
            throw RemEngineException.Sync("sync server returned HTTP 409 [google_purchase_already_linked]")
        }
        manager.verifyUnacknowledgedOnForeground()
        assertEquals(2, engine.verifyGooglePurchaseCalls.size)
        assertTrue(manager.isTerminalRejectedForSession("usr_bob", "tok_revoked_403"))

        // Subsequent foreground check for usr_bob -> skipped (memoized 409)
        manager.verifyUnacknowledgedOnForeground()
        assertEquals(2, engine.verifyGooglePurchaseCalls.size)

        // Manual "Restore purchases" (forceVerify = true) ALWAYS forces a live verification call!
        engine.onVerifyGooglePurchase = null // Now succeeds
        val restored = manager.restorePurchases(forceVerify = true)
        assertTrue(restored.isSuccess)
        assertEquals(3, engine.verifyGooglePurchaseCalls.size)
        assertFalse(manager.isTerminalRejectedForSession("usr_bob", "tok_revoked_403"))

        // HTTP 400 [subscription_expired] is also memoized per (accountId, token)
        engine.accountProfile = makeAccount("usr_bob", EntitlementStateModel.Expired)
        gateway.purchasesResult = PlayPurchasesQueryResult(
            isSuccess = true,
            purchases = listOf(
                PlayPurchaseRecord(
                    purchaseToken = "tok_expired_400",
                    products = listOf(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                    purchaseState = PlayPurchaseState.Purchased,
                    isAcknowledged = true,
                ),
            ),
        )
        engine.onVerifyGooglePurchase = { _, _ ->
            throw RemEngineException.Sync("sync server returned HTTP 400 [subscription_expired]")
        }
        manager.verifyUnacknowledgedOnForeground()
        manager.verifyUnacknowledgedOnForeground()
        assertEquals(4, engine.verifyGooglePurchaseCalls.size)
        assertTrue(manager.isTerminalRejectedForSession("usr_bob", "tok_expired_400"))

        // Clearing session memoization (on sign-out) purges cached rejections
        manager.clearSessionMemoization()
        assertFalse(manager.isTerminalRejectedForSession("usr_bob", "tok_expired_400"))
    }

    @Test
    fun itemAlreadyOwned_fallsBackToLiveRestoreAndExternalPendingClearanceVerifies() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val engine = FakeRemEngine().apply {
            syncState = makeSignedInStatus("usr_alice")
            accountProfile = makeAccount("usr_alice", EntitlementStateModel.None)
        }
        val gateway = FakePlayBillingGateway().apply {
            launchResult = PlayPurchaseFlowResult.AlreadyOwned
            purchasesResult = PlayPurchasesQueryResult(
                isSuccess = true,
                purchases = listOf(
                    PlayPurchaseRecord(
                        purchaseToken = "tok_already_owned",
                        products = listOf(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                        purchaseState = PlayPurchaseState.Purchased,
                        isAcknowledged = true,
                    ),
                ),
            )
        }
        val manager = GooglePlayBillingManager(
            engine = engine,
            gateway = gateway,
            cachedAccountProvider = { engine.accountProfile },
            scope = scope,
        )

        val activity = Robolectric.buildActivity(Activity::class.java).create().get()
        val result = manager.launchSubscriptionPurchase(activity, "usr_alice")
        assertTrue(result.isSuccess)
        assertEquals(1, engine.verifyGooglePurchaseCalls.size)
        assertEquals("tok_already_owned", engine.verifyGooglePurchaseCalls[0].first)

        // Asynchronous external update: PENDING -> PURCHASED
        gateway.emitExternalPurchases(
            listOf(
                PlayPurchaseRecord(
                    purchaseToken = "tok_async_pending",
                    products = listOf(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                    purchaseState = PlayPurchaseState.Pending,
                    isAcknowledged = false,
                ),
            ),
        )
        scope.advanceUntilIdle()
        assertTrue(manager.state.value.isPendingPurchase)
        assertEquals(1, engine.verifyGooglePurchaseCalls.size)

        gateway.emitExternalPurchases(
            listOf(
                PlayPurchaseRecord(
                    purchaseToken = "tok_async_pending",
                    products = listOf(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                    purchaseState = PlayPurchaseState.Purchased,
                    isAcknowledged = false,
                ),
            ),
        )
        scope.advanceUntilIdle()
        assertFalse(manager.state.value.isPendingPurchase)
        assertEquals(2, engine.verifyGooglePurchaseCalls.size)
        assertEquals("tok_async_pending", engine.verifyGooglePurchaseCalls[1].first)
    }

    @Test
    fun transientErrors500AndNetwork_areNotMemoizedAndRetryOnNextResume() = runTest {
        val engine = FakeRemEngine().apply {
            syncState = makeSignedInStatus("usr_alice")
            accountProfile = makeAccount("usr_alice", EntitlementStateModel.None)
        }
        val gateway = FakePlayBillingGateway().apply {
            purchasesResult = PlayPurchasesQueryResult(
                isSuccess = true,
                purchases = listOf(
                    PlayPurchaseRecord(
                        purchaseToken = "tok_transient",
                        products = listOf(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                        purchaseState = PlayPurchaseState.Purchased,
                        isAcknowledged = false,
                    ),
                ),
            )
        }
        val manager = GooglePlayBillingManager(
            engine = engine,
            gateway = gateway,
            cachedAccountProvider = { engine.accountProfile },
        )

        // 500 server error -> transient, must NOT memoize
        engine.onVerifyGooglePurchase = { _, _ ->
            throw RemEngineException.Sync("sync server returned HTTP 500 [internal_error]")
        }
        manager.verifyUnacknowledgedOnForeground()
        assertEquals(1, engine.verifyGooglePurchaseCalls.size)
        assertFalse(manager.isTerminalRejectedForSession("usr_alice", "tok_transient"))

        // Network error -> transient, must NOT memoize
        engine.onVerifyGooglePurchase = { _, _ ->
            throw RemEngineException.Network("Offline")
        }
        manager.verifyUnacknowledgedOnForeground()
        assertEquals(2, engine.verifyGooglePurchaseCalls.size)
        assertFalse(manager.isTerminalRejectedForSession("usr_alice", "tok_transient"))

        // 429 rate-limit -> transient, must NOT memoize
        engine.onVerifyGooglePurchase = { _, _ ->
            throw RemEngineException.Sync("sync server returned HTTP 429 [rate_limited]")
        }
        manager.verifyUnacknowledgedOnForeground()
        assertEquals(3, engine.verifyGooglePurchaseCalls.size)
        assertFalse(manager.isTerminalRejectedForSession("usr_alice", "tok_transient"))

        // Recovery succeeds on next resume
        engine.onVerifyGooglePurchase = null
        manager.verifyUnacknowledgedOnForeground()
        assertEquals(4, engine.verifyGooglePurchaseCalls.size)
    }

    @Test
    fun lifecycleOnStart_triggersGatedVerificationAndStartTrialWorks() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val engine = FakeRemEngine().apply {
            syncState = makeSignedInStatus("usr_alice")
            accountProfile = makeAccount("usr_alice", EntitlementStateModel.None)
        }
        val gateway = FakePlayBillingGateway().apply {
            purchasesResult = PlayPurchasesQueryResult(
                isSuccess = true,
                purchases = listOf(
                    PlayPurchaseRecord(
                        purchaseToken = "tok_startup",
                        products = listOf(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY),
                        purchaseState = PlayPurchaseState.Purchased,
                        isAcknowledged = false,
                    ),
                ),
            )
        }
        val manager = GooglePlayBillingManager(
            engine = engine,
            gateway = gateway,
            cachedAccountProvider = { engine.accountProfile },
            scope = scope,
        )
        val owner = TestLifecycleOwner()
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_CREATE)
        manager.attachToLifecycle(owner.lifecycle)

        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)
        scope.advanceUntilIdle()

        assertEquals(1, engine.verifyGooglePurchaseCalls.size)
        assertEquals("tok_startup", engine.verifyGooglePurchaseCalls[0].first)

        // Trial activation
        val trialResult = manager.startTrial()
        assertTrue(trialResult.isSuccess)
        assertEquals(EntitlementStateModel.Trialing, trialResult.getOrNull()?.entitlement?.state)

        manager.detachFromLifecycle()
    }

    @Test
    fun playPaymentsComplianceAndManagementDeepLink() {
        val uri = GooglePlayBillingManager.manageSubscriptionsUri()
        assertEquals("https", uri.scheme)
        assertEquals("play.google.com", uri.host)
        assertEquals("/store/account/subscriptions", uri.path)
        assertEquals(BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY, uri.getQueryParameter("sku"))
        assertEquals(GooglePlayBillingManager.PLAY_PACKAGE_NAME, uri.getQueryParameter("package"))

        // Polar & Apple show plain non-linked text; Google Play allows management deep link.
        val polarEnt = makeAccount(
            state = EntitlementStateModel.Active,
            provider = "polar",
            syncEnabled = true,
        ).entitlement
        assertEquals("Managed on web", GooglePlayBillingManager.externalBillingNotice(polarEnt))
        assertFalse(GooglePlayBillingManager.canManageInGooglePlay(polarEnt))
        assertFalse(GooglePlayBillingManager.canPurchaseInGooglePlay(polarEnt))

        val appleEnt = makeAccount(
            state = EntitlementStateModel.Active,
            provider = "apple",
            syncEnabled = true,
        ).entitlement
        assertEquals("Managed on Apple", GooglePlayBillingManager.externalBillingNotice(appleEnt))
        assertFalse(GooglePlayBillingManager.canManageInGooglePlay(appleEnt))
        assertFalse(GooglePlayBillingManager.canPurchaseInGooglePlay(appleEnt))

        val googleEnt = makeAccount(
            state = EntitlementStateModel.Active,
            provider = "google_play",
            syncEnabled = true,
        ).entitlement
        assertNull(GooglePlayBillingManager.externalBillingNotice(googleEnt))
        assertTrue(GooglePlayBillingManager.canManageInGooglePlay(googleEnt))
        assertFalse(GooglePlayBillingManager.canPurchaseInGooglePlay(googleEnt))
        assertEquals("Google Play", GooglePlayBillingManager.providerDisplayLabel("google_play"))

        // Trialing / None / Expired users can subscribe via Google Play.
        val trialEnt = makeAccount(
            state = EntitlementStateModel.Trialing,
            provider = "trial",
            syncEnabled = true,
        ).entitlement
        assertTrue(GooglePlayBillingManager.canPurchaseInGooglePlay(trialEnt))
        assertNull(GooglePlayBillingManager.externalBillingNotice(trialEnt))
    }
}
