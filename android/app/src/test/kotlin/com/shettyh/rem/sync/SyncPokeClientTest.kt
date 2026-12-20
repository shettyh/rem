package com.shettyh.rem.sync

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import com.shettyh.rem.ffi.PokeAuthModel
import com.shettyh.rem.ffi.RemEngineException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withTimeout
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class SyncPokeClientTest {

    private class TestLifecycleOwner : LifecycleOwner {
        val registry = LifecycleRegistry(this)
        override val lifecycle: Lifecycle get() = registry
    }

    @Test
    fun websocketUrlConversion_normalizesSchemesPathsAndStripsQueries() {
        assertEquals(
            "wss://rem-sync.shettyh.fyi/v1/sync/ws",
            SyncPokeClient.websocketUrl("https://rem-sync.shettyh.fyi"),
        )
        assertEquals(
            "wss://rem-sync.shettyh.fyi/v1/sync/ws",
            SyncPokeClient.websocketUrl("  https://rem-sync.shettyh.fyi///  "),
        )
        assertEquals(
            "ws://127.0.0.1:8787/custom/v1/sync/ws",
            SyncPokeClient.websocketUrl("http://127.0.0.1:8787/custom/?token=leak#frag"),
        )
        assertEquals(
            "wss://example.com/v1/sync/ws",
            SyncPokeClient.websocketUrl("wss://example.com"),
        )
        assertNull(SyncPokeClient.websocketUrl(""))
        assertNull(SyncPokeClient.websocketUrl("ftp://example.com"))
        assertNull(SyncPokeClient.websocketUrl("not a url"))
    }

    @Test
    fun buildRequest_usesHeaderOnlyAuthAndZeroQueryParams() {
        val request = SyncPokeClient.buildRequest(
            PokeAuthModel(
                serverUrl = "https://rem-sync.shettyh.fyi/?ignored=1",
                deviceId = "dev-abc-123",
                accessToken = "jwt-secret-token",
            ),
        )
        assertNotNull(request)
        assertEquals("Bearer jwt-secret-token", request!!.header(SyncPokeClient.HEADER_AUTHORIZATION))
        assertEquals("dev-abc-123", request.header(SyncPokeClient.HEADER_DEVICE_ID))
        assertNull(request.url.query)
        assertFalse(request.url.toString().contains("jwt-secret-token"))
        assertFalse(request.url.toString().contains("dev-abc-123"))
        assertEquals("/v1/sync/ws", request.url.encodedPath)
    }

    @Test
    fun parseMessage_handlesPokePongAndIgnoredPayloads() {
        assertEquals(SyncPokeMessage.Pong, SyncPokeMessage.parse("pong"))
        assertEquals(
            SyncPokeMessage.Poke(42uL),
            SyncPokeMessage.parse("""{"type":"poke","latestSeq":42,"extra":"ignored"}"""),
        )
        assertEquals(SyncPokeMessage.Ignored, SyncPokeMessage.parse("""{"type":"hello"}"""))
        assertEquals(SyncPokeMessage.Ignored, SyncPokeMessage.parse("""{"type":"poke"}"""))
        assertEquals(SyncPokeMessage.Ignored, SyncPokeMessage.parse("not-json"))
    }

    @Test
    fun shouldTriggerSync_onlyWhenPokeSeqExceedsLocalLastSeq() {
        assertTrue(SyncPokeClient.shouldTriggerSync(pokeLatestSeq = 5uL, localLastSeq = 4uL))
        assertFalse(SyncPokeClient.shouldTriggerSync(pokeLatestSeq = 5uL, localLastSeq = 5uL))
        assertFalse(SyncPokeClient.shouldTriggerSync(pokeLatestSeq = 3uL, localLastSeq = 5uL))
    }

    @Test
    fun backoffAndConnectionLimitDelays_matchCappedSchedules() {
        assertEquals(1_000L, SyncPokeClient.backoffDelayMs(0))
        assertEquals(2_000L, SyncPokeClient.backoffDelayMs(1))
        assertEquals(4_000L, SyncPokeClient.backoffDelayMs(2))
        assertEquals(8_000L, SyncPokeClient.backoffDelayMs(3))
        assertEquals(16_000L, SyncPokeClient.backoffDelayMs(4))
        assertEquals(30_000L, SyncPokeClient.backoffDelayMs(5))
        assertEquals(30_000L, SyncPokeClient.backoffDelayMs(12))

        assertEquals(30_000L, SyncPokeClient.connectionLimitDelayMs(0))
        assertEquals(60_000L, SyncPokeClient.connectionLimitDelayMs(1))
        assertEquals(60_000L, SyncPokeClient.connectionLimitDelayMs(5))
    }

    @Test
    fun exponentialBackoff_capsAt30sAndResetsAfterOpen() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val sleeps = mutableListOf<Long>()
        val attempts = AtomicInteger(0)

        lateinit var client: SyncPokeClient
        client = SyncPokeClient(
            scope = scope,
            sleepHandler = { ms -> sleeps.add(ms) },
            connectionHandler = SyncPokeClient.ConnectionHandler { _, onOpen, _ ->
                when (val n = attempts.incrementAndGet()) {
                    1, 2, 3, 4, 5, 6, 7 -> SyncPokeClient.DisconnectOutcome.Disconnected
                    8 -> {
                        onOpen()
                        SyncPokeClient.DisconnectOutcome.Disconnected
                    }

                    else -> {
                        client.stop()
                        SyncPokeClient.DisconnectOutcome.Disconnected
                    }
                }
            },
        )

        client.start(
            authProvider = { PokeAuthModel("https://rem-sync.shettyh.fyi", "dev-1", "tok-1") },
            onPoke = {},
        )
        scope.advanceUntilIdle()

        // Attempts 1..7 produce 1s, 2s, 4s, 8s, 16s, 30s, 30s; attempt 8 opens (resetting attempt=0) -> 1s
        assertEquals(
            listOf(1_000L, 2_000L, 4_000L, 8_000L, 16_000L, 30_000L, 30_000L, 1_000L),
            sleeps,
        )
    }

    @Test
    fun closeCode4000_connectionLimitCooldownEscalatesAndResetsAfterLongOpen() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val sleeps = mutableListOf<Long>()
        var nowMs = 100_000L
        val calls = AtomicInteger(0)

        lateinit var client: SyncPokeClient
        client = SyncPokeClient(
            scope = scope,
            clock = { nowMs },
            sleepHandler = { ms -> sleeps.add(ms) },
            connectionHandler = SyncPokeClient.ConnectionHandler { _, onOpen, _ ->
                when (calls.incrementAndGet()) {
                    1 -> {
                        onOpen()
                        nowMs += 1_000L // short-lived -> 30s cooldown
                        SyncPokeClient.DisconnectOutcome.ConnectionLimit
                    }

                    2 -> {
                        onOpen()
                        nowMs += 1_000L // consecutive eviction -> 60s cooldown
                        SyncPokeClient.DisconnectOutcome.ConnectionLimit
                    }

                    3 -> {
                        onOpen()
                        nowMs += 35_000L // lived >= 30s -> resets consecutive eviction count back to 30s
                        SyncPokeClient.DisconnectOutcome.ConnectionLimit
                    }

                    else -> {
                        client.stop()
                        SyncPokeClient.DisconnectOutcome.Disconnected
                    }
                }
            },
        )

        client.start(
            authProvider = { PokeAuthModel("https://rem-sync.shettyh.fyi", "dev-1", "tok-1") },
            onPoke = {},
        )
        scope.advanceUntilIdle()

        assertEquals(listOf(30_000L, 60_000L, 30_000L), sleeps)
    }

    @Test
    fun closeCode4001_stopsLoopAndInvokesOnAccountClosed() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        var accountClosedCalls = 0
        val connects = AtomicInteger(0)

        val client = SyncPokeClient(
            scope = scope,
            sleepHandler = {},
            connectionHandler = SyncPokeClient.ConnectionHandler { _, _, _ ->
                connects.incrementAndGet()
                SyncPokeClient.DisconnectOutcome.AccountClosed
            },
        )

        client.start(
            authProvider = { PokeAuthModel("https://rem-sync.shettyh.fyi", "dev-1", "tok-1") },
            onPoke = {},
            onAccountClosed = { accountClosedCalls++ },
        )
        scope.advanceUntilIdle()

        assertEquals(1, connects.get())
        assertEquals(1, accountClosedCalls)
        assertFalse(client.isRunning)
    }

    @Test
    fun closeCode4002_invokesOnSessionRevokedAndReconnectsToSurface402() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        var sessionRevokedCalls = 0
        var subscriptionRequiredCalls = 0
        val connects = AtomicInteger(0)

        val client = SyncPokeClient(
            scope = scope,
            sleepHandler = {},
            connectionHandler = SyncPokeClient.ConnectionHandler { _, _, _ ->
                when (connects.incrementAndGet()) {
                    1 -> SyncPokeClient.DisconnectOutcome.SessionRevoked
                    else -> SyncPokeClient.DisconnectOutcome.SubscriptionRequired
                }
            },
        )

        client.start(
            authProvider = { PokeAuthModel("https://rem-sync.shettyh.fyi", "dev-1", "tok-1") },
            onPoke = {},
            onSessionRevoked = { sessionRevokedCalls++ },
            onSubscriptionRequired = { subscriptionRequiredCalls++ },
        )
        scope.advanceUntilIdle()

        assertEquals(2, connects.get())
        assertEquals(1, sessionRevokedCalls)
        assertEquals(1, subscriptionRequiredCalls)
        assertFalse(client.isRunning)
    }

    @Test
    fun http401_retriesOnceWithForcedRefreshThenStopsOnSecond401() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val forceRefreshFlags = mutableListOf<Boolean>()
        val sleeps = mutableListOf<Long>()
        var authExpiredCalls = 0

        val client = SyncPokeClient(
            scope = scope,
            sleepHandler = { ms -> sleeps.add(ms) },
            connectionHandler = SyncPokeClient.ConnectionHandler { _, _, _ ->
                SyncPokeClient.DisconnectOutcome.Unauthorized
            },
        )

        client.start(
            authProvider = { forceRefresh ->
                forceRefreshFlags.add(forceRefresh)
                PokeAuthModel(
                    serverUrl = "https://rem-sync.shettyh.fyi",
                    deviceId = "dev-1",
                    accessToken = if (forceRefresh) "refreshed-tok" else "stale-tok",
                )
            },
            onPoke = {},
            onAuthExpired = { authExpiredCalls++ },
        )
        scope.advanceUntilIdle()

        assertEquals(listOf(false, true), forceRefreshFlags)
        assertEquals(listOf(SyncPokeClient.UNAUTHORIZED_RETRY_DELAY_MS), sleeps)
        assertEquals(1, authExpiredCalls)
        assertFalse(client.isRunning)
    }

    @Test
    fun authProviderNotAuthenticated_stopsLoopAndInvokesOnAuthExpired() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        var authExpiredCalls = 0

        val client = SyncPokeClient(
            scope = scope,
            sleepHandler = {},
        )

        client.start(
            authProvider = { throw RemEngineException.NotAuthenticated("Session expired") },
            onPoke = {},
            onAuthExpired = { authExpiredCalls++ },
        )
        scope.advanceUntilIdle()

        assertEquals(1, authExpiredCalls)
        assertFalse(client.isRunning)
    }

    @Test
    fun lifecycleGating_connectsOnlyWhileStartedAndDisconnectsImmediatelyOnStop() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val scope = TestScope(dispatcher)
        val owner = TestLifecycleOwner()
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_CREATE)

        val connectCount = AtomicInteger(0)
        val holdOpen = CopyOnWriteArrayList<CompletableDeferred<SyncPokeClient.DisconnectOutcome>>()

        val client = SyncPokeClient(
            scope = scope,
            sleepHandler = {},
            connectionHandler = SyncPokeClient.ConnectionHandler { _, onOpen, _ ->
                connectCount.incrementAndGet()
                onOpen()
                val blocker = CompletableDeferred<SyncPokeClient.DisconnectOutcome>()
                holdOpen.add(blocker)
                blocker.await()
            },
        )

        client.attachToLifecycle(owner.lifecycle)
        client.start(
            authProvider = { PokeAuthModel("https://rem-sync.shettyh.fyi", "dev-1", "tok-1") },
            onPoke = {},
        )
        scope.advanceUntilIdle()

        // Created (background) -> must NOT connect yet.
        assertEquals(0, connectCount.get())
        assertFalse(client.isConnected.value)

        // Foreground ON_START -> connects immediately.
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)
        scope.advanceUntilIdle()
        assertEquals(1, connectCount.get())
        assertTrue(client.isConnected.value)

        // Background ON_STOP -> disconnects immediately.
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_STOP)
        scope.advanceUntilIdle()
        assertFalse(client.isConnected.value)
        assertFalse(client.isRunning)

        // Returning to foreground ON_START -> reconnects.
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)
        scope.advanceUntilIdle()
        assertEquals(2, connectCount.get())
        assertTrue(client.isConnected.value)

        client.stop()
        client.detachFromLifecycle()
    }

    @Test
    fun okHttpMockWebServer_sendsHeaderOnlyAuthReceivesPokeSendsTextPingAndHandles4001() = runBlocking {
        val server = MockWebServer()
        val receivedHeaders = CompletableDeferred<Pair<String?, String?>>()
        val receivedPing = CompletableDeferred<String>()
        val receivedPoke = CompletableDeferred<ULong>()
        val accountClosed = CompletableDeferred<Unit>()

        server.enqueue(
            MockResponse().withWebSocketUpgrade(
                object : WebSocketListener() {
                    override fun onOpen(webSocket: WebSocket, response: Response) {
                        receivedHeaders.complete(
                            response.request.header(SyncPokeClient.HEADER_AUTHORIZATION) to
                                response.request.header(SyncPokeClient.HEADER_DEVICE_ID),
                        )
                        webSocket.send("""{"type":"poke","latestSeq":77}""")
                    }

                    override fun onMessage(webSocket: WebSocket, text: String) {
                        if (text == SyncPokeClient.PING_TEXT_FRAME) {
                            receivedPing.complete(text)
                            webSocket.send("pong")
                            webSocket.close(SyncPokeClient.CLOSE_CODE_ACCOUNT_DELETED, "deleted")
                        }
                    }
                },
            ),
        )
        server.start()

        try {
            val baseUrl = server.url("/").toString().trimEnd('/')
            val client = SyncPokeClient(
                pingIntervalMs = 50L,
            )

            client.start(
                authProvider = { PokeAuthModel(baseUrl, "device-xyz", "bearer-live-123") },
                onPoke = { seq -> receivedPoke.complete(seq) },
                onAccountClosed = { accountClosed.complete(Unit) },
            )

            withTimeout(5_000L) {
                val (authHeader, deviceHeader) = receivedHeaders.await()
                assertEquals("Bearer bearer-live-123", authHeader)
                assertEquals("device-xyz", deviceHeader)
                assertEquals(77uL, receivedPoke.await())
                assertEquals("ping", receivedPing.await())
                accountClosed.await()
            }

            val recorded = server.takeRequest()
            assertEquals("/v1/sync/ws", recorded.path)
            assertFalse(client.isRunning)
            client.stop()
        } finally {
            server.shutdown()
        }
    }

    @Test
    fun okHttpMockWebServer_http401TriggersRefreshThenHttp402StopsWithSubscriptionRequired() =
        runBlocking {
            val server = MockWebServer()
            server.enqueue(MockResponse().setResponseCode(401))
            server.enqueue(MockResponse().setResponseCode(402))
            server.start()

            try {
                val baseUrl = server.url("/").toString().trimEnd('/')
                val refreshFlags = CopyOnWriteArrayList<Boolean>()
                val subscriptionRequired = CompletableDeferred<Unit>()
                val client = SyncPokeClient(
                    sleepHandler = {},
                )

                client.start(
                    authProvider = { forceRefresh ->
                        refreshFlags.add(forceRefresh)
                        PokeAuthModel(
                            serverUrl = baseUrl,
                            deviceId = "dev-http",
                            accessToken = if (forceRefresh) "fresh-tok" else "old-tok",
                        )
                    },
                    onPoke = {},
                    onSubscriptionRequired = { subscriptionRequired.complete(Unit) },
                )

                withTimeout(5_000L) {
                    subscriptionRequired.await()
                }

                assertEquals(listOf(false, true), refreshFlags.toList())
                val req1 = server.takeRequest()
                val req2 = server.takeRequest()
                assertEquals("Bearer old-tok", req1.getHeader(SyncPokeClient.HEADER_AUTHORIZATION))
                assertEquals("Bearer fresh-tok", req2.getHeader(SyncPokeClient.HEADER_AUTHORIZATION))
                assertFalse(client.isRunning)
                client.stop()
            } finally {
                server.shutdown()
            }
        }
}
