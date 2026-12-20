package com.shettyh.rem.features.settings

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import com.shettyh.rem.TestRemAppServices
import com.shettyh.rem.contracts.InMemoryAppPreferencesStore
import com.shettyh.rem.contracts.InMemoryImportHandoffQueue
import com.shettyh.rem.contracts.LocalRemAppServices
import com.shettyh.rem.contracts.NoOpBillingCoordinator
import com.shettyh.rem.contracts.NoOpReminderCoordinator
import com.shettyh.rem.contracts.NoOpWidgetRefreshTrigger
import com.shettyh.rem.contracts.PlainTextCardContentRenderer
import com.shettyh.rem.ffi.AuthProvidersModel
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.PendingOAuthState
import com.shettyh.rem.ffi.PendingOAuthStore
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.sync.OAuthManager
import com.shettyh.rem.sync.SyncController
import com.shettyh.rem.ui.theme.AppAppearance
import com.shettyh.rem.ui.theme.CardTextSize
import com.shettyh.rem.ui.theme.RemLayout
import com.shettyh.rem.ui.theme.RemTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w900dp-h900dp")
class SettingsScreenTest {

    @get:Rule
    val composeRule = createComposeRule()

    private class InMemoryPendingStore : PendingOAuthStore {
        private var current: PendingOAuthState? = null
        override fun savePendingOAuth(pending: PendingOAuthState) {
            current = pending
        }

        override fun loadPendingOAuth(nowMs: Long): PendingOAuthState? = current
        override fun clearPendingOAuth() {
            current = null
        }
    }

    @Test
    fun capsSignedOutOAuthActionButtonWidthsOnWideViewportAndUpdatesPreferences() {
        val backing = FakeRemEngine()
        val engine = object : RemEngine by backing {
            override suspend fun fetchAuthProviders(serverUrl: String): AuthProvidersModel =
                AuthProvidersModel(
                    google = true,
                    apple = true,
                    devToken = true,
                    subscriptionRequired = false,
                    upgradeUrl = null,
                )
        }
        val prefs = InMemoryAppPreferencesStore()
        val syncController = SyncController(engine = engine)
        val services = TestRemAppServices(
            engine = engine,
            cardRenderer = PlainTextCardContentRenderer,
            syncCoordinator = syncController,
            billingCoordinator = NoOpBillingCoordinator(),
            widgetRefreshTrigger = NoOpWidgetRefreshTrigger(),
            reminderCoordinator = NoOpReminderCoordinator(),
            importHandoffQueue = InMemoryImportHandoffQueue(),
            appPreferences = prefs,
        )
        val oauthManager = OAuthManager(
            engine = engine,
            pendingOAuthStore = InMemoryPendingStore(),
            syncController = syncController,
        )
        val vm = SettingsViewModel(
            engine = engine,
            appPreferences = prefs,
            syncCoordinator = syncController,
            billingCoordinator = services.billingCoordinator,
            reminderCoordinator = services.reminderCoordinator,
            oauthManager = oauthManager,
        )

        composeRule.setContent {
            CompositionLocalProvider(LocalRemAppServices provides services) {
                RemTheme(appearance = AppAppearance.Light) {
                    SettingsScreen(
                        onBack = {},
                        oauthManager = oauthManager,
                        viewModel = vm,
                    )
                }
            }
        }

        composeRule.waitUntil(timeoutMillis = 3_000L) {
            vm.uiState.value.oauthState.providers != null
        }
        composeRule.waitForIdle()

        // Appearance group + theme/text size controls work
        composeRule.onNodeWithTag("settings.themeSelector").assertIsDisplayed()
        composeRule.onNodeWithTag("settings.cardTextSizeSelector").assertIsDisplayed()
        composeRule.onNodeWithTag("settings.theme.dark")
            .assertIsDisplayed()
            .performSemanticsAction(SemanticsActions.OnClick)
        composeRule.waitForIdle()
        assertEquals(AppAppearance.Dark, prefs.preferences.value.appearance)
        composeRule.onNodeWithTag("settings.textSize.large")
            .assertIsDisplayed()
            .performSemanticsAction(SemanticsActions.OnClick)
        composeRule.waitForIdle()
        assertEquals(CardTextSize.Large, prefs.preferences.value.cardTextSize)

        // Signed-out auth buttons must be capped at RemLayout.compactActionMaxWidth (380.dp) on wide screens
        val maxWidthPx = with(composeRule.density) { RemLayout.compactActionMaxWidth.toPx() } + 1f

        composeRule.onNodeWithTag("settings.list")
            .performScrollToNode(hasTestTag("settings.signInGoogleButton"))
        val googleBounds = composeRule.onNodeWithTag("settings.signInGoogleButton")
            .assertIsDisplayed()
            .fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Google sign-in button width ${googleBounds.width}px exceeded compactActionMaxWidth ${maxWidthPx}px",
            googleBounds.width <= maxWidthPx,
        )

        composeRule.onNodeWithTag("settings.list")
            .performScrollToNode(hasTestTag("settings.signInAppleButton"))
        val appleBounds = composeRule.onNodeWithTag("settings.signInAppleButton")
            .assertIsDisplayed()
            .fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Apple sign-in button width ${appleBounds.width}px exceeded compactActionMaxWidth ${maxWidthPx}px",
            appleBounds.width <= maxWidthPx,
        )

        composeRule.onNodeWithTag("settings.list")
            .performScrollToNode(hasTestTag("settings.connectDevTokenButton"))
        val devTokenBounds = composeRule.onNodeWithTag("settings.connectDevTokenButton")
            .assertIsDisplayed()
            .fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Dev token button width ${devTokenBounds.width}px exceeded compactActionMaxWidth ${maxWidthPx}px",
            devTokenBounds.width <= maxWidthPx,
        )

        // Grouped sections render cleanly
        composeRule.onNodeWithTag("settings.list")
            .performScrollToNode(hasTestTag("settings.remindersToggle"))
        composeRule.onNodeWithText("Daily Reminders").assertIsDisplayed()
    }
}
