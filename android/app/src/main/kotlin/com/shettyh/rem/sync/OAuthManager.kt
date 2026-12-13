package com.shettyh.rem.sync

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.browser.customtabs.CustomTabsClient
import androidx.browser.customtabs.CustomTabsIntent
import com.shettyh.rem.contracts.AccountMismatchInfo
import com.shettyh.rem.ffi.AndroidCredentialStore
import com.shettyh.rem.ffi.AuthProvidersModel
import com.shettyh.rem.ffi.ConnectResultModel
import com.shettyh.rem.ffi.OAuthProviderModel
import com.shettyh.rem.ffi.PendingOAuthState
import com.shettyh.rem.ffi.PendingOAuthStore
import com.shettyh.rem.ffi.RemEngine
import com.shettyh.rem.ffi.RemEngineException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.net.URI

sealed class OAuthFlowException(
    override val message: String,
    cause: Throwable? = null,
) : Exception(message, cause) {
    class InvalidServerUrl(val serverUrl: String) :
        OAuthFlowException("Enter a valid http:// or https:// server URL.")

    class InvalidAuthorizeUrl :
        OAuthFlowException("Could not construct sign-in URL.")

    class BrowserUnavailable(cause: Throwable? = null) :
        OAuthFlowException("No browser app is available to complete sign-in.", cause)

    class Cancelled :
        OAuthFlowException("Sign-in was cancelled.")

    class ProviderError(val errorCode: String, val errorDescription: String? = null) :
        OAuthFlowException(errorDescription?.takeIf { it.isNotBlank() } ?: "Sign-in failed ($errorCode).")

    class ExpiredOrMissingSession :
        OAuthFlowException("Sign-in session expired. Please try again.")

    class StateMismatch :
        OAuthFlowException("Sign-in state verification failed. Please try again.")

    class MissingAuthorizationCode :
        OAuthFlowException("Sign-in response did not include an authorization code.")
}

sealed class PendingAccountSwitch {
    abstract val serverUrl: String
    abstract val mismatch: AccountMismatchInfo

    data class OAuth(
        override val serverUrl: String,
        val provider: OAuthProviderModel,
        override val mismatch: AccountMismatchInfo,
    ) : PendingAccountSwitch()

    data class DevToken(
        override val serverUrl: String,
        val token: String,
        override val mismatch: AccountMismatchInfo,
    ) : PendingAccountSwitch()
}

data class OAuthUiState(
    val serverUrl: String = "",
    val defaultServerUrl: String = "",
    val providers: AuthProvidersModel? = null,
    val isLoadingProviders: Boolean = false,
    val isAuthenticating: Boolean = false,
    val pendingAccountSwitch: PendingAccountSwitch? = null,
    val lastError: String? = null,
)

/**
 * Abstraction for launching the OAuth authorization URL in Chrome Custom Tabs with
 * standard browser fallback so unit tests can inspect launched URLs and simulate
 * missing Custom Tabs or missing browsers deterministically.
 */
fun interface OAuthBrowserLauncher {
    /**
     * Launch [authorizeUri]. Returns `true` if Chrome Custom Tabs was used, `false` if
     * standard `ACTION_VIEW` fallback was used. Throws [OAuthFlowException.BrowserUnavailable]
     * if no browser can handle the URI.
     */
    fun launch(context: Context, authorizeUri: Uri): Boolean
}

