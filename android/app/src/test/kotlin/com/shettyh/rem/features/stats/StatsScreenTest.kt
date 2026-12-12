package com.shettyh.rem.features.stats

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.assertContentDescriptionContains
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.click
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import com.shettyh.rem.ffi.DailyActivityModel
import com.shettyh.rem.ffi.DeckStatsModel
import com.shettyh.rem.ffi.ForecastDayModel
import com.shettyh.rem.ffi.StatsModel
import com.shettyh.rem.ui.theme.AppAppearance
import com.shettyh.rem.ui.theme.LocalShowRailNavigation
import com.shettyh.rem.ui.theme.RemTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.time.LocalDate
import java.time.ZoneOffset

@RunWith(RobolectricTestRunner::class)
class StatsScreenTest {

    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun rendersKpiCardsChartsGradeDistributionAndByDeck() {
        val today = LocalDate.of(2026, 4, 15)
        val stats = StatsModel(
            reviews = 42u,
            recallRatePercent = 88u,
            currentStreakDays = 6u,
            activeDays = 9u,
            dailyActivity = listOf(
                DailyActivityModel("2026-04-13", 10u),
                DailyActivityModel("2026-04-14", 12u),
                DailyActivityModel("2026-04-15", 20u),
            ),
            againCount = 5u,
            hardCount = 4u,
            goodCount = 25u,
            easyCount = 8u,
            byDeck = listOf(
                DeckStatsModel(
                    deckId = "deck_jp",
                    deckName = "Japanese::Kanji",
                    deckColor = "#5a47e8",
                    deckIcon = "🇯🇵",
                    reviews = 42u,
                    recallRatePercent = 88u,
                ),
            ),
            upcoming7d = listOf(
                ForecastDayModel("2026-04-15", 0L, 7u),
                ForecastDayModel("2026-04-16", 0L, 4u),
                ForecastDayModel("2026-04-17", 0L, 0u),
            ),
        )

        var selectedRange = StatsRange.Days30
        var selectedDeck: String? = null

        val uiState = StatsUiState(
            range = StatsRange.Days30,
            selectedDeckId = null,
            decks = listOf(
                DeckFilterOption(
                    id = "deck_jp",
                    rawName = "Japanese::Kanji",
                    displayPath = "Japanese / Kanji",
                    leafName = "Kanji",
                    depth = 1,
                    color = "#5a47e8",
                    icon = "🇯🇵",
                ),
            ),
            stats = stats,
            activityPoints = StatsFormatter.buildActivityPoints(stats.dailyActivity),
            forecastPoints = StatsFormatter.buildForecastPoints(stats.upcoming7d, today, ZoneOffset.UTC),
            gradeDistribution = StatsFormatter.buildGradeDistribution(stats),
            isLoading = false,
        )

        composeRule.setContent {
            RemTheme(appearance = AppAppearance.Light) {
                StatsScreenContent(
                    state = uiState,
                    onSelectRange = { selectedRange = it },
                    onSelectDeck = { selectedDeck = it },
                    onClearDeckFilter = { selectedDeck = null },
                    onSelectActivityBar = {},
                    onSelectForecastBar = {},
                    onRetry = {},
                )
            }
        }

        // Range selector interaction (visible at top of screen)
        composeRule.onNodeWithTag("stats.range.7D").performClick()
        composeRule.waitForIdle()
        assertEquals(StatsRange.Days7, selectedRange)

        composeRule.onNodeWithTag("stats.kpi.reviews").assertIsDisplayed().assertTextContains("42")
        composeRule.onNodeWithTag("stats.kpi.recall_rate").assertIsDisplayed().assertTextContains("88%")
        composeRule.onNodeWithTag("stats.kpi.current_streak").assertIsDisplayed().assertTextContains("6 days")
        composeRule.onNodeWithTag("stats.kpi.active_days").assertIsDisplayed().assertTextContains("9")

        composeRule.onNodeWithTag("stats.dailyActivityChart")
            .performScrollTo()
            .assertIsDisplayed()
            .assertContentDescriptionContains("42 reviews", substring = true)
        composeRule.onNodeWithTag("stats.upcomingForecastChart")
            .performScrollTo()
            .assertIsDisplayed()
            .assertContentDescriptionContains("11 cards due", substring = true)

        composeRule.onNodeWithTag("stats.grade.again").performScrollTo().assertIsDisplayed()
        composeRule.onNodeWithTag("stats.grade.good").performScrollTo().assertIsDisplayed()

        // By-deck row tap filters by deck
        composeRule.onNodeWithTag("stats.byDeck.deck_jp").performScrollTo().performClick()
        composeRule.waitForIdle()
        assertEquals("deck_jp", selectedDeck)
    }

