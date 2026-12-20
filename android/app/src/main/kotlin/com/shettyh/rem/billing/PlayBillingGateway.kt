package com.shettyh.rem.billing

import android.app.Activity
import android.content.Context
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.PurchasesUpdatedListener
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import com.android.billingclient.api.queryProductDetails
import com.android.billingclient.api.queryPurchasesAsync
import com.shettyh.rem.contracts.BillingProductInfo
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlin.coroutines.resume

enum class PlayPurchaseState {
    Purchased,
    Pending,
    Unspecified,
}

data class PlayPurchaseRecord(
    val purchaseToken: String,
    val products: List<String>,
    val purchaseState: PlayPurchaseState,
    val isAcknowledged: Boolean,
    val obfuscatedAccountId: String? = null,
)

sealed class PlayPurchaseFlowResult {
    data class Purchases(val purchases: List<PlayPurchaseRecord>) : PlayPurchaseFlowResult()
    data object Cancelled : PlayPurchaseFlowResult()
    data object AlreadyOwned : PlayPurchaseFlowResult()
    data class Error(val responseCode: Int, val debugMessage: String) : PlayPurchaseFlowResult()
}

data class PlayProductQueryResult(
    val isAvailable: Boolean,
    val product: BillingProductInfo?,
    val errorMessage: String? = null,
)

data class PlayPurchasesQueryResult(
    val isSuccess: Boolean,
    val purchases: List<PlayPurchaseRecord>,
    val errorMessage: String? = null,
)

/**
 * Thin abstraction over Google Play Billing Library v7 ([BillingClient]) so production code
 * uses the real Play Billing SDK while host-JVM unit tests exercise every billing state
 * transition deterministically without Play Services IPC.
 */
interface PlayBillingGateway {
    fun setExternalPurchasesListener(listener: ((List<PlayPurchaseRecord>) -> Unit)?)

    suspend fun querySubscriptionProduct(
        productId: String,
        basePlanId: String,
    ): PlayProductQueryResult

    suspend fun launchSubscriptionBillingFlow(
        activity: Activity,
        productId: String,
        basePlanId: String,
        offerToken: String,
        obfuscatedAccountId: String,
    ): PlayPurchaseFlowResult

    suspend fun querySubscriptionPurchases(): PlayPurchasesQueryResult

    fun endConnection()
}

/**
 * Production Google Play Billing Library v7.1.1 gateway.
 */
