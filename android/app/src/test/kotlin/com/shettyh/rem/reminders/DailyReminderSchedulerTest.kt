package com.shettyh.rem.reminders

import android.content.Intent
import android.os.Looper
import androidx.test.core.app.ApplicationProvider
import com.shettyh.rem.TestRemApplication
import com.shettyh.rem.contracts.ReminderPreferences
import com.shettyh.rem.ffi.FakeRemEngine
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class DailyReminderSchedulerTest {

    private lateinit var app: TestRemApplication

    @Before
    fun setUp() {
        app = ApplicationProvider.getApplicationContext()
        app.resetForTest()
        ReminderNotificationReceiver.ioDispatcherOverride = null
        ReminderNotificationReceiver.clockOverride = null
        ReminderNotificationReceiver.notifierOverride = null
    }

    @After
    fun tearDown() {
        ReminderNotificationReceiver.ioDispatcherOverride = null
        ReminderNotificationReceiver.clockOverride = null
        ReminderNotificationReceiver.notifierOverride = null
    }

    @Test
    fun computeNextTriggerAtMs_schedulesTodayWhenFutureAndTomorrowWhenPast() {
        val zone = ZoneId.of("America/Los_Angeles")
        val morningNow = ZonedDateTime.of(2026, 7, 1, 8, 0, 0, 0, zone).toInstant().toEpochMilli()

        val futureTrigger = DailyReminderScheduler.computeNextTriggerAtMs(
            hour = 9,
            minute = 30,
            nowMs = morningNow,
            zoneId = zone,
        )
        val expectedToday = ZonedDateTime.of(2026, 7, 1, 9, 30, 0, 0, zone).toInstant().toEpochMilli()
        assertEquals(expectedToday, futureTrigger)

        // Past target time today rolls over to tomorrow.
        val eveningNow = ZonedDateTime.of(2026, 7, 1, 20, 0, 0, 0, zone).toInstant().toEpochMilli()
        val rolledTrigger = DailyReminderScheduler.computeNextTriggerAtMs(
            hour = 9,
            minute = 30,
            nowMs = eveningNow,
            zoneId = zone,
        )
        val expectedTomorrow = ZonedDateTime.of(2026, 7, 2, 9, 30, 0, 0, zone).toInstant().toEpochMilli()
        assertEquals(expectedTomorrow, rolledTrigger)
    }

    @Test
    fun scheduler_usesPermissionless15MinWindowAndCancelsWhenDisabled() = runTest {
        val zone = ZoneId.of("UTC")
        val nowMs = ZonedDateTime.of(2026, 7, 1, 7, 0, 0, 0, zone).toInstant().toEpochMilli()
        val storage = InMemoryReminderPrefsStorage()
        val backend = RecordingAlarmBackend()
        val notifier = RecordingNotifier()

        val scheduler = DailyReminderScheduler(
            storage = storage,
            alarmBackend = backend,
            notifier = notifier,
            scope = backgroundScope,
            clock = { nowMs },
            zoneIdProvider = { zone },
        )

        // Updating time while disabled does not schedule an alarm.
        scheduler.setTime(10, 15)
        assertEquals(0, backend.scheduled.size)

        // Enabling creates notification channel and schedules 15-min window alarm.
        scheduler.setEnabled(true)
        assertEquals(1, notifier.channelEnsuredCount)
        assertEquals(1, backend.scheduled.size)
        val expectedTrigger = ZonedDateTime.of(2026, 7, 1, 10, 15, 0, 0, zone).toInstant().toEpochMilli()
        assertEquals(expectedTrigger, backend.scheduled[0].first)
        assertEquals(DailyReminderScheduler.REMINDER_WINDOW_MS, backend.scheduled[0].second)

        // Updating time while enabled reschedules immediately.
        scheduler.setTime(18, 45)
        assertEquals(2, backend.scheduled.size)
        val expectedUpdated = ZonedDateTime.of(2026, 7, 1, 18, 45, 0, 0, zone).toInstant().toEpochMilli()
        assertEquals(expectedUpdated, backend.scheduled[1].first)

        // Disabling cancels the scheduled alarm.
        scheduler.setEnabled(false)
        assertEquals(1, backend.cancelCount)
    }

    @Test
    fun receiver_runsDueCheckOffMainThreadViaGoAsyncAndNotifiesOnlyWhenDueGreaterThanZero() = runTest {
        val zone = ZoneId.of("UTC")
        val nowMs = ZonedDateTime.of(2026, 7, 1, 9, 0, 0, 0, zone).toInstant().toEpochMilli()
        val engine = FakeRemEngine()
        val deck = engine.createDeck("Spanish", "#5a47e8", null, nowMs)
        engine.createCardOrCloze(deck.id, "Hola", "Hello", emptyList(), nowMs - 60_000L)

        val storage = InMemoryReminderPrefsStorage(ReminderPreferences(enabled = true, hour = 9, minute = 0))
        val backend = RecordingAlarmBackend()
        val notifier = RecordingNotifier()
        val doneLatch = CountDownLatch(1)
        val executionThread = AtomicReference<Thread>()

        val notifyingBackend = object : ReminderAlarmBackend {
            override fun scheduleWindow(triggerAtMs: Long, windowLengthMs: Long) {
                executionThread.set(Thread.currentThread())
                backend.scheduleWindow(triggerAtMs, windowLengthMs)
                doneLatch.countDown()
            }

            override fun cancel() = backend.cancel()
        }

        val scheduler = DailyReminderScheduler(
            storage = storage,
            alarmBackend = notifyingBackend,
            notifier = notifier,
            scope = backgroundScope,
            clock = { nowMs },
            zoneIdProvider = { zone },
        )
        app.resetForTest(engine = engine, reminderCoordinator = scheduler)
        ReminderNotificationReceiver.ioDispatcherOverride = Dispatchers.IO
        ReminderNotificationReceiver.clockOverride = { nowMs }

        val receiver = ReminderNotificationReceiver()
        receiver.onReceive(app, Intent(ReminderNotificationReceiver.ACTION_DAILY_REMINDER))

        assertTrue("Timed out waiting for reminder broadcast", doneLatch.await(5, TimeUnit.SECONDS))
        assertNotEquals(
            "Reminder check must run off the main thread",
            Looper.getMainLooper().thread,
            executionThread.get(),
        )
        assertEquals(1, notifier.shownNotifications.size)
        assertEquals(1, notifier.shownNotifications[0].first)

        // Tomorrow's window was rescheduled so it won't re-fire today.
        val expectedTomorrow = ZonedDateTime.of(2026, 7, 2, 9, 0, 0, 0, zone).toInstant().toEpochMilli()
        assertEquals(1, backend.scheduled.size)
        assertEquals(expectedTomorrow, backend.scheduled[0].first)
        assertEquals(DailyReminderScheduler.REMINDER_WINDOW_MS, backend.scheduled[0].second)
    }

    @Test
    fun receiver_staysSilentWhenZeroCardsDueButStillReschedulesTomorrow() = runTest {
        val zone = ZoneId.of("UTC")
        val nowMs = ZonedDateTime.of(2026, 7, 1, 9, 0, 0, 0, zone).toInstant().toEpochMilli()
        val engine = FakeRemEngine() // 0 cards due

        val storage = InMemoryReminderPrefsStorage(ReminderPreferences(enabled = true, hour = 9, minute = 0))
        val backend = RecordingAlarmBackend()
        val notifier = RecordingNotifier()
        val scheduler = DailyReminderScheduler(
            storage = storage,
            alarmBackend = backend,
            notifier = notifier,
            scope = backgroundScope,
            clock = { nowMs },
            zoneIdProvider = { zone },
        )

        val receiver = ReminderNotificationReceiver()
        val posted = receiver.handleDailyReminderTrigger(app, engine, scheduler, nowMs)

        assertFalse(posted)
        assertTrue(notifier.shownNotifications.isEmpty())
        assertEquals(1, backend.scheduled.size)
        val expectedTomorrow = ZonedDateTime.of(2026, 7, 2, 9, 0, 0, 0, zone).toInstant().toEpochMilli()
        assertEquals(expectedTomorrow, backend.scheduled[0].first)
    }

    @Test
    fun receiver_reschedulesOnBootTimeTimezoneAndPackageReplace() = runTest {
        val zone = ZoneId.of("UTC")
        val nowMs = ZonedDateTime.of(2026, 7, 1, 7, 0, 0, 0, zone).toInstant().toEpochMilli()
        val storage = InMemoryReminderPrefsStorage(ReminderPreferences(enabled = true, hour = 9, minute = 0))
        val backend = RecordingAlarmBackend()
        val notifier = RecordingNotifier()

        val systemActions = listOf(
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
        )
        val latch = CountDownLatch(systemActions.size)
        val countingBackend = object : ReminderAlarmBackend {
            override fun scheduleWindow(triggerAtMs: Long, windowLengthMs: Long) {
                backend.scheduleWindow(triggerAtMs, windowLengthMs)
                latch.countDown()
            }

            override fun cancel() = backend.cancel()
        }

        val scheduler = DailyReminderScheduler(
            storage = storage,
            alarmBackend = countingBackend,
            notifier = notifier,
            scope = backgroundScope,
            clock = { nowMs },
            zoneIdProvider = { zone },
        )
        app.resetForTest(reminderCoordinator = scheduler)
        ReminderNotificationReceiver.ioDispatcherOverride = Dispatchers.IO

        val receiver = ReminderNotificationReceiver()
        for (action in systemActions) {
            receiver.onReceive(app, Intent(action))
        }

        assertTrue("Timed out waiting for reschedule broadcasts", latch.await(5, TimeUnit.SECONDS))
        assertEquals(systemActions.size, backend.scheduled.size)
        assertTrue(notifier.shownNotifications.isEmpty())
    }

    private class RecordingAlarmBackend : ReminderAlarmBackend {
        val scheduled = CopyOnWriteArrayList<Pair<Long, Long>>()
        var cancelCount = 0

        override fun scheduleWindow(triggerAtMs: Long, windowLengthMs: Long) {
            scheduled.add(triggerAtMs to windowLengthMs)
        }

        override fun cancel() {
            cancelCount++
        }
    }

    private class RecordingNotifier : ReminderNotifier {
        var channelEnsuredCount = 0
        val shownNotifications = CopyOnWriteArrayList<Pair<Int, Int>>()

        override fun ensureChannel() {
            channelEnsuredCount++
        }

        override fun showDueReminder(dueCount: Int, estimatedMinutes: Int): Boolean {
            shownNotifications.add(dueCount to estimatedMinutes)
            return true
        }
    }
}
