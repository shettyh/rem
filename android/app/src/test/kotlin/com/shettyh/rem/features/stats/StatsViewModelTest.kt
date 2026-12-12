package com.shettyh.rem.features.stats

import com.shettyh.rem.contracts.NoOpSyncCoordinator
import com.shettyh.rem.ffi.DailyActivityModel
import com.shettyh.rem.ffi.DeckModel
import com.shettyh.rem.ffi.DeckSettingsModel
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.ForecastDayModel
import com.shettyh.rem.ffi.GradeModel
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ffi.RemEngineException
import com.shettyh.rem.ffi.StatsModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneOffset

@OptIn(ExperimentalCoroutinesApi::class)
class StatsViewModelTest {

    private val testDispatcher = StandardTestDispatcher()

    @Before
    fun setUp() {
        Dispatchers.setMain(testDispatcher)
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    @Test
    fun formatterHandlesNestedDeckHierarchyAndSubtreeMatching() {
        assertEquals("Japanese / Kanji / N3", StatsFormatter.formatDeckDisplayPath("Japanese::Kanji::N3"))
        assertTrue(StatsFormatter.matchesDeckSubtree("Japanese::Kanji::N3", "Japanese"))
        assertTrue(StatsFormatter.matchesDeckSubtree("Japanese::Kanji", "Japanese::Kanji"))
        assertFalse(StatsFormatter.matchesDeckSubtree("Japanese2::Kanji", "Japanese"))

        val decks = listOf(
            fakeDeck("d3", "Japanese::Kanji::N3"),
            fakeDeck("d1", "Math"),
            fakeDeck("d2", "Japanese"),
            fakeDeck("d4", "Japanese::Vocab"),
        )
        val options = StatsFormatter.buildDeckFilterOptions(decks)
        assertEquals(
            listOf("Japanese", "Japanese::Kanji::N3", "Japanese::Vocab", "Math"),
            options.map { it.rawName },
        )
        assertEquals(listOf(0, 2, 1, 0), options.map { it.depth })
        assertEquals(listOf("Japanese", "N3", "Vocab", "Math"), options.map { it.leafName })
    }

    @Test
    fun formatterBuildsForecastAndGradeDistributionCorrectly() {
        val today = LocalDate.of(2026, 4, 15)
        val forecast = StatsFormatter.buildForecastPoints(
            entries = listOf(
                ForecastDayModel("2026-04-15", 0L, 5u),
                ForecastDayModel("2026-04-16", 0L, 12u),
                ForecastDayModel("2026-04-17", 0L, 0u),
            ),
            today = today,
            zoneId = ZoneOffset.UTC,
        )
        assertEquals(3, forecast.size)
        assertTrue(forecast[0].isToday)
        assertEquals("Today", forecast[0].label)
        assertEquals(5, forecast[0].count)
        assertFalse(forecast[1].isToday)
        assertEquals("Thu", forecast[1].label)
        assertEquals(12, forecast[1].count)

        val description = StatsFormatter.buildForecastChartDescription(forecast)
        assertTrue(description.contains("17 cards due"))
        assertTrue(description.contains("Today: 5"))

        val stats = StatsModel(
            reviews = 20u,
            recallRatePercent = 85u,
            currentStreakDays = 4u,
            activeDays = 7u,
            dailyActivity = listOf(DailyActivityModel("2026-04-15", 20u)),
            againCount = 3u,
            hardCount = 2u,
            goodCount = 11u,
            easyCount = 4u,
            byDeck = emptyList(),
            upcoming7d = emptyList(),
        )
        val dist = StatsFormatter.buildGradeDistribution(stats)
        assertEquals(4, dist.size)
        assertEquals(listOf(15, 10, 55, 20), dist.map { it.percent })
        assertEquals(listOf("Again", "Hard", "Good", "Easy"), dist.map { it.label })

        assertEquals("85%", StatsFormatter.formatRecallRate(85u))
        assertEquals("—", StatsFormatter.formatRecallRate(null))
        assertEquals("1 day", StatsFormatter.formatStreak(1u))
        assertEquals("4 days", StatsFormatter.formatStreak(4u))
    }

    @Test
    fun viewModelAggregatesStatsAcrossRangesDecksAndMutations() = runTest {
        val fixedNow = 1_776_211_200_000L // 2026-04-15T00:00:00Z
        val fakeEngine = FakeRemEngine()
        val syncCoordinator = NoOpSyncCoordinator()

        val parent = fakeEngine.createDeck("Japanese", "#5a47e8", "🇯🇵", fixedNow)
        val child = fakeEngine.createDeck("Japanese::Kanji", "#1e9b5e", null, fixedNow)
        fakeEngine.createCardOrCloze(parent.id, "Q1", "A1", emptyList(), fixedNow)
        fakeEngine.createCardOrCloze(parent.id, "Q2", "A2", emptyList(), fixedNow)
        fakeEngine.createCardOrCloze(child.id, "Q3", "A3", emptyList(), fixedNow)

        // Complete 3 reviews: 2 Good, 1 Again => 66% recall
        val session = fakeEngine.startStudySession(deckId = null, nowMs = fixedNow)
        session.reveal(fixedNow)
        session.grade(GradeModel.Good, fixedNow)
        session.reveal(fixedNow)
        session.grade(GradeModel.Again, fixedNow)
        session.reveal(fixedNow)
        session.grade(GradeModel.Easy, fixedNow)
        session.close()

        val recordedCalls = mutableListOf<Pair<UInt, String?>>()
        val spyEngine = object : RemEngine by fakeEngine {
            override suspend fun getStats(days: UInt, deckId: String?, nowMs: Long): StatsModel {
                recordedCalls.add(days to deckId)
                return fakeEngine.getStats(days, deckId, nowMs)
            }
        }

        val viewModel = StatsViewModel(
            engine = spyEngine,
            syncCoordinator = syncCoordinator,
            clockMs = { fixedNow },
            zoneId = ZoneOffset.UTC,
        )
        advanceUntilIdle()

        val initial = viewModel.uiState.value
        assertFalse(initial.isLoading)
        assertNull(initial.errorMessage)
        assertEquals(StatsRange.Days30, initial.range)
        assertEquals(3u, initial.stats?.reviews)
        assertEquals(66u, initial.stats?.recallRatePercent)
        assertEquals(1u, initial.stats?.currentStreakDays)
        assertEquals(1u, initial.stats?.activeDays)
        assertEquals(2, initial.decks.size)
        assertEquals("Japanese / Kanji", initial.decks[1].displayPath)
        assertEquals(1, initial.decks[1].depth)
        assertEquals(7, initial.forecastPoints.size)

        // Switch range to 7D and 90D
        viewModel.selectRange(StatsRange.Days7)
        advanceUntilIdle()
        assertEquals(StatsRange.Days7, viewModel.uiState.value.range)

        viewModel.selectRange(StatsRange.Days90)
        advanceUntilIdle()
        assertEquals(StatsRange.Days90, viewModel.uiState.value.range)

        // Filter by nested child deck
        viewModel.selectDeck(child.id)
        advanceUntilIdle()
        val filtered = viewModel.uiState.value
        assertEquals(child.id, filtered.selectedDeckId)
        assertEquals("Japanese / Kanji", filtered.selectedDeckDisplayName)
        assertEquals(1u, filtered.stats?.reviews)
        assertEquals(100u, filtered.stats?.recallRatePercent)

        // Verify engine received exact range & deckId calls
        assertEquals(
            listOf(30u to null, 7u to null, 90u to null, 90u to child.id),
            recordedCalls,
        )

        // Bar selection works and resets on clearDeckFilter
        viewModel.selectActivityBar(0)
        assertEquals(0, viewModel.uiState.value.selectedActivityIndex)
        viewModel.clearDeckFilter()
        advanceUntilIdle()
        assertNull(viewModel.uiState.value.selectedDeckId)
        assertNull(viewModel.uiState.value.selectedActivityIndex)

        // Mutation triggers automatic refresh
        val callsBeforeMutation = recordedCalls.size
        syncCoordinator.notifyLocalMutation()
        advanceUntilIdle()
        assertEquals(callsBeforeMutation + 1, recordedCalls.size)
    }

    @Test
    fun viewModelSurfacesErrorAndRecoversOnRetry() = runTest {
        val fakeEngine = FakeRemEngine()
        fakeEngine.nextError = RemEngineException.Storage("Database locked")

        val viewModel = StatsViewModel(engine = fakeEngine)
        advanceUntilIdle()

        assertFalse(viewModel.uiState.value.isLoading)
        assertNotNull(viewModel.uiState.value.errorMessage)
        assertTrue(viewModel.uiState.value.errorMessage!!.contains("Database locked"))

        viewModel.refresh()
        advanceUntilIdle()
        assertNull(viewModel.uiState.value.errorMessage)
        assertNotNull(viewModel.uiState.value.stats)
    }

    private fun fakeDeck(id: String, name: String): DeckModel = DeckModel(
        id = id,
        name = name,
        color = "#5a47e8",
        icon = null,
        createdAt = 0L,
        updatedAt = 0L,
        desiredRetention = 0.90,
        newPerDay = 20u,
        maxReviews = 200u,
        settings = DeckSettingsModel(),
    )
}
