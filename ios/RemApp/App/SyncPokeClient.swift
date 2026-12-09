import Foundation

/// Authentication bundle required to open `GET /v1/sync/ws`.
struct SyncPokeAuth: Sendable, Equatable {
    let serverURL: String
    let deviceId: String
    let accessToken: String
}

/// Parsed inbound text frame from `UserSyncDO`.
enum SyncPokeMessage: Equatable, Sendable {
    case poke(latestSeq: UInt64)
    case pong
    case ignored

    private struct RawPokePayload: Decodable {
        let type: String
        let latestSeq: UInt64?
    }

    static func parse(_ text: String) -> SyncPokeMessage {
        if text == "pong" {
            return .pong
        }
        guard let data = text.data(using: .utf8),
              let payload = try? JSONDecoder().decode(RawPokePayload.self, from: data)
        else {
            return .ignored
        }
        if payload.type == "poke", let seq = payload.latestSeq {
            return .poke(latestSeq: seq)
        }
        return .ignored
    }
}

/// Lightweight foreground-only WebSocket listener for Cloud Sync v1.1 pokes.
///
/// Connects ONLY while the app is foregrounded (`scenePhase == .active`) and disconnects
/// immediately on `.inactive`/`.background` for zero background battery drain.
/// Auth tokens are passed exclusively via HTTP headers (`Authorization` and `X-Rem-Device-Id`),
/// never in URL query parameters.
@MainActor
final class SyncPokeClient {
    static let pingIntervalSeconds: UInt64 = 30
    static let maxBackoffSeconds: UInt64 = 30
    static let connectionLimitCooldownSeconds: UInt64 = 30
    static let connectionLimitMaxCooldownSeconds: UInt64 = 60
    static let unauthorizedRetryDelayNanoseconds: UInt64 = 500_000_000
    static let connectionLimitCloseCode: Int = 4000
    static let accountDeletedCloseCode: Int = 4001
    static let sessionRevokedCloseCode: Int = 4002

    enum DisconnectOutcome: Equatable, Sendable {
        case disconnected
        case connectionLimit
        case unauthorized
        case subscriptionRequired
        case accountClosed
    }

    typealias ConnectionHandler = @MainActor (
        _ request: URLRequest,
        _ onOpen: @escaping @MainActor () -> Void,
        _ onPoke: @escaping @MainActor (UInt64) -> Void
    ) async -> DisconnectOutcome

    typealias SleepHandler = @Sendable (_ nanoseconds: UInt64) async -> Void

    private(set) var isConnected: Bool = false
    private(set) var isRunning: Bool = false

    private let connectionHandler: ConnectionHandler?
    private let sleepHandler: SleepHandler
    private var generation: UInt64 = 0
    private var runTask: Task<Void, Never>?
    private var activeSocket: URLSessionWebSocketTask?
    private var activeSession: URLSession?

    init(
        connectionHandler: ConnectionHandler? = nil,
        sleepHandler: @escaping SleepHandler = { nanoseconds in
            try? await Task.sleep(nanoseconds: nanoseconds)
        }
    ) {
        self.connectionHandler = connectionHandler
        self.sleepHandler = sleepHandler
    }

