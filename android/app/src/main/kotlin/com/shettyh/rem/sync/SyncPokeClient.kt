package com.shettyh.rem.sync

import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import com.shettyh.rem.ffi.PokeAuthModel
import com.shettyh.rem.ffi.RemEngineException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import java.net.URI
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

/**
 * Parsed inbound text frame from `sync-server`'s `UserSyncDO`.
 */
sealed class SyncPokeMessage {
    data class Poke(val latestSeq: ULong) : SyncPokeMessage()
    data object Pong : SyncPokeMessage()
    data object Ignored : SyncPokeMessage()

    @Serializable
    private data class RawPokePayload(
        val type: String = "",
        val latestSeq: ULong? = null,
    )

    companion object {
        private val json = Json { ignoreUnknownKeys = true }

        fun parse(text: String): SyncPokeMessage {
            if (text == "pong") return Pong
            val payload = runCatching { json.decodeFromString<RawPokePayload>(text) }.getOrNull()
                ?: return Ignored
            if (payload.type == "poke" && payload.latestSeq != null) {
                return Poke(latestSeq = payload.latestSeq)
            }
            return Ignored
        }
    }
}

/**
 * Foreground-only OkHttp WebSocket listener for Cloud Sync v1.1 real-time pokes.
 *
 * Invariants:
 * - Connects ONLY while the attached [Lifecycle] (production: `ProcessLifecycleOwner`) is
 *   at least `STARTED` (`ON_START` -> connect, `ON_STOP` -> disconnect immediately) for
 *   zero background battery drain.
 * - Sends auth exclusively via HTTP headers (`Authorization: Bearer ...` and `X-Rem-Device-Id`),
 *   never in URL query parameters.
 * - Sends text `"ping"` heartbeats every 30s (matching Cloudflare DO auto-response).
 * - Uses capped exponential backoff (1s, 2s, 4s, 8s, 16s, 30s), `4000` connection-limit
 *   cooldown (30s -> 60s), `4001` account-deleted terminal stop, `4002` session-revoked
 *   handling, and single forced-refresh retry on HTTP 401 before stopping.
 */
