package com.shettyh.rem.features.search

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performTextInput
import com.shettyh.rem.TestRemAppServices
import com.shettyh.rem.contracts.InMemoryAppPreferencesStore
import com.shettyh.rem.contracts.InMemoryImportHandoffQueue
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.NoOpBillingCoordinator
import com.shettyh.rem.contracts.NoOpReminderCoordinator
import com.shettyh.rem.contracts.NoOpSyncCoordinator
import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.contracts.PlainTextCardContentRenderer
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ui.theme.AppAppearance
import com.shettyh.rem.ui.theme.LocalShowRailNavigation
import com.shettyh.rem.ui.theme.RemTheme
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w411dp-h915dp")
class SearchScreenTest {

    @get:Rule
    val composeRule = createComposeRule()

    private fun createServices(engine: FakeRemEngine): TestRemAppServices = TestRemAppServices(
        engine = engine,
        cardRenderer = PlainTextCardContentRenderer,
        syncCoordinator = NoOpSyncCoordinator(),
        billingCoordinator = NoOpBillingCoordinator(),
        widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
        reminderCoordinator = NoOpReminderCoordinator(),
        importHandoffQueue = InMemoryImportHandoffQueue(),
        appPreferences = InMemoryAppPreferencesStore(),
    )

    @Test
    fun displaysGroupedDecksWithDisplayPathAndHidesSettingsWhenRailActive() {
        val engine = FakeRemEngine()
        val deck = runBlocking {
            val d = engine.createDeck("Languages::Japanese", "#5a47e8", "🇯🇵", 1_000L)
            engine.createCardOrCloze(d.id, "Japanese kanji for water", "水 (mizu)", listOf("n5"), 1_000L)
            d
        }
        val services = createServices(engine)
        val viewModel = SearchViewModel(
            engine = engine,
            syncCoordinator = services.syncCoordinator,
            debounceMs = 0L,
        )

        var showRail by mutableStateOf(false)

        composeRule.setContent {
            CompositionLocalProvider(
                LocalRemAppServices provides services,
                LocalShowRailNavigation provides showRail,
            ) {
                RemTheme(appearance = AppAppearance.Light) {
                    SearchScreen(
                        onOpenDeck = {},
                        onEditCard = {},
                        onOpenSettings = {},
                        viewModel = viewModel,
                    )
                }
            }
        }

        // Settings button is shown on compact layout and hidden when NavigationRail is active
        composeRule.onNodeWithTag("search.settingsButton").assertIsDisplayed()
        showRail = true
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("search.settingsButton").assertDoesNotExist()

        // Suggested decks list uses DeckTreeBuilder.displayPath
        composeRule.onNodeWithTag("search.suggestedDecksList").assertIsDisplayed()
        composeRule.onNodeWithText("Languages / Japanese").assertIsDisplayed()

        // Search surfaces grouped Matching Decks above Matching Cards
        composeRule.onNodeWithTag("search.input").performTextInput("Japanese")
        composeRule.waitForIdle()

        val decksHeaderTop = composeRule.onNodeWithTag("search.decksHeader")
            .assertIsDisplayed()
            .fetchSemanticsNode().boundsInRoot.top
        val cardsHeaderTop = composeRule.onNodeWithTag("search.cardsHeader")
            .assertIsDisplayed()
            .fetchSemanticsNode().boundsInRoot.top
        assertTrue(decksHeaderTop < cardsHeaderTop)
        composeRule.onNodeWithTag("search.deckRow.${deck.id}").assertIsDisplayed()
    }

    @Test
    fun rendersEmptyStateCleanlyInDarkMode() {
        val engine = FakeRemEngine()
        val services = createServices(engine)
        val viewModel = SearchViewModel(
            engine = engine,
            syncCoordinator = services.syncCoordinator,
            debounceMs = 0L,
        )

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme(appearance = AppAppearance.Dark) {
                    SearchScreen(
                        onOpenDeck = {},
                        onEditCard = {},
                        onCreateDeck = {},
                        viewModel = viewModel,
                    )
                }
            }
        }

        composeRule.onNodeWithTag("search.emptyCollection").assertIsDisplayed()
        composeRule.onNodeWithText("Search your collection").assertIsDisplayed()
    }
}
