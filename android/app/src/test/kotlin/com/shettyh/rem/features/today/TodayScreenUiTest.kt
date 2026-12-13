package com.shettyh.rem.features.today

import androidx.compose.runtime.CompositionLocalProvider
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
import com.shettyh.rem.ui.theme.LocalShowRailNavigation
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
    fun rendersHeroDeckTreeAddMenuAndTriggersCallbacks() {
        var studyDeckArg: String? = "unset"
        var openedDeckId: String? = null
        var quickCaptureClicked = false
        var createDeckClicked = false
        var importApkgClicked = false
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
                    id = "d_lang",
                    name = "Languages",
                    color = "#5a47e8",
                    icon = "🌍",
                    totalCards = 10u,
                    dueCount = 2u,
                    newDueCount = 1u,
                    masteredRatio = 0.5,
                    desiredRetention = 0.90,
                ),
                DeckSummaryModel(
                    id = "d_jp",
                    name = "Languages::Japanese",
                    color = "#5a47e8",
                    icon = "🇯🇵",
                    totalCards = 120u,
                    dueCount = 12u,
                    newDueCount = 4u,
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
                    onCreateDeck = { createDeckClicked = true },
                    onImportApkg = { importApkgClicked = true },
                )
            }
        }

        // Date header, subtitle, inline sync status
        composeRule.onNodeWithTag("today.dateHeader").assertIsDisplayed()
        composeRule.onNodeWithTag("today.subtitle").assertTextContains("14 cards due across 2 decks")
        composeRule.onNodeWithTag("today.syncBadge").assertIsDisplayed()
        composeRule.onNodeWithText("Synced").assertIsDisplayed()

        // Quiet Paper hero card
        composeRule.onNodeWithTag("today.heroCard").assertIsDisplayed()
        composeRule.onNodeWithTag("today.totalDue").assertTextContains("14")
        composeRule.onNodeWithTag("today.dueBreakdown").assertTextContains("5 new · 9 review · ~4 min")
        composeRule.onNodeWithTag("today.streakBadge").assertTextContains("7d streak")
        composeRule.onNodeWithText("Start review").assertIsDisplayed()

        // Hierarchical deck tree inside RemGroupedSection
        composeRule.onNodeWithText("Your Decks").assertIsDisplayed()
        composeRule.onNodeWithText("2 decks").assertIsDisplayed()
        composeRule.onNodeWithTag("today.deckRow.d_lang").assertIsDisplayed()
        composeRule.onNodeWithTag("today.deckRow.d_jp").assertIsDisplayed()

        // Collapse parent hides child subdeck, expand brings it back
        composeRule.onNodeWithTag("today.toggle.Languages").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("today.deckRow.d_jp").assertDoesNotExist()

        composeRule.onNodeWithTag("today.toggle.Languages").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("today.deckRow.d_jp").assertIsDisplayed()

        // Tapping deck row opens deck detail
        composeRule.onNodeWithTag("today.deckRow.d_jp").performClick()
        assertEquals("d_jp", openedDeckId)

        // Tapping due pill starts study for that deck
        composeRule.onNodeWithTag("today.deckStudy.d_jp").performClick()
        assertEquals("d_jp", studyDeckArg)

        // Tapping Start review CTA studies all due decks (null deckId)
        composeRule.onNodeWithTag("today.studyAllButton").performClick()
        assertEquals(null, studyDeckArg)

        // '+' toolbar menu offers New Card, New Deck, Import .apkg
        composeRule.onNodeWithTag("today.addMenu").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("today.quickCaptureButton").performClick()
        assertTrue(quickCaptureClicked)

        composeRule.onNodeWithTag("today.addMenu").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("today.menu.newDeck").performClick()
        assertTrue(createDeckClicked)

        composeRule.onNodeWithTag("today.addMenu").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("today.menu.importApkg").performClick()
        assertTrue(importApkgClicked)

        // Tapping sync badge opens settings
        composeRule.onNodeWithTag("today.syncBadge").performClick()
        assertTrue(settingsClicked)
    }

    @Test
    fun zeroDeckTodayOffersCreateAndImportActions() {
        val actions = mutableListOf<String>()
        val summary = TodaySummaryModel(
            totalDue = 0u,
            newDue = 0u,
            reviewDue = 0u,
            estimatedMinutes = 0u,
            reviewedToday = 0u,
            recallTodayPercent = null,
            currentStreakDays = 0u,
            decks = emptyList(),
        )

        composeRule.setContent {
            RemTheme {
                TodayScreenContent(
                    uiState = TodayUiState(summary = summary, isLoading = false),
                    onPullToRefresh = {},
                    onRetry = {},
                    onDismissError = {},
                    onStartStudy = {},
                    onOpenDeck = {},
                    onQuickCapture = {},
                    onOpenSettings = {},
                    onCreateDeck = { actions += "create" },
                    onImportApkg = { actions += "import" },
                )
            }
        }

        composeRule.onNodeWithText("No decks yet").assertIsDisplayed()
        composeRule.onNodeWithTag("today.createFirstDeckButton").performScrollTo().performClick()
        assertEquals(listOf("create"), actions)
        composeRule.onNodeWithTag("today.importApkgButton").performScrollTo().performClick()
        assertEquals(listOf("create", "import"), actions)
    }

    @Test
    fun rendersCaughtUpCalmStateAndSuppressesSettingsWhenRailNavigationActive() {
        val summary = TodaySummaryModel(
            totalDue = 0u,
            newDue = 0u,
            reviewDue = 0u,
            estimatedMinutes = 0u,
            reviewedToday = 15u,
            recallTodayPercent = 93u,
            currentStreakDays = 4u,
            decks = listOf(
                DeckSummaryModel(
                    id = "d_bio",
                    name = "Biology",
                    color = "#1e9b5e",
                    icon = "🧬",
                    totalCards = 25u,
                    dueCount = 0u,
                    newDueCount = 0u,
                    masteredRatio = 0.8,
                    desiredRetention = 0.90,
                ),
            ),
        )

        composeRule.setContent {
            CompositionLocalProvider(LocalShowRailNavigation provides true) {
                RemTheme {
                    TodayScreenContent(
                        uiState = TodayUiState(
                            summary = summary,
                            isLoading = false,
                        ),
                        onPullToRefresh = {},
                        onRetry = {},
                        onDismissError = {},
                        onStartStudy = {},
                        onOpenDeck = {},
                        onQuickCapture = {},
                        onOpenSettings = {},
                    )
                }
            }
        }

        composeRule.onNodeWithText("All caught up for today").assertIsDisplayed()
        composeRule.onNodeWithText("15 reviewed today · 93% recall · 4d streak").assertIsDisplayed()
        composeRule.onNodeWithTag("today.settingsButton").assertDoesNotExist()
    }

    @Test
    @Config(qualifiers = "w900dp-h720dp")
    fun rendersWideResponsiveHeroAndVirtualFolderCollapse() {
        var studyDeckArg: String? = "unset"
        val summary = TodaySummaryModel(
            totalDue = 6u,
            newDue = 2u,
            reviewDue = 4u,
            estimatedMinutes = 2u,
            reviewedToday = 0u,
            recallTodayPercent = null,
            currentStreakDays = 3u,
            decks = listOf(
                DeckSummaryModel(
                    id = "d_cardio",
                    name = "Medicine::Cardiology",
                    color = "#dc2a2f",
                    icon = "🩺",
                    totalCards = 30u,
                    dueCount = 6u,
                    newDueCount = 2u,
                    masteredRatio = 0.4,
                    desiredRetention = 0.90,
                ),
            ),
        )

        composeRule.setContent {
            RemTheme {
                TodayScreenContent(
                    uiState = TodayUiState(
                        summary = summary,
                        isLoading = false,
                    ),
                    onPullToRefresh = {},
                    onRetry = {},
                    onDismissError = {},
                    onStartStudy = { studyDeckArg = it },
                    onOpenDeck = {},
                    onQuickCapture = {},
                    onOpenSettings = {},
                )
            }
        }

        composeRule.onNodeWithTag("today.heroCard").assertIsDisplayed()
        composeRule.onNodeWithTag("today.totalDue").assertTextContains("6")
        composeRule.onNodeWithTag("today.streakBadge").assertTextContains("3d streak")
        composeRule.onNodeWithTag("today.studyAllButton").assertIsDisplayed().performClick()
        assertEquals(null, studyDeckArg)

        // Virtual ancestor folder Medicine collapses/expands child Cardiology
        composeRule.onNodeWithTag("today.deckRow.group:Medicine").assertIsDisplayed()
        composeRule.onNodeWithTag("today.deckRow.d_cardio").assertIsDisplayed()
        composeRule.onNodeWithTag("today.deckRow.group:Medicine").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("today.deckRow.d_cardio").assertDoesNotExist()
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
