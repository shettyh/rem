package com.shettyh.rem.sync

import android.app.Application
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import com.shettyh.rem.ffi.AndroidCredentialStore
import com.shettyh.rem.ffi.AuthProvidersModel
import com.shettyh.rem.ffi.ConnectResultModel
import com.shettyh.rem.ffi.FakeRemEngine
import com.shettyh.rem.ffi.OAuthProviderModel
import com.shettyh.rem.ffi.PendingOAuthState
import com.shettyh.rem.ffi.PendingOAuthStore
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ffi.RemEngineException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import java.io.File

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class OAuthManagerTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private class InMemoryPendingOAuthStore : PendingOAuthStore {
        var stored: PendingOAuthState? = null
        override fun savePendingOAuth(pending: PendingOAuthState) {
            stored = pending
        }

        override fun loadPendingOAuth(nowMs: Long): PendingOAuthState? {
            val current = stored ?: return null
            if (nowMs >= current.expiresAtMs) {
                stored = null
                return null
            }
            return current
        }

        override fun clearPendingOAuth() {
            stored = null
        }
    }

    /**
     * Wraps [FakeRemEngine] to record exact `finishOAuth` and `connectDevToken` arguments
     * (including `resetExistingBinding`).
     */
    private class RecordingRemEngine(
        val delegate: FakeRemEngine = FakeRemEngine(),
    ) : RemEngine by delegate {
        data class FinishCall(
            val serverUrl: String,
            val code: String,
            val pkceVerifier: String,
            val resetExistingBinding: Boolean,
        )

        data class DevTokenCall(
            val serverUrl: String,
            val token: String,
            val resetExistingBinding: Boolean,
        )

        val finishCalls = mutableListOf<FinishCall>()
        val devTokenCalls = mutableListOf<DevTokenCall>()

        override suspend fun finishOAuth(
            serverUrl: String,
            code: String,
            pkceVerifier: String,
            resetExistingBinding: Boolean,
            nowMs: Long,
        ): ConnectResultModel {
            finishCalls.add(FinishCall(serverUrl, code, pkceVerifier, resetExistingBinding))
            return delegate.finishOAuth(serverUrl, code, pkceVerifier, resetExistingBinding, nowMs)
        }

        override suspend fun connectDevToken(
            serverUrl: String,
            token: String,
            resetExistingBinding: Boolean,
            nowMs: Long,
        ): ConnectResultModel {
            devTokenCalls.add(DevTokenCall(serverUrl, token, resetExistingBinding))
            return delegate.connectDevToken(serverUrl, token, resetExistingBinding, nowMs)
        }
    }

    @Test
    fun fetchAuthProviders_supportsHostedDefaultSelfHostedAndRejectsInvalidUrl() = runTest {
        val engine = FakeRemEngine().apply {
            authProviders = AuthProvidersModel(
                google = true,
                apple = false,
                devToken = true,
                subscriptionRequired = false,
                upgradeUrl = null,
            )
        }
        val manager = OAuthManager(
            engine = engine,
            pendingOAuthStore = InMemoryPendingOAuthStore(),
        )

        val defaultResult = manager.fetchAuthProviders()
        assertTrue(defaultResult.isSuccess)
        assertEquals("https://rem-sync.shettyh.fyi", manager.state.value.serverUrl)
        assertTrue(manager.state.value.providers!!.devToken)

        val customResult = manager.fetchAuthProviders("  http://127.0.0.1:8787///  ")
        assertTrue(customResult.isSuccess)
        assertEquals("http://127.0.0.1:8787", manager.state.value.serverUrl)

        val invalidResult = manager.fetchAuthProviders("ftp://bad.server")
        assertTrue(invalidResult.isFailure)
        assertTrue(invalidResult.exceptionOrNull() is OAuthFlowException.InvalidServerUrl)
    }

    @Test
    fun connectDevToken_handlesAccountMismatchAndConfirmsSwitchWithReset() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val recording = RecordingRemEngine()
        val pokeClient = SyncPokeClient(
            scope = scope,
            sleepHandler = {},
            connectionHandler = SyncPokeClient.ConnectionHandler { _, _, _ ->
                CompletableDeferred<SyncPokeClient.DisconnectOutcome>().await()
            },
        )
        val syncController = SyncController(engine = recording, pokeClient = pokeClient, scope = scope)
        val manager = OAuthManager(
            engine = recording,
            pendingOAuthStore = InMemoryPendingOAuthStore(),
            syncController = syncController,
            scope = scope,
        )
        val context = ApplicationProvider.getApplicationContext<Application>()

        recording.delegate.nextError = RemEngineException.AccountMismatch(
            boundServerUrl = "https://rem-sync.shettyh.fyi",
            boundAccountId = "usr_old",
            incomingServerUrl = "http://127.0.0.1:8787",
            incomingAccountId = "acct_dev",
        )

        val first = manager.connectDevToken(
            token = "secret-dev-token",
            customServerUrl = "http://127.0.0.1:8787/",
        )
        assertTrue(first.isFailure)
        val pending = manager.state.value.pendingAccountSwitch as? PendingAccountSwitch.DevToken
        assertNotNull(pending)
        assertEquals("usr_old", pending!!.mismatch.boundAccountId)
        assertEquals("acct_dev", syncController.state.value.pendingAccountMismatch?.incomingAccountId)

        // User confirms account switch -> retries with resetExistingBinding = true
        val confirmed = manager.confirmAccountSwitch(context)
        assertTrue(confirmed.isSuccess)
        assertEquals(2, recording.devTokenCalls.size)
        assertFalse(recording.devTokenCalls[0].resetExistingBinding)
        assertTrue(recording.devTokenCalls[1].resetExistingBinding)
        assertNull(manager.state.value.pendingAccountSwitch)
        assertNull(syncController.state.value.pendingAccountMismatch)
        assertTrue(syncController.state.value.status?.signedIn == true)

        pokeClient.stop()
    }

    @Test
    fun browserLauncher_prefersCustomTabsAndFallsBackToStandardBrowser() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val targetUri = Uri.parse("https://rem-sync.shettyh.fyi/v1/auth/google?state=s1")

        // 1. Custom Tabs available -> uses Custom Tabs
        var customTabPkgUsed: String? = null
        var fallbackUsed = false
        val withCustomTabs = AndroidOAuthBrowserLauncher(
            customTabsPackageResolver = { "com.android.chrome" },
            customTabStarter = { _, pkg, _ -> customTabPkgUsed = pkg },
            browserFallbackStarter = { _, _ -> fallbackUsed = true },
        )
        assertTrue(withCustomTabs.launch(context, targetUri))
        assertEquals("com.android.chrome", customTabPkgUsed)
        assertFalse(fallbackUsed)

        // 2. No Custom Tabs provider -> falls back to ACTION_VIEW
        val noCustomTabs = AndroidOAuthBrowserLauncher(
            customTabsPackageResolver = { null },
            customTabStarter = { _, _, _ -> error("should not be called") },
            browserFallbackStarter = { _, _ -> fallbackUsed = true },
        )
        assertFalse(noCustomTabs.launch(context, targetUri))
        assertTrue(fallbackUsed)

        // 3. Neither Custom Tabs nor fallback browser available -> throws BrowserUnavailable
        val noBrowser = AndroidOAuthBrowserLauncher(
            customTabsPackageResolver = { "com.android.chrome" },
            customTabStarter = { _, _, _ -> throw ActivityNotFoundException("no chrome") },
            browserFallbackStarter = { _, _ -> throw ActivityNotFoundException("no browser") },
        )
        val thrown = runCatching { noBrowser.launch(context, targetUri) }.exceptionOrNull()
        assertTrue(thrown is OAuthFlowException.BrowserUnavailable)
    }

    @Test
    fun pkceStatePersistedInAndroidCredentialStore_survivesProcessDeathAndCallbackRunsBeforeOnResume() =
        runTest {
            val dispatcher = StandardTestDispatcher(testScheduler)
            val scope = TestScope(dispatcher)
            val context = ApplicationProvider.getApplicationContext<Application>()
            val storeFile = File(tempFolder.root, "oauth_cred_test.preferences_pb")
            val credentialStore = AndroidCredentialStore.createForFile(storeFile)
            val recording = RecordingRemEngine()
            var nowMs = 1_700_000_000_000L
            var launchedUri: Uri? = null

            // Process #1: start OAuth flow, persisting PKCE state to AndroidCredentialStore.
            val managerBeforeDeath = OAuthManager(
                engine = recording,
                pendingOAuthStore = credentialStore,
                browserLauncher = { _, uri ->
                    launchedUri = uri
                    true
                },
                scope = scope,
                clock = { nowMs },
            )
            val started = managerBeforeDeath.beginOAuth(context, OAuthProviderModel.Google)
            assertTrue(started.isSuccess)
            assertNotNull(launchedUri)
            val expectedState = launchedUri!!.getQueryParameter("state")!!
            val savedPending = credentialStore.loadPendingOAuth(nowMs)
            assertNotNull(savedPending)
            assertEquals(expectedState, savedPending!!.state)

            // Simulate process death: brand-new OAuthManager instance backed by the same CredentialStore.
            val pokeClient = SyncPokeClient(
                scope = scope,
                sleepHandler = {},
                connectionHandler = SyncPokeClient.ConnectionHandler { _, _, _ ->
                    CompletableDeferred<SyncPokeClient.DisconnectOutcome>().await()
                },
            )
            val syncController = SyncController(engine = recording, pokeClient = pokeClient, scope = scope)
            val managerAfterDeath = OAuthManager(
                engine = recording,
                pendingOAuthStore = credentialStore,
                syncController = syncController,
                scope = scope,
                clock = { nowMs + 60_000L }, // 1 minute later (within 10-min TTL)
            )

            // MainActivity.onCreate consumes forwarded callback BEFORE onResume runs.
            val callbackUri = Uri.parse("rem://auth/callback?code=auth_code_999&state=$expectedState")
            val forwardedIntent = OAuthRedirectActivity.buildForwardIntent(context, callbackUri)
            val consumed = managerAfterDeath.handleRedirectIntent(forwardedIntent)
            assertTrue(consumed)

            // MainActivity.onResume fires immediately after onCreate — MUST NOT wipe the in-flight callback!
            managerAfterDeath.onHostActivityResumed()

            scope.advanceUntilIdle()

            assertEquals(1, recording.finishCalls.size)
            assertEquals("auth_code_999", recording.finishCalls[0].code)
            assertEquals(savedPending.pkceVerifier, recording.finishCalls[0].pkceVerifier)
            assertFalse(managerAfterDeath.state.value.isAuthenticating)
            assertNull(managerAfterDeath.state.value.lastError)
            assertTrue(syncController.state.value.status?.signedIn == true)
            // PKCE state is cleared on completion.
            assertNull(credentialStore.loadPendingOAuth(nowMs + 60_000L))

            pokeClient.stop()
        }

    @Test
    fun pkceStateExpiresAfterTenMinutes() = runTest {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val store = InMemoryPendingOAuthStore()
        val recording = RecordingRemEngine()
        var nowMs = 1_000_000L
        var launchedUri: Uri? = null

        val manager = OAuthManager(
            engine = recording,
            pendingOAuthStore = store,
            browserLauncher = { _, uri ->
                launchedUri = uri
                true
            },
            clock = { nowMs },
        )

        assertTrue(manager.beginOAuth(context, OAuthProviderModel.Google).isSuccess)
        val state = launchedUri!!.getQueryParameter("state")!!

        // Advance past 10-minute TTL
        nowMs += AndroidCredentialStore.DEFAULT_OAUTH_TTL_MS + 1L
        val result = manager.completeOAuthCallback(
            Uri.parse("rem://auth/callback?code=late_code&state=$state"),
        )
        assertTrue(result.isFailure)
        assertTrue(result.exceptionOrNull() is OAuthFlowException.ExpiredOrMissingSession)
        assertTrue(recording.finishCalls.isEmpty())
    }

    @Test
    fun customTabSilentDismissal_resetsAuthStateAndClearsPkceOnResume() = runTest {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val store = InMemoryPendingOAuthStore()
        val manager = OAuthManager(
            engine = FakeRemEngine(),
            pendingOAuthStore = store,
            browserLauncher = { _, _ -> true },
        )

        assertTrue(manager.beginOAuth(context, OAuthProviderModel.Google).isSuccess)
        assertTrue(manager.state.value.isAuthenticating)
        assertNotNull(store.stored)

        // User closes Chrome Custom Tab via X / Back -> MainActivity.onResume runs with no callback.
        manager.onHostActivityResumed()

        assertFalse(manager.state.value.isAuthenticating)
        assertNull(manager.state.value.lastError)
        assertNull(store.stored)
    }

    @Test
    fun oauthCallbackValidation_rejectsStateMismatchProviderErrorAndMissingCode() = runTest {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val store = InMemoryPendingOAuthStore()
        val recording = RecordingRemEngine()
        var launchedUri: Uri? = null

        val manager = OAuthManager(
            engine = recording,
            pendingOAuthStore = store,
            browserLauncher = { _, uri ->
                launchedUri = uri
                true
            },
        )

        // 1. State mismatch
        manager.beginOAuth(context, OAuthProviderModel.Google)
        val mismatchResult = manager.completeOAuthCallback(
            Uri.parse("rem://auth/callback?code=abc&state=tampered_state"),
        )
        assertTrue(mismatchResult.exceptionOrNull() is OAuthFlowException.StateMismatch)
        assertNull(store.stored)

        // 2. Provider access_denied -> clean cancellation
        manager.beginOAuth(context, OAuthProviderModel.Google)
        val deniedResult = manager.completeOAuthCallback(
            Uri.parse("rem://auth/callback?error=access_denied"),
        )
        assertTrue(deniedResult.exceptionOrNull() is OAuthFlowException.Cancelled)
        assertNull(manager.state.value.lastError)
        assertNull(store.stored)

        // 3. Missing code
        manager.beginOAuth(context, OAuthProviderModel.Google)
        val validState = launchedUri!!.getQueryParameter("state")!!
        val missingCode = manager.completeOAuthCallback(
            Uri.parse("rem://auth/callback?state=$validState"),
        )
        assertTrue(missingCode.exceptionOrNull() is OAuthFlowException.MissingAuthorizationCode)
        assertTrue(recording.finishCalls.isEmpty())
    }

    @Test
    fun oauthAccountMismatch_confirmsReauthWithResetExistingBindingTrue() = runTest {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val store = InMemoryPendingOAuthStore()
        val metadataStore = InMemoryOAuthMetadataStore()
        val recording = RecordingRemEngine()
        var launchedUri: Uri? = null

        val manager = OAuthManager(
            engine = recording,
            pendingOAuthStore = store,
            metadataStore = metadataStore,
            browserLauncher = { _, uri ->
                launchedUri = uri
                true
            },
        )

        assertTrue(manager.beginOAuth(context, OAuthProviderModel.Google).isSuccess)
        val firstState = launchedUri!!.getQueryParameter("state")!!

        recording.delegate.nextError = RemEngineException.AccountMismatch(
            boundServerUrl = "https://rem-sync.shettyh.fyi",
            boundAccountId = "usr_bound",
            incomingServerUrl = "https://rem-sync.shettyh.fyi",
            incomingAccountId = "usr_new",
        )
        val firstFinish = manager.completeOAuthCallback(
            Uri.parse("rem://auth/callback?code=code1&state=$firstState"),
        )
        assertTrue(firstFinish.exceptionOrNull() is RemEngineException.AccountMismatch)
        assertTrue(manager.state.value.pendingAccountSwitch is PendingAccountSwitch.OAuth)

        // Confirm account switch -> starts fresh OAuth with resetExistingBinding = true
        assertTrue(manager.confirmAccountSwitch(context).isSuccess)
        val secondState = launchedUri!!.getQueryParameter("state")!!
        val secondFinish = manager.completeOAuthCallback(
            Uri.parse("rem://auth/callback?code=code2&state=$secondState"),
        )
        assertTrue(secondFinish.isSuccess)
        assertEquals(2, recording.finishCalls.size)
        assertFalse(recording.finishCalls[0].resetExistingBinding)
        assertTrue(recording.finishCalls[1].resetExistingBinding)
    }

    @Test
    fun oauthRedirectActivity_forwardsValidCallbackAndIgnoresUnrelatedDeepLinks() {
        val callbackUri = Uri.parse("rem://auth/callback/?code=xyz&state=st1")
        val activity = Robolectric.buildActivity(
            OAuthRedirectActivity::class.java,
            Intent(Intent.ACTION_VIEW, callbackUri),
        ).create().get()

        assertTrue(activity.isFinishing)
        val forwarded = shadowOf(activity).nextStartedActivity
        assertNotNull(forwarded)
        assertEquals(OAuthRedirectActivity.ACTION_OAUTH_CALLBACK, forwarded.action)
        assertEquals(OAuthRedirectActivity.MAIN_ACTIVITY_CLASS_NAME, forwarded.component?.className)
        assertEquals(callbackUri, OAuthRedirectActivity.extractCallbackUri(forwarded))
        assertTrue(
            (forwarded.flags and Intent.FLAG_ACTIVITY_CLEAR_TOP) != 0 &&
                (forwarded.flags and Intent.FLAG_ACTIVITY_SINGLE_TOP) != 0,
        )

        // Unrelated deep link (rem://today) must NOT be forwarded by OAuthRedirectActivity.
        val ignoredActivity = Robolectric.buildActivity(
            OAuthRedirectActivity::class.java,
            Intent(Intent.ACTION_VIEW, Uri.parse("rem://today")),
        ).create().get()
        assertTrue(ignoredActivity.isFinishing)
        assertNull(shadowOf(ignoredActivity).nextStartedActivity)
    }

    @Test
    fun signOutAndDeleteCloudAccount_clearPendingPkceAndSignOut() = runTest {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val store = InMemoryPendingOAuthStore()
        val engine = FakeRemEngine()
        val manager = OAuthManager(
            engine = engine,
            pendingOAuthStore = store,
            browserLauncher = { _, _ -> true },
        )

        manager.beginOAuth(context, OAuthProviderModel.Google)
        assertNotNull(store.stored)
        assertTrue(manager.signOut().isSuccess)
        assertNull(store.stored)
        assertFalse(manager.state.value.isAuthenticating)

        manager.beginOAuth(context, OAuthProviderModel.Google)
        assertNotNull(store.stored)
        assertTrue(manager.deleteCloudAccount().isSuccess)
        assertNull(store.stored)
        assertFalse(manager.state.value.isAuthenticating)
    }
}