class AndroidPlayBillingGateway(
    context: Context,
) : PlayBillingGateway {

    private val appContext = context.applicationContext ?: context
    private val connectMutex = Mutex()
    private val stateLock = Any()

    @Volatile
    private var cachedProductDetails: ProductDetails? = null

    @Volatile
    private var externalPurchasesListener: ((List<PlayPurchaseRecord>) -> Unit)? = null

    private var inFlightPurchaseDeferred: CompletableDeferred<PlayPurchaseFlowResult>? = null

    private val purchasesUpdatedListener = PurchasesUpdatedListener { billingResult, purchases ->
        val records = purchases.orEmpty().map { it.toRecord() }
        val result = when (billingResult.responseCode) {
            BillingClient.BillingResponseCode.OK -> PlayPurchaseFlowResult.Purchases(records)
            BillingClient.BillingResponseCode.USER_CANCELED -> PlayPurchaseFlowResult.Cancelled
            BillingClient.BillingResponseCode.ITEM_ALREADY_OWNED -> PlayPurchaseFlowResult.AlreadyOwned
            else -> PlayPurchaseFlowResult.Error(
                responseCode = billingResult.responseCode,
                debugMessage = billingResult.debugMessage.ifBlank {
                    "Google Play Billing error (${billingResult.responseCode})"
                },
            )
        }

        val deferred = synchronized(stateLock) {
            val current = inFlightPurchaseDeferred
            inFlightPurchaseDeferred = null
            current
        }
        if (deferred != null) {
            deferred.complete(result)
        } else if (result is PlayPurchaseFlowResult.Purchases && result.purchases.isNotEmpty()) {
            // Asynchronous purchase state change (e.g., a PENDING purchase cleared to PURCHASED).
            externalPurchasesListener?.invoke(result.purchases)
        }
    }

    private val billingClient: BillingClient = BillingClient.newBuilder(appContext)
        .setListener(purchasesUpdatedListener)
        .enablePendingPurchases(
            PendingPurchasesParams.newBuilder()
                .enableOneTimeProducts()
                .enablePrepaidPlans()
                .build(),
        )
        .build()

    override fun setExternalPurchasesListener(listener: ((List<PlayPurchaseRecord>) -> Unit)?) {
        externalPurchasesListener = listener
    }

    private suspend fun ensureConnected(): BillingResult = connectMutex.withLock {
        if (billingClient.isReady) {
            return@withLock BillingResult.newBuilder()
                .setResponseCode(BillingClient.BillingResponseCode.OK)
                .build()
        }
        suspendCancellableCoroutine { cont ->
            billingClient.startConnection(
                object : BillingClientStateListener {
                    override fun onBillingSetupFinished(billingResult: BillingResult) {
                        if (cont.isActive) {
                            cont.resume(billingResult)
                        }
                    }

                    override fun onBillingServiceDisconnected() {
                        // Next ensureConnected() call will reconnect cleanly.
                    }
                },
            )
        }
    }

    override suspend fun querySubscriptionProduct(
        productId: String,
        basePlanId: String,
    ): PlayProductQueryResult {
        val setup = ensureConnected()
        if (setup.responseCode != BillingClient.BillingResponseCode.OK) {
            return PlayProductQueryResult(
                isAvailable = false,
                product = null,
                errorMessage = setup.debugMessage.takeIf { it.isNotBlank() },
            )
        }

        val product = QueryProductDetailsParams.Product.newBuilder()
            .setProductId(productId)
            .setProductType(BillingClient.ProductType.SUBS)
            .build()
        val params = QueryProductDetailsParams.newBuilder()
            .setProductList(listOf(product))
            .build()

        val detailsResult = billingClient.queryProductDetails(params)
        if (detailsResult.billingResult.responseCode != BillingClient.BillingResponseCode.OK) {
            return PlayProductQueryResult(
                isAvailable = false,
                product = null,
                errorMessage = detailsResult.billingResult.debugMessage.takeIf { it.isNotBlank() },
            )
        }

        val matchedDetails = detailsResult.productDetailsList
            .orEmpty()
            .firstOrNull { it.productId == productId }
            ?: return PlayProductQueryResult(
                isAvailable = false,
                product = null,
                errorMessage = "Subscription product is currently unavailable on Google Play.",
            )

        val selectedOffer = selectBasePlanOffer(matchedDetails, basePlanId)
            ?: return PlayProductQueryResult(
                isAvailable = false,
                product = null,
                errorMessage = "No matching yearly subscription plan is available.",
            )

        cachedProductDetails = matchedDetails
        val recurringPhase = selectedOffer.pricingPhases.pricingPhaseList.lastOrNull()
        val info = BillingProductInfo(
            productId = matchedDetails.productId,
            basePlanId = selectedOffer.basePlanId,
            formattedPrice = recurringPhase?.formattedPrice.orEmpty(),
            billingPeriodLabel = formatBillingPeriod(recurringPhase?.billingPeriod),
            offerToken = selectedOffer.offerToken,
        )
        return PlayProductQueryResult(
            isAvailable = true,
            product = info,
            errorMessage = null,
        )
    }

    override suspend fun launchSubscriptionBillingFlow(
        activity: Activity,
        productId: String,
        basePlanId: String,
        offerToken: String,
        obfuscatedAccountId: String,
    ): PlayPurchaseFlowResult {
        val setup = ensureConnected()
        if (setup.responseCode != BillingClient.BillingResponseCode.OK) {
            return PlayPurchaseFlowResult.Error(
                responseCode = setup.responseCode,
                debugMessage = setup.debugMessage.ifBlank { "Google Play Billing is unavailable." },
            )
        }

        val details = cachedProductDetails?.takeIf { it.productId == productId }
            ?: run {
                val queried = querySubscriptionProduct(productId, basePlanId)
                if (!queried.isAvailable) {
                    return PlayPurchaseFlowResult.Error(
                        responseCode = BillingClient.BillingResponseCode.ITEM_UNAVAILABLE,
                        debugMessage = queried.errorMessage ?: "Subscription product unavailable.",
                    )
                }
                cachedProductDetails
            }
            ?: return PlayPurchaseFlowResult.Error(
                responseCode = BillingClient.BillingResponseCode.ITEM_UNAVAILABLE,
                debugMessage = "Subscription product unavailable.",
            )

        val productDetailsParams = BillingFlowParams.ProductDetailsParams.newBuilder()
            .setProductDetails(details)
            .setOfferToken(offerToken)
            .build()

        val flowParams = BillingFlowParams.newBuilder()
            .setProductDetailsParamsList(listOf(productDetailsParams))
            .setObfuscatedAccountId(obfuscatedAccountId)
            .build()

        val deferred = CompletableDeferred<PlayPurchaseFlowResult>()
        synchronized(stateLock) {
            inFlightPurchaseDeferred?.cancel()
            inFlightPurchaseDeferred = deferred
        }

        val launchResult = withContext(Dispatchers.Main) {
            billingClient.launchBillingFlow(activity, flowParams)
        }

        if (launchResult.responseCode != BillingClient.BillingResponseCode.OK) {
            synchronized(stateLock) {
                if (inFlightPurchaseDeferred === deferred) {
                    inFlightPurchaseDeferred = null
                }
            }
            return when (launchResult.responseCode) {
                BillingClient.BillingResponseCode.USER_CANCELED -> PlayPurchaseFlowResult.Cancelled
                BillingClient.BillingResponseCode.ITEM_ALREADY_OWNED -> PlayPurchaseFlowResult.AlreadyOwned
                else -> PlayPurchaseFlowResult.Error(
                    responseCode = launchResult.responseCode,
                    debugMessage = launchResult.debugMessage.ifBlank {
                        "Could not start Google Play checkout (${launchResult.responseCode})."
                    },
                )
            }
        }

        return deferred.await()
    }

    override suspend fun querySubscriptionPurchases(): PlayPurchasesQueryResult {
        val setup = ensureConnected()
        if (setup.responseCode != BillingClient.BillingResponseCode.OK) {
            return PlayPurchasesQueryResult(
                isSuccess = false,
                purchases = emptyList(),
                errorMessage = setup.debugMessage.takeIf { it.isNotBlank() },
            )
        }

        val params = QueryPurchasesParams.newBuilder()
            .setProductType(BillingClient.ProductType.SUBS)
            .build()
        val result = billingClient.queryPurchasesAsync(params)
        if (result.billingResult.responseCode != BillingClient.BillingResponseCode.OK) {
            return PlayPurchasesQueryResult(
                isSuccess = false,
                purchases = emptyList(),
                errorMessage = result.billingResult.debugMessage.takeIf { it.isNotBlank() },
            )
        }

        return PlayPurchasesQueryResult(
            isSuccess = true,
            purchases = result.purchasesList.map { it.toRecord() },
            errorMessage = null,
        )
    }

    override fun endConnection() {
        synchronized(stateLock) {
            inFlightPurchaseDeferred?.cancel()
            inFlightPurchaseDeferred = null
        }
        runCatching { billingClient.endConnection() }
    }

    companion object {
        internal fun selectBasePlanOffer(
            details: ProductDetails,
            basePlanId: String,
        ): ProductDetails.SubscriptionOfferDetails? {
            val matching = details.subscriptionOfferDetails
                .orEmpty()
                .filter { it.basePlanId == basePlanId && it.offerToken.isNotBlank() }
            // Prefer the canonical base-plan offer (offerId == null), falling back to any matching offer.
            return matching.firstOrNull { it.offerId == null } ?: matching.firstOrNull()
        }

        internal fun formatBillingPeriod(isoPeriod: String?): String = when (isoPeriod?.uppercase()) {
            "P1Y" -> "year"
            "P6M" -> "6 months"
            "P3M" -> "3 months"
            "P1M" -> "month"
            "P1W" -> "week"
            null, "" -> "year"
            else -> isoPeriod
        }

        private fun Purchase.toRecord(): PlayPurchaseRecord = PlayPurchaseRecord(
            purchaseToken = purchaseToken,
            products = products.toList(),
            purchaseState = when (purchaseState) {
                Purchase.PurchaseState.PURCHASED -> PlayPurchaseState.Purchased
                Purchase.PurchaseState.PENDING -> PlayPurchaseState.Pending
                else -> PlayPurchaseState.Unspecified
            },
            isAcknowledged = isAcknowledged,
            obfuscatedAccountId = accountIdentifiers?.obfuscatedAccountId,
        )
    }
}
