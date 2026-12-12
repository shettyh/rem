package com.shettyh.rem.reminders

import android.Manifest
import android.annotation.SuppressLint
import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.shettyh.rem.R
import com.shettyh.rem.contracts.ReminderCoordinator
import com.shettyh.rem.contracts.ReminderPreferences
import com.shettyh.rem.widget.WidgetDeepLinks
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.stateIn
import java.time.Instant
import java.time.LocalTime
import java.time.ZoneId

/**
 * Abstraction over permissionless [AlarmManager.setWindow] for unit testability.
 */
interface ReminderAlarmBackend {
    fun scheduleWindow(triggerAtMs: Long, windowLengthMs: Long)
    fun cancel()
}

class AlarmManagerReminderBackend(
    private val context: Context,
) : ReminderAlarmBackend {
    private val appContext = context.applicationContext

    override fun scheduleWindow(triggerAtMs: Long, windowLengthMs: Long) {
        val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            ?: return
        // Permissionless inexact windowed alarm (15-min window) — never uses exact alarm APIs
        // or requires USE_EXACT_ALARM / SCHEDULE_EXACT_ALARM on Android 14+.
        alarmManager.setWindow(
            AlarmManager.RTC_WAKEUP,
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
        const val REQUEST_CODE = 4201

        fun buildIntent(context: Context): Intent =
            Intent(context.applicationContext, ReminderNotificationReceiver::class.java).apply {
                action = ReminderNotificationReceiver.ACTION_DAILY_REMINDER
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
 * Abstraction for notification channel creation & posting.
 */
interface ReminderNotifier {
    fun ensureChannel()
    fun showDueReminder(dueCount: Int, estimatedMinutes: Int): Boolean
}

class AndroidReminderNotifier(
    private val context: Context,
) : ReminderNotifier {
    private val appContext = context.applicationContext

    override fun ensureChannel() {
        val manager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            appContext.getString(R.string.reminder_channel_name),
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = appContext.getString(R.string.reminder_channel_description)
        }
        manager.createNotificationChannel(channel)
    }

    // Permission is explicitly verified below via ContextCompat.checkSelfPermission and declared in
    // AndroidManifest.xml (wired in t3-android-app-wiring); SecurityException is also caught.
    @SuppressLint("MissingPermission", "NotificationPermission")
    override fun showDueReminder(dueCount: Int, estimatedMinutes: Int): Boolean {
        if (dueCount <= 0) return false
        if (ContextCompat.checkSelfPermission(appContext, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return false
        }
        val nmCompat = NotificationManagerCompat.from(appContext)
        if (!nmCompat.areNotificationsEnabled()) return false

        ensureChannel()

        val reviewIntent = Intent(Intent.ACTION_VIEW, WidgetDeepLinks.reviewUri()).apply {
            setPackage(appContext.packageName)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val contentIntent = PendingIntent.getActivity(
            appContext,
            NOTIFICATION_ID,
            reviewIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val cardWord = if (dueCount == 1) "card" else "cards"
        val minutes = estimatedMinutes.coerceAtLeast(1)
        val body = "$dueCount $cardWord due · ~$minutes min session."

        val notification = NotificationCompat.Builder(appContext, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification_rem)
            .setContentTitle(appContext.getString(R.string.app_name))
            .setContentText(body)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setAutoCancel(true)
            .setContentIntent(contentIntent)
            .build()

        return try {
            nmCompat.notify(NOTIFICATION_ID, notification)
            true
        } catch (_: SecurityException) {
            false
        }
    }

    companion object {
        const val CHANNEL_ID = "rem_daily_study_reminders"
        const val NOTIFICATION_ID = 4201
    }
}

/**
 * Coordinates opt-in Daily Study Reminders using permissionless [AlarmManager.setWindow]
 * (15-minute window). Implements [ReminderCoordinator] for `RemAppServices` and Settings UI.
 */
class DailyReminderScheduler(
    private val storage: ReminderPrefsStorage,
    private val alarmBackend: ReminderAlarmBackend,
    private val notifier: ReminderNotifier,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    private val clock: () -> Long = { System.currentTimeMillis() },
    private val zoneIdProvider: () -> ZoneId = { ZoneId.systemDefault() },
) : ReminderCoordinator {

    constructor(
        context: Context,
        scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    ) : this(
        storage = DataStoreReminderPrefsStorage(context),
        alarmBackend = AlarmManagerReminderBackend(context),
        notifier = AndroidReminderNotifier(context),
        scope = scope,
    )

    override val preferences: StateFlow<ReminderPreferences> = storage.flow.stateIn(
        scope = scope,
        started = SharingStarted.Eagerly,
        initialValue = ReminderPreferences(),
    )

    override suspend fun setEnabled(enabled: Boolean) {
        val updated = storage.update { it.copy(enabled = enabled) }
        if (updated.enabled) {
            notifier.ensureChannel()
            scheduleNext(updated)
        } else {
            alarmBackend.cancel()
        }
    }

    override suspend fun setTime(hour: Int, minute: Int) {
        val safeHour = hour.coerceIn(0, 23)
        val safeMinute = minute.coerceIn(0, 59)
        val updated = storage.update { it.copy(hour = safeHour, minute = safeMinute) }
        if (updated.enabled) {
            scheduleNext(updated)
        }
    }

    override suspend fun rescheduleIfEnabled() {
        val current = storage.readCurrent()
        if (current.enabled) {
            notifier.ensureChannel()
            scheduleNext(current)
        } else {
            alarmBackend.cancel()
        }
    }

    /**
     * Schedules the next reminder specifically for tomorrow at the user's configured time
     * (used immediately after an alarm fires so it never re-fires during the same day).
     */
    suspend fun scheduleForTomorrowIfEnabled(): Long? {
        val current = storage.readCurrent()
        if (!current.enabled) {
            alarmBackend.cancel()
            return null
        }
        val triggerAtMs = computeTomorrowTriggerAtMs(
            hour = current.hour,
            minute = current.minute,
            nowMs = clock(),
            zoneId = zoneIdProvider(),
        )
        alarmBackend.scheduleWindow(triggerAtMs = triggerAtMs, windowLengthMs = REMINDER_WINDOW_MS)
        return triggerAtMs
    }

    internal suspend fun isReminderEnabled(): Boolean = storage.readCurrent().enabled

    internal fun showDueNotification(dueCount: Int, estimatedMinutes: Int): Boolean =
        notifier.showDueReminder(dueCount = dueCount, estimatedMinutes = estimatedMinutes)

    private fun scheduleNext(prefs: ReminderPreferences): Long {
        val triggerAtMs = computeNextTriggerAtMs(
            hour = prefs.hour,
            minute = prefs.minute,
            nowMs = clock(),
            zoneId = zoneIdProvider(),
        )
        alarmBackend.scheduleWindow(triggerAtMs = triggerAtMs, windowLengthMs = REMINDER_WINDOW_MS)
        return triggerAtMs
    }

    companion object {
        const val REMINDER_WINDOW_MS: Long = 15L * 60L * 1000L // 15-minute inexact window
        const val MINIMUM_LEAD_MS: Long = 60_000L

        /**
         * Computes the next local trigger instant for `(hour, minute)` safely across DST changes.
         * If today's target time is in the past (or within [minimumLeadMs]), advances to tomorrow.
         */
        fun computeNextTriggerAtMs(
            hour: Int,
            minute: Int,
            nowMs: Long = System.currentTimeMillis(),
            zoneId: ZoneId = ZoneId.systemDefault(),
            minimumLeadMs: Long = MINIMUM_LEAD_MS,
        ): Long {
            val safeTime = LocalTime.of(hour.coerceIn(0, 23), minute.coerceIn(0, 59))
            val nowZoned = Instant.ofEpochMilli(nowMs).atZone(zoneId)
            val todayCandidate = nowZoned.toLocalDate().atTime(safeTime).atZone(zoneId)
            val target = if (todayCandidate.toInstant().toEpochMilli() > nowMs + minimumLeadMs) {
                todayCandidate
            } else {
                nowZoned.toLocalDate().plusDays(1).atTime(safeTime).atZone(zoneId)
            }
            return target.toInstant().toEpochMilli()
        }

        /**
         * Always computes tomorrow's local `(hour, minute)` trigger instant safely across DST changes.
         */
        fun computeTomorrowTriggerAtMs(
            hour: Int,
            minute: Int,
            nowMs: Long = System.currentTimeMillis(),
            zoneId: ZoneId = ZoneId.systemDefault(),
        ): Long {
            val safeTime = LocalTime.of(hour.coerceIn(0, 23), minute.coerceIn(0, 59))
            val localToday = Instant.ofEpochMilli(nowMs).atZone(zoneId).toLocalDate()
            return localToday.plusDays(1).atTime(safeTime).atZone(zoneId).toInstant().toEpochMilli()
        }
    }
}
