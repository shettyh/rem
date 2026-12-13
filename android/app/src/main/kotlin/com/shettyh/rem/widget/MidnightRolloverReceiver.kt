package com.shettyh.rem.widget

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.shettyh.rem.contracts.RemAppServicesProvider
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.time.ZoneId

/**
 * Abstraction over [AlarmManager.setWindow] for deterministic unit testing.
 */
interface MidnightAlarmBackend {
    fun scheduleWindow(triggerAtMs: Long, windowLengthMs: Long)
    fun cancel()
}

class AlarmManagerMidnightBackend(
    private val context: Context,
) : MidnightAlarmBackend {
    private val appContext = context.applicationContext

    override fun scheduleWindow(triggerAtMs: Long, windowLengthMs: Long) {
        val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            ?: return
        // Permissionless inexact windowed alarm — never requires SCHEDULE_EXACT_ALARM / USE_EXACT_ALARM.
        alarmManager.setWindow(
            AlarmManager.RTC,
            triggerAtMs,
            windowLengthMs,
            buildPendingIntent(appContext),
        )
    }

    override fun cancel() {
        val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            ?: return
        val existing = PendingIntent.getBroadcast(
            appContext,
            REQUEST_CODE,
            buildIntent(appContext),
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE,
        )
        if (existing != null) {
            alarmManager.cancel(existing)
            existing.cancel()
        }
    }

    companion object {
        const val REQUEST_CODE = 4101

        fun buildIntent(context: Context): Intent =
            Intent(context.applicationContext, MidnightRolloverReceiver::class.java).apply {
                action = MidnightRolloverReceiver.ACTION_MIDNIGHT_ROLLOVER
            }

        fun buildPendingIntent(context: Context): PendingIntent =
            PendingIntent.getBroadcast(
                context.applicationContext,
                REQUEST_CODE,
                buildIntent(context),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
    }
}

/**
 * Schedules an inexact midnight rollover alarm (`startOfTomorrow + 5s`) so Home Screen widgets
 * refresh past midnight without relying on Android 14+ manifest `ACTION_DATE_CHANGED`.
 */
class MidnightRolloverScheduler(
    private val backend: MidnightAlarmBackend,
    private val clock: () -> Long = { System.currentTimeMillis() },
    private val zoneIdProvider: () -> ZoneId = { ZoneId.systemDefault() },
) {
    constructor(context: Context) : this(AlarmManagerMidnightBackend(context))

    fun scheduleNextMidnight(
        nowMs: Long = clock(),
        zoneId: ZoneId = zoneIdProvider(),
    ): Long {
        val triggerAtMs = WidgetSnapshot.nextMidnightRolloverAtMs(nowMs, zoneId)
        backend.scheduleWindow(triggerAtMs = triggerAtMs, windowLengthMs = ROLLOVER_WINDOW_MS)
        return triggerAtMs
    }

    fun cancel() {
        backend.cancel()
    }

    companion object {
        const val ROLLOVER_WINDOW_MS = 15L * 60L * 1000L // 15-minute inexact window
    }
}

/**
 * Refreshes Glance widgets and reschedules the midnight rollover alarm at local midnight as well
 * as after device boot, manual time/timezone changes, or app updates.
 */
class MidnightRolloverReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action !in SUPPORTED_ACTIONS) return

        val pendingResult: PendingResult? = goAsync()
        val appContext = context.applicationContext
        val dispatcher = ioDispatcherOverride ?: Dispatchers.IO

        CoroutineScope(SupervisorJob() + dispatcher).launch {
            try {
                handleBroadcast(appContext)
            } finally {
                pendingResult?.finish()
            }
        }
    }

    internal suspend fun handleBroadcast(appContext: Context) {
        val provider = appContext as? RemAppServicesProvider
        if (provider != null) {
            runCatching { provider.appServices.widgetRefreshTrigger.refreshWidgets() }
        }
        val scheduler = schedulerFactoryOverride?.invoke(appContext)
            ?: MidnightRolloverScheduler(appContext)
        runCatching { scheduler.scheduleNextMidnight() }
    }

    companion object {
        const val ACTION_MIDNIGHT_ROLLOVER = "com.shettyh.rem.widget.ACTION_MIDNIGHT_ROLLOVER"

        val SUPPORTED_ACTIONS: Set<String> = setOf(
            ACTION_MIDNIGHT_ROLLOVER,
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
        )

        @Volatile
        internal var ioDispatcherOverride: CoroutineDispatcher? = null

        @Volatile
        internal var schedulerFactoryOverride: ((Context) -> MidnightRolloverScheduler)? = null
    }
}
