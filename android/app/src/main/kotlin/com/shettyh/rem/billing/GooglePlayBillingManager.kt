package com.shettyh.rem.billing

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import com.shettyh.rem.contracts.BillingCoordinator
import com.shettyh.rem.contracts.BillingUiState
import com.shettyh.rem.ffi.AccountProfileModel
import com.shettyh.rem.ffi.EntitlementInfoModel
import com.shettyh.rem.ffi.EntitlementStateModel
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ffi.RemEngineException
import com.shettyh.rem.ffi.SyncStatusModel
import com.shettyh.rem.sync.SyncController
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap

/**
 * Production implementation of [BillingCoordinator] backed by Google Play Billing Library v7.
 *
 * Key invariants:
 * - Queries product `rem_premium_yearly` (`basePlanId = "yearly"`) and passes the explicit
 *   `SubscriptionOfferDetails.offerToken` + `obfuscatedAccountId = accountId` to Play Billing.
 * - Handles `PENDING` purchases cleanly in UI state without erroring or acknowledging early.
 * - Startup/foreground resume verification (`verifyUnacknowledgedOnForeground`) is gated on
 *   `syncStatus.signedIn && purchaseState == PURCHASED && (!isAcknowledged || !activeOrInGraceGooglePlay)`
 *   and memoizes terminal `400`/`403`/`409` server rejections per `(accountId, purchaseToken)`
 *   for the process session so routine app switching never burns `sync-server`'s billing rate limit.
 * - Manual `restorePurchases(forceVerify = true)` always forces a live `verify_google_purchase`.
 * - Strictly Play Payments compliant: never surfaces `upgradeUrl`, `canSubscribePolar`, or Polar
 *   `canManageBilling` URLs inside Android UI.
 */