class SyncPokeClient(
    private val okHttpClient: OkHttpClient = defaultOkHttpClient(),
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    private val connectionHandler: ConnectionHandler? = null,
    private val sleepHandler: suspend (Long) -> Unit = { delay(it) },
    private val clock: () -> Long = { System.currentTimeMillis() },
    private val pingIntervalMs: Long = PING_INTERVAL_MS,
) : DefaultLifecycleObserver {

    enum class DisconnectOutcome {
        Disconnected,
        ConnectionLimit,
        Unauthorized,
        SubscriptionRequired,
        AccountClosed,
        SessionRevoked,
    }

    fun interface ConnectionHandler {
        suspend fun connect(
            request: Request,
            onOpen: () -> Unit,
            onPoke: (ULong) -> Unit,
        ): DisconnectOutcome
    }

    data class Config(
        val authProvider: suspend (forceRefresh: Boolean) -> PokeAuthModel,
        val onPoke: (ULong) -> Unit,
        val onConnectionChange: ((Boolean) -> Unit)? = null,
        val onSubscriptionRequired: (() -> Unit)? = null,
        val onAccountClosed: (() -> Unit)? = null,
        val onAuthExpired: (() -> Unit)? = null,
        val onSessionRevoked: (() -> Unit)? = null,
    )

    private val lock = Any()
    private val generation = AtomicLong(0L)
    private var runJob: Job? = null
    private val activeSocket = AtomicReference<WebSocket?>(null)
    private var attachedLifecycle: Lifecycle? = null

    @Volatile
    private var desiredConfig: Config? = null

    @Volatile
    private var foregrounded: Boolean = true

    private val _isConnected = MutableStateFlow(false)
    val isConnected: StateFlow<Boolean> = _isConnected.asStateFlow()

    @Volatile
    var isRunning: Boolean = false
        private set

    /**
     * Attach to `ProcessLifecycleOwner.get().lifecycle` (or a test `LifecycleRegistry`) so
     * WebSockets are strictly foreground-only (`ON_START` connects, `ON_STOP` disconnects).
     */
    fun attachToLifecycle(lifecycle: Lifecycle) {
        synchronized(lock) {
            attachedLifecycle?.removeObserver(this)
            attachedLifecycle = lifecycle
            foregrounded = lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)
            lifecycle.addObserver(this)
            if (!foregrounded) {
                stopLoopLocked()
            } else if (desiredConfig != null && !isRunning) {
                startLoopLocked(desiredConfig!!)
            }
        }
    }

    fun detachFromLifecycle() {
        synchronized(lock) {
            attachedLifecycle?.removeObserver(this)
            attachedLifecycle = null
        }
    }

    override fun onStart(owner: LifecycleOwner) {
        val configToStart: Config? = synchronized(lock) {
            foregrounded = true
            if (desiredConfig != null && !isRunning) desiredConfig else null
        }
        if (configToStart != null) {
            synchronized(lock) {
                if (foregrounded && desiredConfig === configToStart && !isRunning) {
                    startLoopLocked(configToStart)
                }
            }
        }
    }

    override fun onStop(owner: LifecycleOwner) {
        synchronized(lock) {
            foregrounded = false
            stopLoopLocked()
        }
    }

    /**
     * Enable (or restart) the poke client with the given callbacks.
     * If attached to a lifecycle that is currently backgrounded (`< STARTED`), this remembers
     * the config and defers connecting until `ON_START`.
     */
    fun start(
        authProvider: suspend (forceRefresh: Boolean) -> PokeAuthModel,
        onPoke: (ULong) -> Unit,
        onConnectionChange: ((Boolean) -> Unit)? = null,
        onSubscriptionRequired: (() -> Unit)? = null,
        onAccountClosed: (() -> Unit)? = null,
        onAuthExpired: (() -> Unit)? = null,
        onSessionRevoked: (() -> Unit)? = null,
    ) {
        val config = Config(
            authProvider = authProvider,
            onPoke = onPoke,
            onConnectionChange = onConnectionChange,
            onSubscriptionRequired = onSubscriptionRequired,
            onAccountClosed = onAccountClosed,
            onAuthExpired = onAuthExpired,
            onSessionRevoked = onSessionRevoked,
        )
        synchronized(lock) {
            stopLoopLocked()
            desiredConfig = config
            if (foregrounded) {
                startLoopLocked(config)
            }
        }
    }

    /**
     * Disable the poke client and close any open WebSocket immediately.
     */
    fun stop() {
        synchronized(lock) {
            desiredConfig = null
            stopLoopLocked()
        }
    }

    private fun stopLoopLocked() {
        generation.incrementAndGet()
        isRunning = false
        runJob?.cancel()
        runJob = null
        activeSocket.getAndSet(null)?.close(NORMAL_GOING_AWAY_CODE, null)
        setConnected(false, desiredConfig?.onConnectionChange)
    }

    private fun startLoopLocked(config: Config) {
        val runGeneration = generation.incrementAndGet()
        isRunning = true

        runJob = scope.launch {
            var attempt = 0
            var consecutiveLimitEvictions = 0
            var forceRefresh = false
            var freshlyRefreshedToken: String? = null

            try {
                while (isActive && generation.get() == runGeneration && isRunning) {
                    val didForceRefresh = forceRefresh
                    val auth = try {
                        val fetched = config.authProvider(didForceRefresh)
                        forceRefresh = false
                        freshlyRefreshedToken = if (didForceRefresh) fetched.accessToken else null
                        fetched
                    } catch (ce: CancellationException) {
                        throw ce
                    } catch (err: Throwable) {
                        forceRefresh = false
                        freshlyRefreshedToken = null
                        if (!isActive || generation.get() != runGeneration || !isRunning) return@launch

                        when (err) {
                            is RemEngineException.NotConfigured -> {
                                stopFromLoop(runGeneration, config)
                                return@launch
                            }

                            is RemEngineException.NotAuthenticated -> {
                                stopFromLoop(runGeneration, config)
                                config.onAuthExpired?.invoke()
                                return@launch
                            }

                            is RemEngineException.SubscriptionRequired -> {
                                stopFromLoop(runGeneration, config)
                                config.onSubscriptionRequired?.invoke()
                                return@launch
                            }

                            else -> {
                                val delayMs = backoffDelayMs(attempt)
                                attempt += 1
                                sleepHandler(delayMs)
                                continue
                            }
                        }
                    }

                    if (!isActive || generation.get() != runGeneration || !isRunning) break
                    val request = buildRequest(auth)
                    if (request == null) {
                        stopFromLoop(runGeneration, config)
                        break
                    }

                    var openedAtMs: Long? = null
                    val onOpenHandler = {
                        if (generation.get() == runGeneration && isRunning) {
                            openedAtMs = clock()
                            attempt = 0
                            freshlyRefreshedToken = null
                            setConnected(true, config.onConnectionChange)
                        }
                    }
                    val onPokeHandler: (ULong) -> Unit = { latestSeq ->
                        if (generation.get() == runGeneration && isRunning) {
                            config.onPoke(latestSeq)
                        }
                    }

                    val outcome = if (connectionHandler != null) {
                        connectionHandler.connect(request, onOpenHandler, onPokeHandler)
                    } else {
                        connectAndListen(request, runGeneration, onOpenHandler, onPokeHandler)
                    }

                    if (!isActive || generation.get() != runGeneration || !isRunning) break
                    setConnected(false, config.onConnectionChange)

                    when (outcome) {
                        DisconnectOutcome.SubscriptionRequired -> {
                            stopFromLoop(runGeneration, config)
                            config.onSubscriptionRequired?.invoke()
                            return@launch
                        }

                        DisconnectOutcome.AccountClosed -> {
                            stopFromLoop(runGeneration, config)
                            config.onAccountClosed?.invoke()
                            return@launch
                        }

                        DisconnectOutcome.Unauthorized -> {
                            consecutiveLimitEvictions = 0
                            if (freshlyRefreshedToken != null && freshlyRefreshedToken == auth.accessToken) {
                                // A forced refresh immediately preceded this 401 handshake with no
                                // intervening open or network disconnect; stop and require re-auth.
                                stopFromLoop(runGeneration, config)
                                config.onAuthExpired?.invoke()
                                return@launch
                            } else {
                                freshlyRefreshedToken = null
                                forceRefresh = true
                                sleepHandler(UNAUTHORIZED_RETRY_DELAY_MS)
                            }
                        }

                        DisconnectOutcome.ConnectionLimit -> {
                            freshlyRefreshedToken = null
                            val openStart = openedAtMs
                            if (openStart != null &&
                                (clock() - openStart) >= CONNECTION_LIMIT_COOLDOWN_MS
                            ) {
                                consecutiveLimitEvictions = 0
                            }
                            val delayMs = connectionLimitDelayMs(consecutiveLimitEvictions)
                            consecutiveLimitEvictions += 1
                            sleepHandler(delayMs)
                        }

                        DisconnectOutcome.SessionRevoked -> {
                            freshlyRefreshedToken = null
                            consecutiveLimitEvictions = 0
                            config.onSessionRevoked?.invoke()
                            if (!isActive || generation.get() != runGeneration || !isRunning) return@launch
                            // Stay reconnectable so the next upgrade cleanly surfaces HTTP 401/402.
                            val delayMs = backoffDelayMs(attempt)
                            attempt += 1
                            sleepHandler(delayMs)
                        }

                        DisconnectOutcome.Disconnected -> {
                            freshlyRefreshedToken = null
                            consecutiveLimitEvictions = 0
                            val delayMs = backoffDelayMs(attempt)
                            attempt += 1
                            sleepHandler(delayMs)
                        }
                    }
                }
            } finally {
                if (generation.get() == runGeneration) {
                    setConnected(false, config.onConnectionChange)
                }
            }
        }
    }

    private fun stopFromLoop(runGeneration: Long, config: Config) {
        synchronized(lock) {
            if (generation.get() == runGeneration) {
                isRunning = false
                desiredConfig = null
                activeSocket.getAndSet(null)?.close(NORMAL_GOING_AWAY_CODE, null)
                setConnected(false, config.onConnectionChange)
            }
        }
    }

    private fun setConnected(connected: Boolean, onConnectionChange: ((Boolean) -> Unit)?) {
        val previous = _isConnected.value
        if (previous != connected) {
            _isConnected.value = connected
            onConnectionChange?.invoke(connected)
        }
    }

    private suspend fun connectAndListen(
        request: Request,
        runGeneration: Long,
        onOpen: () -> Unit,
        onPoke: (ULong) -> Unit,
    ): DisconnectOutcome {
        val outcomeDeferred = CompletableDeferred<DisconnectOutcome>()
        val observedCloseCode = AtomicInteger(-1)
        var pingJob: Job? = null

        val listener = object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                onOpen()
                pingJob?.cancel()
                pingJob = scope.launch {
                    while (isActive && generation.get() == runGeneration && isRunning) {
                        sleepHandler(pingIntervalMs)
                        if (!isActive || generation.get() != runGeneration || !isRunning) break
                        val sent = runCatching { webSocket.send(PING_TEXT_FRAME) }.getOrDefault(false)
                        if (!sent) break
                    }
                }
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                val msg = SyncPokeMessage.parse(text)
                if (msg is SyncPokeMessage.Poke) {
                    onPoke(msg.latestSeq)
                }
            }

            override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                val msg = SyncPokeMessage.parse(bytes.utf8())
                if (msg is SyncPokeMessage.Poke) {
                    onPoke(msg.latestSeq)
                }
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                observedCloseCode.compareAndSet(-1, code)
                webSocket.close(NORMAL_CLOSE_CODE, null)
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                observedCloseCode.compareAndSet(-1, code)
                pingJob?.cancel()
                outcomeDeferred.complete(mapCloseCode(observedCloseCode.get()))
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                pingJob?.cancel()
                val httpStatus = response?.code
                val outcome = when {
                    httpStatus == 402 -> DisconnectOutcome.SubscriptionRequired
                    httpStatus == 401 -> DisconnectOutcome.Unauthorized
                    observedCloseCode.get() != -1 -> mapCloseCode(observedCloseCode.get())
                    else -> DisconnectOutcome.Disconnected
                }
                outcomeDeferred.complete(outcome)
            }
        }

        val socket = okHttpClient.newWebSocket(request, listener)
        activeSocket.set(socket)

        return try {
            outcomeDeferred.await()
        } finally {
            pingJob?.cancel()
            if (activeSocket.compareAndSet(socket, null)) {
                socket.close(NORMAL_GOING_AWAY_CODE, null)
            }
        }
    }

    companion object {
        const val PING_TEXT_FRAME = "ping"
        const val PING_INTERVAL_MS = 30_000L
        const val MAX_BACKOFF_MS = 30_000L
        const val CONNECTION_LIMIT_COOLDOWN_MS = 30_000L
        const val CONNECTION_LIMIT_MAX_COOLDOWN_MS = 60_000L
        const val UNAUTHORIZED_RETRY_DELAY_MS = 500L

        const val CLOSE_CODE_CONNECTION_LIMIT = 4000
        const val CLOSE_CODE_ACCOUNT_DELETED = 4001
        const val CLOSE_CODE_SESSION_REVOKED = 4002

        const val HEADER_AUTHORIZATION = "Authorization"
        const val HEADER_DEVICE_ID = "X-Rem-Device-Id"

        private const val NORMAL_CLOSE_CODE = 1000
        private const val NORMAL_GOING_AWAY_CODE = 1001

        fun defaultOkHttpClient(): OkHttpClient = OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS) // Required for long-lived WebSockets
            .writeTimeout(15, TimeUnit.SECONDS)
            .build()

        /**
         * Map WebSocket close codes to [DisconnectOutcome].
         */
        fun mapCloseCode(code: Int): DisconnectOutcome = when (code) {
            CLOSE_CODE_CONNECTION_LIMIT -> DisconnectOutcome.ConnectionLimit
            CLOSE_CODE_ACCOUNT_DELETED -> DisconnectOutcome.AccountClosed
            CLOSE_CODE_SESSION_REVOKED -> DisconnectOutcome.SessionRevoked
            else -> DisconnectOutcome.Disconnected
        }

        /**
         * Convert an HTTP(S) sync server base URL into its `ws(s)://.../v1/sync/ws` endpoint,
         * stripping any query string or fragment.
         */
        fun websocketUrl(serverUrl: String): String? {
            val trimmed = serverUrl.trim()
            if (trimmed.isEmpty()) return null
            val uri = runCatching { URI(trimmed) }.getOrNull() ?: return null
            val scheme = uri.scheme?.lowercase() ?: return null
            val wsScheme = when (scheme) {
                "https", "wss" -> "wss"
                "http", "ws" -> "ws"
                else -> return null
            }
            val host = uri.host?.takeIf { it.isNotBlank() } ?: return null
            val rawPath = uri.rawPath.orEmpty().trimEnd('/')
            val wsPath = "$rawPath/v1/sync/ws"
            val portPart = if (uri.port != -1) ":${uri.port}" else ""
            val formattedHost = if (host.contains(':') && !host.startsWith('[')) "[$host]" else host
            return "$wsScheme://$formattedHost$portPart$wsPath"
        }

        /**
         * Build the WebSocket upgrade request with header-only authentication.
         * OkHttp accepts `http`/`https` or `ws`/`wss` URLs; we preserve the `ws(s)` target
         * normalized via HTTP URL parsing (stripping query/fragment).
         */
        fun buildRequest(auth: PokeAuthModel): Request? {
            val wsUrl = websocketUrl(auth.serverUrl) ?: return null
            // Convert ws(s) to http(s) for OkHttp HttpUrl validation, then pass wsUrl directly
            // (OkHttp Request.Builder.url(String) accepts ws:// and wss:// natively and
            // converts them cleanly while keeping the request free of query params).
            val httpEquivalent = when {
                wsUrl.startsWith("wss://") -> "https://" + wsUrl.removePrefix("wss://")
                wsUrl.startsWith("ws://") -> "http://" + wsUrl.removePrefix("ws://")
                else -> return null
            }
            if (httpEquivalent.toHttpUrlOrNull() == null) return null

            return Request.Builder()
                .url(wsUrl)
                .header(HEADER_AUTHORIZATION, "Bearer ${auth.accessToken}")
                .header(HEADER_DEVICE_ID, auth.deviceId)
                .build()
        }

        /**
         * Returns `true` when an incoming poke announces a newer sequence number than already synced.
         */
        fun shouldTriggerSync(pokeLatestSeq: ULong, localLastSeq: ULong): Boolean =
            pokeLatestSeq > localLastSeq

        /**
         * Exponential reconnect delay in milliseconds (1s, 2s, 4s, 8s, 16s, capped at 30s).
         */
        fun backoffDelayMs(attempt: Int): Long {
            val clamped = attempt.coerceIn(0, 5)
            val seconds = minOf(1L shl clamped, MAX_BACKOFF_MS / 1_000L)
            return seconds * 1_000L
        }

        /**
         * Longer reconnect cooldown after close code `4000` (`connection_limit`) so multiple
         * instances sharing a `deviceId` do not evict each other round-robin.
         */
        fun connectionLimitDelayMs(consecutiveEvictions: Int): Long =
            if (consecutiveEvictions <= 0) {
                CONNECTION_LIMIT_COOLDOWN_MS
            } else {
                CONNECTION_LIMIT_MAX_COOLDOWN_MS
            }
    }
}
