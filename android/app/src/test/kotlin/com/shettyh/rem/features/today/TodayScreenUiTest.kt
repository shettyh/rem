package com.shettyh.rem.features.today

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import com.shettyh.rem.contracts.SyncUiState
import com.shettyh.rem.features.onboarding.FirstRunScreen
import com.shettyh.rem.ffi.DeckSummaryModel
import com.shettyh.rem.ffi.SyncModeModel
import com.shettyh.rem.ffi.SyncStatusModel
import com.shettyh.rem.ffi.TodaySummaryModel
import com.shettyh.rem.ui.theme.RemTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h891dp")
class TodayScreenUiTest {

    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun rendersAllTodaySummaryMetricsAndTriggersCallbacks() {
        var studyDeckArg: String? = "unset"
        var openedDeckId: String? = null
        var quickCaptureClicked = false
        var settingsClicked = false

        val summary = TodaySummaryModel(
            totalDue = 14u,
            newDue = 5u,
            reviewDue = 9u,
            estimatedMinutes = 4u,
            reviewedToday = 22u,
            recallTodayPercent = 91u,
            currentStreakDays = 7u,
            decks = listOf(
                DeckSummaryModel(
                    id = "d_jp",
                    name = "Languages::Japanese",
                    color = "#5a47e8",
                    icon = "🇯🇵",
                    totalCards = 120u,
                    dueCount = 14u,
                    newDueCount = 5u,
                    masteredRatio = 0.65,
                    desiredRetention = 0.90,
                ),
            ),
        )
        val syncState = SyncUiState(
            status = SyncStatusModel(
                mode = SyncModeModel.Cloud,
                signedIn = true,
                serverUrl = "https://rem-sync.shettyh.fyi",
                defaultServerUrl = "https://rem-sync.shettyh.fyi",
                accountId = "usr_1",
                email = "reader@example.com",
                provider = "google",
                pendingOutboxCount = 0uL,
                lastSeq = 12uL,
            ),
        )

        composeRule.setContent {
            RemTheme {
                TodayScreenContent(
                    uiState = TodayUiState(
                        summary = summary,
                        isLoading = false,
                        syncState = syncState,
                    ),
                    onPullToRefresh = {},
                    onRetry = {},
                    onDismissError = {},
                    onStartStudy = { studyDeckArg = it },
                    onOpenDeck = { openedDeckId = it },
                    onQuickCapture = { quickCaptureClicked = true },
                    onOpenSettings = { settingsClicked = true },
                )
            }
        }

        composeRule.onNodeWithTag("today.totalDue").assertTextContains("14")
        composeRule.onNodeWithTag("today.newDue").assertTextContains("5 new")
        composeRule.onNodeWithTag("today.reviewDue").assertTextContains("9 review")
        composeRule.onNodeWithTag("today.estimatedMinutes").assertTextContains("~4 min")
        composeRule.onNodeWithText("22").assertIsDisplayed()
        composeRule.onNodeWithText("91%").assertIsDisplayed()
        composeRule.onNodeWithText("7d").assertIsDisplayed()
        composeRule.onNodeWithTag("today.syncBadge").assertIsDisplayed()
        composeRule.onNodeWithText("Synced").assertIsDisplayed()
        composeRule.onNodeWithText("Languages / Japanese").assertIsDisplayed()

        composeRule.onNodeWithTag("today.studyAllButton").performClick()
        assertEquals(null, studyDeckArg)

        composeRule.onNodeWithTag("today.deckDetailButton.d_jp").performClick()
        assertEquals("d_jp", openedDeckId)

        composeRule.onNodeWithTag("today.quickCaptureButton").performClick()
        assertTrue(quickCaptureClicked)

        composeRule.onNodeWithTag("today.syncBadge").performClick()
        assertTrue(settingsClicked)
    }

    @Test
    fun firstRunScreenOffersCreateDeckImportApkgAndSkipToToday() {
        var created = false
        var imported = false
        var skipped = false

        composeRule.setContent {
            RemTheme {
                FirstRunScreen(
                    onSkipToToday = { skipped = true },
                    onImportApkg = { imported = true },
                    onCreateFirstDeck = { created = true },
                )
            }
        }

        composeRule.onNodeWithText("Welcome to rem.").assertIsDisplayed()
        composeRule.onNodeWithTag("onboarding.createFirstDeck").performScrollTo().performClick()
        assertTrue(created)

        composeRule.onNodeWithTag("onboarding.importApkg").performScrollTo().performClick()
        assertTrue(imported)

        composeRule.onNodeWithTag("onboarding.skipToToday").performScrollTo().performClick()
        assertTrue(skipped)
    }
}