class GooglePlayBillingManager(
    private val engine: RemEngine,
    private val gateway: PlayBillingGateway,
    private val syncController: SyncController? = null,
    private val syncStatusProvider: (suspend () -> SyncStatusModel?) = {
        syncController?.state?.value?.status ?: runCatching { engine.syncStatus() }.getOrNull()
    },
    private val cachedAccountProvider: (() -> AccountProfileModel?) = {
        syncController?.state?.value?.account
    },
    private val onAccountVerified: ((AccountProfileModel) -> Unit) = { profile ->
        syncController?.onAccountProfileUpdated(profile)
    },
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    private val clock: () -> Long = { System.currentTimeMillis() },
) : BillingCoordinator, DefaultLifecycleObserver {

    private val _state = MutableStateFlow(BillingUiState())
    override val state: StateFlow<BillingUiState> = _state.asStateFlow()

    private val verifyMutex = Mutex()
    private val purchaseMutex = Mutex()
    private var attachedLifecycle: Lifecycle? = null

    /**
     * Per-session memoization of terminal `400`/`403`/`409` rejections keyed by
     * `(accountId, purchaseToken)` so automatic startup/resume verification never loops
     * against `sync-server`'s rate limit.
     */
    private val terminalRejectedTokens: MutableSet<Pair<String, String>> =
        Collections.newSetFromMap(ConcurrentHashMap())

    init {
        gateway.setExternalPurchasesListener { purchases ->
            scope.launch {
                handleExternalPurchaseUpdates(purchases)
            }
        }
    }

    /**
     * Attach to `ProcessLifecycleOwner.get().lifecycle` (or a test [Lifecycle]) to run
     * gated startup/resume purchase verification on `ON_START`.
     */
    fun attachToLifecycle(lifecycle: Lifecycle) {
        attachedLifecycle?.removeObserver(this)
        attachedLifecycle = lifecycle
        lifecycle.addObserver(this)
    }

    fun detachFromLifecycle() {
        attachedLifecycle?.removeObserver(this)
        attachedLifecycle = null
    }

    override fun onStart(owner: LifecycleOwner) {
        scope.launch {
            verifyUnacknowledgedOnForeground()
        }
    }

    override suspend fun refreshProducts() {
        val result = try {
            gateway.querySubscriptionProduct(
                productId = BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY,
                basePlanId = BillingCoordinator.BASE_PLAN_YEARLY,
            )
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Throwable) {
            _state.update {
                it.copy(
                    isAvailable = false,
                    lastError = e.message ?: "Google Play Billing is unavailable.",
                )
            }
            return
        }

        _state.update { current ->
            current.copy(
                isAvailable = result.isAvailable && result.product != null,
                product = result.product ?: current.product,
                lastError = if (result.isAvailable) null else result.errorMessage,
            )
        }
    }

    override suspend fun launchSubscriptionPurchase(
        activity: Activity,
        accountId: String,
    ): Result<AccountProfileModel?> {
        val trimmedAccountId = accountId.trim()
        if (trimmedAccountId.isEmpty()) {
            val err = RemEngineException.NotAuthenticated("Sign in before subscribing.")
            _state.update { it.copy(lastError = err.message) }
            return Result.failure(err)
        }

        return purchaseMutex.withLock {
            _state.update { it.copy(isPurchasing = true, lastError = null) }

            try {
                if (_state.value.product == null) {
                    refreshProducts()
                }
                val product = _state.value.product
                if (product == null || product.offerToken.isBlank()) {
                    val err = IllegalStateException(
                        "rem Premium is currently unavailable from Google Play. Please try again shortly.",
                    )
                    _state.update { it.copy(isPurchasing = false, lastError = err.message) }
                    return@withLock Result.failure(err)
                }

                when (
                    val flowResult = gateway.launchSubscriptionBillingFlow(
                        activity = activity,
                        productId = product.productId,
                        basePlanId = product.basePlanId,
                        offerToken = product.offerToken,
                        obfuscatedAccountId = trimmedAccountId,
                    )
                ) {
                    is PlayPurchaseFlowResult.Cancelled -> {
                        _state.update { it.copy(isPurchasing = false) }
                        Result.success(null)
                    }

                    is PlayPurchaseFlowResult.AlreadyOwned -> {
                        _state.update { it.copy(isPurchasing = false) }
                        restorePurchases(forceVerify = true)
                    }

                    is PlayPurchaseFlowResult.Error -> {
                        val err = IllegalStateException(flowResult.debugMessage)
                        _state.update {
                            it.copy(
                                isPurchasing = false,
                                lastError = flowResult.debugMessage,
                            )
                        }
                        Result.failure(err)
                    }

                    is PlayPurchaseFlowResult.Purchases -> {
                        val relevant = flowResult.purchases.filter {
                            BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY in it.products
                        }
                        val hasPending = relevant.any { it.purchaseState == PlayPurchaseState.Pending }
                        val purchased = relevant.filter { it.purchaseState == PlayPurchaseState.Purchased }

                        if (purchased.isEmpty()) {
                            _state.update {
                                it.copy(
                                    isPurchasing = false,
                                    isPendingPurchase = hasPending,
                                    lastError = null,
                                )
                            }
                            return@withLock Result.success(null)
                        }

                        var verifiedProfile: AccountProfileModel? = null
                        var lastFailure: Throwable? = null
                        for (purchase in purchased) {
                            val verified = verifyPurchaseWithServer(
                                accountId = trimmedAccountId,
                                purchase = purchase,
                                recordErrorInState = true,
                            )
                            verified.fold(
                                onSuccess = { profile -> verifiedProfile = profile },
                                onFailure = { err -> lastFailure = err },
                            )
                        }

                        _state.update {
                            it.copy(
                                isPurchasing = false,
                                isPendingPurchase = if (verifiedProfile != null) false else hasPending,
                            )
                        }

                        if (verifiedProfile != null) {
                            Result.success(verifiedProfile)
                        } else if (lastFailure != null) {
                            Result.failure(lastFailure!!)
                        } else {
                            Result.success(null)
                        }
                    }
                }
            } catch (ce: CancellationException) {
                _state.update { it.copy(isPurchasing = false) }
                throw ce
            } catch (e: Throwable) {
                _state.update {
                    it.copy(
                        isPurchasing = false,
                        lastError = e.message ?: "Purchase failed.",
                    )
                }
                Result.failure(e)
            }
        }
    }

    /**
     * Manual "Restore purchases" flow.
     *
     * When [forceVerify] is `true` (default), always performs a live `verify_google_purchase`
     * request for every matching `PURCHASED` subscription — bypassing both the
     * `isAcknowledged && activeGooglePlay` gate and per-session terminal rejection memoization.
     */
    override suspend fun restorePurchases(forceVerify: Boolean): Result<AccountProfileModel?> {
        return verifyMutex.withLock {
            val status = syncStatusProvider()
            val accountId = status?.accountId?.takeIf { status.signedIn && it.isNotBlank() }
                ?: return@withLock Result.failure(
                    RemEngineException.NotAuthenticated("Sign in before restoring purchases.").also { err ->
                        _state.update { it.copy(lastError = err.message) }
                    },
                )

            _state.update { it.copy(lastError = null) }

            val query = try {
                gateway.querySubscriptionPurchases()
            } catch (ce: CancellationException) {
                throw ce
            } catch (e: Throwable) {
                _state.update { it.copy(lastError = e.message ?: "Unable to query Google Play purchases.") }
                return@withLock Result.failure(e)
            }

            if (!query.isSuccess) {
                val err = IllegalStateException(
                    query.errorMessage ?: "Unable to query Google Play purchases.",
                )
                _state.update { it.copy(lastError = err.message) }
                return@withLock Result.failure(err)
            }

            val relevant = query.purchases.filter {
                BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY in it.products
            }
            val hasPending = relevant.any { it.purchaseState == PlayPurchaseState.Pending }
            val purchased = relevant.filter { it.purchaseState == PlayPurchaseState.Purchased }

            _state.update { it.copy(isPendingPurchase = hasPending) }

            if (purchased.isEmpty()) {
                return@withLock Result.success(null)
            }

            val activeOrInGraceGooglePlay = isActiveOrInGraceGooglePlay(
                cachedAccountProvider()?.entitlement,
            )

            var verifiedProfile: AccountProfileModel? = null
            var lastFailure: Throwable? = null

            for (purchase in purchased) {
                if (!forceVerify) {
                    if (purchase.isAcknowledged && activeOrInGraceGooglePlay) continue
                    if ((accountId to purchase.purchaseToken) in terminalRejectedTokens) continue
                }
                val verified = verifyPurchaseWithServer(
                    accountId = accountId,
                    purchase = purchase,
                    recordErrorInState = forceVerify,
                )
                verified.fold(
                    onSuccess = { profile -> verifiedProfile = profile },
                    onFailure = { err -> lastFailure = err },
                )
            }

            if (verifiedProfile != null) {
                _state.update { it.copy(isPendingPurchase = false, lastError = null) }
                Result.success(verifiedProfile)
            } else if (lastFailure != null && forceVerify) {
                Result.failure(lastFailure!!)
            } else {
                Result.success(null)
            }
        }
    }

    /**
     * Startup and foreground-resume verification hook (`ProcessLifecycleOwner` `ON_START`).
     *
     * Gated strictly on:
     * 1. `syncStatus.signedIn == true` (with non-blank `accountId`)
     * 2. `purchase.purchaseState == PlayPurchaseState.Purchased` (never verifies `PENDING`)
     * 3. `!purchase.isAcknowledged || !isActiveOrInGraceGooglePlay(cachedEntitlement)`
     * 4. `(accountId, purchaseToken)` has not already received a terminal `400`/`403`/`409`
     *    rejection in this process session.
     */
    override suspend fun verifyUnacknowledgedOnForeground() {
        verifyMutex.withLock {
            val status = syncStatusProvider()
            val accountId = status?.accountId?.takeIf { status.signedIn && it.isNotBlank() }
                ?: return@withLock

            val query = runCatching { gateway.querySubscriptionPurchases() }.getOrNull()
                ?: return@withLock
            if (!query.isSuccess) return@withLock

            val relevant = query.purchases.filter {
                BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY in it.products
            }
            val hasPending = relevant.any { it.purchaseState == PlayPurchaseState.Pending }
            _state.update { it.copy(isPendingPurchase = hasPending) }

            val purchased = relevant.filter { it.purchaseState == PlayPurchaseState.Purchased }
            if (purchased.isEmpty()) return@withLock

            val activeOrInGraceGooglePlay = isActiveOrInGraceGooglePlay(
                cachedAccountProvider()?.entitlement,
            )

            for (purchase in purchased) {
                if (purchase.isAcknowledged && activeOrInGraceGooglePlay) {
                    continue
                }
                val memoKey = accountId to purchase.purchaseToken
                if (memoKey in terminalRejectedTokens) {
                    continue
                }
                val result = verifyPurchaseWithServer(
                    accountId = accountId,
                    purchase = purchase,
                    recordErrorInState = false,
                )
                if (result.isSuccess) {
                    _state.update { it.copy(isPendingPurchase = false) }
                }
            }
        }
    }

    private suspend fun handleExternalPurchaseUpdates(purchases: List<PlayPurchaseRecord>) {
        verifyMutex.withLock {
            val relevant = purchases.filter {
                BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY in it.products
            }
            if (relevant.isEmpty()) return@withLock

            val hasPending = relevant.any { it.purchaseState == PlayPurchaseState.Pending }
            _state.update { it.copy(isPendingPurchase = hasPending) }

            val purchased = relevant.filter { it.purchaseState == PlayPurchaseState.Purchased }
            if (purchased.isEmpty()) return@withLock

            val status = syncStatusProvider()
            val accountId = status?.accountId?.takeIf { status.signedIn && it.isNotBlank() }
                ?: return@withLock

            for (purchase in purchased) {
                val memoKey = accountId to purchase.purchaseToken
                if (memoKey in terminalRejectedTokens) continue
                val result = verifyPurchaseWithServer(
                    accountId = accountId,
                    purchase = purchase,
                    recordErrorInState = false,
                )
                if (result.isSuccess) {
                    _state.update { it.copy(isPendingPurchase = false, lastError = null) }
                }
            }
        }
    }

    private suspend fun verifyPurchaseWithServer(
        accountId: String,
        purchase: PlayPurchaseRecord,
        recordErrorInState: Boolean,
    ): Result<AccountProfileModel> {
        val memoKey = accountId to purchase.purchaseToken
        return try {
            val profile = engine.verifyGooglePurchase(
                purchaseToken = purchase.purchaseToken,
                productId = BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY,
                nowMs = clock(),
            )
            terminalRejectedTokens.remove(memoKey)
            onAccountVerified(profile)
            Result.success(profile)
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Throwable) {
            if (isTerminalGoogleVerificationError(e)) {
                terminalRejectedTokens.add(memoKey)
            }
            if (recordErrorInState) {
                _state.update {
                    it.copy(lastError = e.message ?: "Could not verify Google Play purchase.")
                }
            }
            Result.failure(e)
        }
    }

    /**
     * Activate the 30-day no-card free trial via `sync-server`.
     */
    suspend fun startTrial(): Result<AccountProfileModel> {
        if (syncController != null) {
            return syncController.startTrial()
        }
        return try {
            val profile = engine.startTrial(clock())
            onAccountVerified(profile)
            _state.update { it.copy(lastError = null) }
            Result.success(profile)
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Throwable) {
            _state.update { it.copy(lastError = e.message ?: "Could not start free trial.") }
            Result.failure(e)
        }
    }

    /**
     * Clear per-session terminal rejection memoization (called on sign-out / account deletion).
     */
    fun clearSessionMemoization() {
        terminalRejectedTokens.clear()
        _state.update { it.copy(isPendingPurchase = false, lastError = null) }
    }

    fun isTerminalRejectedForSession(accountId: String, purchaseToken: String): Boolean =
        (accountId to purchaseToken) in terminalRejectedTokens

    fun clearError() {
        _state.update { it.copy(lastError = null) }
    }

    fun close() {
        detachFromLifecycle()
        gateway.setExternalPurchasesListener(null)
        gateway.endConnection()
    }

    companion object {
        const val PLAY_PACKAGE_NAME = "com.shettyh.rem"
        const val PLAY_SUBSCRIPTIONS_BASE_URL = "https://play.google.com/store/account/subscriptions"

        /**
         * Returns `true` when cached entitlement already reflects an active or in-grace
         * Google Play subscription (so acknowledged purchases do not need re-verification on
         * every app resume).
         */
        fun isActiveOrInGraceGooglePlay(entitlement: EntitlementInfoModel?): Boolean {
            if (entitlement == null) return false
            if (entitlement.provider != "google_play") return false
            return entitlement.state == EntitlementStateModel.Active ||
                (entitlement.state == EntitlementStateModel.PastDue && entitlement.syncEnabled)
        }

        /**
         * Returns `true` when `/v1/billing/google/verify` returned a terminal client rejection
         * (`HTTP 400`, `403`, or `409`), mirroring iOS `StoreKitManager`.
         *
         * Transient errors (network/offline, `401`, `429`, `5xx`) return `false` so startup/resume
         * retries them cleanly.
         */
        fun isTerminalGoogleVerificationError(error: Throwable): Boolean =
            error is RemEngineException.Sync && error.isTerminalBillingRejection

        /**
         * Deep link to Google Play's subscription management screen for `rem Premium`.
         */
        fun manageSubscriptionsUri(
            productId: String = BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY,
            packageName: String = PLAY_PACKAGE_NAME,
        ): Uri = Uri.parse(PLAY_SUBSCRIPTIONS_BASE_URL)
            .buildUpon()
            .appendQueryParameter("sku", productId)
            .appendQueryParameter("package", packageName)
            .build()

        fun openManageSubscriptions(
            context: Context,
            productId: String = BillingCoordinator.PRODUCT_ID_PREMIUM_YEARLY,
            packageName: String = PLAY_PACKAGE_NAME,
        ): Boolean {
            val specific = Intent(
                Intent.ACTION_VIEW,
                manageSubscriptionsUri(productId, packageName),
            ).apply {
                if (context !is Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            try {
                context.startActivity(specific)
                return true
            } catch (_: ActivityNotFoundException) {
                val generic = Intent(
                    Intent.ACTION_VIEW,
                    Uri.parse(PLAY_SUBSCRIPTIONS_BASE_URL),
                ).apply {
                    if (context !is Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                return runCatching {
                    context.startActivity(generic)
                    true
                }.getOrDefault(false)
            }
        }

        /**
         * Play Payments policy compliance: returns plain, non-linked status text for non-Google
         * cross-platform subscriptions while strictly ignoring `upgradeUrl`, `canSubscribePolar`,
         * and Polar `canManageBilling` URLs.
         */
        fun externalBillingNotice(entitlement: EntitlementInfoModel?): String? {
            if (entitlement == null) return null
            val hasCrossPlatformSub = entitlement.state == EntitlementStateModel.Active ||
                entitlement.state == EntitlementStateModel.PastDue
            if (!hasCrossPlatformSub) return null
            return when (entitlement.provider) {
                "polar" -> "Managed on web"
                "apple" -> "Managed on Apple"
                else -> null
            }
        }

        fun providerDisplayLabel(provider: String?): String? = when (provider) {
            "google_play" -> "Google Play"
            "polar" -> "Web"
            "apple" -> "Apple App Store"
            "trial" -> "Free Trial"
            else -> null
        }

        fun canManageInGooglePlay(entitlement: EntitlementInfoModel?): Boolean {
            if (entitlement == null) return false
            return entitlement.provider == "google_play" &&
                (entitlement.state == EntitlementStateModel.Active ||
                    entitlement.state == EntitlementStateModel.PastDue)
        }

        fun canPurchaseInGooglePlay(entitlement: EntitlementInfoModel?): Boolean {
            if (entitlement == null) return true
            return when (entitlement.state) {
                EntitlementStateModel.None,
                EntitlementStateModel.Expired,
                EntitlementStateModel.Trialing,
                -> true

                EntitlementStateModel.SelfHosted,
                EntitlementStateModel.Active,
                EntitlementStateModel.PastDue,
                -> false
            }
        }
    }
}
