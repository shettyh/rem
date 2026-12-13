package com.shettyh.rem.contracts

import androidx.compose.runtime.staticCompositionLocalOf
import com.shettyh.rem.ffi.RemEngine

/**
 * Process-wide service graph implemented by `RemApplication` (production) and
 * `TestRemApplication` (host-JVM / Robolectric tests).
 */
interface RemAppServices {
    val engine: RemEngine
    val cardRenderer: CardContentRenderer
    val syncCoordinator: SyncCoordinator
    val billingCoordinator: BillingCoordinator
    val widgetRefreshTrigger: WidgetRefreshTrigger
    val reminderCoordinator: ReminderCoordinator
    val importHandoffQueue: ImportHandoffQueue
    val appPreferences: AppPreferencesStore
}

interface RemAppServicesProvider {
    val appServices: RemAppServices
}

val LocalRemAppServices = staticCompositionLocalOf<RemAppServices> {
    error("LocalRemAppServices was not provided")
}
