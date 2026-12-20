package com.shettyh.rem

import android.app.Application
import com.shettyh.rem.contracts.AppPreferencesStore
import com.shettyh.rem.contracts.BillingCoordinator
import com.shettyh.rem.contracts.CardContentRenderer
import com.shettyh.rem.contracts.ImportHandoffQueue
import com.shettyh.rem.contracts.InMemoryAppPreferencesStore
import com.shettyh.rem.contracts.InMemoryImportHandoffQueue
import com.shettyh.rem.contracts.NoOpBillingCoordinator
import com.shettyh.rem.contracts.NoOpReminderCoordinator
import com.shettyh.rem.contracts.NoOpSyncCoordinator
import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.contracts.PlainTextCardContentRenderer
import com.shettyh.rem.contracts.RemAppServices
import com.shettyh.rem.contracts.RemAppServicesProvider
import com.shettyh.rem.contracts.ReminderCoordinator
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.contracts.WidgetRefreshTrigger
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.RemEngine

/**
 * Host-JVM Robolectric [Application] configured in `src/test/resources/robolectric.properties`.
 *
 * Uses [FakeRemEngine] and pure-Kotlin coordinators so unit & Robolectric Compose tests
 * never attempt to load Android Bionic `librem_ffi.so` or invoke JNI TLS initialization.
 */
class TestRemApplication : Application(), RemAppServicesProvider {

    var fakeEngine: FakeRemEngine = FakeRemEngine()
        private set

    override var appServices: RemAppServices = createDefaultServices(fakeEngine)

    fun resetForTest(
        engine: FakeRemEngine = FakeRemEngine(),
        cardRenderer: CardContentRenderer = PlainTextCardContentRenderer,
        syncCoordinator: SyncCoordinator = NoOpSyncCoordinator(),
        billingCoordinator: BillingCoordinator = NoOpBillingCoordinator(),
        widgetRefreshTrigger: WidgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
        reminderCoordinator: ReminderCoordinator = NoOpReminderCoordinator(),
        importHandoffQueue: ImportHandoffQueue = InMemoryImportHandoffQueue(),
        appPreferences: AppPreferencesStore = InMemoryAppPreferencesStore(),
    ) {
        fakeEngine = engine
        appServices = TestRemAppServices(
            engine = engine,
            cardRenderer = cardRenderer,
            syncCoordinator = syncCoordinator,
            billingCoordinator = billingCoordinator,
            widgetRefreshTrigger = widgetRefreshTrigger,
            reminderCoordinator = reminderCoordinator,
            importHandoffQueue = importHandoffQueue,
            appPreferences = appPreferences,
        )
    }

    private fun createDefaultServices(engine: RemEngine): RemAppServices = TestRemAppServices(
        engine = engine,
        cardRenderer = PlainTextCardContentRenderer,
        syncCoordinator = NoOpSyncCoordinator(),
        billingCoordinator = NoOpBillingCoordinator(),
        widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
        reminderCoordinator = NoOpReminderCoordinator(),
        importHandoffQueue = InMemoryImportHandoffQueue(),
        appPreferences = InMemoryAppPreferencesStore(),
    )
}

class TestRemAppServices(
    override val engine: RemEngine,
    override val cardRenderer: CardContentRenderer,
    override val syncCoordinator: SyncCoordinator,
    override val billingCoordinator: BillingCoordinator,
    override val widgetRefreshTrigger: WidgetRefreshTrigger,
    override val reminderCoordinator: ReminderCoordinator,
    override val importHandoffQueue: ImportHandoffQueue,
    override val appPreferences: AppPreferencesStore,
) : RemAppServices