class AndroidOAuthBrowserLauncher(
    private val customTabsPackageResolver: (Context) -> String? = { ctx ->
        runCatching { CustomTabsClient.getPackageName(ctx, null) }.getOrNull()
    },
    private val customTabStarter: (Context, String, Uri) -> Unit = { ctx, pkg, uri ->
        val customTabsIntent = CustomTabsIntent.Builder()
            .setShowTitle(true)
            .build()
        customTabsIntent.intent.setPackage(pkg)
        if (ctx !is Activity) {
            customTabsIntent.intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        customTabsIntent.launchUrl(ctx, uri)
    },
    private val browserFallbackStarter: (Context, Uri) -> Unit = { ctx, uri ->
        val fallback = Intent(Intent.ACTION_VIEW, uri).apply {
            addCategory(Intent.CATEGORY_BROWSABLE)
            if (ctx !is Activity) {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        }
        ctx.startActivity(fallback)
    },
) : OAuthBrowserLauncher {

    override fun launch(context: Context, authorizeUri: Uri): Boolean {
        val customTabsPkg = customTabsPackageResolver(context)
        if (!customTabsPkg.isNullOrBlank()) {
            try {
                customTabStarter(context, customTabsPkg, authorizeUri)
                return true
            } catch (_: ActivityNotFoundException) {
                // Fall through to standard browser ACTION_VIEW fallback.
            }
        }

        try {
            browserFallbackStarter(context, authorizeUri)
            return false
        } catch (e: ActivityNotFoundException) {
            throw OAuthFlowException.BrowserUnavailable(e)
        }
    }
}

data class PendingOAuthMetadata(
    val state: String,
    val provider: OAuthProviderModel,
    val resetExistingBinding: Boolean,
)

interface OAuthMetadataStore {
    fun save(metadata: PendingOAuthMetadata)
    fun load(state: String): PendingOAuthMetadata?
    fun clear()
}

class InMemoryOAuthMetadataStore : OAuthMetadataStore {
    @Volatile
    private var current: PendingOAuthMetadata? = null

    override fun save(metadata: PendingOAuthMetadata) {
        current = metadata
    }

    override fun load(state: String): PendingOAuthMetadata? =
        current?.takeIf { it.state == state }

    override fun clear() {
        current = null
    }
}

class SharedPrefsOAuthMetadataStore(
    context: Context,
) : OAuthMetadataStore {
    private val prefs = (context.applicationContext ?: context)
        .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    override fun save(metadata: PendingOAuthMetadata) {
        prefs.edit()
            .putString(KEY_STATE, metadata.state)
            .putString(KEY_PROVIDER, metadata.provider.name)
            .putBoolean(KEY_RESET, metadata.resetExistingBinding)
            .apply()
    }

    override fun load(state: String): PendingOAuthMetadata? {
        val savedState = prefs.getString(KEY_STATE, null) ?: return null
        if (savedState != state) return null
        val providerName = prefs.getString(KEY_PROVIDER, OAuthProviderModel.Google.name)
        val provider = runCatching {
            OAuthProviderModel.valueOf(providerName ?: OAuthProviderModel.Google.name)
        }.getOrDefault(OAuthProviderModel.Google)
        val reset = prefs.getBoolean(KEY_RESET, false)
        return PendingOAuthMetadata(
            state = savedState,
            provider = provider,
            resetExistingBinding = reset,
        )
    }

    override fun clear() {
        prefs.edit().clear().apply()
    }

    companion object {
        private const val PREFS_NAME = "rem_oauth_metadata"
        private const val KEY_STATE = "state"
        private const val KEY_PROVIDER = "provider"
        private const val KEY_RESET = "reset_existing_binding"
    }
}

/**
 * Coordinates OAuth PKCE sign-in, self-hosted server selection, `DEV_AUTH_TOKEN` connection,
 * process-death PKCE persistence ([PendingOAuthStore]), Custom Tab silent-dismissal recovery,
 * `AccountMismatch` confirmation, sign-out, and permanent cloud account deletion.
 */
class OAuthManager(
    private val engine: RemEngine,
    private val pendingOAuthStore: PendingOAuthStore,
    private val syncController: SyncController? = null,
    private val browserLauncher: OAuthBrowserLauncher = AndroidOAuthBrowserLauncher(),
    private val metadataStore: OAuthMetadataStore = InMemoryOAuthMetadataStore(),
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    private val clock: () -> Long = { System.currentTimeMillis() },
    private val pkceTtlMs: Long = AndroidCredentialStore.DEFAULT_OAUTH_TTL_MS,
) {
    private val _state = MutableStateFlow(OAuthUiState())
    val state: StateFlow<OAuthUiState> = _state.asStateFlow()

    private val lifecycleLock = Any()

    @Volatile
    private var awaitingBrowserReturn: Boolean = false

    @Volatile
    private var callbackConsumedBeforeResume: Boolean = false

    @Volatile
    private var isFinishingCallback: Boolean = false

    suspend fun loadDefaultServerUrl(): String {
        val url = normalizeServerUrl(engine.defaultCloudServerUrl())
            ?: engine.defaultCloudServerUrl().trim().trimEnd('/')
        _state.update { current ->
            current.copy(
                defaultServerUrl = url,
                serverUrl = current.serverUrl.ifBlank { url },
            )
        }
        return url
    }

    suspend fun fetchAuthProviders(customServerUrl: String? = null): Result<AuthProvidersModel> {
        val targetUrl = resolveTargetServerUrl(customServerUrl)
            ?: return Result.failure(
                OAuthFlowException.InvalidServerUrl(customServerUrl.orEmpty()).also { err ->
                    _state.update { it.copy(lastError = err.message) }
                },
            )

        _state.update {
            it.copy(
                serverUrl = targetUrl,
                isLoadingProviders = true,
                lastError = null,
            )
        }

        return try {
            val providers = engine.fetchAuthProviders(targetUrl)
            _state.update {
                it.copy(
                    serverUrl = targetUrl,
                    providers = providers,
                    isLoadingProviders = false,
                    lastError = null,
                )
            }
            Result.success(providers)
        } catch (ce: CancellationException) {
            _state.update { it.copy(isLoadingProviders = false) }
            throw ce
        } catch (e: Throwable) {
            _state.update {
                it.copy(
                    isLoadingProviders = false,
                    lastError = e.message ?: "Could not reach sync server.",
                )
            }
            Result.failure(e)
        }
    }

    /**
     * Start an OAuth PKCE flow: calls `begin_oauth`, persists `{serverUrl, state, pkceVerifier,
     * expiresAtMs}` (10-min TTL) in [PendingOAuthStore], and opens Chrome Custom Tabs with
     * `ACTION_VIEW` fallback.
     */
    suspend fun beginOAuth(
        context: Context,
        provider: OAuthProviderModel,
        customServerUrl: String? = null,
        resetExistingBinding: Boolean = false,
    ): Result<Unit> {
        val targetUrl = resolveTargetServerUrl(customServerUrl)
            ?: return Result.failure(
                OAuthFlowException.InvalidServerUrl(customServerUrl.orEmpty()).also { err ->
                    _state.update { it.copy(lastError = err.message) }
                },
            )

        _state.update {
            it.copy(
                serverUrl = targetUrl,
                isAuthenticating = true,
                lastError = null,
            )
        }

        return try {
            val start = engine.beginOAuth(targetUrl, provider)
            val authorizeUri = runCatching { Uri.parse(start.authorizeUrl) }
                .getOrNull()
                ?.takeIf { !it.scheme.isNullOrBlank() && !it.host.isNullOrBlank() }
                ?: throw OAuthFlowException.InvalidAuthorizeUrl()

            val expiresAtMs = clock() + pkceTtlMs
            pendingOAuthStore.savePendingOAuth(
                PendingOAuthState(
                    serverUrl = targetUrl,
                    state = start.state,
                    pkceVerifier = start.pkceVerifier,
                    expiresAtMs = expiresAtMs,
                ),
            )
            metadataStore.save(
                PendingOAuthMetadata(
                    state = start.state,
                    provider = provider,
                    resetExistingBinding = resetExistingBinding,
                ),
            )

            synchronized(lifecycleLock) {
                callbackConsumedBeforeResume = false
                awaitingBrowserReturn = true
            }

            browserLauncher.launch(context, authorizeUri)
            Result.success(Unit)
        } catch (ce: CancellationException) {
            clearPendingAuthState()
            _state.update { it.copy(isAuthenticating = false) }
            throw ce
        } catch (e: Throwable) {
            clearPendingAuthState()
            _state.update {
                it.copy(
                    isAuthenticating = false,
                    lastError = e.message ?: "Failed to start sign-in.",
                )
            }
            Result.failure(e)
        }
    }

    /**
     * Synchronously consume a forwarded OAuth callback intent inside `MainActivity.onCreate`
     * and `MainActivity.onNewIntent` **before** [onHostActivityResumed] executes.
     *
     * Returns `true` if [intent] carried a valid `rem://auth/callback` URI and was claimed.
     */
    fun handleRedirectIntent(intent: Intent?): Boolean {
        val callbackUri = OAuthRedirectActivity.extractCallbackUri(intent) ?: return false
        OAuthRedirectActivity.clearCallbackFromIntent(intent)

        synchronized(lifecycleLock) {
            callbackConsumedBeforeResume = true
            isFinishingCallback = true
            awaitingBrowserReturn = false
        }
        _state.update { it.copy(isAuthenticating = true, lastError = null) }

        scope.launch {
            completeOAuthCallbackInternal(callbackUri)
        }
        return true
    }

    /**
     * Suspending entry point for completing an OAuth callback URI directly (also used in tests).
     * Marks the callback as consumed synchronously so a subsequent [onHostActivityResumed] does
     * not misclassify the return as a silent Custom Tab dismissal.
     */
    suspend fun completeOAuthCallback(callbackUri: Uri): Result<ConnectResultModel> {
        if (!OAuthRedirectActivity.isValidCallbackUri(callbackUri)) {
            return Result.failure(OAuthFlowException.MissingAuthorizationCode())
        }
        synchronized(lifecycleLock) {
            callbackConsumedBeforeResume = true
            isFinishingCallback = true
            awaitingBrowserReturn = false
        }
        _state.update { it.copy(isAuthenticating = true, lastError = null) }
        return completeOAuthCallbackInternal(callbackUri)
    }

    private suspend fun completeOAuthCallbackInternal(callbackUri: Uri): Result<ConnectResultModel> {
        var activeProvider = OAuthProviderModel.Google
        return try {
            val errorParam = callbackUri.getQueryParameter("error")?.trim()
            if (!errorParam.isNullOrEmpty()) {
                clearPendingAuthState()
                if (errorParam.equals("access_denied", ignoreCase = true)) {
                    _state.update { it.copy(isAuthenticating = false, lastError = null) }
                    return Result.failure(OAuthFlowException.Cancelled())
                }
                val description = callbackUri.getQueryParameter("error_description")?.trim()
                val err = OAuthFlowException.ProviderError(errorParam, description)
                _state.update { it.copy(isAuthenticating = false, lastError = err.message) }
                return Result.failure(err)
            }

            val pending = pendingOAuthStore.loadPendingOAuth(clock())
            if (pending == null) {
                clearPendingAuthState()
                val err = OAuthFlowException.ExpiredOrMissingSession()
                _state.update { it.copy(isAuthenticating = false, lastError = err.message) }
                return Result.failure(err)
            }

            val returnedState = callbackUri.getQueryParameter("state")
            if (returnedState != pending.state) {
                clearPendingAuthState()
                val err = OAuthFlowException.StateMismatch()
                _state.update { it.copy(isAuthenticating = false, lastError = err.message) }
                return Result.failure(err)
            }

            val code = callbackUri.getQueryParameter("code")?.trim()
            if (code.isNullOrEmpty()) {
                clearPendingAuthState()
                val err = OAuthFlowException.MissingAuthorizationCode()
                _state.update { it.copy(isAuthenticating = false, lastError = err.message) }
                return Result.failure(err)
            }

            val meta = metadataStore.load(pending.state)
            activeProvider = meta?.provider ?: OAuthProviderModel.Google
            val resetExistingBinding = meta?.resetExistingBinding ?: false

            // Clear persisted PKCE state once consumed so it cannot be replayed.
            pendingOAuthStore.clearPendingOAuth()
            metadataStore.clear()

            val result = engine.finishOAuth(
                serverUrl = pending.serverUrl,
                code = code,
                pkceVerifier = pending.pkceVerifier,
                resetExistingBinding = resetExistingBinding,
                nowMs = clock(),
            )
            _state.update {
                it.copy(
                    isAuthenticating = false,
                    pendingAccountSwitch = null,
                    lastError = null,
                )
            }
            syncController?.onSignedIn()
            Result.success(result)
        } catch (ce: CancellationException) {
            _state.update { it.copy(isAuthenticating = false) }
            throw ce
        } catch (mismatch: RemEngineException.AccountMismatch) {
            val info = AccountMismatchInfo(
                boundServerUrl = mismatch.boundServerUrl,
                boundAccountId = mismatch.boundAccountId,
                incomingServerUrl = mismatch.incomingServerUrl,
                incomingAccountId = mismatch.incomingAccountId,
            )
            val targetUrl = mismatch.incomingServerUrl.ifBlank { _state.value.serverUrl }
            _state.update {
                it.copy(
                    isAuthenticating = false,
                    pendingAccountSwitch = PendingAccountSwitch.OAuth(
                        serverUrl = targetUrl,
                        provider = activeProvider,
                        mismatch = info,
                    ),
                    lastError = null,
                )
            }
            syncController?.setPendingAccountMismatch(info)
            Result.failure(mismatch)
        } catch (e: Throwable) {
            _state.update {
                it.copy(
                    isAuthenticating = false,
                    lastError = e.message ?: "Sign-in failed.",
                )
            }
            Result.failure(e)
        } finally {
            synchronized(lifecycleLock) {
                isFinishingCallback = false
            }
        }
    }

    /**
     * Invoked from `MainActivity.onResume()` **after** `onCreate`/`onNewIntent` have passed any
     * forwarded callback intent to [handleRedirectIntent].
     *
     * If the user dismissed Chrome Custom Tabs via `X` or Back without completing sign-in
     * (including across `"Don't keep activities"` / process death), this resets `isAuthenticating`
     * cleanly and purges stored PKCE state.
     */
    fun onHostActivityResumed() {
        val shouldReset = synchronized(lifecycleLock) {
            if (callbackConsumedBeforeResume || isFinishingCallback) {
                callbackConsumedBeforeResume = false
                false
            } else {
                val hadPending = awaitingBrowserReturn ||
                    pendingOAuthStore.loadPendingOAuth(clock()) != null
                awaitingBrowserReturn = false
                hadPending
            }
        }
        if (shouldReset) {
            pendingOAuthStore.clearPendingOAuth()
            metadataStore.clear()
            _state.update {
                it.copy(
                    isAuthenticating = false,
                )
            }
        }
    }

    /**
     * Self-hosted `DEV_AUTH_TOKEN` sign-in when `providers.devToken == true`.
     */
    suspend fun connectDevToken(
        token: String,
        customServerUrl: String? = null,
        resetExistingBinding: Boolean = false,
    ): Result<ConnectResultModel> {
        val trimmedToken = token.trim()
        if (trimmedToken.isEmpty()) {
            val err = RemEngineException.InvalidInput("Enter a valid dev auth token.")
            _state.update { it.copy(lastError = err.message) }
            return Result.failure(err)
        }
        val targetUrl = resolveTargetServerUrl(customServerUrl)
            ?: return Result.failure(
                OAuthFlowException.InvalidServerUrl(customServerUrl.orEmpty()).also { err ->
                    _state.update { it.copy(lastError = err.message) }
                },
            )

        _state.update {
            it.copy(
                serverUrl = targetUrl,
                isAuthenticating = true,
                lastError = null,
            )
        }

        return try {
            val result = engine.connectDevToken(
                serverUrl = targetUrl,
                token = trimmedToken,
                resetExistingBinding = resetExistingBinding,
                nowMs = clock(),
            )
            _state.update {
                it.copy(
                    isAuthenticating = false,
                    pendingAccountSwitch = null,
                    lastError = null,
                )
            }
            syncController?.onSignedIn()
            Result.success(result)
        } catch (ce: CancellationException) {
            _state.update { it.copy(isAuthenticating = false) }
            throw ce
        } catch (mismatch: RemEngineException.AccountMismatch) {
            val info = AccountMismatchInfo(
                boundServerUrl = mismatch.boundServerUrl,
                boundAccountId = mismatch.boundAccountId,
                incomingServerUrl = mismatch.incomingServerUrl,
                incomingAccountId = mismatch.incomingAccountId,
            )
            _state.update {
                it.copy(
                    isAuthenticating = false,
                    pendingAccountSwitch = PendingAccountSwitch.DevToken(
                        serverUrl = targetUrl,
                        token = trimmedToken,
                        mismatch = info,
                    ),
                    lastError = null,
                )
            }
            syncController?.setPendingAccountMismatch(info)
            Result.failure(mismatch)
        } catch (e: Throwable) {
            _state.update {
                it.copy(
                    isAuthenticating = false,
                    lastError = e.message ?: "Failed to connect with dev token.",
                )
            }
            Result.failure(e)
        }
    }

    /**
     * Confirm switching the local collection binding to the incoming account after an
     * `AccountMismatch` prompt.
     *
     * - For `DEV_AUTH_TOKEN`, immediately retries `connectDevToken(..., resetExistingBinding = true)`.
     * - For OAuth, launches a fresh PKCE flow with `resetExistingBinding = true` (because the
     *   original authorization code was already consumed by the server during the first check).
     */
    suspend fun confirmAccountSwitch(context: Context): Result<Unit> {
        val pending = _state.value.pendingAccountSwitch
            ?: return Result.failure(IllegalStateException("No pending account switch"))
        dismissAccountSwitch()
        return when (pending) {
            is PendingAccountSwitch.DevToken ->
                connectDevToken(
                    token = pending.token,
                    customServerUrl = pending.serverUrl,
                    resetExistingBinding = true,
                ).map { }

            is PendingAccountSwitch.OAuth ->
                beginOAuth(
                    context = context,
                    provider = pending.provider,
                    customServerUrl = pending.serverUrl,
                    resetExistingBinding = true,
                )
        }
    }

    fun dismissAccountSwitch() {
        _state.update { it.copy(pendingAccountSwitch = null) }
        syncController?.setPendingAccountMismatch(null)
    }

    fun clearError() {
        _state.update { it.copy(lastError = null) }
    }

    suspend fun signOut(): Result<Unit> {
        clearPendingAuthState()
        dismissAccountSwitch()
        _state.update { it.copy(isAuthenticating = false, lastError = null) }
        return if (syncController != null) {
            syncController.signOut()
        } else {
            runCatching { engine.signOut(clock()) }
        }
    }

    suspend fun deleteCloudAccount(): Result<Unit> {
        clearPendingAuthState()
        dismissAccountSwitch()
        _state.update { it.copy(isAuthenticating = false, lastError = null) }
        return if (syncController != null) {
            syncController.deleteCloudAccount()
        } else {
            runCatching { engine.deleteCloudAccount(clock()) }
        }
    }

    private fun clearPendingAuthState() {
        synchronized(lifecycleLock) {
            awaitingBrowserReturn = false
            callbackConsumedBeforeResume = false
        }
        pendingOAuthStore.clearPendingOAuth()
        metadataStore.clear()
    }

    private suspend fun resolveTargetServerUrl(customServerUrl: String?): String? {
        val candidate = customServerUrl?.trim()?.takeIf { it.isNotEmpty() }
            ?: _state.value.serverUrl.takeIf { it.isNotBlank() }
            ?: loadDefaultServerUrl()
        return normalizeServerUrl(candidate)
    }

    companion object {
        /**
         * Validate and normalize an HTTP(S) sync server base URL (trimming trailing slashes).
         */
        fun normalizeServerUrl(raw: String): String? {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return null
            val uri = runCatching { URI(trimmed) }.getOrNull() ?: return null
            val scheme = uri.scheme?.lowercase() ?: return null
            if (scheme != "https" && scheme != "http") return null
            val host = uri.host?.takeIf { it.isNotBlank() } ?: return null
            val path = uri.rawPath.orEmpty().trimEnd('/')
            val portPart = if (uri.port != -1) ":${uri.port}" else ""
            val formattedHost = if (host.contains(':') && !host.startsWith('[')) "[$host]" else host
            return "$scheme://$formattedHost$portPart$path"
        }
    }
}
