package com.shettyh.rem.contracts

import android.app.Activity
import com.shettyh.rem.ffi.AccountProfileModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class BillingProductInfo(
    val productId: String,
    val basePlanId: String,
    val formattedPrice: String,
    val billingPeriodLabel: String,
    val offerToken: String,
)

data class BillingUiState(
    val isAvailable: Boolean = false,
    val isPurchasing: Boolean = false,
    val isPendingPurchase: Boolean = false,
    val product: BillingProductInfo? = null,
    val lastError: String? = null,
)

/**
 * Google Play Billing Library v7 coordinator contract.
 *
 * Play Payments policy: Android UI strictly ignores `upgradeUrl`, `canSubscribePolar`,
 * and Polar `canManageBilling` URLs, routing in-app purchases exclusively through Play Billing.
 */
interface BillingCoordinator {
    val state: StateFlow<BillingUiState>

    suspend fun refreshProducts()
    suspend fun launchSubscriptionPurchase(
        activity: Activity,
        accountId: String,
    ): Result<AccountProfileModel?>

    suspend fun restorePurchases(forceVerify: Boolean = true): Result<AccountProfileModel?>
    suspend fun verifyUnacknowledgedOnForeground()

    companion object {
        const val PRODUCT_ID_PREMIUM_YEARLY = "rem_premium_yearly"
        const val BASE_PLAN_YEARLY = "yearly"
    }
}

class NoOpBillingCoordinator : BillingCoordinator {
    private val _state = MutableStateFlow(BillingUiState())
    override val state: StateFlow<BillingUiState> = _state.asStateFlow()

    override suspend fun refreshProducts() = Unit

    override suspend fun launchSubscriptionPurchase(
        activity: Activity,
        accountId: String,
    ): Result<AccountProfileModel?> = Result.success(null)

    override suspend fun restorePurchases(forceVerify: Boolean): Result<AccountProfileModel?> =
        Result.success(null)

    override suspend fun verifyUnacknowledgedOnForeground() = Unit
}
