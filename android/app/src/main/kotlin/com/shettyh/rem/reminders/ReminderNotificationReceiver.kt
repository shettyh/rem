package com.shettyh.rem.reminders

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.shettyh.rem.contracts.RemAppServicesProvider
import com.shettyh.rem.ffi.RemEngine
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Handles daily reminder alarm triggers and system reschedule broadcasts
 * (`BOOT_COMPLETED`, `TIME_SET`, `TIMEZONE_CHANGED`, `MY_PACKAGE_REPLACED`).
 *
 * All SQLite due-count checks (`getTodaySummary`) and DataStore reads execute strictly off the
 * main thread via [goAsync] + [Dispatchers.IO].
 */
class ReminderNotificationReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action !in SUPPORTED_ACTIONS) return

        val pendingResult: PendingResult? = goAsync()
        val appContext = context.applicationContext
        val dispatcher = ioDispatcherOverride ?: Dispatchers.IO

        CoroutineScope(SupervisorJob() + dispatcher).launch {
            try {
                handleAction(appContext, action)
            } finally {
                pendingResult?.finish()
            }
        }
    }

    internal suspend fun handleAction(
        appContext: Context,
        action: String,
        nowMs: Long = clockOverride?.invoke() ?: System.currentTimeMillis(),
    ) {
        val provider = appContext as? RemAppServicesProvider
        val coordinator = provider?.appServices?.reminderCoordinator
        val scheduler = coordinator as? DailyReminderScheduler

        when (action) {
            ACTION_DAILY_REMINDER -> {
                val engine = provider?.appServices?.engine
                handleDailyReminderTrigger(
                    appContext = appContext,
                    engine = engine,
                    scheduler = scheduler,
                    nowMs = nowMs,
                )
            }

            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            -> {
                if (coordinator != null) {
                    runCatching { coordinator.rescheduleIfEnabled() }
                } else {
                    runCatching { DailyReminderScheduler(appContext).rescheduleIfEnabled() }
                }
            }
        }
    }

    internal suspend fun handleDailyReminderTrigger(
        appContext: Context,
        engine: RemEngine?,
        scheduler: DailyReminderScheduler?,
        nowMs: Long,
    ): Boolean {
        val effectiveScheduler = scheduler ?: DailyReminderScheduler(appContext)
        if (!effectiveScheduler.isReminderEnabled()) {
            return false
        }

        var posted = false
        if (engine != null) {
            val summary = runCatching { engine.getTodaySummary(nowMs) }.getOrNull()
            if (summary != null && summary.totalDue > 0u) {
                val notifier = notifierOverride
                posted = if (notifier != null) {
                    notifier.showDueReminder(
                        dueCount = summary.totalDue.toInt(),
                        estimatedMinutes = summary.estimatedMinutes.toInt(),
                    )
                } else {
                    effectiveScheduler.showDueNotification(
                        dueCount = summary.totalDue.toInt(),
                        estimatedMinutes = summary.estimatedMinutes.toInt(),
                    )
                }
            }
        }

        runCatching { effectiveScheduler.scheduleForTomorrowIfEnabled() }
        return posted
    }

    companion object {
        const val ACTION_DAILY_REMINDER = "com.shettyh.rem.reminders.ACTION_DAILY_REMINDER"

        val SUPPORTED_ACTIONS: Set<String> = setOf(
            ACTION_DAILY_REMINDER,
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
        )

        @Volatile
        internal var ioDispatcherOverride: CoroutineDispatcher? = null

        @Volatile
        internal var clockOverride: (() -> Long)? = null

        @Volatile
        internal var notifierOverride: ReminderNotifier? = null
    }
}