    /// Convert an HTTP(S) sync server base URL into its `ws(s)://.../v1/sync/ws` endpoint.
    static func websocketURL(from serverURL: String) -> URL? {
        let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var components = URLComponents(string: trimmed) else {
            return nil
        }
        switch components.scheme?.lowercased() {
        case "https":
            components.scheme = "wss"
        case "http":
            components.scheme = "ws"
        case "wss", "ws":
            break
        default:
            return nil
        }
        guard let host = components.host, !host.isEmpty else {
            return nil
        }
        var basePath = components.path
        while basePath.hasSuffix("/") {
            basePath.removeLast()
        }
        components.path = basePath + "/v1/sync/ws"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    /// Build the WebSocket upgrade request with header-only authentication.
    static func makeRequest(auth: SyncPokeAuth) -> URLRequest? {
        guard let url = websocketURL(from: auth.serverURL) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(auth.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(auth.deviceId, forHTTPHeaderField: "X-Rem-Device-Id")
        return request
    }

    /// Returns `true` when an incoming poke announces a newer sequence number than already synced locally.
    static func shouldTriggerSync(pokeLatestSeq: UInt64, localLastSeq: UInt64) -> Bool {
        pokeLatestSeq > localLastSeq
    }

    /// Exponential reconnect delay in nanoseconds (1s, 2s, 4s, 8s, 16s, capped at 30s).
    static func backoffDelayNanoseconds(attempt: Int) -> UInt64 {
        let clamped = max(0, min(attempt, 5))
        let seconds = min(UInt64(1) << clamped, maxBackoffSeconds)
        return seconds * 1_000_000_000
    }

    /// Longer reconnect cooldown after close code `4000` (`connection_limit`) so multiple
    /// instances sharing a `deviceId` do not evict each other round-robin and burn rate limits.
    static func connectionLimitDelayNanoseconds(consecutiveEvictions: Int) -> UInt64 {
        let seconds: UInt64 = consecutiveEvictions <= 0
            ? connectionLimitCooldownSeconds
            : connectionLimitMaxCooldownSeconds
        return seconds * 1_000_000_000
    }

    /// Start (or restart) the foreground WebSocket poke loop.
    func start(
        authProvider: @escaping @Sendable (_ forceRefresh: Bool) async throws -> SyncPokeAuth,
        onPoke: @escaping @MainActor (UInt64) -> Void,
        onConnectionChange: (@MainActor (Bool) -> Void)? = nil,
        onSubscriptionRequired: (@MainActor () -> Void)? = nil,
        onAccountClosed: (@MainActor () -> Void)? = nil,
        onAuthExpired: (@MainActor () -> Void)? = nil
    ) {
        stop()
        generation &+= 1
        let runGeneration = generation
        isRunning = true

        runTask = Task { [weak self] in
            var attempt = 0
            var consecutiveLimitEvictions = 0
            var forceRefresh = false
            var freshlyRefreshedToken: String?

            while let self, self.generation == runGeneration, self.isRunning, !Task.isCancelled {
                let didForceRefresh = forceRefresh
                let auth: SyncPokeAuth
                do {
                    auth = try await authProvider(didForceRefresh)
                    forceRefresh = false
                    freshlyRefreshedToken = didForceRefresh ? auth.accessToken : nil
                } catch {
                    forceRefresh = false
                    freshlyRefreshedToken = nil
                    guard self.generation == runGeneration, self.isRunning, !Task.isCancelled else {
                        return
                    }
                    if let ffi = error as? RemFfiError {
                        switch ffi {
                        case .NotConfigured:
                            self.setConnected(false, onConnectionChange: onConnectionChange)
                            self.isRunning = false
                            return
                        case .NotAuthenticated:
                            self.setConnected(false, onConnectionChange: onConnectionChange)
                            self.isRunning = false
                            onAuthExpired?()
                            return
                        case .SubscriptionRequired:
                            self.setConnected(false, onConnectionChange: onConnectionChange)
                            self.isRunning = false
                            onSubscriptionRequired?()
                            return
                        default:
                            break
                        }
                    }
                    let delay = Self.backoffDelayNanoseconds(attempt: attempt)
                    attempt += 1
                    await self.sleepHandler(delay)
                    continue
                }

                guard self.generation == runGeneration, self.isRunning, !Task.isCancelled else { break }
                guard let request = Self.makeRequest(auth: auth) else {
                    self.isRunning = false
                    break
                }

                var openedAt: Date?
                let onOpenHandler: @MainActor () -> Void = { [weak self] in
                    guard let self, self.generation == runGeneration, self.isRunning else { return }
                    openedAt = Date()
                    attempt = 0
                    freshlyRefreshedToken = nil
                    self.setConnected(true, onConnectionChange: onConnectionChange)
                }
                let onPokeHandler: @MainActor (UInt64) -> Void = { latestSeq in
                    onPoke(latestSeq)
                }
                let outcome: DisconnectOutcome
                if let connectionHandler = self.connectionHandler {
                    outcome = await connectionHandler(request, onOpenHandler, onPokeHandler)
                } else {
                    outcome = await self.connectAndListen(
                        request: request,
                        onOpen: onOpenHandler,
                        onPoke: onPokeHandler
                    )
                }

                guard self.generation == runGeneration, self.isRunning, !Task.isCancelled else { break }
                self.setConnected(false, onConnectionChange: onConnectionChange)

                switch outcome {
                case .subscriptionRequired:
                    self.isRunning = false
                    onSubscriptionRequired?()
                    return
                case .accountClosed:
                    self.isRunning = false
                    onAccountClosed?()
                    return
                case .unauthorized:
                    consecutiveLimitEvictions = 0
                    if let refreshedToken = freshlyRefreshedToken,
                       refreshedToken == auth.accessToken {
                        // A forced refresh immediately preceded this 401 handshake with no
                        // intervening open or network/disconnect error; stop looping and prompt re-auth.
                        self.isRunning = false
                        onAuthExpired?()
                        return
                    } else {
                        freshlyRefreshedToken = nil
                        forceRefresh = true
                        await self.sleepHandler(Self.unauthorizedRetryDelayNanoseconds)
                    }
                case .connectionLimit:
                    freshlyRefreshedToken = nil
                    if let openedAt,
                       Date().timeIntervalSince(openedAt) >= Double(Self.connectionLimitCooldownSeconds) {
                        consecutiveLimitEvictions = 0
                    }
                    let delay = Self.connectionLimitDelayNanoseconds(
                        consecutiveEvictions: consecutiveLimitEvictions
                    )
                    consecutiveLimitEvictions += 1
                    await self.sleepHandler(delay)
                case .disconnected:
                    freshlyRefreshedToken = nil
                    consecutiveLimitEvictions = 0
                    let delay = Self.backoffDelayNanoseconds(attempt: attempt)
                    attempt += 1
                    await self.sleepHandler(delay)
                }
            }
        }
    }

    /// Cleanly close any active WebSocket and cancel reconnection loops.
    func stop() {
        generation &+= 1
        isRunning = false
        runTask?.cancel()
        runTask = nil
        activeSocket?.cancel(with: .goingAway, reason: nil)
        activeSocket = nil
        activeSession?.invalidateAndCancel()
        activeSession = nil
        isConnected = false
    }

    private func setConnected(_ connected: Bool, onConnectionChange: (@MainActor (Bool) -> Void)?) {
        guard isConnected != connected else { return }
        isConnected = connected
        onConnectionChange?(connected)
    }

    private func connectAndListen(
        request: URLRequest,
        onOpen: @escaping @MainActor () -> Void,
        onPoke: @escaping @MainActor (UInt64) -> Void
    ) async -> DisconnectOutcome {
        let delegate = WebSocketDelegateBox(onOpen: {
            Task { @MainActor in onOpen() }
        })
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let socket = session.webSocketTask(with: request)
        self.activeSession = session
        self.activeSocket = socket

        defer {
            socket.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
            if self.activeSocket === socket {
                self.activeSocket = nil
            }
            if self.activeSession === session {
                self.activeSession = nil
            }
        }

        socket.resume()

        // Periodic text "ping" keepalive handled by Cloudflare DO auto-response without waking the DO.
        let pingTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.pingIntervalSeconds * 1_000_000_000)
                guard !Task.isCancelled else { break }
                do {
                    try await socket.send(.string("ping"))
                } catch {
                    break
                }
            }
        }
        defer { pingTask.cancel() }

