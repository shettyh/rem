package com.shettyh.rem

import android.app.Application
import androidx.lifecycle.ProcessLifecycleOwner
import coil3.ImageLoader
import com.shettyh.rem.billing.AndroidPlayBillingGateway
import com.shettyh.rem.billing.GooglePlayBillingManager
import com.shettyh.rem.contracts.AppPreferencesStore
import com.shettyh.rem.contracts.BillingCoordinator
import com.shettyh.rem.contracts.CardContentRenderer
import com.shettyh.rem.contracts.DataStoreAppPreferencesStore
import com.shettyh.rem.contracts.ImportHandoffQueue
import com.shettyh.rem.contracts.InMemoryImportHandoffQueue
import com.shettyh.rem.contracts.RemAppServices
import com.shettyh.rem.contracts.RemAppServicesProvider
import com.shettyh.rem.contracts.ReminderCoordinator
import com.shettyh.rem.contracts.SyncCoordinator
import com.shettyh.rem.contracts.WidgetRefreshTrigger
import com.shettyh.rem.ffi.AndroidCredentialStore
import com.shettyh.rem.ffi.NativeRemEngine
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.markdown.RemCardContentRenderer
import com.shettyh.rem.markdown.RemImageLoaderFactory
import com.shettyh.rem.reminders.DailyReminderScheduler
import com.shettyh.rem.sync.OAuthManager
import com.shettyh.rem.sync.SharedPrefsOAuthMetadataStore
import com.shettyh.rem.sync.SyncController
import com.shettyh.rem.sync.SyncPokeClient
import com.shettyh.rem.widget.GlanceWidgetUpdater

/**
 * Production Android [Application] implementing [RemAppServices] and [RemAppServicesProvider].
 *
 * Critical invariant: **zero** eager JNI (`librem_ffi.so`), TLS, or SQLite initialization runs in
 * [onCreate]. [NativeRemEngine] loads `librem_ffi.so`, initializes `rustls-platform-verifier`,
 * and opens `filesDir/rem/rem.sqlite` lazily on `Dispatchers.IO` upon the first engine call.
 */
class RemApplication : Application(), RemAppServices, RemAppServicesProvider {

    override val appServices: RemAppServices
        get() = this

    val credentialStore: AndroidCredentialStore by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        AndroidCredentialStore(this)
    }

    private var engineOverride: RemEngine? = null

    private val defaultEngine: NativeRemEngine by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        NativeRemEngine(
            context = this,
            credentialStore = credentialStore,
        )
    }

    override val engine: RemEngine
        get() = engineOverride ?: defaultEngine

    val imageLoader: ImageLoader by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        RemImageLoaderFactory.create(this, engine)
    }

    override val cardRenderer: CardContentRenderer by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        RemCardContentRenderer(
            engine = engine,
            imageLoaderOverride = imageLoader,
        )
    }

    override val widgetRefreshTrigger: WidgetRefreshTrigger by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        GlanceWidgetUpdater(
            context = applicationContext,
            engineProvider = { engine },
        )
    }

    override val reminderCoordinator: ReminderCoordinator by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        DailyReminderScheduler(context = applicationContext)
    }

    override val importHandoffQueue: ImportHandoffQueue by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        InMemoryImportHandoffQueue()
    }

    override val appPreferences: AppPreferencesStore by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        DataStoreAppPreferencesStore(context = applicationContext)
    }

    val syncController: SyncController by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        SyncController(
            engine = engine,
            pokeClient = SyncPokeClient(),
            widgetRefreshTrigger = widgetRefreshTrigger,
        )
    }

    override val syncCoordinator: SyncCoordinator
        get() = syncController

    val billingManager: GooglePlayBillingManager by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        GooglePlayBillingManager(
            engine = engine,
            gateway = AndroidPlayBillingGateway(applicationContext),
            syncController = syncController,
        )
    }

    override val billingCoordinator: BillingCoordinator
        get() = billingManager

    val oauthManager: OAuthManager by lazy(LazyThreadSafetyMode.SYNCHRONIZED) {
        OAuthManager(
            engine = engine,
            pendingOAuthStore = credentialStore,
            syncController = syncController,
            metadataStore = SharedPrefsOAuthMetadataStore(applicationContext),
        )
    }

    @Volatile
    private var lifecycleWired: Boolean = false

    override fun onCreate() {
        super.onCreate()
        // Intentionally do NOT load librem_ffi.so, initialize TLS, or open SQLite here.
        // Foreground lifecycle hooks are attached lazily when MainActivity starts.
    }

    /**
     * Attaches [syncController] and [billingManager] callbacks to [ProcessLifecycleOwner] once.
     * Safe to invoke repeatedly from `MainActivity.onCreate`.
     */
    internal fun ensureForegroundCoordinatorsAttached() {
        if (lifecycleWired) return
        synchronized(this) {
            if (lifecycleWired) return
            syncController.setOnSignedOutListener {
                billingManager.clearSessionMemoization()
            }
            syncController.setOnForegroundResumeListener {
                billingManager.verifyUnacknowledgedOnForeground()
            }
            syncController.attachToLifecycle(ProcessLifecycleOwner.get().lifecycle)
            lifecycleWired = true
        }
    }

    /**
     * Allows instrumented tests to supply a custom [RemEngine] before lazy initialization.
     */
    internal fun setEngineForTesting(override: RemEngine?) {
        engineOverride = override
    }
}
