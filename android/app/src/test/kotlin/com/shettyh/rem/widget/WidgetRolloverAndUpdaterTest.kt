package com.shettyh.rem.widget

import android.content.Intent
import androidx.test.core.app.ApplicationProvider
import com.shettyh.rem.TestRemApplication
import com.shettyh.rem.contracts.WidgetRefreshTrigger
import com.shettyh.rem.ffi.FakeRemEngine
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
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
import java.util.concurrent.atomic.AtomicInteger

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class WidgetRolloverAndUpdaterTest {

    private lateinit var app: TestRemApplication

    @Before
    fun setUp() {
        app = ApplicationProvider.getApplicationContext()
        app.resetForTest()
        WidgetSnapshotStore.clear(app)
        MidnightRolloverReceiver.ioDispatcherOverride = null
        MidnightRolloverReceiver.schedulerFactoryOverride = null
    }

    @After
    fun tearDown() {
        MidnightRolloverReceiver.ioDispatcherOverride = null
        MidnightRolloverReceiver.schedulerFactoryOverride = null
        WidgetSnapshotStore.clear(app)
    }

    @Test
    fun calendarDay_detectsStalenessImmediatelyAfterMidnight() {
        val zone = ZoneId.of("America/Los_Angeles")
        val beforeMidnight = ZonedDateTime.of(2026, 5, 10, 23, 59, 50, 0, zone).toInstant().toEpochMilli()
        val afterMidnight = ZonedDateTime.of(2026, 5, 11, 0, 0, 5, 0, zone).toInstant().toEpochMilli()

        val snapshot = WidgetSnapshot(
            generatedAtMs = beforeMidnight,
            calendarDay = WidgetSnapshot.localDayString(beforeMidnight, zone),
            totalDue = 12,
            newDue = 4,
            reviewDue = 8,
            estimatedMinutes = 3,
            reviewedToday = 15,
            recallTodayPercent = 93,
            currentStreakDays = 7,
            totalDecks = 2,
            topDecks = listOf(
                WidgetDeckSummary("d1", "Systems", "#5a47e8", "🦀", dueCount = 12, newDueCount = 4, totalCards = 40),
            ),
        )

        assertEquals("2026-05-10", snapshot.calendarDay)
        assertTrue(snapshot.isFromToday(beforeMidnight, zone))
        assertFalse(snapshot.isStale(beforeMidnight, zoneId = zone))
        assertEquals(15, snapshot.effectiveReviewedToday(beforeMidnight, zone))
        assertEquals(7, snapshot.effectiveStreakDays(beforeMidnight, zone))

        val beforeState = WidgetDisplayState.resolve(snapshot, beforeMidnight, zone)
        assertTrue(beforeState is WidgetDisplayState.DueCards)
        assertEquals("rem://review", beforeState.primaryUri.toString())

        // 15 seconds later, past local midnight -> stale across midnight!
        assertFalse(snapshot.isFromToday(afterMidnight, zone))
        assertTrue(snapshot.isStale(afterMidnight, zoneId = zone))
        assertEquals(0, snapshot.effectiveReviewedToday(afterMidnight, zone))
        // Yesterday had reviewedToday > 0, so streak is preserved across 1 midnight boundary.
        assertEquals(7, snapshot.effectiveStreakDays(afterMidnight, zone))

        val afterState = WidgetDisplayState.resolve(snapshot, afterMidnight, zone)
        assertTrue(afterState is WidgetDisplayState.StaleAcrossMidnight)
        assertEquals("rem://today", afterState.primaryUri.toString())
        assertEquals(7, afterState.streakDays)

        // Two days later -> streak resets to 0.
        val twoDaysLater = ZonedDateTime.of(2026, 5, 12, 8, 0, 0, 0, zone).toInstant().toEpochMilli()
        assertEquals(0, snapshot.effectiveStreakDays(twoDaysLater, zone))
    }

    @Test
    fun effectiveStreakDays_resetsWhenYesterdayHadZeroReviews() {
        val zone = ZoneId.of("UTC")
        val yesterday = ZonedDateTime.of(2026, 5, 10, 14, 0, 0, 0, zone).toInstant().toEpochMilli()
        val today = ZonedDateTime.of(2026, 5, 11, 9, 0, 0, 0, zone).toInstant().toEpochMilli()

        val snapshot = WidgetSnapshot(
            generatedAtMs = yesterday,
            calendarDay = "2026-05-10",
            totalDue = 5,
            newDue = 2,
            reviewDue = 3,
            estimatedMinutes = 2,
            reviewedToday = 0,
            currentStreakDays = 4,
            totalDecks = 1,
            topDecks = emptyList(),
        )

        assertEquals(4, snapshot.effectiveStreakDays(yesterday, zone))
        assertEquals(0, snapshot.effectiveStreakDays(today, zone))
    }

    @Test
    fun nextMidnightRolloverAtMs_computesStartOfTomorrowPlus5sAcrossDst() {
        val zone = ZoneId.of("America/New_York")
        // US Spring Forward occurs on 2026-03-08 at 02:00.
        val beforeDst = ZonedDateTime.of(2026, 3, 7, 15, 30, 0, 0, zone).toInstant().toEpochMilli()
        val rolloverMs = WidgetSnapshot.nextMidnightRolloverAtMs(beforeDst, zone)
        val expected = ZonedDateTime.of(2026, 3, 8, 0, 0, 5, 0, zone).toInstant().toEpochMilli()
        assertEquals(expected, rolloverMs)

        // Day after DST spring-forward (23-hour day) still lands at 00:00:05 local time.
        val onDstDay = ZonedDateTime.of(2026, 3, 8, 12, 0, 0, 0, zone).toInstant().toEpochMilli()
        val afterDstRollover = WidgetSnapshot.nextMidnightRolloverAtMs(onDstDay, zone)
        val expectedAfterDst = ZonedDateTime.of(2026, 3, 9, 0, 0, 5, 0, zone).toInstant().toEpochMilli()
        assertEquals(expectedAfterDst, afterDstRollover)
    }

    @Test
    fun mediumWidget_limitsTopDecksToThreeAndBuildsDeckDeepLinks() {
        val zone = ZoneId.of("UTC")
        val nowMs = ZonedDateTime.of(2026, 5, 10, 10, 0, 0, 0, zone).toInstant().toEpochMilli()
        val snapshot = WidgetSnapshot(
            generatedAtMs = nowMs,
            calendarDay = "2026-05-10",
            totalDue = 25,
            newDue = 5,
            reviewDue = 20,
            estimatedMinutes = 5,
            reviewedToday = 2,
            currentStreakDays = 3,
            totalDecks = 4,
            topDecks = listOf(
                WidgetDeckSummary("d1", "Bio::Anatomy", "#1e9b5e", "🧬", dueCount = 10, newDueCount = 2, totalCards = 20),
                WidgetDeckSummary("d2", "Rust", "#5a47e8", "🦀", dueCount = 8, newDueCount = 1, totalCards = 15),
                WidgetDeckSummary("d3", "Japanese", "#d97914", "🇯🇵", dueCount = 5, newDueCount = 2, totalCards = 10),
                WidgetDeckSummary("d4", "History", "#3ba0e8", null, dueCount = 2, newDueCount = 0, totalCards = 8),
            ),
        )

        val state = WidgetDisplayState.resolve(snapshot, nowMs, zone) as WidgetDisplayState.DueCards
        assertEquals(3, state.topDecks.size)
        assertEquals(listOf("d1", "d2", "d3"), state.topDecks.map { it.id })
        assertEquals("Bio / Anatomy", WidgetSnapshot.formatDeckDisplayPath(state.topDecks[0].name))
        assertEquals("rem://review?deck=d1", WidgetDeepLinks.reviewUri("d1").toString())
        assertEquals("rem://review", WidgetDeepLinks.reviewUri().toString())
        assertEquals("rem://today", WidgetDeepLinks.todayUri().toString())
    }

    @Test
    fun snapshotStore_roundTripsAndRejectsUnknownSchemaVersion() {
        val nowMs = 1_778_400_000_000L
        val snapshot = WidgetSnapshot.empty(nowMs, ZoneId.of("UTC")).copy(totalDue = 4, totalDecks = 1)
        WidgetSnapshotStore.write(app, snapshot)

        val loaded = WidgetSnapshotStore.read(app)
        assertEquals(snapshot, loaded)

        // Corrupt / future schemaVersion returns null instead of throwing.
        val futureJson = WidgetSnapshot.encode(snapshot.copy(schemaVersion = 99))
        assertNull(WidgetSnapshot.decode(futureJson))
        assertNull(WidgetSnapshot.decode("not json"))
    }

    @Test
    fun glanceWidgetUpdater_persistsSnapshotAndSchedulesInexactMidnightAlarm() = runTest {
        val zone = ZoneId.of("UTC")
        val nowMs = ZonedDateTime.of(2026, 6, 15, 14, 20, 0, 0, zone).toInstant().toEpochMilli()
        val engine = FakeRemEngine()
        val d1 = engine.createDeck("Math", "#5a47e8", "∑", nowMs)
        val d2 = engine.createDeck("Biology", "#1e9b5e", "🧬", nowMs)
        engine.createCardOrCloze(d1.id, "2+2", "4", emptyList(), nowMs - 1000)
        engine.createCardOrCloze(d1.id, "3+3", "6", emptyList(), nowMs - 1000)
        engine.createCardOrCloze(d2.id, "ATP", "Energy", emptyList(), nowMs - 1000)

        val alarmBackend = RecordingMidnightAlarmBackend()
        val rolloverScheduler = MidnightRolloverScheduler(
            backend = alarmBackend,
            clock = { nowMs },
            zoneIdProvider = { zone },
        )
        var pushedSnapshot: WidgetSnapshot? = null
        val updater = GlanceWidgetUpdater(
            context = app,
            engineProvider = { engine },
            rolloverScheduler = rolloverScheduler,
            ioDispatcher = Dispatchers.Unconfined,
            clock = { nowMs },
            zoneIdProvider = { zone },
            widgetPushHandler = { _, snap -> pushedSnapshot = snap },
        )

        updater.refreshWidgets()

        assertNotNull(pushedSnapshot)
        assertEquals("2026-06-15", pushedSnapshot!!.calendarDay)
        assertEquals(3, pushedSnapshot!!.totalDue)
        assertEquals(listOf("Math", "Biology"), pushedSnapshot!!.topDecks.map { it.name })
        assertEquals(pushedSnapshot, WidgetSnapshotStore.read(app))

        val expectedMidnight = ZonedDateTime.of(2026, 6, 16, 0, 0, 5, 0, zone).toInstant().toEpochMilli()
        assertEquals(1, alarmBackend.scheduled.size)
        assertEquals(expectedMidnight, alarmBackend.scheduled[0].first)
        assertEquals(MidnightRolloverScheduler.ROLLOVER_WINDOW_MS, alarmBackend.scheduled[0].second)
    }

    @Test
    fun midnightRolloverReceiver_refreshesWidgetsAndReschedulesOnSystemBroadcasts() {
        val refreshCount = AtomicInteger(0)
        val refreshTrigger = object : WidgetRefreshTrigger {
            override suspend fun refreshWidgets() {
                refreshCount.incrementAndGet()
            }

            override fun requestRefreshAsync() {
                refreshCount.incrementAndGet()
            }
        }
        app.resetForTest(widgetRefreshTrigger = refreshTrigger)

        val alarmBackend = RecordingMidnightAlarmBackend()
        val latch = CountDownLatch(MidnightRolloverReceiver.SUPPORTED_ACTIONS.size)
        MidnightRolloverReceiver.ioDispatcherOverride = Dispatchers.IO
        MidnightRolloverReceiver.schedulerFactoryOverride = {
            MidnightRolloverScheduler(
                backend = object : MidnightAlarmBackend {
                    override fun scheduleWindow(triggerAtMs: Long, windowLengthMs: Long) {
                        alarmBackend.scheduleWindow(triggerAtMs, windowLengthMs)
                        latch.countDown()
                    }

                    override fun cancel() = alarmBackend.cancel()
                },
            )
        }

        val receiver = MidnightRolloverReceiver()
        for (action in MidnightRolloverReceiver.SUPPORTED_ACTIONS) {
            receiver.onReceive(app, Intent(action))
        }

        assertTrue("Timed out waiting for MidnightRolloverReceiver", latch.await(5, TimeUnit.SECONDS))
        assertEquals(MidnightRolloverReceiver.SUPPORTED_ACTIONS.size, refreshCount.get())
        assertEquals(MidnightRolloverReceiver.SUPPORTED_ACTIONS.size, alarmBackend.scheduled.size)
    }

    private class RecordingMidnightAlarmBackend : MidnightAlarmBackend {
        val scheduled = CopyOnWriteArrayList<Pair<Long, Long>>()
        var cancelCount = 0

        override fun scheduleWindow(triggerAtMs: Long, windowLengthMs: Long) {
            scheduled.add(triggerAtMs to windowLengthMs)
        }

        override fun cancel() {
            cancelCount++
        }
    }
}