    @Test
    fun rendersEmptyHistoryWithUpcomingForecastInDarkMode() {
        val today = LocalDate.of(2026, 4, 15)
        val stats = StatsModel(
            reviews = 0u,
            recallRatePercent = null,
            currentStreakDays = 0u,
            activeDays = 0u,
            dailyActivity = emptyList(),
            againCount = 0u,
            hardCount = 0u,
            goodCount = 0u,
            easyCount = 0u,
            byDeck = emptyList(),
            upcoming7d = listOf(ForecastDayModel("2026-04-15", 0L, 5u)),
        )

        val uiState = StatsUiState(
            range = StatsRange.Days30,
            stats = stats,
            forecastPoints = StatsFormatter.buildForecastPoints(stats.upcoming7d, today, ZoneOffset.UTC),
            isLoading = false,
        )

        composeRule.setContent {
            RemTheme(appearance = AppAppearance.Dark) {
                StatsScreenContent(
                    state = uiState,
                    onSelectRange = {},
                    onSelectDeck = {},
                    onClearDeckFilter = {},
                    onSelectActivityBar = {},
                    onSelectForecastBar = {},
                    onRetry = {},
                )
            }
        }

        composeRule.onNodeWithTag("stats.emptyHistoryCard").assertIsDisplayed()
        composeRule.onNodeWithText("No activity in this range").assertIsDisplayed()
        composeRule.onNodeWithTag("stats.upcomingForecastCard").assertIsDisplayed()
    }

    @Test
    fun tappingSelectedBarTogglesDeselectionInActivityAndForecastCharts() {
        val today = LocalDate.of(2026, 4, 15)
        val activityPoints = StatsFormatter.buildActivityPoints(
            listOf(
                DailyActivityModel("2026-04-13", 4u),
                DailyActivityModel("2026-04-14", 8u),
                DailyActivityModel("2026-04-15", 12u),
            ),
        )
        val forecastPoints = StatsFormatter.buildForecastPoints(
            listOf(
                ForecastDayModel("2026-04-15", 0L, 5u),
                ForecastDayModel("2026-04-16", 0L, 9u),
                ForecastDayModel("2026-04-17", 0L, 3u),
            ),
            today,
            ZoneOffset.UTC,
        )

        var selectedActivity by mutableStateOf<Int?>(null)
        var selectedForecast by mutableStateOf<Int?>(null)

        composeRule.setContent {
            RemTheme(appearance = AppAppearance.Light) {
                androidx.compose.foundation.layout.Column {
                    DailyActivityBarChart(
                        points = activityPoints,
                        range = StatsRange.Days7,
                        totalReviews = 24u,
                        activeDays = 3u,
                        selectedIndex = selectedActivity,
                        onSelectIndex = { selectedActivity = it },
                    )
                    UpcomingForecastBarChart(
                        points = forecastPoints,
                        selectedIndex = selectedForecast,
                        onSelectIndex = { selectedForecast = it },
                    )
                }
            }
        }

        // Tap center bar (index 1) of DailyActivityBarChart -> selects 1; tap again -> deselects to null
        composeRule.onNodeWithTag("stats.dailyActivityChart.canvas", useUnmergedTree = true)
            .performTouchInput { click(Offset(width * 0.5f, height * 0.5f)) }
        composeRule.waitForIdle()
        assertEquals(1, selectedActivity)

        composeRule.onNodeWithTag("stats.dailyActivityChart.canvas", useUnmergedTree = true)
            .performTouchInput { click(Offset(width * 0.5f, height * 0.5f)) }
        composeRule.waitForIdle()
        assertNull(selectedActivity)

        // Tap center bar (index 1) of UpcomingForecastBarChart -> selects 1; tap again -> deselects to null
        composeRule.onNodeWithTag("stats.upcomingForecastChart.canvas", useUnmergedTree = true)
            .performTouchInput { click(Offset(width * 0.5f, height * 0.5f)) }
        composeRule.waitForIdle()
        assertEquals(1, selectedForecast)

        composeRule.onNodeWithTag("stats.upcomingForecastChart.canvas", useUnmergedTree = true)
            .performTouchInput { click(Offset(width * 0.5f, height * 0.5f)) }
        composeRule.waitForIdle()
        assertNull(selectedForecast)
    }

    @Test
    fun topAppBarSettingsIconIsHiddenWhenRailNavigationIsActive() {
        var showRail by mutableStateOf(false)
        val uiState = StatsUiState(
            range = StatsRange.Days30,
            stats = StatsModel(
                reviews = 0u,
                recallRatePercent = null,
                currentStreakDays = 0u,
                activeDays = 0u,
                dailyActivity = emptyList(),
                againCount = 0u,
                hardCount = 0u,
                goodCount = 0u,
                easyCount = 0u,
                byDeck = emptyList(),
                upcoming7d = emptyList(),
            ),
            isLoading = false,
        )

        composeRule.setContent {
            CompositionLocalProvider(LocalShowRailNavigation provides showRail) {
                RemTheme(appearance = AppAppearance.Light) {
                    StatsScreenContent(
                        state = uiState,
                        onSelectRange = {},
                        onSelectDeck = {},
                        onClearDeckFilter = {},
                        onSelectActivityBar = {},
                        onSelectForecastBar = {},
                        onRetry = {},
                        onOpenSettings = {},
                    )
                }
            }
        }

        composeRule.onNodeWithTag("stats.settingsButton").assertIsDisplayed()

        showRail = true
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("stats.settingsButton").assertDoesNotExist()
    }
}