        while isRunning && !Task.isCancelled {
            do {
                let message = try await socket.receive()
                switch message {
                case .string(let text):
                    if case .poke(let latestSeq) = SyncPokeMessage.parse(text) {
                        onPoke(latestSeq)
                    }
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8),
                       case .poke(let latestSeq) = SyncPokeMessage.parse(text) {
                        onPoke(latestSeq)
                    }
                @unknown default:
                    break
                }
            } catch {
                if let http = socket.response as? HTTPURLResponse {
                    if http.statusCode == 402 {
                        return .subscriptionRequired
                    }
                    if http.statusCode == 401 {
                        return .unauthorized
                    }
                }
                let closeRaw = delegate.closeCodeRaw ?? socket.closeCode.rawValue
                if closeRaw == Self.accountDeletedCloseCode {
                    return .accountClosed
                }
                if closeRaw == Self.connectionLimitCloseCode {
                    return .connectionLimit
                }
                // Close code 4002 (session_revoked / entitlement_revoked) stays reconnectable so
                // the next upgrade cleanly surfaces HTTP 401/402.
                return .disconnected
            }
        }

        return .disconnected
    }
}

private final class WebSocketDelegateBox: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let onOpenHandler: @Sendable () -> Void
    private let lock = NSLock()
    private var _closeCodeRaw: Int?

    var closeCodeRaw: Int? {
        lock.lock()
        defer { lock.unlock() }
        return _closeCodeRaw
    }

    init(onOpen: @escaping @Sendable () -> Void) {
        self.onOpenHandler = onOpen
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        onOpenHandler()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        lock.lock()
        _closeCodeRaw = closeCode.rawValue
        lock.unlock()
    }
}
