import AuthenticationServices
import AVFoundation
import SQLite3
import StoreKit
import StoreKitTest
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import rem

final class RemAppTests: XCTestCase {
    override func setUp() {
        super.setUp()
        UIView.setAnimationsEnabled(false)
    }

    override func tearDown() {
        UIView.setAnimationsEnabled(true)
        super.tearDown()
    }

    private func makeTempStore() throws -> (URL, RemStore) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rem-ios-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbPath = dir.appendingPathComponent("collection.sqlite3").path
        let store = try RemStore(dbPath: dbPath, credentialStore: InMemoryCredentialStore())
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return (dir, store)
    }

    func testDeckCardAssetAndStudyLifecycle() async throws {
        let (_, store) = try makeTempStore()

        let now: Int64 = 1_763_720_000_000
        let deck = try await store.createDeck(name: "Distributed systems", color: "#5a47e8", nowMs: now)
        XCTAssertEqual(deck.name, "Distributed systems")
        XCTAssertEqual(deck.color, "#5a47e8")

        let assetBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let hash = try await store.putAsset(mime: "image/png", bytes: assetBytes, nowMs: now)
        let fetchedAsset = try await store.getAsset(hash: hash)
        XCTAssertEqual(fetchedAsset?.bytes, assetBytes)

        let card = try await store.createCard(
            deckId: deck.id,
            front: "Why single-threaded Durable Objects?",
            back: "Gap-free monotonic seq cursors. ![](asset:\(hash))",
            tags: ["sync", "cloudflare"],
            nowMs: now + 10
        )
        XCTAssertEqual(card.assetHashes, [hash])

        let summary = try await store.getTodaySummary(nowMs: now + 100)
        XCTAssertEqual(summary.totalDue, 1)
        XCTAssertEqual(summary.decks.count, 1)
        XCTAssertEqual(summary.estimatedMinutes, 1)

        let session = try await store.startStudy(deckId: deck.id, nowMs: now + 100)
        let revealed = try session.reveal(nowMs: now + 200)
        XCTAssertTrue(revealed.revealed)
        XCTAssertNotNil(revealed.intervals)

        let outcome = try session.grade(grade: .easy, nowMs: now + 300)
        XCTAssertNil(outcome.conflictCardId)
        XCTAssertEqual(outcome.view.reviewed, 1)
        XCTAssertTrue(outcome.view.canUndo)

        let undone = try session.undoLastGrade(nowMs: now + 350)
        XCTAssertEqual(undone.reviewed, 0)
        XCTAssertEqual(undone.current?.id, card.id)
    }

    func testKeychainAccountKeyNormalization() {
        let keyA = KeychainCredentialStore.accountKey(
            serverUrl: "https://REM-SYNC.shettyh.fyi/",
            accountId: " user-123 "
        )
        let keyB = KeychainCredentialStore.accountKey(
            serverUrl: "https://rem-sync.shettyh.fyi",
            accountId: "user-123"
        )
        XCTAssertEqual(keyA, keyB)
    }

    func testMarkdownParserExtractsCodeQuotesListsAndAssetImages() {
        let hash = String(repeating: "a", count: 64)
        let md = """
        # TypeScript

        Use `satisfies` to validate without widening.

        ```ts
        const x = 1 satisfies number
        ```

        > Keeps literal types intact.

        - First
        - Second

        ![Diagram](asset:\(hash))
        """
        let blocks = MarkdownBlockParser.parse(md)
        XCTAssertEqual(blocks.count, 6)
        XCTAssertEqual(blocks[0], .heading(level: 1, text: "TypeScript"))
        XCTAssertEqual(blocks[1], .paragraph(text: "Use `satisfies` to validate without widening."))
        XCTAssertEqual(blocks[2], .codeBlock(language: "ts", code: "const x = 1 satisfies number"))
        XCTAssertEqual(blocks[3], .blockquote(text: "Keeps literal types intact."))
        XCTAssertEqual(blocks[4], .bulletList(items: ["First", "Second"]))
        XCTAssertEqual(blocks[5], .image(alt: "Diagram", source: .asset(hash: hash)))

        let highlighted = CodeHighlighter.highlight("const x = 'hi' // note", language: "ts")
        XCTAssertEqual(String(highlighted.characters), "const x = 'hi' // note")
    }

    func testMarkdownParserParsesTablesAndPlainTextPreview() {
        let tableMd = """
        | Engine | Write | Read |
        | --- | :---: | ---: |
        | B-Tree | Random | Fast |
        | LSM | Sequential | Compaction |
        """
        let blocks = MarkdownBlockParser.parse(tableMd)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(
            blocks[0],
            .table(
                headers: ["Engine", "Write", "Read"],
                rows: [
                    ["B-Tree", "Random", "Fast"],
                    ["LSM", "Sequential", "Compaction"]
                ]
            )
        )

        let rawCard = """
        ## What is `WAL`?
        **Write-Ahead Logging** in [SQLite](https://sqlite.org)
        ![Diagram](asset:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)
        """
        XCTAssertEqual(
            MarkdownBlockParser.plainTextPreview(rawCard),
            "What is WAL? Write-Ahead Logging in SQLite Diagram"
        )

        XCTAssertEqual(ReviewScreen.formatDuration(seconds: 0), "1s")
        XCTAssertEqual(ReviewScreen.formatDuration(seconds: 42), "42s")
        XCTAssertEqual(ReviewScreen.formatDuration(seconds: 120), "2m")
        XCTAssertEqual(ReviewScreen.formatDuration(seconds: 125), "2m 5s")
    }

    func testOAuthCallbackParsingValidatesStateAndExtractsCode() throws {
        let valid = URL(string: "rem://auth/callback?code=abc123&state=xyz789")!
        XCTAssertEqual(
            try AuthSessionManager.parseOAuthCallback(url: valid, expectedState: "xyz789"),
            "abc123"
        )

        let badState = URL(string: "rem://auth/callback?code=abc123&state=wrong")!
        XCTAssertThrowsError(try AuthSessionManager.parseOAuthCallback(url: badState, expectedState: "xyz789"))

        let providerErr = URL(string: "rem://auth/callback?error=access_denied&state=xyz789")!
        XCTAssertThrowsError(try AuthSessionManager.parseOAuthCallback(url: providerErr, expectedState: "xyz789"))
    }

    func testNativeAppleNonceGenerationAndSha256Hex() {
        let n1 = AuthSessionManager.generateNonce()
        let n2 = AuthSessionManager.generateNonce()
        XCTAssertGreaterThanOrEqual(n1.count, 32)
        XCTAssertNotEqual(n1, n2)
        XCTAssertEqual(
            AuthSessionManager.sha256Hex("abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    func testMapAppleAuthorizationErrorFormatsCleanMessages() {
        let canceled = AuthSessionManager.mapAppleAuthorizationError(ASAuthorizationError(.canceled))
        XCTAssertEqual(canceled as? OAuthFlowError, .cancelled)

        let unknown = AuthSessionManager.mapAppleAuthorizationError(ASAuthorizationError(.unknown))
        let unknownMessage = unknown.remDisplayMessage
        XCTAssertTrue(unknownMessage.contains("Apple error 1000"))
        XCTAssertFalse(unknownMessage.contains("com.apple.AuthenticationServices.AuthorizationError"))

        let failed = AuthSessionManager.mapAppleAuthorizationError(ASAuthorizationError(.failed))
        let failedMessage = failed.remDisplayMessage
        XCTAssertTrue(failedMessage.contains("Apple error 1004"))
        XCTAssertFalse(failedMessage.contains("Operation"))
    }

    func testBackupExportAndPerDeckStats() async throws {
        let (_, store) = try makeTempStore()

        let now: Int64 = 1_763_720_000_000
        let deck = try await store.createDeck(name: "TypeScript", color: "#d97914", nowMs: now)
        _ = try await store.createCard(
            deckId: deck.id,
            front: "What does satisfies do?",
            back: "Validates without widening.",
            tags: ["ts"],
            nowMs: now
        )
        let session = try await store.startStudy(deckId: deck.id, nowMs: now + 10)
        _ = try session.reveal(nowMs: now + 20)
        _ = try session.grade(grade: .easy, nowMs: now + 30)

        let stats = try await store.getStats(deckId: nil, days: 30, nowMs: now + 50)
        XCTAssertEqual(stats.reviews, 1)
        XCTAssertEqual(stats.byDeck.count, 1)
        XCTAssertEqual(stats.byDeck.first?.deckName, "TypeScript")

        let backupJson = try await store.exportBackupJson()
        XCTAssertTrue(backupJson.contains("TypeScript"))
        XCTAssertTrue(backupJson.contains("What does satisfies do?"))
    }

    func testMarkdownFormatterWrapsSelectionAndRemovesAssets() {
        let wrappedBold = MarkdownFormatter.apply(
            .bold,
            to: "Hello hash ring world",
            selectedRange: NSRange(location: 6, length: 9)
        )
        XCTAssertEqual(wrappedBold.text, "Hello **hash ring** world")
        XCTAssertEqual(wrappedBold.selectedRange, NSRange(location: 8, length: 9))

        let emptyItalic = MarkdownFormatter.apply(
            .italic,
            to: "Note: ",
            selectedRange: NSRange(location: 6, length: 0)
        )
        XCTAssertEqual(emptyItalic.text, "Note: *text*")
        XCTAssertEqual(emptyItalic.selectedRange, NSRange(location: 7, length: 4))

        let code = MarkdownFormatter.apply(
            .inlineCode,
            to: "Use map here",
            selectedRange: NSRange(location: 4, length: 3)
        )
        XCTAssertEqual(code.text, "Use `map` here")

        let bullet = MarkdownFormatter.apply(
            .bulletList,
            to: "First\nSecond",
            selectedRange: NSRange(location: 0, length: 12)
        )
        XCTAssertEqual(bullet.text, "- First\n- Second")

        let hash = String(repeating: "f", count: 64)
        let stripped = MarkdownFormatter.removeAssetReference(
            hash: hash,
            from: "Answer text\n![](asset:\(hash))\n"
        )
        XCTAssertEqual(stripped, "Answer text")
    }

    @MainActor
    func testAppStateEntitlementCachingAndPausedStateTransitions() async throws {
        let (_, store) = try makeTempStore()
        defer { AppState.clearCachedEntitlement() }

        let accountId = "usr_test_entitlement"
        let trialInfo = EntitlementInfoDto(
            state: .trialing,
            syncEnabled: true,
            provider: "trial",
            plan: "trial_30d",
            expiresAt: 1_900_000_000_000,
            cancelAtPeriodEnd: false,
            canStartTrial: false,
            trialDays: 30,
            priceDisplay: "$5/year",
            canSubscribePolar: false,
            canManageBilling: false
        )

        AppState.saveCachedEntitlement(trialInfo, for: accountId)
        let loaded = AppState.loadCachedEntitlement(for: accountId)
        XCTAssertEqual(loaded?.state, .trialing)
        XCTAssertEqual(loaded?.syncEnabled, true)
        XCTAssertEqual(loaded?.expiresAt, 1_900_000_000_000)
        XCTAssertNil(AppState.loadCachedEntitlement(for: "usr_other"))

        let appState = AppState(store: store)
        let pausedProfile = AccountProfileDto(
            id: accountId,
            email: "alice@example.com",
            providers: ["apple"],
            authMethod: "jwt",
            syncEnabled: false,
            entitlement: EntitlementInfoDto(
                state: .none,
                syncEnabled: false,
                provider: nil,
                plan: nil,
                expiresAt: nil,
                cancelAtPeriodEnd: false,
                canStartTrial: true,
                trialDays: 30,
                priceDisplay: "$5/year",
                canSubscribePolar: false,
                canManageBilling: false
            )
        )
        appState.applyAccountProfile(pausedProfile)
        XCTAssertEqual(appState.effectiveEntitlementState, .none)
        XCTAssertTrue(appState.syncAccessRestricted)

        let activeProfile = AccountProfileDto(
            id: accountId,
            email: "alice@example.com",
            providers: ["apple"],
            authMethod: "jwt",
            syncEnabled: true,
            entitlement: trialInfo
        )
        appState.applyAccountProfile(activeProfile)
        XCTAssertEqual(appState.effectiveEntitlementState, .trialing)
        XCTAssertFalse(appState.syncAccessRestricted)

        AppState.clearCachedEntitlement()
        XCTAssertNil(AppState.loadCachedEntitlement(for: accountId))
    }

    func testAppleAppAccountTokenMatchesServerTestVectors() {
        // 1. Standard 16-byte production userId (`usr_` + 22 base64url chars) matches server bijectively
        let prodToken = StoreKitManager.appAccountToken(for: "usr_ASNFZ4mrze_-3LqYdlQyEA")
        XCTAssertEqual(prodToken.uuidString.lowercased(), "01234567-89ab-cdef-fedc-ba9876543210")

        // 2. Non-standard userId produces identical RFC 9562 UUIDv8 as `sync-server/src/appleBilling.ts`
        let customToken = StoreKitManager.appAccountToken(for: "usr_test_entitlement")
        XCTAssertEqual(customToken.uuidString.lowercased(), "ffeedbb4-45cf-8678-85e8-487c7c392293")

        // 3. Canonical UUID passes through unchanged
        let direct = StoreKitManager.appAccountToken(for: "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(direct.uuidString.lowercased(), "11111111-2222-3333-4444-555555555555")
    }

    func testStoreKitTerminalAppleVerificationErrorClassification() {
        // Terminal server rejections should finish the StoreKit 2 transaction.
        XCTAssertTrue(StoreKitManager.isTerminalAppleVerificationError(
            RemFfiError.Sync(message: "sync server returned HTTP 403: This App Store transaction has been refunded or revoked. [transaction_revoked]")
        ))
        XCTAssertTrue(StoreKitManager.isTerminalAppleVerificationError(
            RemFfiError.Sync(message: "sync server returned HTTP 400: This App Store subscription has expired. [transaction_expired]")
        ))
        XCTAssertTrue(StoreKitManager.isTerminalAppleVerificationError(
            RemFfiError.Sync(message: "sync server returned HTTP 409: This App Store transaction is older than the latest billing state. [stale_transaction]")
        ))
        XCTAssertTrue(StoreKitManager.isTerminalAppleVerificationError(
            RemFfiError.Sync(message: "sync server returned HTTP 403: transaction_revoked")
        ))

        // Transient, auth, rate-limit, server, ownership, and partial-token errors stay unfinished.
        XCTAssertFalse(StoreKitManager.isTerminalAppleVerificationError(
            RemFfiError.Network(message: "offline")
        ))
        XCTAssertFalse(StoreKitManager.isTerminalAppleVerificationError(
            RemFfiError.NotAuthenticated(message: "Session expired. Please sign in again.")
        ))
        XCTAssertFalse(StoreKitManager.isTerminalAppleVerificationError(
            RemFfiError.Sync(message: "sync server returned HTTP 429: Too many requests [rate_limited]")
        ))
        XCTAssertFalse(StoreKitManager.isTerminalAppleVerificationError(
            RemFfiError.Sync(message: "sync server returned HTTP 500: transaction_revoked")
        ))
        XCTAssertFalse(StoreKitManager.isTerminalAppleVerificationError(
            RemFfiError.Sync(message: "sync server returned HTTP 503: Service unavailable")
        ))
        XCTAssertFalse(StoreKitManager.isTerminalAppleVerificationError(
            RemFfiError.Sync(message: "sync server returned HTTP 403: Account mismatch [app_account_token_mismatch]")
        ))
        XCTAssertFalse(StoreKitManager.isTerminalAppleVerificationError(
            RemFfiError.Sync(message: "sync server returned HTTP 409: Already linked [transaction_already_linked]")
        ))
        XCTAssertFalse(StoreKitManager.isTerminalAppleVerificationError(
            RemFfiError.Sync(message: "sync server returned HTTP 409: Already linked [apple_transaction_already_linked]")
        ))
        XCTAssertFalse(StoreKitManager.isTerminalAppleVerificationError(
            RemFfiError.Sync(message: "sync server returned HTTP 403: not_transaction_revoked")
        ))
        XCTAssertFalse(StoreKitManager.isTerminalAppleVerificationError(
            URLError(.notConnectedToInternet)
        ))
    }

    @MainActor
    func testAppleSubscribeAndManageVisibilityPreventsDoubleBilling() throws {
        let (_, store) = try makeTempStore()
        defer { AppState.clearCachedEntitlement() }

        let appState = AppState(store: store)
        appState.syncStatus = SyncStatusDto(
            mode: .cloud,
            signedIn: true,
            serverUrl: "https://rem-sync.shettyh.fyi",
            defaultServerUrl: "https://rem-sync.shettyh.fyi",
            accountId: "usr_vis_test",
            email: "alice@example.com",
            provider: "apple",
            pendingOutboxCount: 0,
            lastSeq: 0
        )

        func makeEntitlement(
            state: EntitlementStateDto,
            syncEnabled: Bool,
            provider: String?,
            expiresAt: Int64? = nil
        ) -> EntitlementInfoDto {
            EntitlementInfoDto(
                state: state,
                syncEnabled: syncEnabled,
                provider: provider,
                plan: nil,
                expiresAt: expiresAt,
                cancelAtPeriodEnd: false,
                canStartTrial: state == .none,
                trialDays: 30,
                priceDisplay: "$5/year",
                canSubscribePolar: false,
                canManageBilling: false
            )
        }

        // none -> show Subscribe, hide Manage
        appState.entitlement = makeEntitlement(state: .none, syncEnabled: false, provider: nil)
        XCTAssertTrue(appState.canShowAppleSubscribe)
        XCTAssertFalse(appState.canShowAppleManageSubscription)

        // trialing -> show Subscribe, hide Manage
        appState.entitlement = makeEntitlement(state: .trialing, syncEnabled: true, provider: "trial", expiresAt: 1_900_000_000_000)
        XCTAssertTrue(appState.canShowAppleSubscribe)
        XCTAssertFalse(appState.canShowAppleManageSubscription)

        // active Polar -> hide Subscribe (prevent double-billing!) & hide Apple Manage
        appState.entitlement = makeEntitlement(state: .active, syncEnabled: true, provider: "polar", expiresAt: 1_900_000_000_000)
        XCTAssertFalse(appState.canShowAppleSubscribe)
        XCTAssertFalse(appState.canShowAppleManageSubscription)

        // active Apple -> hide Subscribe & show Apple Manage
        appState.entitlement = makeEntitlement(state: .active, syncEnabled: true, provider: "apple", expiresAt: 1_900_000_000_000)
        XCTAssertFalse(appState.canShowAppleSubscribe)
        XCTAssertTrue(appState.canShowAppleManageSubscription)

        // allowlisted active -> hide Subscribe & hide Manage
        appState.entitlement = makeEntitlement(state: .active, syncEnabled: true, provider: "allowlist", expiresAt: nil)
        XCTAssertFalse(appState.canShowAppleSubscribe)
        XCTAssertFalse(appState.canShowAppleManageSubscription)

        // past_due Apple -> hide Subscribe, show Manage
        appState.entitlement = makeEntitlement(state: .pastDue, syncEnabled: true, provider: "apple", expiresAt: 1_900_000_000_000)
        XCTAssertFalse(appState.canShowAppleSubscribe)
        XCTAssertTrue(appState.canShowAppleManageSubscription)

        // past_due Polar -> hide Subscribe, hide Apple Manage
        appState.entitlement = makeEntitlement(state: .pastDue, syncEnabled: true, provider: "polar", expiresAt: 1_900_000_000_000)
        XCTAssertFalse(appState.canShowAppleSubscribe)
        XCTAssertFalse(appState.canShowAppleManageSubscription)

        // expired -> show Subscribe, hide Manage
        appState.entitlement = makeEntitlement(state: .expired, syncEnabled: false, provider: "trial")
        XCTAssertTrue(appState.canShowAppleSubscribe)
        XCTAssertFalse(appState.canShowAppleManageSubscription)

        // self-hosted -> hide both
        appState.entitlement = makeEntitlement(state: .selfHosted, syncEnabled: true, provider: "self_hosted")
        XCTAssertFalse(appState.canShowAppleSubscribe)
        XCTAssertFalse(appState.canShowAppleManageSubscription)
    }

    @MainActor
    func testStoreKitPurchaseAndRestoreFlowWithLocalConfiguration() async throws {
        let session = try SKTestSession(configurationFileNamed: "RemPremium")
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions() }

        let manager = StoreKitManager()
        XCTAssertNil(manager.localizedPrice)
        await manager.loadProducts()
        XCTAssertEqual(manager.product?.id, StoreKitManager.premiumYearlyProductID)
        XCTAssertEqual(manager.localizedPrice, "$4.99")
        XCTAssertEqual(manager.displayPrice, "$4.99")

        var verifiedJwsList: [String] = []
        let purchaseOutcome = await manager.purchase(accountId: "usr_ASNFZ4mrze_-3LqYdlQyEA") { jws in
            verifiedJwsList.append(jws)
        }
        XCTAssertEqual(purchaseOutcome, .purchased)
        XCTAssertEqual(verifiedJwsList.count, 1)
        let purchasedJws = try XCTUnwrap(verifiedJwsList.first)
        XCTAssertEqual(purchasedJws.split(separator: ".").count, 3)

        var restoredJwsList: [String] = []
        let restoreOutcome = await manager.restorePurchases { jws in
            restoredJwsList.append(jws)
        }
        XCTAssertEqual(restoreOutcome, .restored)
        XCTAssertEqual(restoredJwsList.count, 1)
        let restoredJws = try XCTUnwrap(restoredJwsList.first)
        XCTAssertEqual(restoredJws.split(separator: ".").count, 3)
    }

    func testDeckStepParserHandlesValidAndInvalidTokens() {
        XCTAssertEqual(DeckStepParser.parseTokens("  1m   10m\t1d "), ["1m", "10m", "1d"])
        XCTAssertTrue(DeckStepParser.isValidToken("30s"))
        XCTAssertTrue(DeckStepParser.isValidToken("10m"))
        XCTAssertTrue(DeckStepParser.isValidToken("2h"))
        XCTAssertTrue(DeckStepParser.isValidToken("1d"))
        XCTAssertTrue(DeckStepParser.isValidToken("15"))
        XCTAssertFalse(DeckStepParser.isValidToken(""))
        XCTAssertFalse(DeckStepParser.isValidToken("m"))
        XCTAssertFalse(DeckStepParser.isValidToken("10w"))
        XCTAssertFalse(DeckStepParser.isValidToken("abc"))
    }

    @MainActor
    func testUpdateDeckPersistsNameColorAndFullFsrsSettings() async throws {
        let (_, store) = try makeTempStore()

        let appState = AppState(store: store)
        let createdDeck = await appState.createDeck(name: "Systems", icon: "🦀")
        let created = try XCTUnwrap(createdDeck)
        XCTAssertEqual(created.icon, "🦀")
        XCTAssertFalse(created.color.isEmpty)
        XCTAssertEqual(created.settings.desiredRetention, 0.9, accuracy: 0.0001)
        XCTAssertEqual(created.settings.newPerDay, 20)
        XCTAssertEqual(created.settings.maxReviews, 9999)
        XCTAssertEqual(created.settings.insertionOrder, .sequential)
        XCTAssertEqual(created.settings.leechAction, .tag)

        let patch = DeckSettingsPatchDto(
            newPerDay: 30,
            maxReviews: 180,
            learnSteps: "1m 10m 1d",
            insertionOrder: .random,
            relearnSteps: "15m",
            minimumInterval: 2,
            leechThreshold: 5,
            leechAction: .suspend,
            buryRelated: true,
            showTimer: false,
            desiredRetention: 0.93,
            maximumInterval: 36_500
        )

        let updatedDeck = await appState.updateDeck(
            id: created.id,
            name: "Distributed Systems",
            color: "#1e9b5e",
            icon: .set(icon: "⚙️"),
            settings: patch
        )
        let updated = try XCTUnwrap(updatedDeck)
        XCTAssertEqual(updated.name, "Distributed Systems")
        XCTAssertEqual(updated.color, "#1e9b5e")
        XCTAssertEqual(updated.icon, "⚙️")
        XCTAssertEqual(updated.desiredRetention, 0.93, accuracy: 0.0001)
        XCTAssertEqual(updated.newPerDay, 30)
        XCTAssertEqual(updated.maxReviews, 180)
        XCTAssertEqual(updated.settings.learnSteps, "1m 10m 1d")
        XCTAssertEqual(updated.settings.insertionOrder, .random)
        XCTAssertEqual(updated.settings.relearnSteps, "15m")
        XCTAssertEqual(updated.settings.minimumInterval, 2)
        XCTAssertEqual(updated.settings.leechThreshold, 5)
        XCTAssertEqual(updated.settings.leechAction, .suspend)

        let reloadedDeck = try await store.getDeck(id: created.id)
        let reloaded = try XCTUnwrap(reloadedDeck)
        XCTAssertEqual(reloaded.name, "Distributed Systems")
        XCTAssertEqual(reloaded.color, "#1e9b5e")
        XCTAssertEqual(reloaded.settings, updated.settings)
        XCTAssertEqual(appState.decks.first(where: { $0.id == created.id })?.name, "Distributed Systems")

        let fsrsStatus = try await store.getDeckFsrsStatus(deckId: created.id)
        XCTAssertEqual(fsrsStatus.reviewCount, 0)
        XCTAssertFalse(fsrsStatus.canOptimize)
        XCTAssertFalse(fsrsStatus.hasPersonalizedWeights)
    }

    func testCloudSyncFormatterHidesPrivateRelayAndFormatsRelativeTime() {
        XCTAssertNil(CloudSyncFormatter.visibleEmail("7w2pfz25mf@privaterelay.appleid.com"))
        XCTAssertNil(CloudSyncFormatter.visibleEmail("  USER@PrivateRelay.AppleID.com  "))
        XCTAssertNil(CloudSyncFormatter.visibleEmail("   "))
        XCTAssertNil(CloudSyncFormatter.visibleEmail(nil))
        XCTAssertEqual(CloudSyncFormatter.visibleEmail(" alice@example.com "), "alice@example.com")

        let now = Date(timeIntervalSince1970: 1_764_000_000)
        XCTAssertEqual(CloudSyncFormatter.relativeLastSynced(now, now: now), "just now")
        XCTAssertEqual(CloudSyncFormatter.relativeLastSynced(now.addingTimeInterval(2), now: now), "just now")
        XCTAssertEqual(CloudSyncFormatter.relativeLastSynced(now.addingTimeInterval(-59), now: now), "just now")
        XCTAssertNotEqual(CloudSyncFormatter.relativeLastSynced(now.addingTimeInterval(-120), now: now), "just now")

        XCTAssertFalse(CloudSyncFormatter.isCustomServer(
            serverUrl: "https://rem-sync.shettyh.fyi/",
            defaultServerUrl: "https://rem-sync.shettyh.fyi"
        ))
        XCTAssertTrue(CloudSyncFormatter.isCustomServer(
            serverUrl: "https://sync.example.com/",
            defaultServerUrl: "https://rem-sync.shettyh.fyi"
        ))
        XCTAssertEqual(CloudSyncFormatter.displayServerHost(serverUrl: "https://sync.example.com/"), "sync.example.com")
        XCTAssertEqual(CloudSyncFormatter.billingProviderDisplayName("apple"), "App Store")
        XCTAssertEqual(CloudSyncFormatter.billingProviderDisplayName("polar"), "Web")
        XCTAssertNil(CloudSyncFormatter.billingProviderDisplayName("trial"))
    }

    func testUndoLastGradeRemovesReviewLogFromStatsAndFsrsStatus() async throws {
        let (_, store) = try makeTempStore()

        let now: Int64 = 1_764_000_000_000
        let deck = try await store.createDeck(name: "Undo Stats", color: "#5a47e8", nowMs: now)
        _ = try await store.updateDeck(
            id: deck.id,
            name: nil,
            color: nil,
            settings: DeckSettingsPatchDto(
                newPerDay: 20,
                maxReviews: 200,
                learnSteps: "",
                insertionOrder: .sequential,
                relearnSteps: "",
                minimumInterval: 1,
                leechThreshold: 8,
                leechAction: .suspend,
                buryRelated: true,
                showTimer: false,
                desiredRetention: 0.9,
                maximumInterval: 36_500
            ),
            nowMs: now + 5
        )
        _ = try await store.createCard(
            deckId: deck.id,
            front: "Q1",
            back: "A1",
            tags: [],
            nowMs: now + 10
        )

        let session = try await store.startStudy(deckId: deck.id, nowMs: now + 100)
        _ = try session.reveal(nowMs: now + 150)
        _ = try session.grade(grade: .good, nowMs: now + 200)

        let statsAfterGrade = try await store.getStats(deckId: deck.id, days: 30, nowMs: now + 250)
        XCTAssertEqual(statsAfterGrade.reviews, 1)
        let fsrsAfterGrade = try await store.getDeckFsrsStatus(deckId: deck.id)
        XCTAssertEqual(fsrsAfterGrade.reviewCount, 1)

        _ = try session.undoLastGrade(nowMs: now + 300)

        let statsAfterUndo = try await store.getStats(deckId: deck.id, days: 30, nowMs: now + 350)
        XCTAssertEqual(statsAfterUndo.reviews, 0)
        let fsrsAfterUndo = try await store.getDeckFsrsStatus(deckId: deck.id)
        XCTAssertEqual(fsrsAfterUndo.reviewCount, 0)
    }

    func testCrossDeckSearchCustomStudyPreviewAndBackupImportRoundTrip() async throws {
        let (_, store) = try makeTempStore()

        let now: Int64 = 1_764_100_000_000
        let rust = try await store.createDeck(name: "Rust", color: "#5a47e8", nowMs: now)
        let sql = try await store.createDeck(name: "SQL", color: "#1e9b5e", nowMs: now + 1)
        _ = try await store.createCard(
            deckId: rust.id,
            front: "What does Pin<P> guarantee?",
            back: "Pointee cannot move in memory.",
            tags: ["async"],
            nowMs: now + 2
        )
        _ = try await store.createCard(
            deckId: sql.id,
            front: "What is WAL mode?",
            back: "Write-ahead logging for concurrent readers.",
            tags: ["sqlite"],
            nowMs: now + 3
        )

        // Cross-deck search finds the right card and deck metadata.
        let hits = try await store.searchCards(query: "Pin<P>", limit: 20)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.deckName, "Rust")
        XCTAssertEqual(hits.first?.card.tags, ["async"])

        // Custom study preview advances without changing schedules or review logs, and rejects suspend.
        let previewSession = try await store.startCustomStudy(
            deckId: rust.id,
            mode: .previewNew,
            amount: 5,
            nowMs: now + 10
        )
        let initial = try await store.studyCurrentView(session: previewSession, nowMs: now + 10)
        XCTAssertTrue(initial.preview)
        XCTAssertEqual(initial.remaining, 1)
        do {
            _ = try await store.studySuspendCurrent(session: previewSession, nowMs: now + 10)
            XCTFail("Expected preview session to reject suspend")
        } catch {
            XCTAssertTrue(error.remDisplayMessage.lowercased().contains("preview"))
        }
        let revealed = try await store.studyReveal(session: previewSession, nowMs: now + 11)
        XCTAssertTrue(revealed.revealed)
        XCTAssertNil(revealed.intervals)
        let finished = try await store.studyAdvancePreview(session: previewSession, nowMs: now + 12)
        XCTAssertNil(finished.current)
        XCTAssertEqual(finished.reviewed, 1)
        let statsAfterPreview = try await store.getStats(deckId: rust.id, days: 30, nowMs: now + 20)
        XCTAssertEqual(statsAfterPreview.reviews, 0)

        // Backup export -> preview -> import replaces matching deck names cleanly.
        let exported = try await store.exportBackupJson()
        let preview = try await store.previewBackupJson(json: exported)
        XCTAssertTrue(preview.added.isEmpty)
        XCTAssertEqual(Set(preview.replaced), Set(["Rust", "SQL"]))
        XCTAssertEqual(preview.totalCards, 2)

        let imported = try await store.importBackupJson(json: exported, nowMs: now + 30)
        XCTAssertEqual(Set(imported.replaced), Set(["Rust", "SQL"]))
        let hitsAfterImport = try await store.searchCards(query: "concurrent", limit: 10)
        XCTAssertEqual(hitsAfterImport.count, 1)
        XCTAssertEqual(hitsAfterImport.first?.deckName, "SQL")

        // Lenient parser accepts older backups with partial DeckSettings & legacy SM-2 scheduling.
        let legacyBackup = """
        {
          "format": "rem-backup",
          "version": 1,
          "decks": [{
            "name": "Legacy",
            "createdAt": 1000,
            "settings": { "newPerDay": 15 },
            "cards": [{
              "front": "Legacy Q",
              "back": "Legacy A",
              "createdAt": 1000,
              "updatedAt": 1000,
              "scheduling": { "repetitions": 2, "intervalDays": 6, "easeFactor": 2.5, "due": 2000 }
            }]
          }]
        }
        """
        let legacyPreview = try await store.previewBackupJson(json: legacyBackup)
        XCTAssertEqual(legacyPreview.added, ["Legacy"])
        XCTAssertEqual(legacyPreview.totalCards, 1)
        let legacyImported = try await store.importBackupJson(json: legacyBackup, nowMs: now + 40)
        XCTAssertEqual(legacyImported.added, ["Legacy"])
    }

    func testWave1DeckTreeClozeMathAndMarkdownAudio() {
        // DeckTreeBuilder: nested hierarchy, virtual folders, rolled-up counts, prefix safety
        XCTAssertTrue(DeckTreeBuilder.isDescendantOrSelf("CS::OS", of: "CS"))
        XCTAssertFalse(DeckTreeBuilder.isDescendantOrSelf("CSS", of: "CS"))

        let summaries: [DeckSummaryDto] = [
            DeckSummaryDto(id: "d1", name: "Languages::Spanish::Verbs", color: "#5a47e8", icon: nil, totalCards: 10, dueCount: 3, newDueCount: 1, masteredRatio: 0.5, desiredRetention: 0.9),
            DeckSummaryDto(id: "d2", name: "Languages::Spanish::Vocab", color: "#1e9b5e", icon: nil, totalCards: 5, dueCount: 2, newDueCount: 2, masteredRatio: 0.2, desiredRetention: 0.9),
            DeckSummaryDto(id: "d3", name: "Languages", color: "#d97914", icon: "🇪🇸", totalCards: 4, dueCount: 1, newDueCount: 0, masteredRatio: 0.75, desiredRetention: 0.9),
        ]
        let roots = DeckTreeBuilder.build(from: summaries)
        XCTAssertEqual(roots.count, 1)
        XCTAssertEqual(roots[0].path, "Languages")
        XCTAssertEqual(roots[0].dueCount, 6)
        XCTAssertEqual(roots[0].newDueCount, 3)
        XCTAssertEqual(roots[0].totalCards, 19)
        XCTAssertEqual(roots[0].children.count, 1)
        XCTAssertNil(roots[0].children[0].deck) // Virtual folder "Languages::Spanish"
        XCTAssertEqual(roots[0].children[0].dueCount, 5)

        let collapsed = DeckTreeBuilder.flatten(roots, collapsed: ["Languages::Spanish"])
        XCTAssertEqual(collapsed.map(\.path), ["Languages", "Languages::Spanish"])

        // ClozeRenderer: nested LaTeX braces, hints, rendering & formatter
        let clozeText = "Euler: {{c1::$e^{i\\pi} + 1 = 0$::identity}} and {{c2::42}}"
        XCTAssertEqual(ClozeRenderer.extractIndices(clozeText), [1, 2])
        XCTAssertEqual(ClozeRenderer.nextIndex(in: clozeText), 3)
        XCTAssertEqual(ClozeRenderer.stripMarkup(clozeText), "Euler: $e^{i\\pi} + 1 = 0$ and 42")

        let q1 = ClozeRenderer.render(clozeText, activeIndex: 1, revealed: false)
        XCTAssertTrue(q1.contains("[identity]"))
        XCTAssertTrue(q1.contains("42"))
        XCTAssertFalse(q1.contains("{{c1"))

        // ClozeRenderer skips inline backtick code spans
        let codeCloze = "Literal `{{c1::ignored}}` and {{c1::active}}"
        XCTAssertEqual(ClozeRenderer.extractIndices(codeCloze), [1])
        let codeClozeQ = ClozeRenderer.render(codeCloze, activeIndex: 1, revealed: false)
        XCTAssertTrue(codeClozeQ.contains("`{{c1::ignored}}`"))
        XCTAssertFalse(codeClozeQ.contains("active"))

        // RubyFormatter strips `{base|reading}` outside code spans and GFM table cells preserve escaped `\|`
        XCTAssertEqual(
            RubyFormatter.stripMarkup("{答|こた}えに **{丸|まる}** and `{残|のこ}`"),
            "答えに **丸** and `{残|のこ}`"
        )
        XCTAssertEqual(
            MarkdownBlockParser.plainTextPreview("{答|こた}えに **{丸|まる}** をつける"),
            "答えに 丸 をつける"
        )
        let rubyTable = MarkdownBlockParser.parse("| Kanji | Meaning |\n| --- | --- |\n| {日\\|にち} | day |")
        XCTAssertEqual(rubyTable, [.table(headers: ["Kanji", "Meaning"], rows: [["{日|にち}", "day"]])])

        let formattedCloze = MarkdownFormatter.apply(
            .cloze(index: 2),
            to: "Capital of France is Paris.",
            selectedRange: NSRange(location: 21, length: 5)
        )
        XCTAssertEqual(formattedCloze.text, "Capital of France is {{c2::Paris}}.")

        // LatexMathFormatter + MarkdownBlockParser
        let normalized = LatexMathFormatter.normalizeDelimiters("Inline \\(x^2\\) and `\\(code\\)`\n\\[\\frac{a}{b}\\]")
        XCTAssertEqual(normalized, "Inline $x^2$ and `\\(code\\)`\n$$\\frac{a}{b}$$")
        XCTAssertEqual(LatexMathFormatter.formatUnicode("\\alpha + x^2 \\leq \\infty"), "α + x² ≤ ∞")
        // Regression checks for command prefix collisions & nested commands
        XCTAssertEqual(LatexMathFormatter.formatUnicode("\\left(x + 1\\right)"), "(x + 1)")
        XCTAssertEqual(LatexMathFormatter.formatUnicode("\\neg P + a_1 + \\cdots + a_n"), "¬ P + a₁ + ⋯ + aₙ")
        XCTAssertEqual(LatexMathFormatter.formatUnicode("\\textbf{hi} \\text{world}"), "\\textbf{hi} world")
        XCTAssertEqual(LatexMathFormatter.formatUnicode("\\frac{1}{\\frac{2}{3}}"), "1/(2/3)")
        let frac = LatexMathFormatter.parseTopLevelFraction("\\frac{1}{2}")
        XCTAssertEqual(frac?.0, "1")
        XCTAssertEqual(frac?.1, "2")

        // Regression check: inline $$...$$ with trailing text or $$$$ must not swallow subsequent paragraphs
        let trailingMathBlocks = MarkdownBlockParser.parse("$$E = mc^2$$ is Einstein's formula.\n\nNext paragraph.")
        XCTAssertEqual(trailingMathBlocks.count, 2)
        let emptyDollarBlocks = MarkdownBlockParser.parse("$$$$\n\nKeep me.")
        XCTAssertEqual(emptyDollarBlocks.count, 2)

        let audioHash = String(repeating: "c", count: 64)
        let blocks = MarkdownBlockParser.parse("$$\nE = mc^2\n$$\n\n[Audio: pron.mp3](asset:\(audioHash))")
        XCTAssertEqual(blocks, [
            .mathBlock(latex: "E = mc^2"),
            .audio(label: "pron.mp3", hash: audioHash),
        ])
        // Audio asset removal removes `[Audio: ...](asset:...)` as well as `![...](asset:...)`
        let strippedAudio = MarkdownFormatter.removeAssetReference(
            hash: audioHash,
            from: "Hello\n[Audio: pron.mp3](asset:\(audioHash))"
        )
        XCTAssertEqual(strippedAudio, "Hello")
    }

    func testWave1StoreClozeSiblingsTimerAndNestedDecks() async throws {
        let (_, store) = try makeTempStore()

        let now: Int64 = 1_764_200_000_000
        let parent = try await store.createDeck(name: "Bio", color: "#5a47e8", nowMs: now)
        let child = try await store.createDeck(name: "Bio::Cells", color: "#1e9b5e", nowMs: now + 1)

        // Enable showTimer and buryRelated on child deck
        _ = try await store.updateDeck(
            id: child.id,
            name: nil,
            color: nil,
            settings: DeckSettingsPatchDto(
                newPerDay: 20,
                maxReviews: 200,
                learnSteps: "",
                insertionOrder: .sequential,
                relearnSteps: "",
                minimumInterval: 1,
                leechThreshold: 8,
                leechAction: .tag,
                buryRelated: true,
                showTimer: true,
                desiredRetention: 0.9,
                maximumInterval: 36_500
            ),
            nowMs: now + 2
        )

        let clozeCards = try await store.createCardOrCloze(
            deckId: child.id,
            front: "{{c1::Mitochondria}} make {{c2::ATP}}.",
            back: "Cell bio",
            tags: ["bio"],
            nowMs: now + 5
        )
        XCTAssertEqual(clozeCards.count, 2)
        XCTAssertEqual(clozeCards[0].siblingGroupId, clozeCards[1].siblingGroupId)
        XCTAssertEqual(clozeCards.compactMap(\.clozeIndex), [1, 2])

        // Updating cloze note propagates to siblings and creates c3
        let updated = try await store.updateClozeNote(
            cardId: clozeCards[0].id,
            front: "{{c1::Mitochondria}} make {{c2::ATP}} via {{c3::respiration}}.",
            back: "Updated extra",
            tags: ["bio", "cells"],
            nowMs: now + 10
        )
        XCTAssertEqual(updated.count, 3)

        // Studying parent includes child cards, surfaces showTimer, and buries siblings after grading c1
        let session = try await store.startStudy(deckId: parent.id, nowMs: now + 20)
        let initial = try await store.studyCurrentView(session: session, nowMs: now + 20)
        XCTAssertTrue(initial.showTimer)
        XCTAssertEqual(initial.current?.clozeIndex, 1)

        _ = try await store.studyReveal(session: session, nowMs: now + 25)
        let graded = try await store.studyGrade(session: session, grade: .easy, nowMs: now + 30)
        // Siblings c2 & c3 buried for today!
        XCTAssertNil(graded.view.current)
    }

    func testImageOcclusionParsingPreviewCompositeAndSiblingLifecycle() async throws {
        let (_, store) = try makeTempStore()

        let now: Int64 = 1_764_300_000_000
        let deck = try await store.createDeck(name: "Systems", color: "#5a47e8", nowMs: now)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64))
        let img = renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let pngBytes = try XCTUnwrap(img.pngData())
        let hash = try await store.putAsset(mime: "image/png", bytes: pngBytes, nowMs: now + 1)

        let block = OcclusionBlock(
            v: 1,
            image: "asset:\(hash)",
            mode: .hideAll,
            alt: "TCP Header",
            masks: [
                OcclusionMask(id: 1, type: .rect, x: 0.1, y: 0.1, w: 0.3, h: 0.2),
                OcclusionMask(id: 1, type: .ellipse, x: 0.5, y: 0.1, w: 0.3, h: 0.2),
                OcclusionMask(id: 2, type: .rect, x: 0.1, y: 0.5, w: 0.8, h: 0.2),
            ]
        )
        let front = ImageOcclusionParser.composeDocument(header: "TCP Header", block: block)

        XCTAssertTrue(ImageOcclusionParser.hasOcclusion(front))
        XCTAssertEqual(ImageOcclusionParser.extractIndices(front), [1, 2])
        let parsedBlocks = MarkdownBlockParser.parse(front)
        XCTAssertEqual(parsedBlocks.count, 2)
        if case .imageOcclusion(let parsed) = parsedBlocks[1] {
            XCTAssertEqual(parsed.masks.count, 3)
            XCTAssertEqual(parsed.mode, .hideAll)
        } else {
            XCTFail("Expected .imageOcclusion block")
        }

        let preview = MarkdownBlockParser.plainTextPreview(front)
        XCTAssertTrue(preview.contains("TCP Header"))
        XCTAssertFalse(preview.contains("\"masks\""))

        let composite = ImageOcclusionParser.renderCompositeImage(
            base: img,
            block: block,
            activeIndex: 1,
            revealed: false,
            peekAll: false
        )
        XCTAssertEqual(composite.size.width * composite.scale, img.size.width * img.scale)
        XCTAssertEqual(composite.size.height * composite.scale, img.size.height * img.scale)
        XCTAssertLessThanOrEqual(max(composite.size.width, composite.size.height), 2048)

        let created = try await store.createCardOrCloze(
            deckId: deck.id,
            front: front,
            back: "RFC 9293",
            tags: ["networking"],
            nowMs: now + 5
        )
        XCTAssertEqual(created.count, 2)
        XCTAssertEqual(created[0].siblingGroupId, created[1].siblingGroupId)
        XCTAssertEqual(created.compactMap(\.clozeIndex), [1, 2])

        // Lossy JSON parsing preserves valid masks when invalid/future elements exist,
        // and tilde fences (`~~~rem-occlusion`) parse into `.imageOcclusion`.
        let mixedPayload = """
        ~~~rem-occlusion extra-info
        {"v":1,"image":"asset:\(hash)","mode":"future","masks":[{"id":-1,"x":0.1,"y":0.1,"w":0.2,"h":0.2},{"id":1,"type":"polygon","x":0.1,"y":0.1,"w":0.2,"h":0.2},{"id":2,"x":null,"y":0.1,"w":0.2,"h":0.2}]}
        ~~~
        """
        let tildeBlocks = MarkdownBlockParser.parse(mixedPayload)
        XCTAssertEqual(tildeBlocks.count, 1)
        if case .imageOcclusion(let parsedMixed) = tildeBlocks[0] {
            XCTAssertEqual(parsedMixed.masks.count, 1)
            XCTAssertEqual(parsedMixed.masks[0].id, 1)
            XCTAssertEqual(parsedMixed.masks[0].type, .rect)
        } else {
            XCTFail("Expected .imageOcclusion from tilde fence")
        }

        // Clearing header with syncAltFromHeader removes stale alt
        let cleared = ImageOcclusionParser.composeDocument(
            header: "",
            block: block,
            syncAltFromHeader: true
        )
        XCTAssertNil(ImageOcclusionParser.extractDocument(cleared)?.block.alt)

        // Asset images with desktop/CLI alignment fragments (#left, #center, #right) parse cleanly
        for align in ["left", "center", "right"] {
            let alignedBlocks = MarkdownBlockParser.parse("![Diagram](asset:\(hash)#\(align))")
            XCTAssertEqual(alignedBlocks.count, 1)
            if case .image(let alt, .asset(let parsedHash)) = alignedBlocks[0] {
                XCTAssertEqual(alt, "Diagram")
                XCTAssertEqual(parsedHash, hash)
            } else {
                XCTFail("Expected .image(.asset) for #\(align)")
            }
        }
        let invalidFragment = MarkdownBlockParser.parse("![Diagram](asset:\(hash)#bogus)")
        if case .image = invalidFragment.first {
            XCTFail("Expected unknown fragment to be rejected")
        }
    }

    func testDeckTreeBuilderDuplicatesSubtreeSummaryAndDeleteTreeLifecycle() async throws {
        // 1. Strict descendant matching excludes self and non-matching prefixes
        XCTAssertFalse(DeckTreeBuilder.isStrictDescendant("CS", of: "CS"))
        XCTAssertTrue(DeckTreeBuilder.isStrictDescendant("CS::Rust", of: "CS"))
        XCTAssertFalse(DeckTreeBuilder.isStrictDescendant("CSS", of: "CS"))

        // 2. Duplicate-named decks are preserved as siblings instead of overwriting
        let summaries: [DeckSummaryDto] = [
            DeckSummaryDto(id: "d1", name: "Anatomy::Unit 01::Cells", color: "#5a47e8", icon: nil, totalCards: 10, dueCount: 3, newDueCount: 1, masteredRatio: 0.5, desiredRetention: 0.9),
            DeckSummaryDto(id: "d2", name: "Anatomy::Unit 02::Bones", color: "#1e9b5e", icon: nil, totalCards: 15, dueCount: 2, newDueCount: 2, masteredRatio: 0.2, desiredRetention: 0.9),
            DeckSummaryDto(id: "d3", name: "CS", color: "#d97914", icon: nil, totalCards: 4, dueCount: 1, newDueCount: 0, masteredRatio: 0.75, desiredRetention: 0.9),
            DeckSummaryDto(id: "d4", name: "CS::Rust", color: "#3ba0e8", icon: "🦀", totalCards: 6, dueCount: 2, newDueCount: 1, masteredRatio: 0.5, desiredRetention: 0.9),
            DeckSummaryDto(id: "d5", name: "CS", color: "#e8638c", icon: nil, totalCards: 2, dueCount: 0, newDueCount: 0, masteredRatio: 1.0, desiredRetention: 0.9),
        ]
        let roots = DeckTreeBuilder.build(from: summaries)
        XCTAssertEqual(roots.count, 3)

        // Virtual parent folder "Anatomy"
        let anatomy = roots[0]
        XCTAssertNil(anatomy.deck)
        XCTAssertEqual(anatomy.subtreeDeckIds, ["d1", "d2"])
        XCTAssertEqual(anatomy.subtreeDeckCount, 2)
        XCTAssertEqual(anatomy.subdeckCount, 2)
        XCTAssertEqual(anatomy.subtreeCardCount, 25)
        let anatomyDelete = DeckTreeBuilder.describeDelete(node: anatomy)
        XCTAssertEqual(anatomyDelete.title, "Delete \"Anatomy\"?")
        XCTAssertTrue(anatomyDelete.message.contains("2 subdecks and 25 cards"))
        XCTAssertEqual(anatomyDelete.confirmLabel, "Delete all")

        // Real parent deck "CS" and duplicate sibling "CS"
        let csPrimary = roots[1]
        let csDup = roots[2]
        XCTAssertEqual(csPrimary.deck?.id, "d3")
        XCTAssertEqual(csPrimary.subdeckCount, 1)
        XCTAssertEqual(csPrimary.subtreeCardCount, 10)
        XCTAssertEqual(csDup.deck?.id, "d5")
        XCTAssertEqual(csDup.subdeckCount, 0)
        XCTAssertEqual(csDup.subtreeCardCount, 2)

        // Ancestor paths & node lookup helpers
        XCTAssertEqual(DeckTreeBuilder.ancestorPaths("Rust"), [])
        XCTAssertEqual(
            DeckTreeBuilder.ancestorPaths("Anatomy::Unit 01::Cells"),
            ["Anatomy", "Anatomy::Unit 01"]
        )
        let foundCs = DeckTreeBuilder.findNode(deckId: "d3", in: roots)
        XCTAssertEqual(foundCs?.label, "CS")
        XCTAssertEqual(foundCs?.children.map(\.label), ["Rust"])

        // Collapsed path pruning
        let pruned = DeckTreeBuilder.pruneCollapsedPaths(
            ["Anatomy", "Anatomy::Unit 01", "Anatomy2", "CS"],
            removing: ["Anatomy"]
        )
        XCTAssertEqual(pruned, ["Anatomy2", "CS"])

        // 3. End-to-end store: cascading deleteDeck, virtual-folder deleteDeckTree, and sweepOrphanAssets
        let (_, store) = try makeTempStore()

        let now: Int64 = 1_764_400_000_000
        let parent = try await store.createDeck(name: "Bio", color: "#5a47e8", nowMs: now)
        let child = try await store.createDeck(name: "Bio::Cells", color: "#1e9b5e", nowMs: now + 1)
        let dupSibling = try await store.createDeck(name: "Bio", color: "#d97914", nowMs: now + 2)
        let prefixCollision = try await store.createDeck(name: "Bio2::Lab", color: "#3ba0e8", nowMs: now + 3)

        let v1 = try await store.createDeck(name: "JLPT::N5::Vocab", color: "#5a47e8", nowMs: now + 4)
        let v2 = try await store.createDeck(name: "JLPT::N4::Kanji", color: "#1e9b5e", nowMs: now + 5)

        let doomedHash = try await store.putAsset(mime: "image/png", bytes: Data([1, 2, 3]), nowMs: now + 6)
        let keptHash = try await store.putAsset(mime: "image/png", bytes: Data([4, 5, 6]), nowMs: now + 7)
        _ = try await store.createCard(deckId: v1.id, front: "![](asset:\(doomedHash))", back: "a", tags: [], nowMs: now + 8)
        _ = try await store.createCard(deckId: dupSibling.id, front: "![](asset:\(keptHash))", back: "b", tags: [], nowMs: now + 9)
        _ = try await store.createCard(deckId: child.id, front: "Cell", back: "Unit", tags: [], nowMs: now + 10)

        // Cascading deleteDeck removes parent + child, keeps duplicate sibling + prefix collision
        try await store.deleteDeck(id: parent.id, nowMs: now + 20)
        let afterParentDelete = Set(try await store.listDecks().map(\.id))
        XCTAssertFalse(afterParentDelete.contains(parent.id))
        XCTAssertFalse(afterParentDelete.contains(child.id))
        XCTAssertTrue(afterParentDelete.contains(dupSibling.id))
        XCTAssertTrue(afterParentDelete.contains(prefixCollision.id))

        // deleteDeckTree removes parent "JLPT" and all its materialized ancestors + subdecks
        let deletedTreeIds = try await store.deleteDeckTree(path: "JLPT", nowMs: now + 30)
        XCTAssertEqual(deletedTreeIds.count, 5)
        XCTAssertTrue(deletedTreeIds.contains(v1.id))
        XCTAssertTrue(deletedTreeIds.contains(v2.id))
        let remainingDecks = try await store.listDecks()
        let remainingIds = Set(remainingDecks.map(\.id))
        XCTAssertTrue(remainingIds.contains(dupSibling.id))
        XCTAssertTrue(remainingIds.contains(prefixCollision.id))
        XCTAssertEqual(Set(remainingDecks.map(\.name)), Set(["Bio", "Bio2", "Bio2::Lab"]))

        // Orphan asset sweep deletes asset from deleted JLPT card and preserves surviving asset
        let swept = try await store.sweepOrphanAssets()
        XCTAssertEqual(swept, 1)
        let fetchedDoomed = try await store.getAsset(hash: doomedHash)
        let fetchedKept = try await store.getAsset(hash: keptHash)
        XCTAssertNil(fetchedDoomed)
        XCTAssertNotNil(fetchedKept)
    }

    @MainActor
    func testDeckImportRequestCoordinatesSheetDismissalAndAlertFormatting() throws {
        let (dir, store) = try makeTempStore()

        let appState = AppState(store: store)

        // Direct request when no sheet is open activates the file importer immediately.
        appState.requestDeckImport(.apkg)
        XCTAssertEqual(appState.activeImportPicker, .apkg)
        XCTAssertNil(appState.deferredImportPicker)

        // Re-entrant request while picker is already active is ignored.
        appState.requestDeckImport(.backup)
        XCTAssertEqual(appState.activeImportPicker, .apkg)

        appState.activeImportPicker = nil

        // Request from inside NewDeckSheet dismisses the sheet and defers picker until onDismiss.
        appState.showNewDeckSheet = true
        appState.requestDeckImport(.backup)
        XCTAssertFalse(appState.showNewDeckSheet)
        XCTAssertNil(appState.activeImportPicker)
        XCTAssertEqual(appState.deferredImportPicker, .backup)
        XCTAssertFalse(appState.canRequestDeckImport)

        // Rapid second tap during dismissal animation must not wedge activeImportPicker.
        appState.requestDeckImport(.apkg)
        XCTAssertNil(appState.activeImportPicker)
        XCTAssertEqual(appState.deferredImportPicker, .backup)

        appState.presentDeferredImportIfNeeded(delayMs: 0)
        XCTAssertNil(appState.deferredImportPicker)
        XCTAssertEqual(appState.activeImportPicker, .backup)

        // Busy import or competing modal guards block new picker requests.
        appState.activeImportPicker = nil
        appState.isImportingApkg = true
        appState.requestDeckImport(.backup)
        XCTAssertNil(appState.activeImportPicker)
        appState.isImportingApkg = false

        appState.editingDeckRequest = DeckEditRequest(deckId: "deck-1", onDeleted: nil)
        appState.requestDeckImport(.apkg)
        XCTAssertNil(appState.activeImportPicker)
        appState.editingDeckRequest = nil

        // Cancel pending .apkg removes staged temp file cleanly.
        let stagedURL = dir.appendingPathComponent("staged-test.apkg")
        try Data([0x50, 0x4B]).write(to: stagedURL)
        let pending = PendingApkgImport(
            tempFileURL: stagedURL,
            preview: ApkgImportPreviewDto(
                added: ["Test"],
                replaced: [],
                totalCards: 1,
                mediaCount: 0,
                reviewLogs: 0,
                warnings: []
            )
        )
        appState.pendingApkgImport = pending
        appState.cancelPendingApkgImport(pending)
        XCTAssertNil(appState.pendingApkgImport)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedURL.path))

        // Alert message formatting handles added, replaced, media, review logs, and warnings.
        let cleanPreview = ApkgImportPreviewDto(
            added: ["Japanese"],
            replaced: [],
            totalCards: 12,
            mediaCount: 2,
            reviewLogs: 5,
            warnings: []
        )
        XCTAssertEqual(
            AppState.apkgImportAlertMessage(cleanPreview),
            "Found 1 deck, 12 cards, 2 media, 5 review logs."
        )

        let replacePreview = ApkgImportPreviewDto(
            added: ["Spanish::Verbs"],
            replaced: ["Spanish"],
            totalCards: 1,
            mediaCount: 0,
            reviewLogs: 0,
            warnings: ["Skipped 1 empty note."]
        )
        XCTAssertEqual(
            AppState.apkgImportAlertMessage(replacePreview),
            "Found 2 decks, 1 card. Existing deck(s) will be replaced: Spanish.\n\nNote: Skipped 1 empty note."
        )
    }

    // MARK: - Test Fixture Helpers (.apkg, Synthetic Audio, SwiftUI Rendering)

    private static func crc32IEEE(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xEDB8_8320
                } else {
                    crc >>= 1
                }
            }
        }
        return ~crc
    }

    private static func appendLE16(_ data: inout Data, _ value: UInt16) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    private static func appendLE32(_ data: inout Data, _ value: UInt32) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    private static func appendBE16(_ data: inout Data, _ value: UInt16) {
        var v = value.bigEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    private static func appendBE32(_ data: inout Data, _ value: UInt32) {
        var v = value.bigEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    private static func buildStoredZip(_ entries: [(name: String, data: Data)]) -> Data {
        var out = Data()
        var centralDir = Data()

        for (name, payload) in entries {
            let nameData = Data(name.utf8)
            let crc = crc32IEEE(payload)
            let size = UInt32(payload.count)
            let nameLen = UInt16(nameData.count)
            let localOffset = UInt32(out.count)

            // Local file header
            appendLE32(&out, 0x0403_4B50)
            appendLE16(&out, 20) // version needed
            appendLE16(&out, 0)  // flags
            appendLE16(&out, 0)  // compression = stored
            appendLE16(&out, 0)  // mod time
            appendLE16(&out, 0)  // mod date
            appendLE32(&out, crc)
            appendLE32(&out, size)
            appendLE32(&out, size)
            appendLE16(&out, nameLen)
            appendLE16(&out, 0)  // extra len
            out.append(nameData)
            out.append(payload)

            // Central directory header
            appendLE32(&centralDir, 0x0201_4B50)
            appendLE16(&centralDir, 20) // version made by
            appendLE16(&centralDir, 20) // version needed
            appendLE16(&centralDir, 0)  // flags
            appendLE16(&centralDir, 0)  // compression = stored
            appendLE16(&centralDir, 0)  // mod time
            appendLE16(&centralDir, 0)  // mod date
            appendLE32(&centralDir, crc)
            appendLE32(&centralDir, size)
            appendLE32(&centralDir, size)
            appendLE16(&centralDir, nameLen)
            appendLE16(&centralDir, 0)  // extra len
            appendLE16(&centralDir, 0)  // comment len
            appendLE16(&centralDir, 0)  // disk number
            appendLE16(&centralDir, 0)  // internal attrs
            appendLE32(&centralDir, 0)  // external attrs
            appendLE32(&centralDir, localOffset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(out.count)
        let cdSize = UInt32(centralDir.count)
        let entryCount = UInt16(entries.count)
        out.append(centralDir)

        // End of central directory
        appendLE32(&out, 0x0605_4B50)
        appendLE16(&out, 0) // disk number
        appendLE16(&out, 0) // cd start disk
        appendLE16(&out, entryCount)
        appendLE16(&out, entryCount)
        appendLE32(&out, cdSize)
        appendLE32(&out, cdOffset)
        appendLE16(&out, 0) // comment len
        return out
    }

    private static func makeSilentWavData(sampleRate: UInt32 = 8_000, durationSeconds: Double = 0.25) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let numFrames = UInt32(Double(sampleRate) * durationSeconds)
        let byteRate = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = numFrames * UInt32(blockAlign)

        var wav = Data()
        wav.append(contentsOf: Array("RIFF".utf8))
        appendLE32(&wav, 36 + dataSize)
        wav.append(contentsOf: Array("WAVE".utf8))
        wav.append(contentsOf: Array("fmt ".utf8))
        appendLE32(&wav, 16) // PCM chunk size
        appendLE16(&wav, 1)  // PCM format
        appendLE16(&wav, numChannels)
        appendLE32(&wav, sampleRate)
        appendLE32(&wav, byteRate)
        appendLE16(&wav, blockAlign)
        appendLE16(&wav, bitsPerSample)
        wav.append(contentsOf: Array("data".utf8))
        appendLE32(&wav, dataSize)
        wav.append(Data(count: Int(dataSize)))
        return wav
    }

    private static func makeSilentAiffData(numFrames: UInt32 = 2_000) -> Data {
        // 80-bit IEEE 754 extended float for 8000.0 Hz: exp=0x400B, mantissa=0xFA00_0000_0000_0000
        let sampleRate80: [UInt8] = [0x40, 0x0B, 0xFA, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        let sampleDataSize = numFrames * 2 // mono 16-bit PCM
        let commChunkSize: UInt32 = 18
        let ssndChunkSize: UInt32 = 8 + sampleDataSize
        let formSize: UInt32 = 4 + (8 + commChunkSize) + (8 + ssndChunkSize)

        var aiff = Data()
        aiff.append(contentsOf: Array("FORM".utf8))
        appendBE32(&aiff, formSize)
        aiff.append(contentsOf: Array("AIFF".utf8))

        aiff.append(contentsOf: Array("COMM".utf8))
        appendBE32(&aiff, commChunkSize)
        appendBE16(&aiff, 1) // channels
        appendBE32(&aiff, numFrames)
        appendBE16(&aiff, 16) // sample size bits
        aiff.append(contentsOf: sampleRate80)

        aiff.append(contentsOf: Array("SSND".utf8))
        appendBE32(&aiff, ssndChunkSize)
        appendBE32(&aiff, 0) // offset
        appendBE32(&aiff, 0) // blockSize
        aiff.append(Data(count: Int(sampleDataSize)))
        return aiff
    }

    private static func makeSyntheticDiagramImage(size: CGSize = CGSize(width: 360, height: 240)) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            UIColor(red: 0.96, green: 0.95, blue: 0.93, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))

            // Draw stylized heart-chamber diagram boxes with labels
            let boxes: [(CGRect, UIColor, String)] = [
                (CGRect(x: 24, y: 28, width: 140, height: 76), UIColor(red: 0.87, green: 0.91, blue: 0.99, alpha: 1), "Right Atrium"),
                (CGRect(x: 196, y: 28, width: 140, height: 76), UIColor(red: 0.99, green: 0.88, blue: 0.88, alpha: 1), "Left Atrium"),
                (CGRect(x: 24, y: 132, width: 140, height: 76), UIColor(red: 0.85, green: 0.96, blue: 0.90, alpha: 1), "Right Ventricle"),
                (CGRect(x: 196, y: 132, width: 140, height: 76), UIColor(red: 0.99, green: 0.94, blue: 0.84, alpha: 1), "Left Ventricle"),
            ]
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 14, weight: .semibold),
                .foregroundColor: UIColor(red: 0.14, green: 0.13, blue: 0.12, alpha: 1),
            ]
            for (rect, fill, label) in boxes {
                let path = UIBezierPath(roundedRect: rect, cornerRadius: 12)
                fill.setFill()
                path.fill()
                UIColor(red: 0.35, green: 0.34, blue: 0.32, alpha: 0.45).setStroke()
                path.lineWidth = 1.5
                path.stroke()
                let textSize = label.size(withAttributes: attrs)
                let origin = CGPoint(
                    x: rect.midX - textSize.width / 2,
                    y: rect.midY - textSize.height / 2
                )
                label.draw(at: origin, withAttributes: attrs)
            }
        }
    }

    private static func sqlQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "''"))'"
    }

    private static func buildRichApkgData(nowMs: Int64) throws -> Data {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rem-apkg-builder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let dbURL = tmpDir.appendingPathComponent("collection.anki21")
        var db: OpaquePointer?
        guard sqlite3_open(dbURL.path, &db) == SQLITE_OK, let db else {
            throw NSError(domain: "ApkgBuilder", code: 1, userInfo: [NSLocalizedDescriptionKey: "sqlite3_open failed"])
        }
        defer { sqlite3_close(db) }

        let crtSecs = (nowMs / 1000) - 30 * 86_400
        let msPerDay: Int64 = 86_400_000
        let rev1 = nowMs - 10 * msPerDay
        let rev2 = nowMs - 5 * msPerDay
        let rev3 = nowMs - 2 * msPerDay

        let decksJson = """
        {"1":{"id":1,"name":"Default"},"10":{"id":10,"name":"Languages::Spanish"},"20":{"id":20,"name":"STEM::Physics"},"30":{"id":30,"name":"Anatomy::Heart"}}
        """
        let modelsJson = """
        {"100":{"id":100,"name":"Basic","type":0,"flds":[{"name":"Front"},{"name":"Back"}],"tmpls":[{"name":"Card 1","qfmt":"{{Front}}","afmt":"{{FrontSide}}<hr id=answer>{{Back}}"}]},"200":{"id":200,"name":"Cloze","type":1,"flds":[{"name":"Text"},{"name":"Extra"}],"tmpls":[{"name":"Cloze","qfmt":"{{cloze:Text}}","afmt":"{{cloze:Text}}<br>{{Extra}}"}]},"300":{"id":300,"name":"Image Occlusion","type":1,"flds":[{"name":"Occlusion"},{"name":"Image"},{"name":"Header"},{"name":"Back Extra"},{"name":"Comments"}],"tmpls":[{"name":"Image Occlusion","qfmt":"{{Header}}{{cloze:Occlusion}}","afmt":"{{FrontSide}}<hr id=answer>{{Back Extra}}"}]}}
        """
        let clozeText = #"Mass-energy equivalence is {{c1::\(E = mc^2\)}} by {{c2::Einstein}}."#
        let occField = "{{c1::image-occlusion:rect:left=.07:top=.12:width=.39:height=.32:oi=1}}<br>{{c2::image-occlusion:ellipse:left=.54:top=.55:width=.39:height=.32:oi=1}}"

        let sql = """
        CREATE TABLE col (id INTEGER PRIMARY KEY, crt INTEGER NOT NULL, models TEXT NOT NULL, decks TEXT NOT NULL);
        CREATE TABLE notes (id INTEGER PRIMARY KEY, mid INTEGER NOT NULL, tags TEXT NOT NULL, flds TEXT NOT NULL);
        CREATE TABLE cards (
            id INTEGER PRIMARY KEY, nid INTEGER NOT NULL, did INTEGER NOT NULL, ord INTEGER NOT NULL,
            type INTEGER NOT NULL, queue INTEGER NOT NULL, due INTEGER NOT NULL, ivl INTEGER NOT NULL,
            factor INTEGER NOT NULL, reps INTEGER NOT NULL, lapses INTEGER NOT NULL, data TEXT NOT NULL DEFAULT '{}'
        );
        CREATE TABLE revlog (
            id INTEGER PRIMARY KEY, cid INTEGER NOT NULL, ease INTEGER NOT NULL,
            ivl INTEGER NOT NULL, lastIvl INTEGER NOT NULL, factor INTEGER NOT NULL,
            time INTEGER NOT NULL, type INTEGER NOT NULL
        );

        INSERT INTO col(id, crt, models, decks)
        VALUES (1, \(crtSecs), \(sqlQuote(modelsJson)), \(sqlQuote(decksJson)));

        INSERT INTO notes(id, mid, tags, flds)
        VALUES (1001, 100, ' vocab greeting ', '<b>Hola</b> [sound:hola.wav]' || char(31) || 'Hello <img src="wave.png">');
        INSERT INTO cards(id, nid, did, ord, type, queue, due, ivl, factor, reps, lapses)
        VALUES (2001, 1001, 10, 0, 2, 2, 35, 10, 2500, 2, 0);
        INSERT INTO revlog(id, cid, ease, ivl, lastIvl, factor, time, type)
        VALUES (\(rev1), 2001, 3, 1, 0, 2500, 3000, 0);
        INSERT INTO revlog(id, cid, ease, ivl, lastIvl, factor, time, type)
        VALUES (\(rev2), 2001, 3, 10, 1, 2500, 2500, 1);

        INSERT INTO notes(id, mid, tags, flds)
        VALUES (1002, 200, ' physics math ', \(sqlQuote(clozeText)) || char(31) || 'Special relativity');
        INSERT INTO cards(id, nid, did, ord, type, queue, due, ivl, factor, reps, lapses)
        VALUES (2002, 1002, 20, 0, 0, 0, 1, 0, 0, 0, 0);
        INSERT INTO cards(id, nid, did, ord, type, queue, due, ivl, factor, reps, lapses)
        VALUES (2003, 1002, 20, 1, 0, 0, 2, 0, 0, 0, 0);

        INSERT INTO notes(id, mid, tags, flds)
        VALUES (1003, 300, ' anatomy cardiac ', \(sqlQuote(occField)) || char(31) || '<img src="heart.png" alt="Heart">' || char(31) || 'Heart Chambers' || char(31) || 'Ventricles &amp; atria' || char(31) || '');
        INSERT INTO cards(id, nid, did, ord, type, queue, due, ivl, factor, reps, lapses)
        VALUES (2004, 1003, 30, 0, 2, 2, 32, 5, 2500, 1, 0);
        INSERT INTO cards(id, nid, did, ord, type, queue, due, ivl, factor, reps, lapses)
        VALUES (2005, 1003, 30, 1, 0, 0, 1, 0, 0, 0, 0);
        INSERT INTO revlog(id, cid, ease, ivl, lastIvl, factor, time, type)
        VALUES (\(rev3), 2004, 3, 5, 1, 2500, 1500, 1);
        """

        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? "sqlite3_exec failed (\(rc))"
            sqlite3_free(errMsg)
            throw NSError(domain: "ApkgBuilder", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: message])
        }

        let dbBytes = try Data(contentsOf: dbURL)
        let wavePng = try XCTUnwrap(makeSyntheticDiagramImage(size: CGSize(width: 32, height: 32)).pngData())
        let holaWav = makeSilentWavData()
        let heartPng = try XCTUnwrap(makeSyntheticDiagramImage().pngData())
        let mediaJson = Data(#"{"0":"wave.png","1":"hola.wav","2":"heart.png"}"#.utf8)

        return buildStoredZip([
            ("collection.anki21", dbBytes),
            ("media", mediaJson),
            ("0", wavePng),
            ("1", holaWav),
            ("2", heartPng),
        ])
    }

    // MARK: - Real .apkg Import Tests (RemStore & AppState)

    @MainActor
    func testApkgRealImportEndToEndThroughStoreAndAppState() async throws {
        let (dir, store) = try makeTempStore()

        let now: Int64 = 1_764_600_000_000
        let apkgBytes = try Self.buildRichApkgData(nowMs: now)
        let apkgURL = dir.appendingPathComponent("anki-sample.apkg")
        try apkgBytes.write(to: apkgURL)

        // 1. Direct RemStore bytes preview + import into a separate isolated store
        let (_, bytesStore) = try makeTempStore()

        let bytesPreview = try await bytesStore.previewApkg(data: apkgBytes, nowMs: now)
        XCTAssertEqual(Set(bytesPreview.added), Set(["Languages::Spanish", "STEM::Physics", "Anatomy::Heart"]))
        XCTAssertTrue(bytesPreview.replaced.isEmpty)
        XCTAssertEqual(bytesPreview.totalCards, 5)
        XCTAssertEqual(bytesPreview.mediaCount, 3)
        XCTAssertEqual(bytesPreview.reviewLogs, 3)

        let bytesResult = try await bytesStore.importApkg(data: apkgBytes, nowMs: now)
        XCTAssertEqual(bytesResult.importedCards, 5)
        XCTAssertEqual(bytesResult.importedMedia, 3)
        XCTAssertEqual(bytesResult.importedReviews, 3)

        // 2. AppState end-to-end flow: pre-existing deck triggers replacement detection
        let appState = AppState(store: store)
        let existing = await appState.createDeck(name: "Languages::Spanish", icon: nil)
        XCTAssertNotNil(existing)

        let pending = await appState.prepareApkgImport(from: apkgURL)
        let unwrappedPending = try XCTUnwrap(pending)
        XCTAssertEqual(unwrappedPending.preview.replaced, ["Languages::Spanish"])
        XCTAssertEqual(Set(unwrappedPending.preview.added), Set(["STEM::Physics", "Anatomy::Heart"]))
        XCTAssertEqual(unwrappedPending.preview.totalCards, 5)
        XCTAssertEqual(unwrappedPending.preview.mediaCount, 3)
        XCTAssertEqual(unwrappedPending.preview.reviewLogs, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unwrappedPending.tempFileURL.path))
        XCTAssertTrue(
            AppState.apkgImportAlertMessage(unwrappedPending.preview)
                .contains("Existing deck(s) will be replaced: Languages::Spanish")
        )

        await appState.commitApkgImport(tempFileURL: unwrappedPending.tempFileURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: unwrappedPending.tempFileURL.path))
        XCTAssertFalse(appState.isImportingApkg)
        // 3 imported leaf decks + 3 materialized ancestor container decks (Languages, STEM, Anatomy)
        XCTAssertEqual(appState.decks.count, 6)
        XCTAssertEqual(
            Set(appState.decks.map(\.name)),
            Set(["Languages", "Languages::Spanish", "STEM", "STEM::Physics", "Anatomy", "Anatomy::Heart"])
        )
        XCTAssertTrue(appState.toastMessage?.contains("Imported 5 cards across 3 decks") == true)

        let decksByName = Dictionary(uniqueKeysWithValues: appState.decks.map { ($0.name, $0) })

        // Verify Spanish audio + image assets
        let spanishDeck = try XCTUnwrap(decksByName["Languages::Spanish"])
        let spanishCards = try await store.listCards(deckId: spanishDeck.id)
        XCTAssertEqual(spanishCards.count, 1)
        XCTAssertTrue(spanishCards[0].front.contains("[Audio: hola.wav](asset:"))
        XCTAssertEqual(spanishCards[0].assetHashes.count, 2)
        for hash in spanishCards[0].assetHashes {
            let asset = try await store.getAsset(hash: hash)
            XCTAssertNotNil(asset)
        }

        // Verify Physics cloze siblings
        let physicsDeck = try XCTUnwrap(decksByName["STEM::Physics"])
        let physicsCards = try await store.listCards(deckId: physicsDeck.id)
        XCTAssertEqual(physicsCards.count, 2)
        XCTAssertNotNil(physicsCards[0].siblingGroupId)
        XCTAssertEqual(physicsCards[0].siblingGroupId, physicsCards[1].siblingGroupId)
        XCTAssertEqual(Set(physicsCards.compactMap(\.clozeIndex)), Set([1, 2]))

        // Verify Anatomy Image Occlusion siblings and asset decode
        let heartDeck = try XCTUnwrap(decksByName["Anatomy::Heart"])
        let heartCards = try await store.listCards(deckId: heartDeck.id)
        XCTAssertEqual(heartCards.count, 2)
        XCTAssertEqual(heartCards[0].siblingGroupId, heartCards[1].siblingGroupId)
        let occDoc = try XCTUnwrap(ImageOcclusionParser.extractDocument(heartCards[0].front))
        XCTAssertEqual(occDoc.header, "Heart Chambers")
        XCTAssertEqual(occDoc.block.masks.count, 2)
        let heartHash = try XCTUnwrap(occDoc.block.assetHash)
        let fetchedHeartAsset = try await store.getAsset(hash: heartHash)
        let heartAsset = try XCTUnwrap(fetchedHeartAsset)
        XCTAssertEqual(heartAsset.mime, "image/png")
        XCTAssertNotNil(UIImage(data: heartAsset.bytes))

        // Verify review logs persisted into stats
        let stats = try await store.getStats(deckId: nil, days: 30, nowMs: now)
        XCTAssertEqual(stats.reviews, 3)

        // 3. Re-prepare detects all 3 decks as replacements and cancel removes staged temp file
        let secondPendingOpt = await appState.prepareApkgImport(from: apkgURL)
        let secondPending = try XCTUnwrap(secondPendingOpt)
        XCTAssertTrue(secondPending.preview.added.isEmpty)
        XCTAssertEqual(secondPending.preview.replaced.count, 3)
        let stagedPath = secondPending.tempFileURL.path
        appState.cancelPendingApkgImport(secondPending)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedPath))

        // 4. Corrupt archive error paths (store & AppState)
        let corruptBytes = Data("not-a-valid-apkg-archive".utf8)
        do {
            _ = try await store.previewApkg(data: corruptBytes, nowMs: now)
            XCTFail("Expected corrupt previewApkg to throw")
        } catch let err as RemFfiError {
            if case .InvalidInput = err {
                // expected
            } else {
                XCTFail("Expected RemFfiError.InvalidInput, got \(err)")
            }
        }
        do {
            _ = try await store.importApkg(data: corruptBytes, nowMs: now)
            XCTFail("Expected corrupt importApkg to throw")
        } catch let err as RemFfiError {
            if case .InvalidInput = err {
                // expected
            } else {
                XCTFail("Expected RemFfiError.InvalidInput, got \(err)")
            }
        }

        let corruptURL = dir.appendingPathComponent("corrupt.apkg")
        try corruptBytes.write(to: corruptURL)
        let corruptPending = await appState.prepareApkgImport(from: corruptURL)
        XCTAssertNil(corruptPending)
        XCTAssertFalse(appState.isImportingApkg)
        XCTAssertTrue(appState.toastMessage?.hasPrefix("Anki import failed:") == true)

        // 5. 250 MB iOS import guard rejects oversized files upfront via fileSize without copying 250 MB
        let oversizedURL = dir.appendingPathComponent("oversized.apkg")
        FileManager.default.createFile(atPath: oversizedURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: oversizedURL)
        try handle.truncate(atOffset: UInt64(250 * 1024 * 1024 + 4096))
        try handle.close()

        let oversizedStart = CFAbsoluteTimeGetCurrent()
        let oversizedPending = await appState.prepareApkgImport(from: oversizedURL)
        let oversizedElapsed = CFAbsoluteTimeGetCurrent() - oversizedStart
        XCTAssertNil(oversizedPending)
        XCTAssertFalse(appState.isImportingApkg)
        XCTAssertLessThan(
            oversizedElapsed,
            5.0,
            "Oversized .apkg pre-check should fail fast without copying 250 MB (took \(oversizedElapsed)s)"
        )
        XCTAssertTrue(
            appState.toastMessage?.contains("250 MB iOS import limit") == true,
            "Unexpected toast for oversized apkg: \(appState.toastMessage ?? "nil")"
        )

        // 6. Streaming byte-counter guard (defense-in-depth when reported fileSize is unavailable)
        appState.toastMessage = nil
        let streamingURL = dir.appendingPathComponent("streaming-oversized.apkg")
        try Data(repeating: 0x50, count: 8 * 1024).write(to: streamingURL)
        let streamingPending = await appState.prepareApkgImport(
            from: streamingURL,
            maxBytes: 4 * 1024,
            checkReportedSize: false
        )
        XCTAssertNil(streamingPending)
        XCTAssertFalse(appState.isImportingApkg)
        XCTAssertTrue(
            appState.toastMessage?.contains("250 MB iOS import limit") == true,
            "Unexpected toast for streaming oversized apkg: \(appState.toastMessage ?? "nil")"
        )
    }

    // MARK: - InlineAudioPlayerModel Tests

    @MainActor
    func testInlineAudioPlayerModelMimeHintsMissingCorruptAndStop() async throws {
        let (_, store) = try makeTempStore()

        let now: Int64 = 1_764_700_000_000
        let model = InlineAudioPlayerModel()
        defer { model.reset() }

        // 1. Missing asset reports "Audio not downloaded yet"
        let missingHash = String(repeating: "0", count: 64)
        await model.togglePlay(hash: missingHash, store: store)
        XCTAssertFalse(model.isPlaying)
        XCTAssertNil(model.durationText)
        XCTAssertEqual(model.errorMessage, "Audio not downloaded yet")

        // 2. Corrupt bytes across all mapped & unmapped MIME types report "Audio format unsupported on iOS"
        let mimeCases: [String] = [
            "audio/mpeg",
            "audio/mp3",
            "audio/mp4",
            "audio/m4a",
            "audio/aac",
            "audio/wav",
            "audio/x-wav",
            "audio/aiff",
            "audio/ogg",
        ]
        for (idx, mime) in mimeCases.enumerated() {
            let garbage = Data("corrupt-audio-\(idx)-\(mime)".utf8)
            let hash = try await store.putAsset(mime: mime, bytes: garbage, nowMs: now + Int64(idx))
            await model.togglePlay(hash: hash, store: store)
            XCTAssertFalse(model.isPlaying, "Corrupt \(mime) must not play")
            XCTAssertNil(model.durationText, "Corrupt \(mime) must not set duration")
            XCTAssertEqual(model.errorMessage, "Audio format unsupported on iOS", "Unexpected error for \(mime)")
        }

        // 3. Valid WAV decodes cleanly with `audio/wav`, `audio/x-wav`, and nil-hint fallback
        let wavBytes = Self.makeSilentWavData(sampleRate: 8_000, durationSeconds: 0.25)
        for (offset, mime) in ["audio/wav", "audio/x-wav", "application/octet-stream"].enumerated() {
            // Vary trailing silence byte count slightly so each MIME gets a distinct content-addressed hash
            let payload = wavBytes + Data(repeating: 0, count: offset * 2)
            let hash = try await store.putAsset(mime: mime, bytes: payload, nowMs: now + 100 + Int64(offset))
            model.reset()
            await model.togglePlay(hash: hash, store: store)
            XCTAssertNotEqual(model.errorMessage, "Audio format unsupported on iOS", "Valid WAV should decode with \(mime)")
            XCTAssertEqual(model.durationText, "0:01", "Valid WAV should format duration for \(mime)")

            // Toggling again exercises cached-player play/pause branch without hanging
            await model.togglePlay(hash: hash, store: store)
            model.stop()
            XCTAssertFalse(model.isPlaying)
        }

        // 4. Valid AIFF decodes cleanly with `audio/aiff` hint and stop/reset clear state
        let aiffBytes = Self.makeSilentAiffData(numFrames: 2_000)
        let aiffHash = try await store.putAsset(mime: "audio/aiff", bytes: aiffBytes, nowMs: now + 200)
        model.reset()
        await model.togglePlay(hash: aiffHash, store: store)
        XCTAssertNotEqual(model.errorMessage, "Audio format unsupported on iOS")
        XCTAssertEqual(model.durationText, "0:01")
        model.stop()
        XCTAssertFalse(model.isPlaying)

        // 5. Unrelated delegate callback does not clobber state; reset clears duration and error
        let unrelatedPlayer = try AVAudioPlayer(data: wavBytes, fileTypeHint: AVFileType.wav.rawValue)
        model.audioPlayerDecodeErrorDidOccur(unrelatedPlayer, error: nil)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertNotEqual(model.errorMessage, "Could not play audio")

        model.reset()
        XCTAssertFalse(model.isPlaying)
        XCTAssertNil(model.durationText)
        XCTAssertNil(model.errorMessage)
    }

    // MARK: - SwiftUI Visual & Layout Rendering Verification

    @MainActor
    private func renderWithImageRenderer<V: View>(
        _ view: V,
        size: CGSize,
        colorScheme: ColorScheme
    ) -> UIImage? {
        let wrapped = view
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .environment(\.colorScheme, colorScheme)
        let renderer = ImageRenderer(content: wrapped)
        renderer.proposedSize = ProposedViewSize(size)
        renderer.scale = 2.0
        return renderer.uiImage
    }

    private struct RenderViewport {
        let name: String
        let size: CGSize
        let horizontalSizeClass: UIUserInterfaceSizeClass
        let verticalSizeClass: UIUserInterfaceSizeClass

        static let iphone = RenderViewport(
            name: "iphone",
            size: CGSize(width: 393, height: 852),
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular
        )
        static let duoLandscape = RenderViewport(
            name: "duo-landscape",
            size: CGSize(width: 951, height: 669),
            horizontalSizeClass: .regular,
            verticalSizeClass: .compact
        )
        static let duoPortrait = RenderViewport(
            name: "duo-portrait",
            size: CGSize(width: 669, height: 951),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular
        )
        static let ipadPortrait = RenderViewport(
            name: "ipad-portrait",
            size: CGSize(width: 834, height: 1194),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular
        )
        static let ipadLandscape = RenderViewport(
            name: "ipad-landscape",
            size: CGSize(width: 1194, height: 834),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular
        )
        static let ipad13Landscape = RenderViewport(
            name: "ipad-13-landscape",
            size: CGSize(width: 1366, height: 1024),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular
        )

        static let adaptiveMatrix: [RenderViewport] = [
            .iphone,
            .duoLandscape,
            .duoPortrait,
            .ipadPortrait,
            .ipadLandscape,
        ]
    }

    @MainActor
    private struct RenderHostContext {
        let controller: UIViewController
        let rootView: UIView
        let size: CGSize

        var inspector: ViewTreeInspector {
            ViewTreeInspector(root: rootView)
        }

        func allViewControllers() -> [UIViewController] {
            var result: [UIViewController] = []
            var queue: [UIViewController] = [controller]
            var seen = Set<ObjectIdentifier>()
            var index = 0
            while index < queue.count {
                let current = queue[index]
                index += 1
                guard seen.insert(ObjectIdentifier(current)).inserted else { continue }
                result.append(current)
                queue.append(contentsOf: current.children)
                if let presented = current.presentedViewController {
                    queue.append(presented)
                }
            }
            return result
        }

        func settle(_ ms: UInt64 = 120) async {
            rootView.setNeedsLayout()
            rootView.layoutIfNeeded()
            if ms > 0 {
                try? await Task.sleep(for: .milliseconds(ms))
                rootView.setNeedsLayout()
                rootView.layoutIfNeeded()
            }
        }

        func captureImage(scale: CGFloat = 1.0) -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: size, format: format)
            return renderer.image { ctx in
                let drew = rootView.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
                if !drew {
                    rootView.layer.render(in: ctx.cgContext)
                }
            }
        }
    }

    @MainActor
    private struct ViewTreeInspector {
        let root: UIView

        struct AccessibilityNodeInfo {
            let object: NSObject
            let label: String
            let value: String
            let identifier: String
            let traits: UIAccessibilityTraits
            let frameInRoot: CGRect
        }

        func allSubviews(includeHidden: Bool = false) -> [UIView] {
            var result: [UIView] = []
            var queue: [UIView] = [root]
            var index = 0
            while index < queue.count {
                let current = queue[index]
                index += 1
                if current !== root && !includeHidden && (current.isHidden || current.alpha < 0.01) {
                    continue
                }
                result.append(current)
                queue.append(contentsOf: current.subviews)
            }
            return result
        }

        func views<T: UIView>(ofType _: T.Type, includeHidden: Bool = false) -> [T] {
            allSubviews(includeHidden: includeHidden).compactMap { $0 as? T }
        }

        func frameInRoot(of view: UIView) -> CGRect {
            view.convert(view.bounds, to: root)
        }

        func convertScreenRectToRoot(_ screenRect: CGRect) -> CGRect {
            guard !screenRect.isEmpty, !screenRect.isNull, !screenRect.isInfinite else {
                return .zero
            }
            if let window = root.window {
                return root.convert(screenRect, from: window.screen.coordinateSpace)
            }
            return screenRect
        }

        func accessibilityNodes() -> [AccessibilityNodeInfo] {
            var nodes: [AccessibilityNodeInfo] = []
            var visited = Set<ObjectIdentifier>()

            func visit(_ object: NSObject) {
                let id = ObjectIdentifier(object)
                guard visited.insert(id).inserted else { return }

                if let view = object as? UIView, view !== root {
                    if view.isHidden || view.alpha < 0.01 {
                        return
                    }
                }

                let label = (object.accessibilityLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let value = (object.accessibilityValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let identifier = ((object as? UIAccessibilityIdentification)?.accessibilityIdentifier ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                let frame: CGRect
                if let view = object as? UIView {
                    frame = frameInRoot(of: view)
                } else {
                    frame = convertScreenRectToRoot(object.accessibilityFrame)
                }

                if (!label.isEmpty || !identifier.isEmpty || !value.isEmpty) && frame.width > 0.5 && frame.height > 0.5 {
                    nodes.append(AccessibilityNodeInfo(
                        object: object,
                        label: label,
                        value: value,
                        identifier: identifier,
                        traits: object.accessibilityTraits,
                        frameInRoot: frame
                    ))
                }

                if let elements = object.accessibilityElements {
                    for case let child as NSObject in elements {
                        visit(child)
                    }
                }

                let count = object.accessibilityElementCount()
                if count != NSNotFound && count > 0 {
                    for idx in 0..<count {
                        if let child = object.accessibilityElement(at: idx) as? NSObject {
                            visit(child)
                        }
                    }
                }

                if let view = object as? UIView {
                    for subview in view.subviews {
                        visit(subview)
                    }
                }
            }

            visit(root)
            return nodes
        }

        func firstNode(matching predicate: (AccessibilityNodeInfo) -> Bool) -> AccessibilityNodeInfo? {
            accessibilityNodes().first(where: predicate)
        }

        func nodes(labeledExact text: String) -> [AccessibilityNodeInfo] {
            accessibilityNodes().filter { $0.label == text }
        }

        func nodes(labelContaining substring: String) -> [AccessibilityNodeInfo] {
            accessibilityNodes().filter { $0.label.localizedCaseInsensitiveContains(substring) }
        }

        func recognizedTextBoxes(
            in image: UIImage,
            regionOfInterest: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
            usesLanguageCorrection: Bool = false,
            recognitionLevel: VNRequestTextRecognitionLevel = .fast
        ) -> [(text: String, frame: CGRect)] {
            guard let cgImage = image.cgImage else { return [] }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = recognitionLevel
            request.usesLanguageCorrection = usesLanguageCorrection
            request.regionOfInterest = regionOfInterest
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return []
            }
            let size = image.size
            var results: [(String, CGRect)] = []
            for obs in request.results ?? [] {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let box = obs.boundingBox
                // Vision boundingBox is normalized bottom-left origin; convert to UIKit top-left point coordinates.
                let rect = CGRect(
                    x: box.minX * size.width,
                    y: (1.0 - box.maxY) * size.height,
                    width: box.width * size.width,
                    height: box.height * size.height
                )
                results.append((candidate.string, rect))
            }
            return results
        }

        /// Crops `image` to `pointRect` (in UIKit top-left point coordinates) and runs Vision OCR
        /// at native crop resolution, avoiding full-frame downscaling that can drop small 13pt
        /// toast/pill labels on wide iPad canvases in software-rendered CI simulators.
        func recognizedTextBoxes(
            in image: UIImage,
            croppedTo pointRect: CGRect,
            usesLanguageCorrection: Bool = true,
            recognitionLevel: VNRequestTextRecognitionLevel = .accurate
        ) -> [(text: String, frame: CGRect)] {
            guard let cgImage = image.cgImage, image.size.width > 0, image.size.height > 0 else {
                return []
            }
            let scaleX = CGFloat(cgImage.width) / image.size.width
            let scaleY = CGFloat(cgImage.height) / image.size.height
            let imageBounds = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
            let pixelRect = CGRect(
                x: pointRect.minX * scaleX,
                y: pointRect.minY * scaleY,
                width: pointRect.width * scaleX,
                height: pointRect.height * scaleY
            ).integral.intersection(imageBounds)
            guard pixelRect.width >= 4, pixelRect.height >= 4,
                  let cropped = cgImage.cropping(to: pixelRect) else {
                return []
            }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = recognitionLevel
            request.usesLanguageCorrection = usesLanguageCorrection
            let handler = VNImageRequestHandler(cgImage: cropped, orientation: .up, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return []
            }
            let cropPointOrigin = CGPoint(x: pixelRect.minX / scaleX, y: pixelRect.minY / scaleY)
            let cropPointSize = CGSize(width: pixelRect.width / scaleX, height: pixelRect.height / scaleY)
            var results: [(String, CGRect)] = []
            for obs in request.results ?? [] {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let box = obs.boundingBox
                let rect = CGRect(
                    x: cropPointOrigin.x + box.minX * cropPointSize.width,
                    y: cropPointOrigin.y + (1.0 - box.maxY) * cropPointSize.height,
                    width: box.width * cropPointSize.width,
                    height: box.height * cropPointSize.height
                )
                results.append((candidate.string, rect))
            }
            return results
        }

        func allLayers() -> [CALayer] {
            var result: [CALayer] = []
            var queue: [CALayer] = [root.layer]
            var idx = 0
            while idx < queue.count {
                let current = queue[idx]
                idx += 1
                if current !== root.layer && (current.isHidden || current.opacity < 0.01) {
                    continue
                }
                result.append(current)
                if let sublayers = current.sublayers {
                    queue.append(contentsOf: sublayers)
                }
            }
            return result
        }

        func frameInRoot(of layer: CALayer) -> CGRect {
            layer.convert(layer.bounds, to: root.layer)
        }

        /// Finds the tightest rounded/styled container CALayer enclosing `innerFrame` (e.g. a SwiftUI button or toast pill).
        func enclosingStyledLayerFrame(
            containing innerFrame: CGRect,
            minHeight: CGFloat = 24,
            maxHeight: CGFloat = 120,
            maxWidth: CGFloat? = nil
        ) -> CGRect? {
            let maxW = maxWidth ?? (root.bounds.width - 1.0)
            var best: CGRect?
            var bestArea = CGFloat.greatestFiniteMagnitude
            for layer in allLayers() {
                guard layer !== root.layer else { continue }
                let f = frameInRoot(of: layer)
                guard f.height >= minHeight, f.height <= maxHeight, f.width > 10, f.width <= maxW else { continue }
                guard layer.cornerRadius >= 4 || layer.borderWidth > 0 || layer.backgroundColor != nil else { continue }
                if f.insetBy(dx: -4, dy: -4).contains(innerFrame) {
                    let area = f.width * f.height
                    if area < bestArea {
                        bestArea = area
                        best = f
                    }
                }
            }
            return best
        }

        func findKeyCommands(from controller: UIViewController) -> [(UIResponder, UIKeyCommand)] {
            var found: [(UIResponder, UIKeyCommand)] = []
            var visited = Set<ObjectIdentifier>()
            func visitResponder(_ r: UIResponder) {
                guard visited.insert(ObjectIdentifier(r)).inserted else { return }
                for cmd in r.keyCommands ?? [] {
                    found.append((r, cmd))
                }
                if let vc = r as? UIViewController {
                    for child in vc.children { visitResponder(child) }
                    if let v = vc.viewIfLoaded { visitResponder(v) }
                } else if let v = r as? UIView {
                    for sub in v.subviews { visitResponder(sub) }
                }
            }
            visitResponder(controller)
            return found
        }

        func firstTextBox(
            in boxes: [(text: String, frame: CGRect)],
            matching predicate: (String) -> Bool
        ) -> (text: String, frame: CGRect)? {
            boxes.first { predicate($0.text) }
        }

        func firstTextBox(
            in boxes: [(text: String, frame: CGRect)],
            containing substring: String
        ) -> (text: String, frame: CGRect)? {
            boxes.first { $0.text.localizedCaseInsensitiveContains(substring) }
        }

        func triggerKeyCommand(input: String, from controller: UIViewController) -> Bool {
            _ = controller.becomeFirstResponder()
            for (responder, cmd) in findKeyCommands(from: controller) {
                if cmd.input == input, let action = cmd.action {
                    if let target = responder.target(forAction: action, withSender: cmd) as? NSObject {
                        _ = target.perform(action, with: cmd)
                        return true
                    }
                    if responder.responds(to: action) {
                        _ = responder.perform(action, with: cmd)
                        return true
                    }
                }
            }
            return false
        }
    }

    private static func defaultHorizontalSizeClass(for size: CGSize) -> UIUserInterfaceSizeClass {
        size.width >= 660 ? .regular : .compact
    }

    private static func defaultVerticalSizeClass(for size: CGSize) -> UIUserInterfaceSizeClass {
        size.height >= 700 ? .regular : .compact
    }

    private static func swiftUISizeClass(_ sizeClass: UIUserInterfaceSizeClass) -> UserInterfaceSizeClass {
        sizeClass == .regular ? .regular : .compact
    }

    @MainActor
    private func renderWithHostingController<V: View>(
        _ view: V,
        viewport: RenderViewport,
        interfaceStyle: UIUserInterfaceStyle,
        settleMs: UInt64 = 200
    ) async -> UIImage {
        await renderWithHostingController(
            view,
            size: viewport.size,
            interfaceStyle: interfaceStyle,
            horizontalSizeClass: viewport.horizontalSizeClass,
            verticalSizeClass: viewport.verticalSizeClass,
            settleMs: settleMs
        )
    }

    @MainActor
    private func renderWithHostingController<V: View>(
        _ view: V,
        size: CGSize,
        interfaceStyle: UIUserInterfaceStyle,
        horizontalSizeClass: UIUserInterfaceSizeClass? = nil,
        verticalSizeClass: UIUserInterfaceSizeClass? = nil,
        settleMs: UInt64 = 200
    ) async -> UIImage {
        let resolvedHorizontal = horizontalSizeClass ?? Self.defaultHorizontalSizeClass(for: size)
        let resolvedVertical = verticalSizeClass ?? Self.defaultVerticalSizeClass(for: size)
        let colorScheme: ColorScheme = interfaceStyle == .dark ? .dark : .light
        let styledView = view
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .environment(\.colorScheme, colorScheme)
            .environment(\.horizontalSizeClass, Self.swiftUISizeClass(resolvedHorizontal))
            .environment(\.verticalSizeClass, Self.swiftUISizeClass(resolvedVertical))
        let controller = UIHostingController(rootView: styledView)
        controller.safeAreaRegions = []
        controller.overrideUserInterfaceStyle = interfaceStyle
        controller.traitOverrides.horizontalSizeClass = resolvedHorizontal
        controller.traitOverrides.verticalSizeClass = resolvedVertical
        controller.traitOverrides.userInterfaceStyle = interfaceStyle
        controller.view.overrideUserInterfaceStyle = interfaceStyle
        controller.view.insetsLayoutMarginsFromSafeArea = false
        controller.view.traitOverrides.horizontalSizeClass = resolvedHorizontal
        controller.view.traitOverrides.verticalSizeClass = resolvedVertical
        controller.view.traitOverrides.userInterfaceStyle = interfaceStyle
        controller.view.frame = CGRect(origin: .zero, size: size)
        controller.view.backgroundColor = interfaceStyle == .dark ? .black : .white

        let windowScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let hostWindow = windowScene?.windows.first(where: \.isKeyWindow)
            ?? windowScene?.windows.first

        let fallbackWindow: UIWindow?
        if let hostWindow {
            fallbackWindow = nil
            hostWindow.addSubview(controller.view)
        } else {
            let w = UIWindow(frame: CGRect(origin: .zero, size: size))
            w.overrideUserInterfaceStyle = interfaceStyle
            w.traitOverrides.horizontalSizeClass = resolvedHorizontal
            w.traitOverrides.verticalSizeClass = resolvedVertical
            w.traitOverrides.userInterfaceStyle = interfaceStyle
            w.rootViewController = controller
            w.isHidden = false
            fallbackWindow = w
        }

        let context = RenderHostContext(controller: controller, rootView: controller.view, size: size)
        await context.settle(min(settleMs, 120))
        let image = context.captureImage(scale: 1.0)

        controller.view.endEditing(true)
        controller.view.removeFromSuperview()
        if let fallbackWindow {
            fallbackWindow.isHidden = true
            fallbackWindow.rootViewController = nil
        }
        await Task.yield()
        return image
    }

    @MainActor
    private func renderAndInspectWithHostingController<V: View>(
        _ view: V,
        viewport: RenderViewport,
        interfaceStyle: UIUserInterfaceStyle,
        settleMs: UInt64 = 250,
        inspect: (RenderHostContext, UIImage) async throws -> Void
    ) async throws -> UIImage {
        try await renderAndInspectWithHostingController(
            view,
            size: viewport.size,
            interfaceStyle: interfaceStyle,
            horizontalSizeClass: viewport.horizontalSizeClass,
            verticalSizeClass: viewport.verticalSizeClass,
            settleMs: settleMs,
            inspect: inspect
        )
    }

    @MainActor
    private func renderAndInspectWithHostingController<V: View>(
        _ view: V,
        size: CGSize,
        interfaceStyle: UIUserInterfaceStyle,
        horizontalSizeClass: UIUserInterfaceSizeClass? = nil,
        verticalSizeClass: UIUserInterfaceSizeClass? = nil,
        settleMs: UInt64 = 250,
        inspect: (RenderHostContext, UIImage) async throws -> Void
    ) async throws -> UIImage {
        let resolvedHorizontal = horizontalSizeClass ?? Self.defaultHorizontalSizeClass(for: size)
        let resolvedVertical = verticalSizeClass ?? Self.defaultVerticalSizeClass(for: size)
        let colorScheme: ColorScheme = interfaceStyle == .dark ? .dark : .light
        let styledView = view
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .environment(\.colorScheme, colorScheme)
            .environment(\.horizontalSizeClass, Self.swiftUISizeClass(resolvedHorizontal))
            .environment(\.verticalSizeClass, Self.swiftUISizeClass(resolvedVertical))
        let controller = UIHostingController(rootView: styledView)
        controller.safeAreaRegions = []
        controller.overrideUserInterfaceStyle = interfaceStyle
        controller.traitOverrides.horizontalSizeClass = resolvedHorizontal
        controller.traitOverrides.verticalSizeClass = resolvedVertical
        controller.traitOverrides.userInterfaceStyle = interfaceStyle
        controller.view.overrideUserInterfaceStyle = interfaceStyle
        controller.view.traitOverrides.horizontalSizeClass = resolvedHorizontal
        controller.view.traitOverrides.verticalSizeClass = resolvedVertical
        controller.view.traitOverrides.userInterfaceStyle = interfaceStyle
        controller.view.frame = CGRect(origin: .zero, size: size)
        controller.view.backgroundColor = interfaceStyle == .dark ? .black : .white

        let windowScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let hostWindow = windowScene?.windows.first(where: \.isKeyWindow)
            ?? windowScene?.windows.first

        let fallbackWindow: UIWindow?
        if let hostWindow {
            fallbackWindow = nil
            hostWindow.addSubview(controller.view)
        } else {
            let w = UIWindow(frame: CGRect(origin: .zero, size: size))
            w.overrideUserInterfaceStyle = interfaceStyle
            w.traitOverrides.horizontalSizeClass = resolvedHorizontal
            w.traitOverrides.verticalSizeClass = resolvedVertical
            w.traitOverrides.userInterfaceStyle = interfaceStyle
            w.rootViewController = controller
            w.isHidden = false
            fallbackWindow = w
        }

        defer {
            controller.view.endEditing(true)
            controller.view.removeFromSuperview()
            if let fallbackWindow {
                fallbackWindow.isHidden = true
                fallbackWindow.rootViewController = nil
            }
        }

        let context = RenderHostContext(controller: controller, rootView: controller.view, size: size)
        await context.settle(settleMs)
        let image = context.captureImage(scale: 2.0)
        try await inspect(context, image)
        return image
    }

    private func inspectRenderedImage(
        _ image: UIImage?,
        expectedSize: CGSize,
        label: String
    ) throws -> Double {
        let img = try XCTUnwrap(image, "\(label): rendered UIImage was nil")
        XCTAssertEqual(img.size.width, expectedSize.width, accuracy: 1.0, "\(label): unexpected width")
        XCTAssertEqual(img.size.height, expectedSize.height, accuracy: 1.0, "\(label): unexpected height")

        // Sample downscaled RGBA pixels to guarantee non-blank visual content and measure luminance
        let sampleW = 64
        let sampleH = 128
        var pixels = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let cg = img.cgImage,
              cg.width > 0,
              cg.height > 0,
              let ctx = CGContext(
                data: &pixels,
                width: sampleW,
                height: sampleH,
                bitsPerComponent: 8,
                bytesPerRow: sampleW * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            XCTFail("\(label): could not inspect CGImage pixels")
            return 0
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        var distinctBuckets = Set<UInt32>()
        var luminanceSum: Double = 0
        let totalPixels = sampleW * sampleH
        for i in 0..<totalPixels {
            let r = pixels[i * 4]
            let g = pixels[i * 4 + 1]
            let b = pixels[i * 4 + 2]
            // Quantize slightly so subtle antialiasing doesn't inflate count artificially
            let bucket = (UInt32(r >> 3) << 10) | (UInt32(g >> 3) << 5) | UInt32(b >> 3)
            distinctBuckets.insert(bucket)
            luminanceSum += 0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)
        }
        XCTAssertGreaterThanOrEqual(
            distinctBuckets.count,
            3,
            "\(label): rendered image appears blank/uniform (distinct color buckets = \(distinctBuckets.count))"
        )
        return luminanceSum / Double(totalPixels)
    }

    private func exportScreenshotIfConfigured(_ image: UIImage, filename: String) {
        guard let dirPath = ProcessInfo.processInfo.environment["REM_RENDER_SCREENSHOT_DIR"],
              !dirPath.isEmpty,
              let png = image.pngData()
        else { return }
        let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let url = dirURL.appendingPathComponent(filename)
        try? png.write(to: url, options: .atomic)
    }

    @MainActor
    func testSwiftUIViewsRenderNonEmptyInLightAndDarkModes() async throws {
        let (_, store) = try makeTempStore()

        let now: Int64 = 1_764_800_000_000
        let phoneSize = CGSize(width: 390, height: 844)

        // Seed audio and diagram assets in store + warm AssetImageCache
        let audioHash = try await store.putAsset(mime: "audio/wav", bytes: Self.makeSilentWavData(), nowMs: now)
        let diagramUIImage = Self.makeSyntheticDiagramImage()
        let diagramPng = try XCTUnwrap(diagramUIImage.pngData())
        let diagramHash = try await store.putAsset(mime: "image/png", bytes: diagramPng, nowMs: now + 1)
        let cachedDiagram = await AssetImageCache.shared.load(hash: diagramHash, store: store)
        XCTAssertNotNil(cachedDiagram)

        // 1. RemMarkdownView: cloze blank & revealed + LaTeX math + furigana ruby + audio link
        let richMarkdown = """
        # {日本語|にほんご}と{数学|すうがく}

        Euler's identity is {{c1::$e^{i\\pi} + 1 = 0$::identity}} and {答|こた}えは **{{c2::42}}** です。

        $$
        \\frac{\\alpha + \\beta}{\\sqrt{2}}
        $$

        [Audio: pron.wav](asset:\(audioHash))
        """

        let mdShowcaseView = VStack(alignment: .leading, spacing: 18) {
            Text("QUESTION · CLOZE BLANK")
                .font(.caption.weight(.bold))
                .foregroundStyle(RemColor.muted)
            RemMarkdownView(
                markdown: richMarkdown,
                store: store,
                baseFontSize: 19,
                codeFontSize: 13,
                clozeIndex: 1,
                clozeRevealed: false
            )
            Divider().overlay(RemColor.border)
            Text("ANSWER · CLOZE REVEALED")
                .font(.caption.weight(.bold))
                .foregroundStyle(RemColor.muted)
            RemMarkdownView(
                markdown: richMarkdown,
                store: store,
                baseFontSize: 19,
                codeFontSize: 13,
                clozeIndex: 1,
                clozeRevealed: true
            )
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RemColor.bg)

        let mdBlankLight = renderWithImageRenderer(mdShowcaseView, size: phoneSize, colorScheme: .light)
        let mdBlankDark = renderWithImageRenderer(mdShowcaseView, size: phoneSize, colorScheme: .dark)
        let mdLightLum = try inspectRenderedImage(mdBlankLight, expectedSize: phoneSize, label: "RemMarkdownView(light)")
        let mdDarkLum = try inspectRenderedImage(mdBlankDark, expectedSize: phoneSize, label: "RemMarkdownView(dark)")
        XCTAssertGreaterThan(mdLightLum, mdDarkLum + 40, "Light mode should be noticeably brighter than dark mode")

        let mdHostedLight = await renderWithHostingController(mdShowcaseView, size: phoneSize, interfaceStyle: .light, settleMs: 120)
        _ = try inspectRenderedImage(mdHostedLight, expectedSize: phoneSize, label: "RemMarkdownViewHosted(light)")
        exportScreenshotIfConfigured(mdHostedLight, filename: "ios-markdown-cloze-math-ruby.png")

        // 2. AssetOcclusionImageView: hide-all & hide-one masks (unrevealed & revealed)
        let masks: [OcclusionMask] = [
            OcclusionMask(id: 1, type: .rect, x: 0.06, y: 0.11, w: 0.40, h: 0.33, label: "Right Atrium"),
            OcclusionMask(id: 2, type: .ellipse, x: 0.54, y: 0.54, w: 0.40, h: 0.33, label: "Left Ventricle"),
        ]
        let hideAllBlock = OcclusionBlock(v: 1, image: "asset:\(diagramHash)", mode: .hideAll, alt: "Heart Chambers", masks: masks)
        let hideOneBlock = OcclusionBlock(v: 1, image: "asset:\(diagramHash)", mode: .hideOne, alt: "Heart Chambers", masks: masks)

        // Composite image smoke check across modes
        let compHideAllQ = ImageOcclusionParser.renderCompositeImage(base: diagramUIImage, block: hideAllBlock, activeIndex: 1, revealed: false, peekAll: false)
        let compHideAllA = ImageOcclusionParser.renderCompositeImage(base: diagramUIImage, block: hideAllBlock, activeIndex: 1, revealed: true, peekAll: false)
        let compHideOneQ = ImageOcclusionParser.renderCompositeImage(base: diagramUIImage, block: hideOneBlock, activeIndex: 1, revealed: false, peekAll: false)
        XCTAssertNotEqual(compHideAllQ.pngData(), compHideAllA.pngData())
        XCTAssertNotEqual(compHideAllQ.pngData(), compHideOneQ.pngData())

        let occlusionHideAllView = VStack(alignment: .leading, spacing: 18) {
            Text("IMAGE OCCLUSION · HIDE ALL (QUESTION)")
                .font(.caption.weight(.bold))
                .foregroundStyle(RemColor.muted)
            AssetOcclusionImageView(block: hideAllBlock, store: store, activeIndex: 1, revealed: false)
            Divider().overlay(RemColor.border)
            Text("IMAGE OCCLUSION · HIDE ALL (REVEALED)")
                .font(.caption.weight(.bold))
                .foregroundStyle(RemColor.muted)
            AssetOcclusionImageView(block: hideAllBlock, store: store, activeIndex: 1, revealed: true)
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RemColor.bg)

        let occHideAllLight = await renderWithHostingController(occlusionHideAllView, size: phoneSize, interfaceStyle: .light)
        let occHideAllDark = await renderWithHostingController(occlusionHideAllView, size: phoneSize, interfaceStyle: .dark)
        let occHideAllLightLum = try inspectRenderedImage(occHideAllLight, expectedSize: phoneSize, label: "ImageOcclusion(hideAll,light)")
        let occHideAllDarkLum = try inspectRenderedImage(occHideAllDark, expectedSize: phoneSize, label: "ImageOcclusion(hideAll,dark)")
        XCTAssertGreaterThan(occHideAllLightLum, occHideAllDarkLum + 30)
        exportScreenshotIfConfigured(occHideAllLight, filename: "ios-image-occlusion-hide-all.png")

        let occlusionHideOneView = VStack(alignment: .leading, spacing: 18) {
            Text("IMAGE OCCLUSION · HIDE ONE (QUESTION)")
                .font(.caption.weight(.bold))
                .foregroundStyle(RemColor.muted)
            AssetOcclusionImageView(block: hideOneBlock, store: store, activeIndex: 1, revealed: false)
            Divider().overlay(RemColor.border)
            Text("IMAGE OCCLUSION · HIDE ONE (REVEALED)")
                .font(.caption.weight(.bold))
                .foregroundStyle(RemColor.muted)
            AssetOcclusionImageView(block: hideOneBlock, store: store, activeIndex: 1, revealed: true)
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RemColor.bg)

        let occHideOneLight = await renderWithHostingController(occlusionHideOneView, size: phoneSize, interfaceStyle: .light)
        let occHideOneDark = await renderWithHostingController(occlusionHideOneView, size: phoneSize, interfaceStyle: .dark)
        _ = try inspectRenderedImage(occHideOneLight, expectedSize: phoneSize, label: "ImageOcclusion(hideOne,light)")
        _ = try inspectRenderedImage(occHideOneDark, expectedSize: phoneSize, label: "ImageOcclusion(hideOne,dark)")

        // 3. DecksView & nested deck tree rows (light & dark)
        let appState = AppState(store: store)
        appState.collapsedDeckPaths = []
        let verbs = try await store.createDeck(name: "Languages::Spanish::Verbs", color: "#5a47e8", nowMs: now + 10)
        let vocab = try await store.createDeck(name: "Languages::Spanish::Vocab", color: "#1e9b5e", nowMs: now + 11)
        let physics = try await store.createDeck(name: "STEM::Physics", color: "#d97914", nowMs: now + 12)
        let heart = try await store.createDeck(name: "Anatomy::Heart", color: "#dc2a2f", nowMs: now + 13)
        _ = try await store.createCard(deckId: verbs.id, front: "Hablar", back: "To speak", tags: [], nowMs: now + 20)
        _ = try await store.createCard(deckId: vocab.id, front: "Hola", back: "Hello", tags: [], nowMs: now + 21)
        _ = try await store.createCard(deckId: physics.id, front: "F = ma", back: "Newton's 2nd law", tags: [], nowMs: now + 22)
        _ = try await store.createCard(deckId: heart.id, front: "Aorta", back: "Main artery", tags: [], nowMs: now + 23)
        await appState.refreshAll()
        // 4 leaf decks + 4 materialized ancestor decks (Languages, Languages::Spanish, STEM, Anatomy)
        XCTAssertEqual(appState.todaySummary?.decks.count, 8)

        let decksLight = await renderWithHostingController(DecksView(appState: appState), size: phoneSize, interfaceStyle: .light, settleMs: 220)
        let decksDark = await renderWithHostingController(DecksView(appState: appState), size: phoneSize, interfaceStyle: .dark, settleMs: 220)
        let decksLightLum = try inspectRenderedImage(decksLight, expectedSize: phoneSize, label: "DecksView(light)")
        let decksDarkLum = try inspectRenderedImage(decksDark, expectedSize: phoneSize, label: "DecksView(dark)")
        XCTAssertGreaterThan(decksLightLum, decksDarkLum + 40)
        exportScreenshotIfConfigured(decksLight, filename: "ios-decks-nested-tree.png")

        let todayLight = await renderWithHostingController(TodayView(appState: appState), size: phoneSize, interfaceStyle: .light, settleMs: 220)
        let todayDark = await renderWithHostingController(TodayView(appState: appState), size: phoneSize, interfaceStyle: .dark, settleMs: 220)
        let todayLightLum = try inspectRenderedImage(todayLight, expectedSize: phoneSize, label: "TodayView(light)")
        let todayDarkLum = try inspectRenderedImage(todayDark, expectedSize: phoneSize, label: "TodayView(dark)")
        XCTAssertGreaterThan(todayLightLum, todayDarkLum + 40)
        exportScreenshotIfConfigured(todayLight, filename: "ios-today-nested-decks.png")

        // Also render nested deck tree rows directly via ImageRenderer (materialized ancestors, child rows, and a synthetic virtual parent folder)
        let syntheticVirtualLeaf = DeckSummaryDto(
            id: "virtual-archive-notes",
            name: "Archive::Notes",
            color: "#3ba0e8",
            icon: nil,
            totalCards: 4,
            dueCount: 2,
            newDueCount: 1,
            masteredRatio: 0.5,
            desiredRetention: 0.9
        )
        let roots = DeckTreeBuilder.build(from: (appState.todaySummary?.decks ?? []) + [syntheticVirtualLeaf])
        let flatNodes = DeckTreeBuilder.flatten(roots, collapsed: [])
        XCTAssertEqual(flatNodes.count, 10)
        XCTAssertTrue(flatNodes.contains { $0.deck == nil && $0.path == "Archive" })
        let treeRowsView = VStack(spacing: 0) {
            ForEach(Array(flatNodes.enumerated()), id: \.element.id) { idx, node in
                if let deck = node.deck {
                    DeckSummaryRow(
                        deck: deck,
                        showChevron: true,
                        displayName: node.label,
                        depth: node.depth,
                        hasSubdecks: !node.children.isEmpty,
                        subdeckCount: node.subdeckCount,
                        dueOverride: node.dueCount,
                        newDueOverride: node.newDueCount,
                        totalOverride: node.totalCards
                    )
                } else {
                    VirtualDeckFolderRow(node: node, isCollapsed: false) {}
                }
                if idx < flatNodes.count - 1 {
                    Divider().overlay(RemColor.border)
                }
            }
        }
        .background(RemColor.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RemColor.groupedBg)

        let treeRowsLight = renderWithImageRenderer(treeRowsView, size: phoneSize, colorScheme: .light)
        let treeRowsDark = renderWithImageRenderer(treeRowsView, size: phoneSize, colorScheme: .dark)
        _ = try inspectRenderedImage(treeRowsLight, expectedSize: phoneSize, label: "NestedDeckTreeRows(light)")
        _ = try inspectRenderedImage(treeRowsDark, expectedSize: phoneSize, label: "NestedDeckTreeRows(dark)")
    }

    @MainActor
    func testSyncPokeClientURLRequestParsingAndSeqGating() throws {
        XCTAssertEqual(
            SyncPokeClient.websocketURL(from: "https://rem-sync.shettyh.fyi/")?.absoluteString,
            "wss://rem-sync.shettyh.fyi/v1/sync/ws"
        )
        XCTAssertEqual(
            SyncPokeClient.websocketURL(from: "http://127.0.0.1:8787")?.absoluteString,
            "ws://127.0.0.1:8787/v1/sync/ws"
        )
        XCTAssertEqual(
            SyncPokeClient.websocketURL(from: "https://sync.example.com/rem/")?.absoluteString,
            "wss://sync.example.com/rem/v1/sync/ws"
        )
        XCTAssertNil(SyncPokeClient.websocketURL(from: "ftp://example.com"))
        XCTAssertNil(SyncPokeClient.websocketURL(from: "   "))

        let auth = SyncPokeAuth(
            serverURL: "https://rem-sync.shettyh.fyi",
            deviceId: "dev-iphone-1",
            accessToken: "jwt-secret-token"
        )
        let request = try XCTUnwrap(SyncPokeClient.makeRequest(auth: auth))
        XCTAssertEqual(request.url?.absoluteString, "wss://rem-sync.shettyh.fyi/v1/sync/ws")
        XCTAssertNil(request.url?.query)
        XCTAssertFalse(request.url?.absoluteString.contains("jwt-secret-token") ?? true)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer jwt-secret-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Rem-Device-Id"), "dev-iphone-1")

        XCTAssertEqual(
            SyncPokeMessage.parse(#"{"type":"poke","latestSeq":42}"#),
            .poke(latestSeq: 42)
        )
        XCTAssertEqual(SyncPokeMessage.parse("pong"), .pong)
        XCTAssertEqual(SyncPokeMessage.parse(#"{"type":"other","latestSeq":42}"#), .ignored)
        XCTAssertEqual(SyncPokeMessage.parse(#"{"type":"poke","latestSeq":-1}"#), .ignored)
        XCTAssertEqual(SyncPokeMessage.parse("not json"), .ignored)

        XCTAssertTrue(SyncPokeClient.shouldTriggerSync(pokeLatestSeq: 42, localLastSeq: 41))
        XCTAssertFalse(SyncPokeClient.shouldTriggerSync(pokeLatestSeq: 42, localLastSeq: 42))
        XCTAssertFalse(SyncPokeClient.shouldTriggerSync(pokeLatestSeq: 41, localLastSeq: 42))

        XCTAssertEqual(SyncPokeClient.backoffDelayNanoseconds(attempt: 0), 1_000_000_000)
        XCTAssertEqual(SyncPokeClient.backoffDelayNanoseconds(attempt: 1), 2_000_000_000)
        XCTAssertEqual(SyncPokeClient.backoffDelayNanoseconds(attempt: 4), 16_000_000_000)
        XCTAssertEqual(SyncPokeClient.backoffDelayNanoseconds(attempt: 5), 30_000_000_000)
        XCTAssertEqual(SyncPokeClient.backoffDelayNanoseconds(attempt: 20), 30_000_000_000)

        XCTAssertEqual(SyncPokeClient.connectionLimitCloseCode, 4000)
        XCTAssertEqual(SyncPokeClient.accountDeletedCloseCode, 4001)
        XCTAssertEqual(SyncPokeClient.sessionRevokedCloseCode, 4002)
        XCTAssertEqual(SyncPokeClient.connectionLimitDelayNanoseconds(consecutiveEvictions: 0), 30_000_000_000)
        XCTAssertEqual(SyncPokeClient.connectionLimitDelayNanoseconds(consecutiveEvictions: 1), 60_000_000_000)
        XCTAssertEqual(SyncPokeClient.connectionLimitDelayNanoseconds(consecutiveEvictions: 5), 60_000_000_000)
    }

    @MainActor
    func testSyncPokeClientStopsAndNotifiesOnAuthExpired() async {
        let client = SyncPokeClient()
        let exp = expectation(description: "onAuthExpired called")
        var authCalls = 0

        client.start(
            authProvider: { _ in
                await MainActor.run { authCalls += 1 }
                throw RemFfiError.NotAuthenticated(message: "Session expired. Please sign in again.")
            },
            onPoke: { _ in },
            onAuthExpired: {
                exp.fulfill()
            }
        )

        await fulfillment(of: [exp], timeout: 2.0)
        XCTAssertFalse(client.isRunning)
        XCTAssertFalse(client.isConnected)
        XCTAssertEqual(authCalls, 1)
    }

    @MainActor
    func testSyncPokeClientIgnoresStaleAuthExpiredAfterStop() async {
        let client = SyncPokeClient()
        let started = expectation(description: "authProvider started")
        let finished = expectation(description: "stale authProvider threw")
        var expiredCallbacks = 0

        client.start(
            authProvider: { _ in
                started.fulfill()
                try? await Task.sleep(nanoseconds: 120_000_000)
                finished.fulfill()
                throw RemFfiError.NotAuthenticated(message: "Session expired. Please sign in again.")
            },
            onPoke: { _ in },
            onAuthExpired: {
                expiredCallbacks += 1
            }
        )

        await fulfillment(of: [started], timeout: 2.0)
        client.stop()
        await fulfillment(of: [finished], timeout: 2.0)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(expiredCallbacks, 0)
        XCTAssertFalse(client.isRunning)
    }

    @MainActor
    func testSyncPokeClientResetsPost401FlagAfterNetworkDisconnect() async {
        var forceRefreshFlags: [Bool] = []
        var seenAuthHeaders: [String] = []
        var connectAttempt = 0
        var authExpiredCount = 0
        let connectedExp = expectation(description: "reconnected after post-network-error 401 refresh")
        var holdOpenContinuation: CheckedContinuation<SyncPokeClient.DisconnectOutcome, Never>?

        let client = SyncPokeClient(
            connectionHandler: { request, onOpen, _ in
                connectAttempt += 1
                seenAuthHeaders.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
                switch connectAttempt {
                case 1:
                    // First connect gets 401 -> should trigger forced refresh.
                    return .unauthorized
                case 2:
                    // Forced refresh succeeded, but WS connect fails due to transient network error.
                    return .disconnected
                case 3:
                    // Subsequent connect gets 401 -> must retry refresh instead of firing onAuthExpired.
                    return .unauthorized
                default:
                    onOpen()
                    connectedExp.fulfill()
                    return await withCheckedContinuation { continuation in
                        holdOpenContinuation = continuation
                    }
                }
            },
            sleepHandler: { _ in }
        )

        let tokens = ["token-1", "token-2", "token-2", "token-3"]
        client.start(
            authProvider: { forceRefresh in
                let idx = await MainActor.run { () -> Int in
                    forceRefreshFlags.append(forceRefresh)
                    return min(forceRefreshFlags.count - 1, tokens.count - 1)
                }
                return SyncPokeAuth(
                    serverURL: "https://rem-sync.shettyh.fyi",
                    deviceId: "dev-ios-1",
                    accessToken: tokens[idx]
                )
            },
            onPoke: { _ in },
            onAuthExpired: {
                authExpiredCount += 1
            }
        )

        await fulfillment(of: [connectedExp], timeout: 2.0)
        XCTAssertEqual(forceRefreshFlags, [false, true, false, true])
        XCTAssertEqual(
            seenAuthHeaders,
            ["Bearer token-1", "Bearer token-2", "Bearer token-2", "Bearer token-3"]
        )
        XCTAssertEqual(authExpiredCount, 0)
        XCTAssertTrue(client.isConnected)
        XCTAssertTrue(client.isRunning)

        client.stop()
        holdOpenContinuation?.resume(returning: .disconnected)
    }

    @MainActor
    func testSyncPokeClientFiresAuthExpiredOnImmediate401AfterForcedRefresh() async {
        var forceRefreshFlags: [Bool] = []
        var seenAuthHeaders: [String] = []
        let authExpiredExp = expectation(description: "onAuthExpired fired on back-to-back 401")

        let client = SyncPokeClient(
            connectionHandler: { request, _, _ in
                seenAuthHeaders.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
                return .unauthorized
            },
            sleepHandler: { _ in }
        )

        let tokens = ["stale-token", "fresh-rejected-token"]
        client.start(
            authProvider: { forceRefresh in
                let idx = await MainActor.run { () -> Int in
                    forceRefreshFlags.append(forceRefresh)
                    return min(forceRefreshFlags.count - 1, tokens.count - 1)
                }
                return SyncPokeAuth(
                    serverURL: "https://rem-sync.shettyh.fyi",
                    deviceId: "dev-ios-1",
                    accessToken: tokens[idx]
                )
            },
            onPoke: { _ in },
            onAuthExpired: {
                authExpiredExp.fulfill()
            }
        )

        await fulfillment(of: [authExpiredExp], timeout: 2.0)
        XCTAssertEqual(forceRefreshFlags, [false, true])
        XCTAssertEqual(seenAuthHeaders, ["Bearer stale-token", "Bearer fresh-rejected-token"])
        XCTAssertFalse(client.isRunning)
        XCTAssertFalse(client.isConnected)
    }

    @MainActor
    func testSyncPokeClientFiresAuthExpiredWhenForcedRefreshThrowsNotAuthenticated() async {
        var forceRefreshFlags: [Bool] = []
        let authExpiredExp = expectation(description: "onAuthExpired fired when forced refresh fails")

        let client = SyncPokeClient(
            connectionHandler: { _, _, _ in
                .unauthorized
            },
            sleepHandler: { _ in }
        )

        client.start(
            authProvider: { forceRefresh in
                await MainActor.run { forceRefreshFlags.append(forceRefresh) }
                if forceRefresh {
                    throw RemFfiError.NotAuthenticated(message: "Session expired. Please sign in again.")
                }
                return SyncPokeAuth(
                    serverURL: "https://rem-sync.shettyh.fyi",
                    deviceId: "dev-ios-1",
                    accessToken: "stale-token"
                )
            },
            onPoke: { _ in },
            onAuthExpired: {
                authExpiredExp.fulfill()
            }
        )

        await fulfillment(of: [authExpiredExp], timeout: 2.0)
        XCTAssertEqual(forceRefreshFlags, [false, true])
        XCTAssertFalse(client.isRunning)
        XCTAssertFalse(client.isConnected)
    }

    @MainActor
    func testSyncPokeClientResetsForceRefreshAfterTransientAuthProviderError() async {
        var forceRefreshFlags: [Bool] = []
        var authExpiredCount = 0
        var connectAttempt = 0
        let connectedExp = expectation(description: "connected after transient authProvider failure")
        var holdOpenContinuation: CheckedContinuation<SyncPokeClient.DisconnectOutcome, Never>?

        let client = SyncPokeClient(
            connectionHandler: { _, onOpen, _ in
                connectAttempt += 1
                if connectAttempt == 1 {
                    return .unauthorized
                }
                onOpen()
                connectedExp.fulfill()
                return await withCheckedContinuation { continuation in
                    holdOpenContinuation = continuation
                }
            },
            sleepHandler: { _ in }
        )

        client.start(
            authProvider: { forceRefresh in
                let callIndex = await MainActor.run { () -> Int in
                    forceRefreshFlags.append(forceRefresh)
                    return forceRefreshFlags.count
                }
                if callIndex == 2 {
                    throw RemFfiError.Network(message: "Offline")
                }
                return SyncPokeAuth(
                    serverURL: "https://rem-sync.shettyh.fyi",
                    deviceId: "dev-ios-1",
                    accessToken: callIndex == 1 ? "stale-token" : "recovered-token"
                )
            },
            onPoke: { _ in },
            onAuthExpired: {
                authExpiredCount += 1
            }
        )

        await fulfillment(of: [connectedExp], timeout: 2.0)
        XCTAssertEqual(forceRefreshFlags, [false, true, false])
        XCTAssertEqual(authExpiredCount, 0)
        XCTAssertTrue(client.isConnected)

        client.stop()
        holdOpenContinuation?.resume(returning: .disconnected)
    }

    @MainActor
    func testAppStateCheckAccessAndRetrySyncRecoversFromNeedsReauth() async throws {
        let (_, store) = try makeTempStore()
        defer { AppState.clearCachedEntitlement() }

        let accountId = "usr_retry_recovery"
        let activeProfile = AccountProfileDto(
            id: accountId,
            email: "alice@example.com",
            providers: ["apple"],
            authMethod: "jwt",
            syncEnabled: true,
            entitlement: EntitlementInfoDto(
                state: .active,
                syncEnabled: true,
                provider: "apple",
                plan: "premium_yearly",
                expiresAt: 1_900_000_000_000,
                cancelAtPeriodEnd: false,
                canStartTrial: false,
                trialDays: 30,
                priceDisplay: "$5/year",
                canSubscribePolar: false,
                canManageBilling: true
            )
        )
        let pausedProfile = AccountProfileDto(
            id: accountId,
            email: "alice@example.com",
            providers: ["apple"],
            authMethod: "jwt",
            syncEnabled: false,
            entitlement: EntitlementInfoDto(
                state: .expired,
                syncEnabled: false,
                provider: "trial",
                plan: nil,
                expiresAt: nil,
                cancelAtPeriodEnd: false,
                canStartTrial: false,
                trialDays: 30,
                priceDisplay: "$5/year",
                canSubscribePolar: false,
                canManageBilling: false
            )
        )

        var nextFetchResult: Result<AccountProfileDto, Error> = .success(activeProfile)
        var fetchCalls = 0
        var syncCalls = 0

        let appState = AppState(
            store: store,
            fetchAccountOverride: {
                fetchCalls += 1
                return try nextFetchResult.get()
            },
            syncNowOverride: {
                syncCalls += 1
                return SyncReportDto(
                    uploadedAssets: 0,
                    pushedOps: 0,
                    pulledOps: 0,
                    appliedOps: 0,
                    downloadedAssets: 0,
                    latestSeq: 5
                )
            }
        )

        let signedInStatus = SyncStatusDto(
            mode: .cloud,
            signedIn: true,
            serverUrl: "https://rem-sync.shettyh.fyi",
            defaultServerUrl: "https://rem-sync.shettyh.fyi",
            accountId: accountId,
            email: "alice@example.com",
            provider: "apple",
            pendingOutboxCount: 1,
            lastSeq: 4
        )

        // 1. Active session recovers cleanly from needsReauth and triggers sync.
        appState.syncStatus = signedInStatus
        appState.needsReauth = true
        appState.lastSyncError = "Session expired. Please sign in again."
        await appState.checkAccessAndRetrySync()
        XCTAssertEqual(fetchCalls, 1)
        XCTAssertEqual(syncCalls, 1)
        XCTAssertFalse(appState.needsReauth)
        XCTAssertNil(appState.lastSyncError)
        XCTAssertNotNil(appState.lastSyncedAt)
        XCTAssertEqual(appState.toastMessage, "Synced with rem Cloud")

        // 2. Paused subscription clears needsReauth and stale session-expired error without syncing.
        appState.syncStatus = signedInStatus
        appState.needsReauth = true
        appState.lastSyncError = "Session expired. Please sign in again."
        nextFetchResult = .success(pausedProfile)
        await appState.checkAccessAndRetrySync()
        XCTAssertEqual(fetchCalls, 2)
        XCTAssertEqual(syncCalls, 1)
        XCTAssertFalse(appState.needsReauth)
        XCTAssertNil(appState.lastSyncError)
        XCTAssertTrue(appState.isSyncPaused)
        XCTAssertEqual(appState.toastMessage, "Cloud sync is still paused for this account")

        // 3. Genuine NotAuthenticated keeps needsReauth set and surfaces re-auth toast.
        appState.syncStatus = signedInStatus
        appState.needsReauth = true
        nextFetchResult = .failure(RemFfiError.NotAuthenticated(message: "Session expired."))
        await appState.checkAccessAndRetrySync()
        XCTAssertEqual(fetchCalls, 3)
        XCTAssertEqual(syncCalls, 1)
        XCTAssertTrue(appState.needsReauth)
        XCTAssertEqual(appState.lastSyncError, "Session expired.")
        XCTAssertEqual(appState.toastMessage, "Session expired · sign in again to sync")

        // 4. Transient network error keeps needsReauth set without clearing state.
        appState.syncStatus = signedInStatus
        appState.needsReauth = true
        nextFetchResult = .failure(RemFfiError.Network(message: "No internet connection"))
        await appState.checkAccessAndRetrySync()
        XCTAssertEqual(fetchCalls, 4)
        XCTAssertEqual(syncCalls, 1)
        XCTAssertTrue(appState.needsReauth)
        XCTAssertEqual(appState.toastMessage, "No internet connection")
    }

    @MainActor
    func testSettingsViewSessionExpiredCardRendersReconnectAndRetryButtons() async throws {
        let (dir, store) = try makeTempStore()
        defer {
            AppState.clearCachedEntitlement()
            try? FileManager.default.removeItem(at: dir)
        }

        let appState = AppState(store: store)
        await appState.refreshAll()
        appState.syncStatus = SyncStatusDto(
            mode: .cloud,
            signedIn: true,
            serverUrl: "https://rem-sync.shettyh.fyi",
            defaultServerUrl: "https://rem-sync.shettyh.fyi",
            accountId: "usr_reauth_layout",
            email: "alice@example.com",
            provider: "apple",
            pendingOutboxCount: 2,
            lastSeq: 12
        )
        appState.needsReauth = true
        appState.lastSyncError = "Session expired. Please sign in again."

        for viewport in [RenderViewport.iphone, RenderViewport.ipadLandscape] {
            let lightImg = try await renderAndInspectWithHostingController(
                SettingsView(appState: appState),
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 260
            ) { context, image in
                let inspector = context.inspector
                let textBoxes = inspector.recognizedTextBoxes(in: image)

                XCTAssertNotNil(
                    inspector.firstTextBox(in: textBoxes, containing: "Session expired"),
                    "SettingsView.needsReauth(\(viewport.name)): expected 'Session expired' title"
                )
                let appleButton = try XCTUnwrap(
                    inspector.views(ofType: ASAuthorizationAppleIDButton.self).first,
                    "SettingsView.needsReauth(\(viewport.name)): expected Apple reconnect button"
                )
                let appleFrame = inspector.frameInRoot(of: appleButton)

                let retryText = try XCTUnwrap(
                    inspector.firstTextBox(in: textBoxes) { text in
                        text.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("Retry") == .orderedSame
                    } ?? inspector.firstTextBox(
                        in: inspector.recognizedTextBoxes(in: image, recognitionLevel: .accurate)
                    ) { text in
                        text.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("Retry") == .orderedSame
                    },
                    "SettingsView.needsReauth(\(viewport.name)): expected Retry button text"
                )
                let retryFrame = try XCTUnwrap(
                    inspector.enclosingStyledLayerFrame(
                        containing: retryText.frame,
                        minHeight: 36,
                        maxHeight: 68
                    ),
                    "SettingsView.needsReauth(\(viewport.name)): expected enclosing button frame for Retry"
                )

                XCTAssertGreaterThanOrEqual(appleFrame.minX, 0)
                XCTAssertLessThanOrEqual(appleFrame.maxX, viewport.size.width)
                XCTAssertGreaterThanOrEqual(retryFrame.minX, 0)
                XCTAssertLessThanOrEqual(retryFrame.maxX, viewport.size.width)
                XCTAssertEqual(appleFrame.height, retryFrame.height, accuracy: 4.0)

                if viewport.horizontalSizeClass == .regular {
                    XCTAssertLessThanOrEqual(appleFrame.width, 365)
                    XCTAssertLessThanOrEqual(retryFrame.width, 365)
                    XCTAssertLessThanOrEqual(appleFrame.maxX, retryFrame.minX + 1.0)
                    XCTAssertEqual(appleFrame.midY, retryFrame.midY, accuracy: 4.0)
                } else {
                    XCTAssertLessThanOrEqual(appleFrame.maxY, retryFrame.minY + 1.0)
                }
            }
            let darkImg = await renderWithHostingController(
                SettingsView(appState: appState),
                viewport: viewport,
                interfaceStyle: .dark,
                settleMs: 240
            )
            let lightLum = try inspectRenderedImage(
                lightImg,
                expectedSize: viewport.size,
                label: "SettingsView.needsReauth(\(viewport.name),light)"
            )
            let darkLum = try inspectRenderedImage(
                darkImg,
                expectedSize: viewport.size,
                label: "SettingsView.needsReauth(\(viewport.name),dark)"
            )
            XCTAssertGreaterThan(lightLum, darkLum + 35)
        }
    }

    func testCardSearchResultMetaAndInDeckRationaleFilter() async throws {
        let (_, store) = try makeTempStore()

        let now: Int64 = 1_763_720_000_000
        let deck = try await store.createDeck(name: "Rust::Memory", color: "#5a47e8", nowMs: now)
        let card = try await store.createCard(
            deckId: deck.id,
            front: "What does `Drop` do?",
            back: "Runs **cleanup** when a value leaves scope.",
            tags: ["ownership", "raii", "lifetimes", "extra"],
            nowMs: now + 10
        )

        let hit = CardSearchHitDto(card: card, deckName: deck.name, deckColor: deck.color, deckIcon: deck.icon)
        let tagMeta = CardSearchResultMeta.build(hit: hit, query: "extra")
        XCTAssertEqual(tagMeta.displayDeckName, "Rust / Memory")
        XCTAssertEqual(tagMeta.backPreview, "Runs cleanup when a value leaves scope.")
        XCTAssertEqual(tagMeta.visibleTags.first, "extra")
        XCTAssertEqual(tagMeta.visibleTags.count, 3)
        XCTAssertEqual(tagMeta.matchingTags, ["extra"])
        XCTAssertNil(tagMeta.rationalePreview)

        // Rationale-only match surfaces rationale preview and works in DeckDetailView filter.
        let cardWithRationale = CardDto(
            id: card.id,
            deckId: card.deckId,
            front: card.front,
            back: card.back,
            tags: card.tags,
            suspended: false,
            createdAt: card.createdAt,
            updatedAt: card.updatedAt,
            due: card.due,
            state: card.state,
            reps: card.reps,
            lapses: card.lapses,
            assetHashes: card.assetHashes,
            rationale: "Hit an allocator destructor ordering bug during refactor.",
            sources: [],
            proposedBy: "agent",
            siblingGroupId: nil,
            clozeIndex: 2
        )
        let rationaleHit = CardSearchHitDto(card: cardWithRationale, deckName: deck.name, deckColor: deck.color, deckIcon: deck.icon)
        let rationaleMeta = CardSearchResultMeta.build(hit: rationaleHit, query: "allocator")
        XCTAssertEqual(rationaleMeta.clozeBadge, "c2")
        XCTAssertEqual(rationaleMeta.rationalePreview, "Hit an allocator destructor ordering bug during refactor.")
        XCTAssertEqual(
            CardSearchResultMeta.rationaleOnlyPreview(card: cardWithRationale, query: "allocator"),
            "Hit an allocator destructor ordering bug during refactor."
        )
        XCTAssertNil(CardSearchResultMeta.rationaleOnlyPreview(card: cardWithRationale, query: "Drop"))
        XCTAssertTrue(CardSearchResultMeta.matchesInDeckFilter(card: cardWithRationale, query: "allocator"))
        XCTAssertTrue(CardSearchResultMeta.matchesInDeckFilter(card: cardWithRationale, query: "Drop cleanup"))
        XCTAssertFalse(CardSearchResultMeta.matchesInDeckFilter(card: cardWithRationale, query: "nonexistent"))

        // Nested deck matching supports raw ::, formatted " / ", and multi-word tokens.
        XCTAssertTrue(CardSearchResultMeta.matchesDeck(name: "Rust::Memory", query: "Rust::Memory"))
        XCTAssertTrue(CardSearchResultMeta.matchesDeck(name: "Rust::Memory", query: "Rust / Memory"))
        XCTAssertTrue(CardSearchResultMeta.matchesDeck(name: "Rust::Memory", query: "Rust Memory"))
        XCTAssertFalse(CardSearchResultMeta.matchesDeck(name: "Rust::Memory", query: "SQL Memory"))
    }

    func testSearchHighlightingWindowedSnippetAndDeckTerms() {
        // Windowed snippet keeps short text intact.
        let short = "Raft consensus protocol"
        XCTAssertEqual(CardSearchResultMeta.windowedSnippet(short, terms: ["raft"], maxLength: 60), short)

        // Windowed snippet centers around a deep match and strictly respects maxLength even with both ellipses.
        let deepText = String(repeating: "prefix context words ", count: 8)
            + "Write-Ahead Logging guarantees durability across sudden power loss "
            + String(repeating: "trailing explanation words ", count: 6)
        let windowed = CardSearchResultMeta.windowedSnippet(deepText, terms: ["durability"], maxLength: 70)
        XCTAssertTrue(windowed.hasPrefix("…"))
        XCTAssertTrue(windowed.hasSuffix("…"))
        XCTAssertTrue(windowed.localizedCaseInsensitiveContains("durability"))
        XCTAssertLessThanOrEqual(windowed.count, 70)

        // Early match truncates cleanly from the end without leading ellipsis.
        let earlyText = "Raft leader election requires a majority quorum " + String(repeating: "extra detail ", count: 12)
        let earlyWindow = CardSearchResultMeta.windowedSnippet(earlyText, terms: ["raft"], maxLength: 50)
        XCTAssertFalse(earlyWindow.hasPrefix("…"))
        XCTAssertTrue(earlyWindow.hasSuffix("…"))
        XCTAssertTrue(earlyWindow.localizedCaseInsensitiveContains("raft"))
        XCTAssertLessThanOrEqual(earlyWindow.count, 50)

        // Highlight ranges merge overlapping hyphenated terms and handle Unicode safely.
        let terms = CardSearchResultMeta.searchTerms(from: "write-ahead")
        XCTAssertEqual(terms, ["write-ahead", "ahead", "write"])
        let ranges = CardSearchResultMeta.highlightRanges(
            in: "Use Write-Ahead Logging (write ahead)",
            terms: terms
        )
        XCTAssertEqual(ranges.count, 3)
        let matchedSubstrings = ranges.map { String("Use Write-Ahead Logging (write ahead)"[$0]) }
        XCTAssertEqual(matchedSubstrings, ["Write-Ahead", "write", "ahead"])

        // iOS Smart Punctuation (curly quotes/apostrophes) splits tokens and matches typographic apostrophes.
        let smartTerms = CardSearchResultMeta.searchTerms(from: "\u{201C}don\u{2019}t\u{201D} panic")
        XCTAssertEqual(smartTerms, ["don't", "panic"])
        let smartHighlight = CardSearchResultMeta.highlightRanges(
            in: "Don\u{2019}t panic when a leader steps down.",
            terms: smartTerms
        )
        XCTAssertEqual(smartHighlight.count, 2)
        XCTAssertTrue(CardSearchResultMeta.matchesDeck(name: "Systems::Newton's Laws", query: "Systems Newton\u{2019}s"))
        XCTAssertTrue(CardSearchResultMeta.matchesDeck(name: "Systems::Distributed", query: "\u{201C}Systems\u{201D} Distributed"))

        // Unicode strings with case-folding length differences (Turkish İ, emoji) never crash.
        let unicodeText = "🚀 İstanbul café RAFT protocol"
        let unicodeAttr = CardSearchResultMeta.highlighted(unicodeText, terms: ["raft", "café"])
        XCTAssertEqual(String(unicodeAttr.characters), unicodeText)
        let highlightedRuns = unicodeAttr.runs.filter { $0.backgroundColor != nil }
        XCTAssertEqual(highlightedRuns.count, 2)

        // Deck path highlight terms normalize :: to " / " and preserve parts longest-first.
        let deckTerms = CardSearchResultMeta.deckHighlightTerms(from: "Systems::Distributed")
        XCTAssertEqual(deckTerms.first, "Systems / Distributed")
        XCTAssertTrue(deckTerms.contains("Distributed"))
        XCTAssertTrue(deckTerms.contains("Systems"))

        // Code punctuation queries stay intact as a single literal search term.
        XCTAssertEqual(CardSearchResultMeta.searchTerms(from: "foo_bar()"), ["foo_bar()"])
    }

    @MainActor
    func testSearchTabAndHighlightedRowsRenderInLightAndDarkModes() async throws {
        let (_, store) = try makeTempStore()

        let now: Int64 = 1_763_720_000_000
        let appState = AppState(store: store)
        let initialVersion = appState.dataVersion
        let deck = try await store.createDeck(name: "Systems::Distributed", color: "#5a47e8", nowMs: now)
        let card = try await store.createCard(
            deckId: deck.id,
            front: "In Raft, when can a candidate win an election?",
            back: "Only if its log is at least as up-to-date as a majority.",
            tags: ["raft", "consensus"],
            nowMs: now + 10
        )
        await appState.refreshAll()
        XCTAssertGreaterThan(appState.dataVersion, initialVersion)

        let phoneSize = CGSize(width: 393, height: 852)

        // 1. RootTabView on Today tab (verifies Search tab chrome in light & dark mode).
        appState.selectedTab = .today
        let rootTodayLight = await renderWithHostingController(
            RootTabView(appState: appState),
            size: phoneSize,
            interfaceStyle: .light,
            settleMs: 220
        )
        let rootTodayDark = await renderWithHostingController(
            RootTabView(appState: appState),
            size: phoneSize,
            interfaceStyle: .dark,
            settleMs: 220
        )
        let rootTodayLightLum = try inspectRenderedImage(rootTodayLight, expectedSize: phoneSize, label: "RootTabView.today(light)")
        let rootTodayDarkLum = try inspectRenderedImage(rootTodayDark, expectedSize: phoneSize, label: "RootTabView.today(dark)")
        XCTAssertGreaterThan(rootTodayLightLum, rootTodayDarkLum + 40)
        exportScreenshotIfConfigured(rootTodayLight, filename: "ios-root-today-with-search-tab.png")

        // 2. RootTabView on Search tab (verifies SearchView empty / Jump to deck state).
        appState.selectedTab = .search
        let rootSearchLight = await renderWithHostingController(
            RootTabView(appState: appState),
            size: phoneSize,
            interfaceStyle: .light,
            settleMs: 220
        )
        let rootSearchDark = await renderWithHostingController(
            RootTabView(appState: appState),
            size: phoneSize,
            interfaceStyle: .dark,
            settleMs: 220
        )
        let rootSearchLightLum = try inspectRenderedImage(rootSearchLight, expectedSize: phoneSize, label: "RootTabView.search(light)")
        let rootSearchDarkLum = try inspectRenderedImage(rootSearchDark, expectedSize: phoneSize, label: "RootTabView.search(dark)")
        XCTAssertGreaterThan(rootSearchLightLum, rootSearchDarkLum + 40)
        exportScreenshotIfConfigured(rootSearchLight, filename: "ios-root-search-tab-light.png")
        exportScreenshotIfConfigured(rootSearchDark, filename: "ios-root-search-tab-dark.png")

        // 3. Highlighted CardSearchResultRow renders cleanly in light & dark mode.
        let hit = CardSearchHitDto(card: card, deckName: deck.name, deckColor: deck.color, deckIcon: deck.icon)
        let entry = CardSearchEntry(hit: hit, meta: CardSearchResultMeta.build(hit: hit, query: "raft"))
        let rowView = CardSearchResultRow(entry: entry) {}
            .padding(16)
            .background(RemColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(RemColor.groupedBg)
        let rowLight = renderWithImageRenderer(rowView, size: phoneSize, colorScheme: .light)
        let rowDark = renderWithImageRenderer(rowView, size: phoneSize, colorScheme: .dark)
        _ = try inspectRenderedImage(rowLight, expectedSize: phoneSize, label: "CardSearchResultRow(light)")
        _ = try inspectRenderedImage(rowDark, expectedSize: phoneSize, label: "CardSearchResultRow(dark)")
        if let rowLight { exportScreenshotIfConfigured(rowLight, filename: "ios-search-row-light.png") }
        if let rowDark { exportScreenshotIfConfigured(rowDark, filename: "ios-search-row-dark.png") }
    }

    @MainActor
    func testIncomingApkgAndColpkgFileURLHandoffAndModalQueueing() async throws {
        XCTAssertTrue(AppState.isSupportedApkgFileURL(URL(fileURLWithPath: "/tmp/biology.apkg")))
        XCTAssertTrue(AppState.isSupportedApkgFileURL(URL(fileURLWithPath: "/tmp/backup.colpkg")))
        XCTAssertTrue(AppState.isSupportedApkgFileURL(URL(fileURLWithPath: "/tmp/DECK.APKG")))
        XCTAssertFalse(AppState.isSupportedApkgFileURL(URL(fileURLWithPath: "/tmp/backup.json")))
        XCTAssertFalse(AppState.isSupportedApkgFileURL(URL(string: "rem://auth/callback?code=1")!))
        XCTAssertFalse(AppState.isSupportedApkgFileURL(URL(string: "https://example.com/deck.apkg")!))

        let (dir, store) = try makeTempStore()

        let now: Int64 = 1_764_600_000_000
        let archiveBytes = try Self.buildRichApkgData(nowMs: now)
        let colpkgURL = dir.appendingPathComponent("collection.colpkg")
        try archiveBytes.write(to: colpkgURL)

        let appState = AppState(store: store)
        appState.hasDismissedOnboarding = false
        appState.selectedTab = .today

        // 1. Direct incoming .colpkg handoff dismisses onboarding, switches to Decks, and shows preview alert.
        let handled = await appState.handleIncomingFileURL(colpkgURL)
        XCTAssertTrue(handled)
        XCTAssertTrue(appState.hasDismissedOnboarding)
        XCTAssertEqual(appState.selectedTab, .decks)
        let pending = try XCTUnwrap(appState.pendingApkgImport)
        XCTAssertEqual(pending.tempFileURL.pathExtension, "colpkg")
        XCTAssertEqual(pending.preview.totalCards, 5)
        XCTAssertNil(appState.queuedApkgImport)
        appState.cancelPendingApkgImport(pending)

        // 2. Incoming .apkg while ReviewScreen is presented stages into queuedApkgImport and promotes on dismiss.
        let apkgURL = dir.appendingPathComponent("incoming.apkg")
        try archiveBytes.write(to: apkgURL)
        appState.startStudy(deckId: nil)
        XCTAssertTrue(appState.isRootAlertBlockedByModal)

        let queuedHandled = await appState.handleIncomingFileURL(apkgURL)
        XCTAssertTrue(queuedHandled)
        XCTAssertNil(appState.pendingApkgImport)
        let queued = try XCTUnwrap(appState.queuedApkgImport)
        XCTAssertEqual(queued.preview.totalCards, 5)
        XCTAssertTrue(appState.toastMessage?.contains("ready to import") == true)

        appState.studyLaunch = nil
        appState.presentQueuedApkgImportIfNeeded(delayMs: 0)
        XCTAssertNil(appState.queuedApkgImport)
        XCTAssertEqual(appState.pendingApkgImport?.tempFileURL, queued.tempFileURL)
        appState.cancelPendingApkgImport()
    }

    @MainActor
    func testAdaptiveLayoutMetricsKeyboardShortcutsAndOcclusionAspectFit() async throws {
        // 1. Readable list margins remain 0 on compact widths and center on regular iPad/Duo widths.
        XCTAssertEqual(RemLayout.adaptiveHorizontalMargin(for: 393), 0)
        XCTAssertEqual(RemLayout.adaptiveHorizontalMargin(for: 760), 0)
        XCTAssertEqual(RemLayout.adaptiveHorizontalMargin(for: 820), 30)
        XCTAssertEqual(RemLayout.adaptiveHorizontalMargin(for: 1032), 136)

        // 2. Image occlusion editor aspect-fit strictly respects live container bounds across resize poses.
        let wideFit = ImageOcclusionEditorSheet.aspectFitSize(
            imageSize: CGSize(width: 1600, height: 900),
            containerSize: CGSize(width: 720, height: 600)
        )
        XCTAssertEqual(wideFit.width, 720)
        XCTAssertEqual(wideFit.height, 405)

        let tallFit = ImageOcclusionEditorSheet.aspectFitSize(
            imageSize: CGSize(width: 900, height: 1600),
            containerSize: CGSize(width: 720, height: 480)
        )
        XCTAssertEqual(tallFit.width, 270)
        XCTAssertEqual(tallFit.height, 480)

        // 3. Hardware keyboard shortcut helpers respect onboarding & modal state.
        let (_, store) = try makeTempStore()
        let appState = AppState(store: store)
        appState.isLoading = false
        appState.hasDismissedOnboarding = false
        XCTAssertFalse(appState.canTriggerGlobalShortcuts)

        let deck = await appState.createDeck(name: "Systems", icon: nil)
        XCTAssertNotNil(deck)
        XCTAssertTrue(appState.canTriggerGlobalShortcuts)

        let prevToken = appState.searchFocusRequestToken
        appState.triggerKeyboardSearch()
        XCTAssertEqual(appState.selectedTab, .search)
        XCTAssertEqual(appState.searchFocusRequestToken, prevToken + 1)
        // Lazy-mounted SearchView consumes the pending focus token once on initial .onAppear.
        XCTAssertTrue(SearchView.shouldConsumeSearchFocus(
            selectedTab: appState.selectedTab,
            pendingToken: appState.searchFocusRequestToken,
            handledToken: prevToken
        ))
        XCTAssertFalse(SearchView.shouldConsumeSearchFocus(
            selectedTab: appState.selectedTab,
            pendingToken: appState.searchFocusRequestToken,
            handledToken: appState.searchFocusRequestToken
        ))

        appState.triggerKeyboardQuickCapture()
        XCTAssertNotNil(appState.captureRequest)
        XCTAssertFalse(appState.canTriggerGlobalShortcuts)

        // While Quick Capture is active, global search shortcut does not hijack focus.
        let blockedToken = appState.searchFocusRequestToken
        appState.selectedTab = .today
        appState.triggerKeyboardSearch()
        XCTAssertEqual(appState.selectedTab, .today)
        XCTAssertEqual(appState.searchFocusRequestToken, blockedToken)
    }

    func testInfoPlistDeclaresUniversalOrientationsAndApkgDocumentTypes() throws {
        // Read the raw Info.plist from the app bundle so device-modifier keys (~ipad) are preserved
        // regardless of whether tests execute on an iPhone, iPhone Duo, or iPad Simulator.
        let plistURL = try XCTUnwrap(Bundle.main.url(forResource: "Info", withExtension: "plist"))
        let plistData = try Data(contentsOf: plistURL)
        let info = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any]
        )

        let deviceFamilies = try XCTUnwrap(info["UIDeviceFamily"] as? [Int])
        XCTAssertTrue(deviceFamilies.contains(1), "Expected iPhone device family (1)")
        XCTAssertTrue(deviceFamilies.contains(2), "Expected iPad device family (2)")

        XCTAssertEqual(info["LSSupportsOpeningDocumentsInPlace"] as? Bool, true)
        XCTAssertEqual(info["UISupportsDocumentBrowser"] as? Bool, false)

        let orientations = try XCTUnwrap(info["UISupportedInterfaceOrientations"] as? [String])
        XCTAssertTrue(orientations.contains("UIInterfaceOrientationPortrait"))
        XCTAssertTrue(orientations.contains("UIInterfaceOrientationLandscapeLeft"))
        XCTAssertTrue(orientations.contains("UIInterfaceOrientationLandscapeRight"))

        let ipadOrientations = try XCTUnwrap(info["UISupportedInterfaceOrientations~ipad"] as? [String])
        XCTAssertEqual(ipadOrientations.count, 4)
        XCTAssertTrue(ipadOrientations.contains("UIInterfaceOrientationPortraitUpsideDown"))

        let docTypes = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        let contentTypes = docTypes.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        XCTAssertTrue(contentTypes.contains("net.ankiweb.apkg"))
        XCTAssertTrue(contentTypes.contains("net.ankiweb.colpkg"))

        let importedTypes = try XCTUnwrap(info["UTImportedTypeDeclarations"] as? [[String: Any]])
        let importedIds = Set(importedTypes.compactMap { $0["UTTypeIdentifier"] as? String })
        XCTAssertTrue(importedIds.contains("net.ankiweb.apkg"))
        XCTAssertTrue(importedIds.contains("net.ankiweb.colpkg"))
    }

    @MainActor
    func testAdaptiveRootTabAndReviewViewsRenderAcrossCompactAndRegularSizes() async throws {
        let (_, store) = try makeTempStore()

        let now: Int64 = 1_763_720_000_000
        let appState = AppState(store: store)
        let deck = try await store.createDeck(name: "Distributed Systems", color: "#5a47e8", nowMs: now)
        _ = try await store.createCard(
            deckId: deck.id,
            front: "Why does Raft require a leader's log to be at least as up-to-date as a majority?",
            back: "So committed entries are guaranteed to survive every future leader election.",
            tags: ["raft", "consensus"],
            nowMs: now + 10
        )
        await appState.refreshAll()
        appState.selectedTab = .today

        // Compact (iPhone / folded iPhone Duo) -> Regular (unfolded Duo / iPad) preserves tab state.
        let compactSize = CGSize(width: 393, height: 852)
        let duoUnfoldedSize = CGSize(width: 820, height: 960)
        let ipadSize = CGSize(width: 1032, height: 1376)

        let compactImg = await renderWithHostingController(
            RootTabView(appState: appState),
            size: compactSize,
            interfaceStyle: .light,
            settleMs: 220
        )
        _ = try inspectRenderedImage(compactImg, expectedSize: compactSize, label: "RootTabView(compact)")

        let duoImg = await renderWithHostingController(
            RootTabView(appState: appState),
            size: duoUnfoldedSize,
            interfaceStyle: .light,
            settleMs: 220
        )
        _ = try inspectRenderedImage(duoImg, expectedSize: duoUnfoldedSize, label: "RootTabView(duo-unfolded)")

        let ipadImg = await renderWithHostingController(
            RootTabView(appState: appState),
            size: ipadSize,
            interfaceStyle: .dark,
            settleMs: 220
        )
        _ = try inspectRenderedImage(ipadImg, expectedSize: ipadSize, label: "RootTabView(ipad-dark)")
        XCTAssertEqual(appState.selectedTab, .today)

        let reviewIpad = await renderWithHostingController(
            ReviewScreen(appState: appState, deckId: deck.id),
            size: ipadSize,
            interfaceStyle: .light,
            settleMs: 250
        )
        _ = try inspectRenderedImage(reviewIpad, expectedSize: ipadSize, label: "ReviewScreen(ipad-light)")
        exportScreenshotIfConfigured(reviewIpad, filename: "ios-ipad-review.png")
    }

    @MainActor
    func testStatsUpcoming7dForecastMappingAndChartRendering() async throws {
        let (_, store) = try makeTempStore()

        let now = RemStore.nowMs()
        let deckA = try await store.createDeck(name: "Algorithms", color: "#5a47e8", nowMs: now)
        let deckB = try await store.createDeck(name: "Rust", color: "#1e9b5e", nowMs: now)

        _ = try await store.createCard(
            deckId: deckA.id,
            front: "What is the time complexity of Dijkstra with a binary heap?",
            back: "O((V + E) log V).",
            tags: ["graphs"],
            nowMs: now
        )
        _ = try await store.createCard(
            deckId: deckB.id,
            front: "What does `Pin<P>` guarantee?",
            back: "The pointee will not be moved in memory before being dropped.",
            tags: ["rust"],
            nowMs: now
        )

        // Review one card with Again (stays due soon / within 7d) and one with Hard (due within 7d)
        let session = try await store.startStudy(deckId: nil, nowMs: now + 10)
        _ = try session.reveal(nowMs: now + 20)
        _ = try session.grade(grade: .hard, nowMs: now + 30)
        _ = try session.reveal(nowMs: now + 40)
        _ = try session.grade(grade: .again, nowMs: now + 50)

        let allStats = try await store.getStats(deckId: nil, days: 30, nowMs: now + 100)
        XCTAssertEqual(allStats.upcoming7d.count, 7)
        let allForecastSum = allStats.upcoming7d.reduce(UInt32(0)) { $0 + $1.count }
        XCTAssertGreaterThanOrEqual(allForecastSum, 1)

        let deckAStats = try await store.getStats(deckId: deckA.id, days: 30, nowMs: now + 100)
        let deckBStats = try await store.getStats(deckId: deckB.id, days: 30, nowMs: now + 100)
        XCTAssertEqual(deckAStats.upcoming7d.count, 7)
        XCTAssertEqual(deckBStats.upcoming7d.count, 7)
        let combinedDeckSum = deckAStats.upcoming7d.reduce(UInt32(0)) { $0 + $1.count }
            + deckBStats.upcoming7d.reduce(UInt32(0)) { $0 + $1.count }
        XCTAssertEqual(combinedDeckSum, allForecastSum)

        let points = StatsView.makeForecastPoints(from: allStats.upcoming7d)
        XCTAssertEqual(points.count, 7)
        XCTAssertEqual(points.first?.label, "Today")
        XCTAssertEqual(points.first?.isToday, true)
        XCTAssertTrue(points.dropFirst().allSatisfy { !$0.isToday && !$0.label.isEmpty && $0.label != "Today" })
        XCTAssertEqual(points.map(\.count), allStats.upcoming7d.map { Int($0.count) })

        let appState = AppState(store: store)
        await appState.refreshAll()
        let statsIpad = await renderWithHostingController(
            StatsView(appState: appState),
            size: CGSize(width: 1032, height: 1376),
            interfaceStyle: .light,
            settleMs: 300
        )
        _ = try inspectRenderedImage(
            statsIpad,
            expectedSize: CGSize(width: 1032, height: 1376),
            label: "StatsView(ipad-forecast)"
        )
        exportScreenshotIfConfigured(statsIpad, filename: "ios-ipad-stats-forecast.png")
    }

    func testClozeAwarePreviewWindowingAndHighlighting() {
        let anatomyFront = """
        Name - **Vastus Medialis**. Origin - Intertrochanteric line and medial lip of linea aspera. \
        Insertion - Patella and tibial tuberosity via patellar ligament. Action - Extends knee. \
        Artery - {{c4::Femoral artery}}. Nerve - {{c5::Femoral nerve (L2-L4)}}. \
        Clinical - {{c7::Prevents lateral tracking of patella}}.
        """

        // Deep cloze c4 windows around "Femoral artery" with both ellipses and highlights the active span.
        let c4 = MarkdownBlockParser.clozeAwarePreview(anatomyFront, activeClozeIndex: 4, maxLength: 100)
        XCTAssertTrue(c4.text.hasPrefix("…"), "Expected leading ellipsis for deep cloze c4: \(c4.text)")
        XCTAssertTrue(c4.text.hasSuffix("…"), "Expected trailing ellipsis for middle cloze c4: \(c4.text)")
        XCTAssertLessThanOrEqual(c4.text.count, 100)
        XCTAssertEqual(c4.activeRanges.count, 1)
        XCTAssertEqual(String(c4.text[c4.activeRanges[0]]), "Femoral artery")
        XCTAssertEqual(String(c4.attributed.characters), c4.text)
        let c4Highlighted = c4.attributed.runs.filter { $0.backgroundColor != nil }
        XCTAssertEqual(c4Highlighted.count, 1)
        XCTAssertEqual(String(c4.attributed[c4Highlighted[0].range].characters), "Femoral artery")

        // Siblings c4, c5, c7 produce distinct previews showing what each card tests.
        let c5 = MarkdownBlockParser.clozeAwarePreview(anatomyFront, activeClozeIndex: 5, maxLength: 100)
        let c7 = MarkdownBlockParser.clozeAwarePreview(anatomyFront, activeClozeIndex: 7, maxLength: 100)
        XCTAssertNotEqual(c4.text, c5.text)
        XCTAssertNotEqual(c5.text, c7.text)
        XCTAssertTrue(c5.text.contains("Femoral nerve (L2-L4)"))
        XCTAssertTrue(c7.text.hasPrefix("…"))
        XCTAssertFalse(c7.text.hasSuffix("…"), "End-of-note cloze c7 should reach the end without trailing ellipsis: \(c7.text)")
        XCTAssertEqual(c7.activeRanges.count, 1)
        XCTAssertEqual(String(c7.text[c7.activeRanges[0]]), "Prevents lateral tracking of patella")

        // Early cloze near the start keeps the opening prefix with no leading ellipsis.
        let earlyFront = "Name - {{c1::Vastus Medialis}}. Origin - Intertrochanteric line and medial lip of linea aspera. Insertion - Patella and tibial tuberosity."
        let c1 = MarkdownBlockParser.clozeAwarePreview(earlyFront, activeClozeIndex: 1, maxLength: 90)
        XCTAssertFalse(c1.text.hasPrefix("…"))
        XCTAssertTrue(c1.text.hasSuffix("…"))
        XCTAssertTrue(c1.text.hasPrefix("Name - Vastus Medialis."))
        XCTAssertEqual(c1.activeRanges.count, 1)
        XCTAssertEqual(String(c1.text[c1.activeRanges[0]]), "Vastus Medialis")

        // Short cloze card stays intact with no ellipses.
        let shortCloze = MarkdownBlockParser.clozeAwarePreview("Capital of France is {{c1::Paris}}.", activeClozeIndex: 1, maxLength: 100)
        XCTAssertEqual(shortCloze.text, "Capital of France is Paris.")
        XCTAssertEqual(shortCloze.activeRanges.count, 1)
        XCTAssertEqual(String(shortCloze.text[shortCloze.activeRanges[0]]), "Paris")

        // Multiple spans with the same clozeIndex are all highlighted.
        let multi = MarkdownBlockParser.clozeAwarePreview("Both {{c2::alpha}} and {{c2::beta}} matter.", activeClozeIndex: 2, maxLength: 100)
        XCTAssertEqual(multi.activeRanges.count, 2)
        XCTAssertEqual(multi.activeRanges.map { String(multi.text[$0]) }, ["alpha", "beta"])

        // CardSearchResultMeta preserves cloze-aware windowing AND overlays search term highlighting.
        let now: Int64 = 1_764_900_000_000
        let c4Card = CardDto(
            id: "card-c4",
            deckId: "deck-1",
            front: anatomyFront,
            back: "Anterior compartment of thigh",
            tags: ["anatomy"],
            suspended: false,
            createdAt: now,
            updatedAt: now,
            due: now,
            state: 0,
            reps: 0,
            lapses: 0,
            assetHashes: [],
            rationale: nil,
            sources: [],
            proposedBy: nil,
            siblingGroupId: "grp-vastus",
            clozeIndex: 4
        )
        let searchMeta = CardSearchResultMeta.build(
            hit: CardSearchHitDto(card: c4Card, deckName: "Lower Limb::Anatomy", deckColor: "#5a47e8", deckIcon: nil),
            query: "artery"
        )
        XCTAssertEqual(searchMeta.clozeBadge, "c4")
        XCTAssertTrue(searchMeta.clozeBadgeEmphasized)
        XCTAssertTrue(searchMeta.frontPreview.hasPrefix("…"))
        XCTAssertTrue(searchMeta.frontPreview.contains("Femoral artery"))
        let highlightedFragments = searchMeta.highlightedFront.runs
            .filter { $0.backgroundColor != nil }
            .map { String(searchMeta.highlightedFront[$0.range].characters) }
        XCTAssertTrue(
            highlightedFragments.contains { $0.localizedCaseInsensitiveContains("Artery") },
            "Expected search term 'Artery' to be highlighted in \(highlightedFragments)"
        )
        XCTAssertTrue(
            highlightedFragments.contains { $0.localizedCaseInsensitiveContains("Femoral") },
            "Expected active cloze 'Femoral artery' to remain highlighted in \(highlightedFragments)"
        )
    }

    func testImageOcclusionPreviewMaskCountBackFallbackAndBadges() {
        let hash = String(repeating: "b", count: 64)
        let now: Int64 = 1_764_900_000_000

        // Anki IO Enhanced hide-all card: 1 active mask (id=1) + 4 inactive masks (id=2) = 5 total masks.
        let ioEnhancedBlock = OcclusionBlock(
            v: 1,
            image: "asset:\(hash)",
            mode: .hideAll,
            alt: nil,
            masks: [
                OcclusionMask(id: 1, type: .rect, x: 0.1, y: 0.1, w: 0.2, h: 0.1),
                OcclusionMask(id: 2, type: .rect, x: 0.1, y: 0.25, w: 0.2, h: 0.1),
                OcclusionMask(id: 2, type: .rect, x: 0.1, y: 0.4, w: 0.2, h: 0.1),
                OcclusionMask(id: 2, type: .rect, x: 0.1, y: 0.55, w: 0.2, h: 0.1),
                OcclusionMask(id: 2, type: .rect, x: 0.1, y: 0.7, w: 0.2, h: 0.1),
            ]
        )
        let untitledIOFront = ImageOcclusionParser.serializeBlock(ioEnhancedBlock)

        // stripMarkup drops brackets and reports total mask count (5), not distinct group count (2).
        let strippedUntitled = ImageOcclusionParser.stripMarkup(untitledIOFront)
        XCTAssertEqual(strippedUntitled, "Image occlusion · 5 masks")
        XCTAssertFalse(strippedUntitled.contains("["))
        XCTAssertFalse(strippedUntitled.contains("]"))

        // Single mask singularization & zero masks fallback.
        let oneMaskFront = ImageOcclusionParser.serializeBlock(
            OcclusionBlock(v: 1, image: "asset:\(hash)", mode: .hideOne, alt: nil, masks: [
                OcclusionMask(id: 1, type: .rect, x: 0.2, y: 0.2, w: 0.3, h: 0.2),
            ])
        )
        XCTAssertEqual(ImageOcclusionParser.stripMarkup(oneMaskFront), "Image occlusion · 1 mask")
        let zeroMaskFront = ImageOcclusionParser.serializeBlock(
            OcclusionBlock(v: 1, image: "asset:\(hash)", mode: .hideAll, alt: nil, masks: [])
        )
        XCTAssertEqual(ImageOcclusionParser.stripMarkup(zeroMaskFront), "Image occlusion")

        // Header does not duplicate matching alt in stripMarkup.
        let titledBlock = OcclusionBlock(v: 1, image: "asset:\(hash)", mode: .hideAll, alt: "Brachial Plexus", masks: ioEnhancedBlock.masks)
        let titledFront = ImageOcclusionParser.composeDocument(header: "Brachial Plexus", block: titledBlock)
        XCTAssertEqual(ImageOcclusionParser.stripMarkup(titledFront), "Brachial Plexus")

        // cardPreviewText fallback chain: header -> footer -> alt -> back/remarks -> mask count.
        XCTAssertEqual(
            ImageOcclusionParser.cardPreviewText(front: titledFront, back: "Extra remarks"),
            "Brachial Plexus"
        )
        let altOnlyFront = ImageOcclusionParser.serializeBlock(titledBlock)
        XCTAssertEqual(
            ImageOcclusionParser.cardPreviewText(front: altOnlyFront, back: "Extra remarks"),
            "Brachial Plexus"
        )
        XCTAssertEqual(
            ImageOcclusionParser.cardPreviewText(front: untitledIOFront, back: "**Femoral triangle** boundaries"),
            "Femoral triangle boundaries"
        )
        XCTAssertEqual(
            ImageOcclusionParser.cardPreviewText(front: untitledIOFront, back: ""),
            "Image occlusion · 5 masks"
        )

        func makeCard(front: String, back: String = "", siblingGroupId: String?, clozeIndex: UInt32?) -> CardDto {
            CardDto(
                id: UUID().uuidString,
                deckId: "deck-io",
                front: front,
                back: back,
                tags: ["anatomy"],
                suspended: false,
                createdAt: now,
                updatedAt: now,
                due: now,
                state: 0,
                reps: 0,
                lapses: 0,
                assetHashes: [hash],
                rationale: nil,
                sources: [],
                proposedBy: nil,
                siblingGroupId: siblingGroupId,
                clozeIndex: clozeIndex
            )
        }

        // Badge logic: single-card IO Enhanced note gets subtle "IO" (not loud "IO 1").
        let ioEnhancedCard = makeCard(front: untitledIOFront, back: "Femoral triangle remarks", siblingGroupId: nil, clozeIndex: 1)
        XCTAssertEqual(
            ImageOcclusionParser.badgeDescriptor(for: ioEnhancedCard),
            ImageOcclusionParser.CardBadgeDescriptor(text: "IO", isEmphasized: false)
        )

        // Single-group native IO also gets subtle "IO".
        let singleGroupNative = makeCard(front: oneMaskFront, siblingGroupId: "grp-single", clozeIndex: 1)
        XCTAssertEqual(
            ImageOcclusionParser.badgeDescriptor(for: singleGroupNative),
            ImageOcclusionParser.CardBadgeDescriptor(text: "IO", isEmphasized: false)
        )

        // Multi-group native IO cards keep distinct emphasized "IO 1", "IO 2", "IO 3" badges.
        let multiGroupBlock = OcclusionBlock(
            v: 1,
            image: "asset:\(hash)",
            mode: .hideAll,
            alt: "Anterior Thigh",
            masks: [
                OcclusionMask(id: 1, type: .rect, x: 0.1, y: 0.1, w: 0.2, h: 0.1),
                OcclusionMask(id: 2, type: .rect, x: 0.1, y: 0.3, w: 0.2, h: 0.1),
                OcclusionMask(id: 3, type: .rect, x: 0.1, y: 0.5, w: 0.2, h: 0.1),
            ]
        )
        let multiGroupFront = ImageOcclusionParser.composeDocument(header: "Anterior Thigh", block: multiGroupBlock)
        let nativeIO1 = makeCard(front: multiGroupFront, siblingGroupId: "grp-native", clozeIndex: 1)
        let nativeIO2 = makeCard(front: multiGroupFront, siblingGroupId: "grp-native", clozeIndex: 2)
        XCTAssertEqual(
            ImageOcclusionParser.badgeDescriptor(for: nativeIO1),
            ImageOcclusionParser.CardBadgeDescriptor(text: "IO 1", isEmphasized: true)
        )
        XCTAssertEqual(
            ImageOcclusionParser.badgeDescriptor(for: nativeIO2),
            ImageOcclusionParser.CardBadgeDescriptor(text: "IO 2", isEmphasized: true)
        )

        // Regular cloze card keeps "c4" emphasized, basic card has nil badge.
        let clozeCard = makeCard(front: "Artery - {{c4::Femoral artery}}", siblingGroupId: "grp-c", clozeIndex: 4)
        XCTAssertEqual(
            ImageOcclusionParser.badgeDescriptor(for: clozeCard),
            ImageOcclusionParser.CardBadgeDescriptor(text: "c4", isEmphasized: true)
        )
        let basicCard = makeCard(front: "Basic question", siblingGroupId: nil, clozeIndex: nil)
        XCTAssertNil(ImageOcclusionParser.badgeDescriptor(for: basicCard))

        // Search meta for untitled IO Enhanced card uses back fallback without duplicating backPreview.
        let ioSearchMeta = CardSearchResultMeta.build(
            hit: CardSearchHitDto(card: ioEnhancedCard, deckName: "Anatomy::Lower Limb", deckColor: "#1e9b5e", deckIcon: nil),
            query: "femoral"
        )
        XCTAssertEqual(ioSearchMeta.frontPreview, "Femoral triangle remarks")
        XCTAssertNil(ioSearchMeta.backPreview)
        XCTAssertEqual(ioSearchMeta.clozeBadge, "IO")
        XCTAssertFalse(ioSearchMeta.clozeBadgeEmphasized)
    }

    @MainActor
    func testDeckDetailClozeOcclusionAndLayoutPolishRender() async throws {
        let (_, store) = try makeTempStore()

        let now: Int64 = 1_764_950_000_000
        let phoneSize = CGSize(width: 393, height: 852)

        // Seed realistic diagram image in store + warm AssetImageCache
        let diagramImage = Self.makeSyntheticDiagramImage()
        let diagramPng = try XCTUnwrap(diagramImage.pngData())
        let diagramHash = try await store.putAsset(mime: "image/png", bytes: diagramPng, nowMs: now)
        let cached = await AssetImageCache.shared.load(hash: diagramHash, store: store)
        XCTAssertNotNil(cached)

        let parentDeck = try await store.createDeck(name: "Lower Limb Anatomy Cloze", color: "#5a47e8", nowMs: now)
        let clozeSubdeck = try await store.createDeck(
            name: "Lower Limb Anatomy Cloze::1. Name, Origin, Insertion, Action",
            color: "#5a47e8",
            nowMs: now + 1
        )
        _ = try await store.createDeck(
            name: "Lower Limb Anatomy Cloze::2. Innervation, Blood Supply & Clinical Correlations",
            color: "#1e9b5e",
            nowMs: now + 2
        )
        let ioSubdeck = try await store.createDeck(
            name: "Lower Limb Anatomy Cloze::3. Image Occlusion Diagrams",
            color: "#d97914",
            nowMs: now + 3
        )

        // Seed multi-cloze Anatomy note (c4, c5, c7) + an image-bearing card in clozeSubdeck
        let anatomyClozeFront = """
        Name - Vastus Medialis. Origin - Intertrochanteric line and medial lip of linea aspera. \
        Insertion - Patella and tibial tuberosity via patellar ligament. Action - Extends knee. \
        Artery - {{c4::Femoral artery}}. Nerve - {{c5::Femoral nerve (L2-L4)}}. \
        Clinical - {{c7::Prevents lateral tracking of patella}}.
        """
        let createdCloze = try await store.createCardOrCloze(
            deckId: clozeSubdeck.id,
            front: anatomyClozeFront,
            back: "Anterior compartment of thigh",
            tags: ["anatomy", "lower-limb"],
            nowMs: now + 10
        )
        XCTAssertEqual(createdCloze.compactMap(\.clozeIndex), [4, 5, 7])
        _ = try await store.createCard(
            deckId: clozeSubdeck.id,
            front: "Name - Rectus Femoris. Origin - AIIS and ilium above acetabulum.\n![Anterior thigh](asset:\(diagramHash))",
            back: "Extends knee and flexes hip.",
            tags: ["anatomy"],
            nowMs: now + 11
        )

        // Seed IO cards in ioSubdeck:
        // 1) Untitled IO Enhanced card (5 masks, empty back, siblingGroupId: nil, clozeIndex: 1) via backup import
        // 2) Untitled IO Enhanced card with back remarks
        // 3) Native multi-group IO note ("Anterior Thigh Muscles" -> IO 1, IO 2)
        let ioEnhancedBlock = OcclusionBlock(
            v: 1,
            image: "asset:\(diagramHash)",
            mode: .hideAll,
            alt: nil,
            masks: [
                OcclusionMask(id: 1, type: .rect, x: 0.08, y: 0.12, w: 0.35, h: 0.16),
                OcclusionMask(id: 2, type: .rect, x: 0.08, y: 0.32, w: 0.35, h: 0.16),
                OcclusionMask(id: 2, type: .rect, x: 0.08, y: 0.52, w: 0.35, h: 0.16),
                OcclusionMask(id: 2, type: .rect, x: 0.54, y: 0.18, w: 0.35, h: 0.16),
                OcclusionMask(id: 2, type: .rect, x: 0.54, y: 0.44, w: 0.35, h: 0.16),
            ]
        )
        let untitledIOFront = ImageOcclusionParser.serializeBlock(ioEnhancedBlock)
        let escapedUntitledFront = String(
            data: try JSONEncoder().encode(untitledIOFront),
            encoding: .utf8
        )!
        let ioBackupJson = """
        {
          "format": "rem-backup",
          "version": 1,
          "decks": [{
            "name": "Lower Limb Anatomy Cloze::3. Image Occlusion Diagrams",
            "color": "#d97914",
            "createdAt": \(now + 3),
            "cards": [
              {
                "front": \(escapedUntitledFront),
                "back": "",
                "tags": ["io-enhanced"],
                "createdAt": \(now + 20),
                "updatedAt": \(now + 20),
                "scheduling": { "repetitions": 0, "intervalDays": 0, "easeFactor": 2.5, "due": \(now + 20) },
                "clozeIndex": 1
              },
              {
                "front": \(escapedUntitledFront),
                "back": "Femoral triangle: inguinal ligament, sartorius, and adductor longus.",
                "tags": ["io-enhanced"],
                "createdAt": \(now + 21),
                "updatedAt": \(now + 21),
                "scheduling": { "repetitions": 0, "intervalDays": 0, "easeFactor": 2.5, "due": \(now + 21) },
                "clozeIndex": 1
              }
            ]
          }]
        }
        """
        _ = try await store.importBackupJson(json: ioBackupJson, nowMs: now + 22)

        // Add native multi-group IO cards to the same IO subdeck
        let nativeIOBlock = OcclusionBlock(
            v: 1,
            image: "asset:\(diagramHash)",
            mode: .hideAll,
            alt: "Anterior Thigh Muscles",
            masks: [
                OcclusionMask(id: 1, type: .rect, x: 0.1, y: 0.12, w: 0.36, h: 0.2),
                OcclusionMask(id: 2, type: .ellipse, x: 0.52, y: 0.52, w: 0.36, h: 0.2),
            ]
        )
        let nativeIOFront = ImageOcclusionParser.composeDocument(header: "Anterior Thigh Muscles", block: nativeIOBlock)
        let refreshedDecks = try await store.listDecks()
        let resolvedIoDeck = try XCTUnwrap(refreshedDecks.first { $0.name == ioSubdeck.name })
        _ = try await store.createCardOrCloze(
            deckId: resolvedIoDeck.id,
            front: nativeIOFront,
            back: "Quadriceps femoris group",
            tags: ["anatomy"],
            nowMs: now + 25
        )

        let appState = AppState(store: store)
        await appState.refreshAll()

        // 1. Parent DeckDetailView showing 2-line subdeck titles
        let parentView = NavigationStack {
            DeckDetailView(appState: appState, deckId: parentDeck.id) { _ in }
        }
        let parentLight = await renderWithHostingController(parentView, size: phoneSize, interfaceStyle: .light, settleMs: 300)
        _ = try inspectRenderedImage(parentLight, expectedSize: phoneSize, label: "DeckDetailParentSubdecks(light)")
        exportScreenshotIfConfigured(parentLight, filename: "ios-deck-detail-subdecks.png")

        // 2. Cloze subdeck DeckDetailView showing unclipped parent breadcrumb + c4/c5/c7 windowed & highlighted cloze previews + full-width separators
        let clozeView = NavigationStack {
            DeckDetailView(appState: appState, deckId: clozeSubdeck.id) { _ in }
        }
        let clozeLight = await renderWithHostingController(clozeView, size: phoneSize, interfaceStyle: .light, settleMs: 300)
        let clozeDark = await renderWithHostingController(clozeView, size: phoneSize, interfaceStyle: .dark, settleMs: 300)
        let clozeLightLum = try inspectRenderedImage(clozeLight, expectedSize: phoneSize, label: "DeckDetailCloze(light)")
        let clozeDarkLum = try inspectRenderedImage(clozeDark, expectedSize: phoneSize, label: "DeckDetailCloze(dark)")
        XCTAssertGreaterThan(clozeLightLum, clozeDarkLum + 40)
        exportScreenshotIfConfigured(clozeLight, filename: "ios-deck-detail-cloze-previews.png")

        // 3. IO subdeck DeckDetailView showing diagram thumbnails, clean mask counts, back fallback, subtle IO vs IO 1/IO 2 badges, and full-width separators
        let ioView = NavigationStack {
            DeckDetailView(appState: appState, deckId: resolvedIoDeck.id) { _ in }
        }
        let ioLight = await renderWithHostingController(ioView, size: phoneSize, interfaceStyle: .light, settleMs: 300)
        _ = try inspectRenderedImage(ioLight, expectedSize: phoneSize, label: "DeckDetailIO(light)")
        exportScreenshotIfConfigured(ioLight, filename: "ios-deck-detail-io-thumbnails.png")
    }

    @MainActor
    func testSheetPresentationSizingNeverCollapses() async throws {
        let (_, store) = try makeTempStore()

        let appState = AppState(store: store)
        await appState.refreshAll()
        XCTAssertTrue(appState.decks.isEmpty)

        let driver = SheetPresentationTestDriver()
        let hostView = SheetPresentationTestHost(
            appState: appState,
            driver: driver,
            customStudyDeckName: "Spanish::Verbs"
        )

        let windowScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let hostWindow = windowScene?.windows.first(where: \.isKeyWindow)
            ?? windowScene?.windows.first
        let originalRoot = hostWindow?.rootViewController
        let originalStyle = hostWindow?.overrideUserInterfaceStyle ?? .unspecified

        let controller = UIHostingController(rootView: hostView)
        controller.overrideUserInterfaceStyle = .light
        controller.view.overrideUserInterfaceStyle = .light

        let activeWindow: UIWindow
        let ownsWindow: Bool
        if let hostWindow {
            activeWindow = hostWindow
            ownsWindow = false
            hostWindow.overrideUserInterfaceStyle = .light
            hostWindow.rootViewController = controller
            hostWindow.makeKeyAndVisible()
        } else {
            let fallback = UIWindow(frame: CGRect(x: 0, y: 0, width: 834, height: 1194))
            fallback.overrideUserInterfaceStyle = .light
            fallback.rootViewController = controller
            fallback.makeKeyAndVisible()
            activeWindow = fallback
            ownsWindow = true
        }

        defer {
            controller.dismiss(animated: false)
            if ownsWindow {
                activeWindow.isHidden = true
                activeWindow.rootViewController = nil
            } else {
                activeWindow.overrideUserInterfaceStyle = originalStyle
                activeWindow.rootViewController = originalRoot
            }
        }

        try? await Task.sleep(for: .milliseconds(120))

        let windowSize = activeWindow.bounds.size
        let isRegularPad = activeWindow.traitCollection.horizontalSizeClass == .regular && windowSize.width >= 700
        let minFormWidth: CGFloat = isRegularPad ? 480 : min(300, windowSize.width - 32)
        let minFormHeight: CGFloat = isRegularPad ? 400 : min(360, windowSize.height * 0.5)
        let minPageWidth: CGFloat = isRegularPad ? 540 : min(300, windowSize.width - 32)
        let minPageHeight: CGFloat = isRegularPad ? 500 : min(440, windowSize.height * 0.6)
        let prefix = ProcessInfo.processInfo.environment["REM_SHEET_SCREENSHOT_PREFIX"] ?? "sheet"

        func waitForPresented(timeoutMs: Int = 3000) async -> UIViewController? {
            let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
            while Date() < deadline {
                if let presented = controller.presentedViewController,
                   !presented.isBeingPresented,
                   presented.view.bounds.width > 0,
                   presented.view.bounds.height > 0 {
                    return presented
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return controller.presentedViewController
        }

        func waitForDismissed(timeoutMs: Int = 3000) async {
            let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
            while Date() < deadline {
                if controller.presentedViewController == nil {
                    return
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }

        func captureWindow() -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: activeWindow.bounds.size, format: format)
            return renderer.image { ctx in
                let drew = activeWindow.drawHierarchy(in: activeWindow.bounds, afterScreenUpdates: true)
                if !drew {
                    activeWindow.layer.render(in: ctx.cgContext)
                }
            }
        }

        func findFirstTextField(in view: UIView) -> UITextField? {
            if let tf = view as? UITextField { return tf }
            for sub in view.subviews {
                if let found = findFirstTextField(in: sub) { return found }
            }
            return nil
        }

        func assertSheet(
            label: String,
            filename: String,
            minWidth: CGFloat,
            minHeight: CGFloat,
            present: () -> Void,
            verify: ((UIViewController) -> Void)? = nil,
            dismiss: () -> Void
        ) async throws {
            present()
            let maybePresented = await waitForPresented()
            let presented = try XCTUnwrap(maybePresented, "\(label): sheet did not present")
            try? await Task.sleep(for: .milliseconds(120))
            activeWindow.layoutIfNeeded()
            presented.view.layoutIfNeeded()

            let size = presented.view.bounds.size
            print("[SheetSizing] \(prefix) \(label): presented=\(Int(size.width))x\(Int(size.height)) window=\(Int(windowSize.width))x\(Int(windowSize.height))")
            XCTAssertGreaterThanOrEqual(
                size.width,
                minWidth,
                "\(label) collapsed horizontally to \(size.width)pt (expected >= \(minWidth)pt on \(windowSize))"
            )
            XCTAssertGreaterThanOrEqual(
                size.height,
                minHeight,
                "\(label) collapsed vertically to \(size.height)pt (expected >= \(minHeight)pt on \(windowSize))"
            )
            verify?(presented)
            let snapshot = captureWindow()
            exportScreenshotIfConfigured(snapshot, filename: "\(prefix)-\(filename)")

            dismiss()
            await waitForDismissed()
            try? await Task.sleep(for: .milliseconds(150))
        }

        // 1. NewDeckSheet over empty TodayView ("No decks yet" -> "Create first deck")
        try await assertSheet(
            label: "NewDeckSheet",
            filename: "new-deck-sheet.png",
            minWidth: minFormWidth,
            minHeight: minFormHeight,
            present: { appState.showNewDeckSheet = true },
            verify: { presented in
                if let tf = findFirstTextField(in: presented.view) {
                    XCTAssertGreaterThanOrEqual(
                        tf.bounds.width,
                        isRegularPad ? 300 : 180,
                        "NewDeckSheet deck name TextField was too narrow: \(tf.bounds.width)pt"
                    )
                }
            },
            dismiss: { appState.showNewDeckSheet = false }
        )

        // End-to-end deck creation + card seed for remaining sheets
        let createdDeck = await appState.createDeck(name: "Spanish::Verbs", icon: "🇪🇸")
        let deck = try XCTUnwrap(createdDeck, "Creating deck end-to-end should succeed")
        XCTAssertTrue(appState.decks.contains { $0.id == deck.id && $0.name == "Spanish::Verbs" })
        appState.toastMessage = nil
        _ = try await store.createCard(
            deckId: deck.id,
            front: "What is **hablar** in English?",
            back: "To speak",
            tags: ["spanish", "verbs"],
            nowMs: RemStore.nowMs()
        )
        await appState.refreshAll()

        // 2. DeckOptionsSheet
        try await assertSheet(
            label: "DeckOptionsSheet",
            filename: "deck-options-sheet.png",
            minWidth: minFormWidth,
            minHeight: minFormHeight,
            present: { appState.editingDeckRequest = DeckEditRequest(deckId: deck.id, onDeleted: nil) },
            dismiss: { appState.editingDeckRequest = nil }
        )

        // 3. CustomStudySheet
        try await assertSheet(
            label: "CustomStudySheet",
            filename: "custom-study-sheet.png",
            minWidth: minFormWidth,
            minHeight: minFormHeight,
            present: { driver.showCustomStudy = true },
            dismiss: { driver.showCustomStudy = false }
        )

        // 4. PremiumPaywallSheet
        try await assertSheet(
            label: "PremiumPaywallSheet",
            filename: "premium-paywall-sheet.png",
            minWidth: minFormWidth,
            minHeight: minFormHeight,
            present: { driver.showPaywall = true },
            dismiss: { driver.showPaywall = false }
        )

        // 5. QuickCaptureSheet (.presentationSizing(.page))
        try await assertSheet(
            label: "QuickCaptureSheet",
            filename: "quick-capture-sheet.png",
            minWidth: minPageWidth,
            minHeight: minPageHeight,
            present: { appState.openQuickCapture(deckId: deck.id) },
            dismiss: { appState.captureRequest = nil }
        )
    }

    func testStudyGradingMultipleCardsWithPreexistingUuidDailyStatsRow() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rem-ios-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("collection.sqlite3").path
        let store = try RemStore(dbPath: dbPath, credentialStore: InMemoryCredentialStore())

        let now = RemStore.nowMs()
        let deck = try await store.createDeck(name: "Medicine::Cardiology", color: "#d64545", nowMs: now - 1000)
        for i in 1...3 {
            _ = try await store.createCard(
                deckId: deck.id,
                front: "Cardiology question #\(i)",
                back: "Cardiology answer #\(i)",
                tags: ["cardiology"],
                nowMs: now - Int64(100 * i)
            )
        }

        // Seed a UUID-keyed daily_stats row for today (not "{deck_id}:{day}") to mirror
        // seeded/migrated collections that previously triggered UNIQUE(deck_id, day) failures.
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        let todayKey = formatter.string(from: Date(timeIntervalSince1970: Double(now) / 1000.0))

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let seedSql = "INSERT INTO daily_stats(id, deck_id, day, new_introduced, reviews_done) VALUES ('\(UUID().uuidString)', '\(deck.id)', '\(todayKey)', 2, 2);"
        XCTAssertEqual(sqlite3_exec(db, seedSql, nil, nil, nil), SQLITE_OK)

        let session = try await store.startStudy(deckId: deck.id, nowMs: now)
        for step in 0..<3 {
            let t = now + Int64(step * 100)
            let revealed = try await store.studyReveal(session: session, nowMs: t)
            XCTAssertTrue(revealed.revealed)
            let outcome = try await store.studyGrade(session: session, grade: .easy, nowMs: t + 10)
            XCTAssertNil(outcome.conflictCardId)
            XCTAssertEqual(outcome.view.reviewed, UInt32(step + 1))
        }

        func readDailyStats() -> (Int32, Int32) {
            var stmt: OpaquePointer?
            let query = "SELECT new_introduced, reviews_done FROM daily_stats WHERE deck_id = '\(deck.id)' AND day = '\(todayKey)';"
            XCTAssertEqual(sqlite3_prepare_v2(db, query, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
            return (sqlite3_column_int(stmt, 0), sqlite3_column_int(stmt, 1))
        }

        let afterGrading = readDailyStats()
        XCTAssertEqual(afterGrading.0, 5)
        XCTAssertEqual(afterGrading.1, 2)

        // Undoing the last grade must also decrement the UUID-keyed row.
        let undone = try await store.studyUndoLastGrade(session: session, nowMs: now + 500)
        XCTAssertEqual(undone.reviewed, 2)
        let afterUndo = readDailyStats()
        XCTAssertEqual(afterUndo.0, 4)
        XCTAssertEqual(afterUndo.1, 2)
    }

    @MainActor
    func testReviewScreenToastAppearsAboveBottomDock() async throws {
        let (_, store) = try makeTempStore()

        let now = RemStore.nowMs()
        let deck = try await store.createDeck(name: "Medicine::Cardiology", color: "#d64545", nowMs: now - 100)
        _ = try await store.createCard(
            deckId: deck.id,
            front: "Frank–Starling Law: How does increased preload affect stroke volume?",
            back: "Greater venous return stretches cardiac myocytes toward optimal sarcomere overlap.",
            tags: ["cardiology", "physiology"],
            nowMs: now - 50
        )

        let appState = AppState(store: store)
        await appState.refreshAll()
        appState.toastMessage = "Restored previous card"

        let renderSize = CGSize(width: 960, height: 680)
        let image = await renderWithHostingController(
            ReviewScreen(appState: appState, deckId: deck.id),
            size: renderSize,
            interfaceStyle: .light,
            settleMs: 350
        )
        _ = try inspectRenderedImage(image, expectedSize: renderSize, label: "ReviewScreen(toast-above-dock)")
        exportScreenshotIfConfigured(image, filename: "review-toast-above-dock.png")

        // Verify the dark toast pill (#171614) renders cleanly above the bottom dock (height ~83pt)
        // and does NOT cover the bottom dock button band (bottom 78pt).
        let cgImage = try XCTUnwrap(image.cgImage)
        let scale = Int(image.scale.rounded())
        let pxWidth = cgImage.width
        let pxHeight = cgImage.height
        let bytesPerRow = pxWidth * 4
        var rgba = [UInt8](repeating: 0, count: pxHeight * bytesPerRow)
        let ctx = try XCTUnwrap(CGContext(
            data: &rgba,
            width: pxWidth,
            height: pxHeight,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: pxWidth, height: pxHeight))

        func darkToastPixelCount(yPtRange: Range<Int>) -> Int {
            let xStart = max(0, (Int(renderSize.width) / 2 - 120) * scale)
            let xEnd = min(pxWidth, (Int(renderSize.width) / 2 + 120) * scale)
            let yStart = max(0, yPtRange.lowerBound * scale)
            let yEnd = min(pxHeight, yPtRange.upperBound * scale)
            var count = 0
            for y in yStart..<yEnd {
                let rowOffset = y * bytesPerRow
                for x in xStart..<xEnd {
                    let i = rowOffset + x * 4
                    if rgba[i] < 45 && rgba[i + 1] < 45 && rgba[i + 2] < 45 {
                        count += 1
                    }
                }
            }
            return count
        }

        let heightPt = Int(renderSize.height)
        let darkPixelsAboveDock = darkToastPixelCount(yPtRange: (heightPt - 155)..<(heightPt - 88))
        let darkPixelsOnBottomDock = darkToastPixelCount(yPtRange: (heightPt - 76)..<(heightPt - 12))

        XCTAssertGreaterThan(
            darkPixelsAboveDock,
            200,
            "Expected dark toast pill to appear cleanly above ReviewScreen's bottom dock"
        )
        XCTAssertEqual(
            darkPixelsOnBottomDock,
            0,
            "Toast pill must not overlap ReviewScreen's bottom dock buttons"
        )
    }

    // MARK: - PR #313 Adversarial-Review Regression Tests

    @MainActor
    func testDeepLinkClearsGlobalSearchAndQueuesBehindActiveModals() async throws {
        let (_, store) = try makeTempStore()
        let now = RemStore.nowMs()
        let deck = try await store.createDeck(name: "Systems", color: "#5a47e8", nowMs: now)
        _ = try await store.createCard(deckId: deck.id, front: "Q", back: "A", tags: [], nowMs: now + 1)

        let appState = AppState(store: store)
        await appState.refreshAll()

        // 1. rem://today clears globalSearchText and returns selectedTab to .today.
        appState.selectedTab = .search
        appState.globalSearchText = "raft"
        XCTAssertTrue(appState.handleDeepLink(RemDeepLink.todayURL))
        XCTAssertEqual(appState.globalSearchText, "")
        XCTAssertEqual(appState.selectedTab, .today)

        // 2. rem://review while QuickCaptureSheet is active queues pendingDeepLink instead of colliding.
        appState.openQuickCapture(deckId: deck.id)
        XCTAssertNotNil(appState.captureRequest)
        XCTAssertTrue(appState.handleDeepLink(RemDeepLink.reviewURL(deckId: deck.id)))
        XCTAssertNil(appState.studyLaunch)
        XCTAssertEqual(appState.pendingDeepLink, .review(deckId: deck.id))

        // Dismissing QuickCaptureSheet flushes the queued deep link.
        appState.captureRequest = nil
        appState.handleRootModalDismissed()
        XCTAssertNil(appState.pendingDeepLink)
        XCTAssertEqual(appState.studyLaunch?.deckId, deck.id)
        appState.studyLaunch = nil

        // 3. rem://review while pendingBackupImport alert or child modal is active also queues safely.
        let backupPreview = BackupPreviewDto(added: ["Other"], replaced: ["Systems"], totalCards: 1)
        appState.pendingBackupImport = PendingBackupImport(json: "{}", preview: backupPreview)
        XCTAssertTrue(appState.handleDeepLink(RemDeepLink.reviewURL(deckId: deck.id)))
        XCTAssertNil(appState.studyLaunch)
        XCTAssertEqual(appState.pendingDeepLink, .review(deckId: deck.id))

        appState.cancelPendingBackupImport()
        XCTAssertNil(appState.pendingDeepLink)
        XCTAssertEqual(appState.studyLaunch?.deckId, deck.id)
        appState.studyLaunch = nil

        appState.beginChildModalPresentation()
        XCTAssertTrue(appState.handleDeepLink(RemDeepLink.reviewURL(deckId: deck.id)))
        XCTAssertNil(appState.studyLaunch)
        XCTAssertEqual(appState.pendingDeepLink, .review(deckId: deck.id))
        appState.endChildModalPresentation()
        XCTAssertEqual(appState.studyLaunch?.deckId, deck.id)
    }

    @MainActor
    func testIncomingApkgGuardsConcurrentImportInboxCleanupModalBlockingAndTempSweep() async throws {
        let (dir, store) = try makeTempStore()
        let now: Int64 = 1_764_600_000_000
        let archiveBytes = try Self.buildRichApkgData(nowMs: now)

        // Simulate an iOS Documents/Inbox copy.
        let docsDir = try XCTUnwrap(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
        let inboxDir = docsDir.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)
        let inboxFile = inboxDir.appendingPathComponent("concurrent-\(UUID().uuidString).apkg")
        try archiveBytes.write(to: inboxFile)
        addTeardownBlock { try? FileManager.default.removeItem(at: inboxFile) }

        let appState = AppState(store: store)
        await appState.refreshAll()

        // 1. When an import is already running, handleIncomingFileURL must NOT dismiss sheets or delete Inbox file.
        appState.isImportingApkg = true
        appState.showNewDeckSheet = true
        appState.activeImportPicker = .backup
        let concurrentResult = await appState.handleIncomingFileURL(inboxFile)
        XCTAssertFalse(concurrentResult)
        XCTAssertTrue(FileManager.default.fileExists(atPath: inboxFile.path))
        XCTAssertTrue(appState.showNewDeckSheet)
        XCTAssertEqual(appState.activeImportPicker, .backup)
        XCTAssertEqual(appState.queuedIncomingFileURL, inboxFile)
        XCTAssertNotNil(appState.toastMessage)

        appState.isImportingApkg = false
        appState.queuedIncomingFileURL = nil
        appState.showNewDeckSheet = false
        appState.activeImportPicker = nil

        // 2. pendingBackupImport and activeImportPicker block root alert presentation.
        let backupPreview = BackupPreviewDto(added: [], replaced: ["Deck"], totalCards: 1)
        appState.pendingBackupImport = PendingBackupImport(json: "{}", preview: backupPreview)
        XCTAssertTrue(appState.isRootAlertBlockedByModal)
        appState.pendingBackupImport = nil

        // 3. With root container mounted and activeImportPicker open, incoming file queues until onDismiss.
        appState.isRootContainerMounted = true
        appState.activeImportPicker = .apkg
        let handled = await appState.handleIncomingFileURL(inboxFile)
        XCTAssertTrue(handled)
        XCTAssertNil(appState.activeImportPicker)
        XCTAssertNil(appState.pendingApkgImport)
        XCTAssertNotNil(appState.queuedApkgImport)
        XCTAssertFalse(FileManager.default.fileExists(atPath: inboxFile.path))

        appState.handleRootModalDismissed()
        XCTAssertNil(appState.queuedApkgImport)
        XCTAssertNotNil(appState.pendingApkgImport)
        appState.cancelPendingApkgImport()

        // 4. sweepStaleImportTempFiles removes rem-import-* and rem-backup-export-* while keeping other files.
        let tempTestDir = dir.appendingPathComponent("sweep-tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: tempTestDir, withIntermediateDirectories: true)
        let staleApkg = tempTestDir.appendingPathComponent("rem-import-\(UUID().uuidString).apkg")
        let staleExportDir = tempTestDir.appendingPathComponent("rem-backup-export-\(UUID().uuidString)", isDirectory: true)
        let unrelated = tempTestDir.appendingPathComponent("keep-me.txt")
        try Data("x".utf8).write(to: staleApkg)
        try FileManager.default.createDirectory(at: staleExportDir, withIntermediateDirectories: true)
        try Data("y".utf8).write(to: unrelated)

        let removed = AppState.sweepStaleImportTempFiles(in: tempTestDir)
        XCTAssertEqual(removed, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleApkg.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleExportDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }

    @MainActor
    func testQuickCaptureSheetRendersCleanlyAtOscillationBoundaryHeight() async throws {
        let (_, store) = try makeTempStore()
        let now = RemStore.nowMs()
        let deck = try await store.createDeck(name: "Algorithms", color: "#5a47e8", nowMs: now)
        let appState = AppState(store: store)
        await appState.refreshAll()
        appState.toastMessage = "Validation notice"

        // 720x638 sits directly inside the old 636-639pt regular-width layout oscillation band.
        let boundarySize = CGSize(width: 720, height: 638)
        let img = await renderWithHostingController(
            QuickCaptureSheet(appState: appState, initialDeckId: deck.id, editingCard: nil, onSaved: nil),
            size: boundarySize,
            interfaceStyle: .light,
            settleMs: 250
        )
        _ = try inspectRenderedImage(img, expectedSize: boundarySize, label: "QuickCaptureSheet(720x638)")
    }

    func testWidgetSnapshotTopSixDecksAndSemanticReloadThrottling() async throws {
        let (dir, store) = try makeTempStore()
        let container = RemSharedContainer(rootDirectory: dir.appendingPathComponent("shared", isDirectory: true))
        let nowMs: Int64 = 1_764_300_000_000
        let baseDate = Date(timeIntervalSince1970: TimeInterval(nowMs) / 1000.0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        var deckIds: [String] = []
        for idx in 1...8 {
            let deck = try await store.createDeck(name: "Deck \(idx)", color: "#5a47e8", nowMs: nowMs + Int64(idx))
            deckIds.append(deck.id)
            _ = try await store.createCard(
                deckId: deck.id,
                front: "Q \(idx)",
                back: "A \(idx)",
                tags: [],
                nowMs: nowMs + Int64(10 + idx)
            )
        }

        let summary = try await store.getTodaySummary(nowMs: nowMs + 100)
        let decks = try await store.listDecks()

        // 1. First publish writes up to 6 topDecks (Large 5 / ExtraLarge 6) and reports semantic change.
        let firstChanged = await store.publishSharedSnapshots(
            summary: summary,
            decks: decks,
            defaultDeckId: deckIds.first,
            container: container,
            now: baseDate,
            calendar: calendar,
            reloadWidgets: false
        )
        XCTAssertTrue(firstChanged)
        let snap1 = try XCTUnwrap(WidgetSnapshotStore.read(from: container))
        XCTAssertEqual(snap1.topDecks.count, 6)
        XCTAssertEqual(snap1.totalDecks, 8)

        // 2. Identical semantic snapshot 30s later is throttled (returns false, avoids budget drain).
        let secondChanged = await store.publishSharedSnapshots(
            summary: summary,
            decks: decks,
            defaultDeckId: deckIds.first,
            container: container,
            now: baseDate.addingTimeInterval(30),
            calendar: calendar,
            reloadWidgets: false
        )
        XCTAssertFalse(secondChanged)

        // 3. Semantic change (new card graded or calendar day rolled) triggers reload again.
        let nextDayChanged = await store.publishSharedSnapshots(
            summary: summary,
            decks: decks,
            defaultDeckId: deckIds.first,
            container: container,
            now: baseDate.addingTimeInterval(24 * 3600),
            calendar: calendar,
            reloadWidgets: false
        )
        XCTAssertTrue(nextDayChanged)
    }

    @MainActor
    func testShareCaptureIngestionFailsOnMissingAttachmentSweepsAssetsAndDedupesRetries() async throws {
        let (dir, store) = try makeTempStore()
        let container = RemSharedContainer(rootDirectory: dir.appendingPathComponent("shared", isDirectory: true))
        let nowMs: Int64 = 1_764_400_000_000

        let deck = try await store.createDeck(name: "Systems", color: "#5a47e8", nowMs: nowMs)

        // 1. Enqueue a capture with 2 images, then delete the 2nd sidecar image file to simulate missing attachment.
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let brokenCapture = try ShareCaptureQueue.enqueue(
            front: "Diagram card",
            back: "Explanation",
            deckId: deck.id,
            deckName: deck.name,
            images: [
                ShareImagePayload(data: pngBytes, mimeType: "image/png", altText: "First", placement: .front),
                ShareImagePayload(data: jpegBytes, mimeType: "image/jpeg", altText: "Missing", placement: .back),
            ],
            in: container,
            id: "broken-cap-1",
            nowMs: nowMs + 10
        )
        let missingMediaURL = try XCTUnwrap(ShareCaptureQueue.mediaURL(for: brokenCapture.attachments[1], in: container))
        try FileManager.default.removeItem(at: missingMediaURL)

        let appState = AppState(store: store)
        let failedResult = await appState.ingestPendingShareCaptures(from: container, refreshIfChanged: false)
        XCTAssertEqual(failedResult.ingestedCaptures, 0)
        XCTAssertEqual(failedResult.createdCards, 0)
        XCTAssertEqual(failedResult.failedCaptures, 1)
        XCTAssertTrue(
            appState.toastMessage?.contains("Could not import 1 shared capture") == true,
            "Expected failure toast, got: \(appState.toastMessage ?? "nil")"
        )
        // First uploaded asset must have been swept when the 2nd attachment threw!
        let storageAfterFailure = try await store.getStorageSummary()
        XCTAssertEqual(storageAfterFailure.assetCount, 0)
        let cardsAfterFailure = try await store.listCards(deckId: deck.id)
        XCTAssertTrue(cardsAfterFailure.isEmpty)

        // Failing capture must be quarantined into failed/ so it does not loop on next foreground.
        XCTAssertTrue(ShareCaptureQueue.listPending(in: container).isEmpty)
        let failedNames = try FileManager.default.contentsOfDirectory(
            at: container.failedCapturesDirectory,
            includingPropertiesForKeys: nil
        ).map(\.lastPathComponent)
        XCTAssertTrue(failedNames.contains("broken-cap-1.json"))
        XCTAssertTrue(failedNames.contains("broken-cap-1.error.txt"))

        // 2. Retry deduplication: ingest cap-dedupe-1, then re-enqueue the exact same ID (simulating crash before remove)
        // and reopen a fresh RemStore on the same SQLite DB -> must NOT create a duplicate card!
        try ShareCaptureQueue.enqueue(
            front: "Unique shared note",
            back: "Should only exist once",
            deckId: deck.id,
            deckName: deck.name,
            in: container,
            id: "cap-dedupe-1",
            nowMs: nowMs + 20
        )
        let firstIngest = try await store.ingestPendingShareCaptures(from: container, nowMs: nowMs + 30)
        XCTAssertEqual(firstIngest.createdCards, 1)
        XCTAssertEqual(firstIngest.failedCaptures, 0)

        try ShareCaptureQueue.enqueue(
            front: "Unique shared note",
            back: "Should only exist once",
            deckId: deck.id,
            deckName: deck.name,
            in: container,
            id: "cap-dedupe-1",
            nowMs: nowMs + 20
        )
        let dbPath = dir.appendingPathComponent("collection.sqlite3").path
        let reopenedStore = try RemStore(dbPath: dbPath, credentialStore: InMemoryCredentialStore())
        let retryIngest = try await reopenedStore.ingestPendingShareCaptures(from: container, nowMs: nowMs + 40)
        XCTAssertEqual(retryIngest.createdCards, 0)
        XCTAssertEqual(retryIngest.failedCaptures, 0)
        XCTAssertTrue(ShareCaptureQueue.listPending(in: container).isEmpty)
        let finalCards = try await reopenedStore.listCards(deckId: deck.id)
        XCTAssertEqual(finalCards.count, 1)
    }

    @MainActor
    func testBackgroundWidgetRefreshGlobalShortcutsAndAdaptiveTransitions() async throws {
        let (_, store) = try makeTempStore()
        let now = RemStore.nowMs()
        let deck = try await store.createDeck(name: "Languages::Japanese", color: "#1e9b5e", nowMs: now)
        _ = try await store.createCard(deckId: deck.id, front: "日本語", back: "Japanese", tags: [], nowMs: now + 1)

        let appState = AppState(store: store)
        await appState.refreshAll()

        // 1. Background widget snapshot refresh completes cleanly with UIBackgroundTask wrapping.
        await appState.refreshWidgetSnapshotInBackground()

        // 2. Global keyboard shortcuts are gated on import pickers, import/account alerts, and child modals.
        XCTAssertTrue(appState.canTriggerGlobalShortcuts)

        appState.activeImportPicker = .apkg
        XCTAssertFalse(appState.canTriggerGlobalShortcuts)
        appState.activeImportPicker = nil
        XCTAssertTrue(appState.canTriggerGlobalShortcuts)

        let backupPreview = BackupPreviewDto(added: [], replaced: ["Languages::Japanese"], totalCards: 1)
        appState.pendingBackupImport = PendingBackupImport(json: "{}", preview: backupPreview)
        XCTAssertFalse(appState.canTriggerGlobalShortcuts)
        appState.pendingBackupImport = nil
        XCTAssertTrue(appState.canTriggerGlobalShortcuts)

        appState.pendingAccountSwitch = PendingAccountSwitch(
            serverUrl: "https://example.com",
            code: "",
            pkceVerifier: "",
            boundServerUrl: "https://example.com",
            boundAccountId: "a",
            incomingAccountId: "b"
        )
        XCTAssertFalse(appState.canTriggerGlobalShortcuts)
        appState.dismissPendingAccountSwitch()
        XCTAssertTrue(appState.canTriggerGlobalShortcuts)

        appState.beginChildModalPresentation()
        XCTAssertFalse(appState.canTriggerGlobalShortcuts)
        appState.endChildModalPresentation()
        XCTAssertTrue(appState.canTriggerGlobalShortcuts)

        // 2b. Settings sheet presentation blocks global shortcuts, root alerts, and deep-link reviews,
        // while preserving the active tab.
        appState.selectedTab = .stats
        appState.openSettings()
        XCTAssertTrue(appState.showSettingsSheet)
        XCTAssertEqual(appState.selectedTab, .stats)
        XCTAssertFalse(appState.canTriggerGlobalShortcuts)
        XCTAssertTrue(appState.isRootAlertBlockedByModal)
        XCTAssertTrue(appState.hasActiveModalBlockingDeepLinkReview)
        appState.showSettingsSheet = false
        XCTAssertTrue(appState.canTriggerGlobalShortcuts)
        XCTAssertEqual(appState.selectedTab, .stats)

        // 3. Compact <-> Regular size-class transitions preserve active tab and valid deck path.
        appState.selectedTab = .decks
        appState.compactDecksNavPath = [deck.id]
        appState.activeDeckId = deck.id
        appState.syncForRegularWidth()
        XCTAssertEqual(appState.selectedTab, .decks)
        XCTAssertEqual(appState.compactDecksNavPath, [deck.id])
        XCTAssertEqual(appState.activeDeckId, deck.id)

        appState.syncForCompactWidth()
        XCTAssertEqual(appState.selectedTab, .decks)
        XCTAssertEqual(appState.compactDecksNavPath, [deck.id])
        XCTAssertEqual(appState.activeDeckId, deck.id)

        // 4. Stale deleted deck IDs are pruned without switching away from the active tab.
        appState.selectedTab = .stats
        appState.compactDecksNavPath = [deck.id, "deleted-deck-id"]
        appState.activeDeckId = "deleted-deck-id"
        appState.syncForRegularWidth()
        XCTAssertEqual(appState.selectedTab, .stats)
        XCTAssertEqual(appState.compactDecksNavPath, [deck.id])
        XCTAssertNil(appState.activeDeckId)
    }

    @MainActor
    func testStatsForecastCalendarDayMatchingBackupExportTempSubdirAndSearchNavGuard() async throws {
        // 1. StatsView.makeForecastPoints compares entry.day against today's local ISO date (not index == 0).
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let todayDate = calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 10))!
        let entries = [
            ForecastDayDto(day: "2026-11-28", timestampMs: 0, count: 2),
            ForecastDayDto(day: "2026-11-29", timestampMs: 0, count: 5),
            ForecastDayDto(day: "2026-11-30", timestampMs: 0, count: 3),
        ]
        let points = StatsView.makeForecastPoints(from: entries, now: todayDate, calendar: calendar)
        XCTAssertEqual(points.count, 3)
        XCTAssertFalse(points[0].isToday)
        XCTAssertNotEqual(points[0].label, "Today")
        XCTAssertTrue(points[1].isToday)
        XCTAssertEqual(points[1].label, "Today")
        XCTAssertFalse(points[2].isToday)
        XCTAssertNotEqual(points[2].label, "Today")

        // 2. Backup export writes off MainActor into unique temp subdirectories and respects isExportingBackup guard.
        let (_, store) = try makeTempStore()
        _ = try await store.createDeck(name: "ExportDeck", color: "#5a47e8", nowMs: RemStore.nowMs())
        let appState = AppState(store: store)
        await appState.refreshAll()

        let rawUrl1 = await appState.exportBackupFile()
        let rawUrl2 = await appState.exportBackupFile()
        let url1 = try XCTUnwrap(rawUrl1)
        let url2 = try XCTUnwrap(rawUrl2)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url1.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: url2.deletingLastPathComponent())
        }
        XCTAssertFalse(appState.isExportingBackup)
        XCTAssertNotEqual(url1.deletingLastPathComponent(), url2.deletingLastPathComponent())
        XCTAssertTrue(url1.lastPathComponent.hasPrefix("rem-backup-"))
        XCTAssertTrue(url1.lastPathComponent.hasSuffix(".json"))
        let exportedJson = try String(contentsOf: url1, encoding: .utf8)
        XCTAssertTrue(exportedJson.contains("ExportDeck"))

        appState.isExportingBackup = true
        let blockedExport = await appState.exportBackupFile()
        XCTAssertNil(blockedExport)
        appState.isExportingBackup = false

        // 3. SearchView guards tab-return autofocus when a deck detail is pushed on navPath.
        XCTAssertTrue(SearchView.shouldAutoFocusOnTabReturn(navPathIsEmpty: true))
        XCTAssertFalse(SearchView.shouldAutoFocusOnTabReturn(navPathIsEmpty: false))
    }

    // MARK: - Adaptive 3-Viewport Matrix & Layout-Invariant Guardrails

    @MainActor
    func testRenderWithHostingControllerAppliesExplicitAndInferredSizeClasses() async throws {
        // Verify both UIKit traitOverrides and SwiftUI @Environment size classes honor explicit
        // viewport traits regardless of whether tests execute on iPhone, iPhone Duo, or iPad.
        for viewport in RenderViewport.adaptiveMatrix {
            let probe = SizeClassProbeState()
            _ = try await renderAndInspectWithHostingController(
                SizeClassProbeView(state: probe),
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 120
            ) { context, image in
                _ = try self.inspectRenderedImage(
                    image,
                    expectedSize: viewport.size,
                    label: "SizeClassProbe(\(viewport.name))"
                )
                XCTAssertEqual(
                    context.rootView.traitCollection.horizontalSizeClass,
                    viewport.horizontalSizeClass,
                    "\(viewport.name): UIKit horizontalSizeClass mismatch"
                )
                XCTAssertEqual(
                    context.rootView.traitCollection.verticalSizeClass,
                    viewport.verticalSizeClass,
                    "\(viewport.name): UIKit verticalSizeClass mismatch"
                )
                XCTAssertEqual(
                    probe.horizontal,
                    Self.swiftUISizeClass(viewport.horizontalSizeClass),
                    "\(viewport.name): SwiftUI horizontalSizeClass mismatch"
                )
                XCTAssertEqual(
                    probe.vertical,
                    Self.swiftUISizeClass(viewport.verticalSizeClass),
                    "\(viewport.name): SwiftUI verticalSizeClass mismatch"
                )
            }
        }

        // Verify inferred defaults when callers omit explicit size classes.
        let inferredRegularProbe = SizeClassProbeState()
        _ = try await renderAndInspectWithHostingController(
            SizeClassProbeView(state: inferredRegularProbe),
            size: CGSize(width: 951, height: 669),
            interfaceStyle: .light,
            settleMs: 100
        ) { context, _ in
            XCTAssertEqual(context.rootView.traitCollection.horizontalSizeClass, .regular)
            XCTAssertEqual(context.rootView.traitCollection.verticalSizeClass, .compact)
            XCTAssertEqual(inferredRegularProbe.horizontal, .regular)
            XCTAssertEqual(inferredRegularProbe.vertical, .compact)
        }

        let inferredCompactProbe = SizeClassProbeState()
        _ = try await renderAndInspectWithHostingController(
            SizeClassProbeView(state: inferredCompactProbe),
            size: CGSize(width: 393, height: 852),
            interfaceStyle: .light,
            settleMs: 100
        ) { context, _ in
            XCTAssertEqual(context.rootView.traitCollection.horizontalSizeClass, .compact)
            XCTAssertEqual(context.rootView.traitCollection.verticalSizeClass, .regular)
            XCTAssertEqual(inferredCompactProbe.horizontal, .compact)
            XCTAssertEqual(inferredCompactProbe.vertical, .regular)
        }
    }

    @MainActor
    func testAdaptiveThreeViewportMatrixInLightAndDarkModes() async throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = RemStore.nowMs()
        let deckA = try await store.createDeck(name: "Systems::Distributed", color: "#5a47e8", nowMs: now - 200)
        let deckB = try await store.createDeck(name: "Medicine::Cardiology", color: "#d64545", nowMs: now - 150)
        _ = try await store.createCard(
            deckId: deckA.id,
            front: "What does Raft require for leader election safety?",
            back: "A candidate's log must be at least as up-to-date as any majority quorum.",
            tags: ["raft", "consensus"],
            nowMs: now - 100
        )
        _ = try await store.createCard(
            deckId: deckB.id,
            front: "What drives the Frank–Starling mechanism?",
            back: "Increased end-diastolic volume stretches sarcomeres toward optimal overlap.",
            tags: ["cardiology"],
            nowMs: now - 50
        )

        let appState = AppState(store: store)
        await appState.refreshAll()
        appState.selectedTab = .today

        for viewport in RenderViewport.adaptiveMatrix {
            let lightImg = try await renderAndInspectWithHostingController(
                RootTabView(appState: appState),
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 240
            ) { context, _ in
                let inspector = context.inspector
                let tabBars = inspector.views(ofType: UITabBar.self)
                let tabControllers = context.allViewControllers().compactMap { $0 as? UITabBarController }
                for tabController in tabControllers {
                    XCTAssertEqual(
                        tabController.tabs.count,
                        4,
                        "\(viewport.name): RootTabView must strictly expose 4 static tabs (Today, Decks, Stats, Search)"
                    )
                    let items = tabController.tabBar.items ?? []
                    XCTAssertLessThanOrEqual(
                        items.count,
                        4,
                        "\(viewport.name): UITabBar must never overflow past 4 tabs"
                    )
                    XCTAssertFalse(
                        items.contains { ($0.title ?? "").localizedCaseInsensitiveContains("More") },
                        "\(viewport.name): RootTabView must never trigger a More overflow tab"
                    )
                }
                if viewport.horizontalSizeClass == .compact {
                    XCTAssertFalse(
                        tabBars.isEmpty,
                        "\(viewport.name): compact RootTabView should render bottom UITabBar"
                    )
                } else if UIDevice.current.userInterfaceIdiom == .pad {
                    let visibleBottomTabBars = tabBars.filter { tabBar in
                        !tabBar.isHidden
                            && tabBar.alpha > 0.01
                            && inspector.frameInRoot(of: tabBar).minY > viewport.size.height * 0.65
                    }
                    XCTAssertTrue(
                        visibleBottomTabBars.isEmpty,
                        "\(viewport.name): regular RootTabView on iPad should use top floating tab bar rather than a bottom UITabBar"
                    )
                }
            }
            let darkImg = await renderWithHostingController(
                RootTabView(appState: appState),
                viewport: viewport,
                interfaceStyle: .dark,
                settleMs: 240
            )
            let lightLum = try inspectRenderedImage(
                lightImg,
                expectedSize: viewport.size,
                label: "RootTabView(\(viewport.name),light)"
            )
            let darkLum = try inspectRenderedImage(
                darkImg,
                expectedSize: viewport.size,
                label: "RootTabView(\(viewport.name),dark)"
            )
            XCTAssertGreaterThan(
                lightLum,
                darkLum + 35,
                "\(viewport.name): expected clear light/dark luminance separation"
            )
            exportScreenshotIfConfigured(lightImg, filename: "matrix-root-\(viewport.name)-light.png")
            exportScreenshotIfConfigured(darkImg, filename: "matrix-root-\(viewport.name)-dark.png")
        }
    }

    @MainActor
    func testSettingsViewSignedOutAndSignedInLayoutInvariants() async throws {
        let (dir, store) = try makeTempStore()
        defer {
            AppState.clearCachedEntitlement()
            try? FileManager.default.removeItem(at: dir)
        }

        let appState = AppState(store: store)
        await appState.refreshAll()

        // 1. Signed-out state across iPhone, Duo (landscape & portrait), and iPad landscape.
        appState.syncStatus = SyncStatusDto(
            mode: .local,
            signedIn: false,
            serverUrl: nil,
            defaultServerUrl: "https://rem-sync.shettyh.fyi",
            accountId: nil,
            email: nil,
            provider: nil,
            pendingOutboxCount: 0,
            lastSeq: 0
        )
        appState.entitlement = nil

        for viewport in RenderViewport.adaptiveMatrix {
            let lightImg = try await renderAndInspectWithHostingController(
                SettingsView(appState: appState),
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 260
            ) { context, image in
                let inspector = context.inspector
                let textBoxes = inspector.recognizedTextBoxes(in: image)

                let appleButtons = inspector.views(ofType: ASAuthorizationAppleIDButton.self)
                let appleButton = try XCTUnwrap(
                    appleButtons.first,
                    "SettingsView(\(viewport.name)): expected Sign in with Apple button"
                )
                let appleFrame = inspector.frameInRoot(of: appleButton)

                let googleText = try XCTUnwrap(
                    inspector.firstTextBox(in: textBoxes, containing: "Continue with Google"),
                    "SettingsView(\(viewport.name)): expected Continue with Google button text"
                )
                let googleFrame = try XCTUnwrap(
                    inspector.enclosingStyledLayerFrame(
                        containing: googleText.frame,
                        minHeight: 36,
                        maxHeight: 68
                    ),
                    "SettingsView(\(viewport.name)): expected enclosing styled layer for Continue with Google button"
                )

                // Both auth buttons must sit cleanly inside horizontal bounds (no clipping).
                XCTAssertGreaterThanOrEqual(appleFrame.minX, 0, "\(viewport.name): Apple button clipped on left")
                XCTAssertLessThanOrEqual(appleFrame.maxX, viewport.size.width, "\(viewport.name): Apple button clipped on right")
                XCTAssertGreaterThanOrEqual(googleFrame.minX, 0, "\(viewport.name): Google button clipped on left")
                XCTAssertLessThanOrEqual(googleFrame.maxX, viewport.size.width, "\(viewport.name): Google button clipped on right")

                // On regular width, auth buttons must be capped (width <= 365pt, catching 720pt regressions).
                if viewport.horizontalSizeClass == .regular {
                    XCTAssertLessThanOrEqual(
                        appleFrame.width,
                        365,
                        "\(viewport.name): Sign in with Apple stretched to \(appleFrame.width)pt (expected <= 365pt)"
                    )
                    XCTAssertLessThanOrEqual(
                        googleFrame.width,
                        365,
                        "\(viewport.name): Continue with Google stretched to \(googleFrame.width)pt (expected <= 365pt)"
                    )
                    XCTAssertGreaterThanOrEqual(appleFrame.width, 200, "\(viewport.name): Apple button collapsed")
                    XCTAssertGreaterThanOrEqual(googleFrame.width, 200, "\(viewport.name): Google button collapsed")
                }

                // Matching button heights (~48pt) and arranged without overlap
                // (side-by-side on regular width, stacked vertically on compact width).
                XCTAssertEqual(
                    appleFrame.height,
                    googleFrame.height,
                    accuracy: 4.0,
                    "\(viewport.name): auth button heights mismatched (apple=\(appleFrame.height), google=\(googleFrame.height))"
                )
                XCTAssertGreaterThanOrEqual(appleFrame.height, 44, "\(viewport.name): Apple button too short")
                if viewport.horizontalSizeClass == .regular {
                    XCTAssertLessThanOrEqual(
                        appleFrame.maxX,
                        googleFrame.minX + 1.0,
                        "\(viewport.name): Apple and Google buttons overlap horizontally"
                    )
                    XCTAssertEqual(
                        appleFrame.midY,
                        googleFrame.midY,
                        accuracy: 4.0,
                        "\(viewport.name): side-by-side Apple and Google buttons should align vertically"
                    )
                } else {
                    XCTAssertLessThanOrEqual(
                        appleFrame.maxY,
                        googleFrame.minY + 1.0,
                        "\(viewport.name): Apple and Google buttons overlap vertically"
                    )
                }
            }

            let darkImg = await renderWithHostingController(
                SettingsView(appState: appState),
                viewport: viewport,
                interfaceStyle: .dark,
                settleMs: 240
            )
            let lightLum = try inspectRenderedImage(
                lightImg,
                expectedSize: viewport.size,
                label: "SettingsView.signedOut(\(viewport.name),light)"
            )
            let darkLum = try inspectRenderedImage(
                darkImg,
                expectedSize: viewport.size,
                label: "SettingsView.signedOut(\(viewport.name),dark)"
            )
            XCTAssertGreaterThan(lightLum, darkLum + 35)
            exportScreenshotIfConfigured(lightImg, filename: "settings-signed-out-\(viewport.name)-light.png")
            exportScreenshotIfConfigured(darkImg, filename: "settings-signed-out-\(viewport.name)-dark.png")
        }

        // 2. Signed-in state (paused/free-trial CTA and active premium) across iPhone, Duo, and iPad.
        appState.syncStatus = SyncStatusDto(
            mode: .cloud,
            signedIn: true,
            serverUrl: "https://rem-sync.shettyh.fyi",
            defaultServerUrl: "https://rem-sync.shettyh.fyi",
            accountId: "usr_settings_layout",
            email: "learner@example.com",
            provider: "apple",
            pendingOutboxCount: 0,
            lastSeq: 12
        )
        appState.entitlement = EntitlementInfoDto(
            state: .none,
            syncEnabled: false,
            provider: nil,
            plan: nil,
            expiresAt: nil,
            cancelAtPeriodEnd: false,
            canStartTrial: true,
            trialDays: 30,
            priceDisplay: "$5/year",
            canSubscribePolar: false,
            canManageBilling: false
        )

        for viewport in RenderViewport.adaptiveMatrix {
            let pausedLight = try await renderAndInspectWithHostingController(
                SettingsView(appState: appState),
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 260
            ) { context, image in
                let inspector = context.inspector
                let textBoxes = inspector.recognizedTextBoxes(in: image)
                let trialText = try XCTUnwrap(
                    inspector.firstTextBox(in: textBoxes) { text in
                        text.localizedCaseInsensitiveContains("Start 30-day free trial")
                    } ?? inspector.firstTextBox(
                        in: inspector.recognizedTextBoxes(in: image, recognitionLevel: .accurate)
                    ) { text in
                        text.localizedCaseInsensitiveContains("Start 30-day free trial")
                    },
                    "SettingsView.signedInPaused(\(viewport.name)): expected 'Start 30-day free trial' CTA button"
                )
                let trialFrame = inspector.enclosingStyledLayerFrame(
                    containing: trialText.frame,
                    minHeight: 36,
                    maxHeight: 72
                ) ?? trialText.frame
                XCTAssertGreaterThanOrEqual(trialFrame.minX, 0)
                XCTAssertLessThanOrEqual(trialFrame.maxX, viewport.size.width)
                if viewport.horizontalSizeClass == .regular {
                    XCTAssertLessThanOrEqual(
                        trialFrame.width,
                        365,
                        "\(viewport.name): signed-in primary CTA stretched to \(trialFrame.width)pt"
                    )
                }
            }
            let pausedDark = await renderWithHostingController(
                SettingsView(appState: appState),
                viewport: viewport,
                interfaceStyle: .dark,
                settleMs: 240
            )
            let lightLum = try inspectRenderedImage(
                pausedLight,
                expectedSize: viewport.size,
                label: "SettingsView.signedInPaused(\(viewport.name),light)"
            )
            let darkLum = try inspectRenderedImage(
                pausedDark,
                expectedSize: viewport.size,
                label: "SettingsView.signedInPaused(\(viewport.name),dark)"
            )
            XCTAssertGreaterThan(lightLum, darkLum + 35)
            exportScreenshotIfConfigured(pausedLight, filename: "settings-signed-in-paused-\(viewport.name)-light.png")
        }

        // Active signed-in Premium state on iPad & iPhone
        appState.entitlement = EntitlementInfoDto(
            state: .active,
            syncEnabled: true,
            provider: "apple",
            plan: "premium_yearly",
            expiresAt: RemStore.nowMs() + 180 * 86_400_000,
            cancelAtPeriodEnd: false,
            canStartTrial: false,
            trialDays: 30,
            priceDisplay: "$5/year",
            canSubscribePolar: false,
            canManageBilling: true
        )
        for viewport in [RenderViewport.iphone, RenderViewport.duoLandscape, RenderViewport.ipadLandscape] {
            let activeLight = await renderWithHostingController(
                SettingsView(appState: appState),
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 240
            )
            let activeDark = await renderWithHostingController(
                SettingsView(appState: appState),
                viewport: viewport,
                interfaceStyle: .dark,
                settleMs: 240
            )
            let lightLum = try inspectRenderedImage(
                activeLight,
                expectedSize: viewport.size,
                label: "SettingsView.signedInActive(\(viewport.name),light)"
            )
            let darkLum = try inspectRenderedImage(
                activeDark,
                expectedSize: viewport.size,
                label: "SettingsView.signedInActive(\(viewport.name),dark)"
            )
            XCTAssertGreaterThan(lightLum, darkLum + 35)
            exportScreenshotIfConfigured(activeLight, filename: "settings-signed-in-active-\(viewport.name)-light.png")
        }
    }

    @MainActor
    func testFirstRunViewBalancedLayoutAcrossIpadAndShortDuo() async throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let appState = AppState(store: store)
        appState.isLoading = false
        appState.hasDismissedOnboarding = false

        let viewports: [RenderViewport] = [
            .ipad13Landscape,
            .ipadLandscape,
            .duoLandscape,
            .duoPortrait,
            .iphone,
        ]

        for viewport in viewports {
            let lightImg = try await renderAndInspectWithHostingController(
                FirstRunView(appState: appState),
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 220
            ) { context, image in
                let inspector = context.inspector
                let textBoxes = inspector.recognizedTextBoxes(in: image)

                let welcomeText = try XCTUnwrap(
                    inspector.firstTextBox(in: textBoxes, containing: "Welcome to rem"),
                    "FirstRunView(\(viewport.name)): missing Welcome headline"
                )
                let startText = try XCTUnwrap(
                    inspector.firstTextBox(in: textBoxes, containing: "Start locally"),
                    "FirstRunView(\(viewport.name)): missing Start locally button"
                )
                let signInText = try XCTUnwrap(
                    inspector.firstTextBox(in: textBoxes, containing: "Sign in to rem"),
                    "FirstRunView(\(viewport.name)): missing Sign in to rem Premium button"
                )

                let startFrame = inspector.enclosingStyledLayerFrame(
                    containing: startText.frame,
                    minHeight: 36,
                    maxHeight: 72
                ) ?? startText.frame
                let signInFrame = inspector.enclosingStyledLayerFrame(
                    containing: signInText.frame,
                    minHeight: 36,
                    maxHeight: 72
                ) ?? signInText.frame

                for (name, frame) in [
                    ("Welcome", welcomeText.frame),
                    ("Start locally", startFrame),
                    ("Sign in", signInFrame),
                ] {
                    XCTAssertGreaterThanOrEqual(frame.minX, 0, "\(viewport.name): \(name) clipped left")
                    XCTAssertLessThanOrEqual(frame.maxX, viewport.size.width, "\(viewport.name): \(name) clipped right")
                    XCTAssertGreaterThanOrEqual(frame.minY, 0, "\(viewport.name): \(name) clipped top")
                    XCTAssertLessThanOrEqual(frame.maxY, viewport.size.height, "\(viewport.name): \(name) clipped bottom")
                }

                XCTAssertLessThan(
                    welcomeText.frame.maxY,
                    startFrame.minY,
                    "\(viewport.name): Welcome title should sit cleanly above action buttons"
                )
                XCTAssertLessThanOrEqual(
                    startFrame.maxY,
                    signInFrame.minY + 1.0,
                    "\(viewport.name): primary and secondary onboarding buttons must not overlap"
                )

                if viewport.horizontalSizeClass == .regular {
                    // Balanced centered column on iPad 13"/11" and unfolded Duo (including 669pt short landscape).
                    XCTAssertLessThanOrEqual(
                        startFrame.width,
                        326,
                        "\(viewport.name): onboarding CTA too wide (\(startFrame.width)pt)"
                    )
                    XCTAssertEqual(
                        startFrame.midX,
                        viewport.size.width / 2.0,
                        accuracy: 24.0,
                        "\(viewport.name): Start locally button should be horizontally centered"
                    )
                    XCTAssertEqual(
                        signInFrame.midX,
                        viewport.size.width / 2.0,
                        accuracy: 24.0,
                        "\(viewport.name): Sign in button should be horizontally centered"
                    )
                }
            }

            let darkImg = await renderWithHostingController(
                FirstRunView(appState: appState),
                viewport: viewport,
                interfaceStyle: .dark,
                settleMs: 220
            )
            let lightLum = try inspectRenderedImage(
                lightImg,
                expectedSize: viewport.size,
                label: "FirstRunView(\(viewport.name),light)"
            )
            let darkLum = try inspectRenderedImage(
                darkImg,
                expectedSize: viewport.size,
                label: "FirstRunView(\(viewport.name),dark)"
            )
            XCTAssertGreaterThan(lightLum, darkLum + 40)
            exportScreenshotIfConfigured(lightImg, filename: "first-run-\(viewport.name)-light.png")
            exportScreenshotIfConfigured(darkImg, filename: "first-run-\(viewport.name)-dark.png")
        }
    }

    @MainActor
    func testDeckDetailInsideNavigationSplitViewLayoutInvariants() async throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = RemStore.nowMs()
        _ = try await store.createDeck(name: "Systems", color: "#5a47e8", nowMs: now - 300)
        let raftDeck = try await store.createDeck(name: "Systems::Distributed::Raft", color: "#5a47e8", nowMs: now - 250)
        _ = try await store.createCard(
            deckId: raftDeck.id,
            front: "Why does Raft require log completeness for leader election?",
            back: "So every committed entry is guaranteed to be present in future leaders.",
            tags: ["raft", "consensus"],
            nowMs: now - 200
        )
        _ = try await store.createCard(
            deckId: raftDeck.id,
            front: "How does a Raft leader commit entries from previous terms?",
            back: "Indirectly by committing an entry from its current term on a majority.",
            tags: ["raft", "safety"],
            nowMs: now - 150
        )
        _ = try await store.createCard(
            deckId: raftDeck.id,
            front: "What triggers a Raft follower to start a new election?",
            back: "Elapsing the randomized election timeout without hearing from a valid leader.",
            tags: ["raft", "liveness"],
            nowMs: now - 100
        )

        let appState = AppState(store: store)
        await appState.refreshAll()
        appState.selectedTab = .decks
        appState.compactDecksNavPath = [raftDeck.id]
        appState.activeDeckId = raftDeck.id

        let regularViewports: [RenderViewport] = [
            .ipadLandscape,
            .ipadPortrait,
            .duoLandscape,
            .duoPortrait,
        ]

        for viewport in regularViewports {
            let lightImg = try await renderAndInspectWithHostingController(
                RootTabView(appState: appState),
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 360
            ) { context, image in
                let inspector = context.inspector

                // 1. DeckDetailView uses native `.searchable` when the deck has direct cards,
                //    attaching at most 1 native UISearchController in the detail column.
                let attachedSearchControllers = context.allViewControllers().compactMap { $0.navigationItem.searchController }
                XCTAssertEqual(
                    attachedSearchControllers.count,
                    1,
                    "DeckDetail in RootTabView(\(viewport.name)): expected 1 native UISearchController when deck has direct cards (found \(attachedSearchControllers.count))"
                )
                let searchBars = inspector.views(ofType: UISearchBar.self)
                XCTAssertEqual(
                    searchBars.count,
                    1,
                    "DeckDetail in RootTabView(\(viewport.name)): expected exactly 1 card filter UISearchBar when deck has direct cards (found \(searchBars.count))"
                )

                // 2. Detail list cards sit cleanly inside safe area and never clip outside viewport.
                let collectionViews = inspector.views(ofType: UICollectionView.self)
                    .filter { $0.bounds.width > 100 && $0.bounds.height > 100 }
                let detailCollectionView = try XCTUnwrap(
                    collectionViews.max(by: { inspector.frameInRoot(of: $0).maxX < inspector.frameInRoot(of: $1).maxX }),
                    "DeckDetail in RootTabView(\(viewport.name)): expected detail UICollectionView"
                )
                let detailFrameInRoot = inspector.frameInRoot(of: detailCollectionView)
                let detailSafeLeading = detailCollectionView.safeAreaInsets.left
                let detailSafeTrailing = detailCollectionView.safeAreaInsets.right

                let textBoxes = inspector.recognizedTextBoxes(in: image)
                let detailCardBoxes = textBoxes.filter { box in
                    box.text.localizedCaseInsensitiveContains("Raft")
                        && box.frame.minX >= detailFrameInRoot.minX + detailSafeLeading - 2.0
                        && box.frame.maxX <= detailFrameInRoot.maxX - detailSafeTrailing + 2.0
                }
                XCTAssertFalse(
                    detailCardBoxes.isEmpty,
                    "DeckDetail in RootTabView(\(viewport.name)): expected visible Raft cards inside detail safe area"
                )

                // 2b. Verify no duplicate summary subtitle in the detail pane (excluding the floating sidebar column).
                let detailSubtitleMatches = textBoxes.filter { box in
                    box.text.localizedCaseInsensitiveContains("3 cards")
                        && box.text.localizedCaseInsensitiveContains("3 due")
                        && box.frame.minX >= detailFrameInRoot.minX + detailSafeLeading - 2.0
                }
                XCTAssertLessThanOrEqual(
                    detailSubtitleMatches.count,
                    1,
                    "DeckDetail in RootTabView(\(viewport.name)): summary metadata subtitle rendered \(detailSubtitleMatches.count) times in detail pane"
                )

                // 3. On wide regular viewports (>= 900pt), the prominent Study action renders directly
                //    in the top navigation chrome without clipping (narrower regular widths like Duo
                //    portrait may legitimately fold extra toolbar actions into UIKit's overflow menu).
                if viewport.size.width >= 900 {
                    let studyFrame: CGRect? = inspector.firstTextBox(in: textBoxes, containing: "Study")?.frame
                        ?? inspector.accessibilityNodes().first(where: {
                            $0.identifier == "deckDetail.studyButton" || $0.label.localizedCaseInsensitiveContains("Study")
                        })?.frameInRoot
                    let resolvedStudyFrame = try XCTUnwrap(
                        studyFrame,
                        "DeckDetail in RootTabView(\(viewport.name)): expected prominent Study toolbar button"
                    )
                    XCTAssertGreaterThanOrEqual(resolvedStudyFrame.minX, 0)
                    XCTAssertLessThanOrEqual(resolvedStudyFrame.maxX, viewport.size.width)
                }

                for cell in detailCollectionView.visibleCells {
                    let cellInDetail = cell.convert(cell.bounds, to: detailCollectionView)
                    let cellInRoot = inspector.frameInRoot(of: cell)
                    guard cellInRoot.width > 10, cellInRoot.height > 10 else { continue }
                    XCTAssertGreaterThanOrEqual(
                        cellInDetail.minX,
                        detailSafeLeading - 1.0,
                        "\(viewport.name): detail cell minX (\(cellInDetail.minX)) violated leading safeArea (\(detailSafeLeading))"
                    )
                    XCTAssertLessThanOrEqual(
                        cellInDetail.maxX,
                        detailCollectionView.bounds.width - detailSafeTrailing + 1.0,
                        "\(viewport.name): detail cell maxX (\(cellInDetail.maxX)) violated trailing safeArea"
                    )
                    XCTAssertGreaterThanOrEqual(cellInRoot.minX, -0.5, "\(viewport.name): detail cell clipped left of viewport")
                    XCTAssertLessThanOrEqual(cellInRoot.maxX, viewport.size.width + 0.5, "\(viewport.name): detail cell clipped right of viewport")
                    if viewport.name == RenderViewport.ipadLandscape.name {
                        XCTAssertLessThanOrEqual(
                            cellInDetail.width,
                            RemLayout.wideContentMeasure + 20.0,
                            "\(viewport.name): detail cell stretched to \(cellInDetail.width)pt (expected readable measure ~\(RemLayout.wideContentMeasure)pt)"
                        )
                    }
                }
            }

            let darkImg = await renderWithHostingController(
                RootTabView(appState: appState),
                viewport: viewport,
                interfaceStyle: .dark,
                settleMs: 320
            )
            let lightLum = try inspectRenderedImage(
                lightImg,
                expectedSize: viewport.size,
                label: "SplitDeckDetail(\(viewport.name),light)"
            )
            let darkLum = try inspectRenderedImage(
                darkImg,
                expectedSize: viewport.size,
                label: "SplitDeckDetail(\(viewport.name),dark)"
            )
            XCTAssertGreaterThan(lightLum, darkLum + 35)
            exportScreenshotIfConfigured(lightImg, filename: "split-deck-detail-\(viewport.name)-light.png")
            exportScreenshotIfConfigured(darkImg, filename: "split-deck-detail-\(viewport.name)-dark.png")
        }
    }

    @MainActor
    func testReviewScreenToastNeverOverlapsDockOrHeaderInUnrevealedAndRevealedStates() async throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = RemStore.nowMs()
        let deck = try await store.createDeck(name: "Medicine::Cardiology", color: "#d64545", nowMs: now - 200)
        _ = try await store.createCard(
            deckId: deck.id,
            front: "Frank–Starling Law: How does increased preload affect ventricular stroke volume?",
            back: "Greater venous return stretches cardiac myocytes toward optimal sarcomere overlap, increasing contractility and stroke volume.",
            tags: ["cardiology", "physiology"],
            nowMs: now - 100
        )

        let appState = AppState(store: store)
        await appState.refreshAll()

        let toastText = "Restored previous card"
        let testCases: [(RenderViewport, UIUserInterfaceStyle)] = [
            (.iphone, .light),
            (.duoLandscape, .light),
            (.duoLandscape, .dark),
            (.ipadPortrait, .light),
            (.ipadLandscape, .light),
        ]

        for (viewport, style) in testCases {
            let styleName = style == .dark ? "dark" : "light"
            appState.toastMessage = toastText

            _ = try await renderAndInspectWithHostingController(
                ReviewScreen(appState: appState, deckId: deck.id),
                viewport: viewport,
                interfaceStyle: style,
                settleMs: 350
            ) { context, unrevealedImage in
                _ = try self.inspectRenderedImage(
                    unrevealedImage,
                    expectedSize: viewport.size,
                    label: "ReviewToast.unrevealed(\(viewport.name),\(styleName))"
                )
                self.exportScreenshotIfConfigured(
                    unrevealedImage,
                    filename: "review-toast-unrevealed-\(viewport.name)-\(styleName).png"
                )

                @MainActor
                func findHeaderFrame(in inspector: ViewTreeInspector) throws -> CGRect {
                    let navBar = try XCTUnwrap(
                        inspector.views(ofType: UINavigationBar.self).first,
                        "ReviewScreen(\(viewport.name)): missing UINavigationBar in header"
                    )
                    return inspector.frameInRoot(of: navBar)
                }

                @MainActor
                func findToastFrame(
                    in inspector: ViewTreeInspector,
                    image: UIImage,
                    textBoxes: [(text: String, frame: CGRect)],
                    phase: String
                ) throws -> CGRect {
                    let maxToastWidth = min(500, viewport.size.width)
                    func toastFrame(for msgFrame: CGRect) -> CGRect {
                        inspector.enclosingStyledLayerFrame(
                            containing: msgFrame,
                            minHeight: 28,
                            maxHeight: 84,
                            maxWidth: maxToastWidth
                        ) ?? msgFrame
                    }

                    if let directMsgFrame = inspector.firstTextBox(in: textBoxes, containing: toastText)?.frame
                        ?? inspector.firstNode(matching: { node in
                            node.identifier == "rem.toastMessage"
                                || node.label.localizedCaseInsensitiveContains(toastText)
                        })?.frameInRoot
                    {
                        return toastFrame(for: directMsgFrame)
                    }

                    // Vision full-frame OCR on wide 2388px iPad canvases can drop small 13pt
                    // light-on-dark footnote text inside the toast pill while still detecting "OK"
                    // or the styled toast CALayer. Probe candidate toast regions at native crop
                    // resolution (both accurate and fast passes) before falling back to full-frame
                    // OCR or the styled pill enclosing "OK".
                    let viewportBounds = CGRect(origin: .zero, size: viewport.size)
                    var candidateRegions: [CGRect] = []
                    let okBox = inspector.firstTextBox(in: textBoxes, matching: {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines)
                            .caseInsensitiveCompare("OK") == .orderedSame
                    })
                    let okPill: CGRect? = okBox.flatMap { box in
                        inspector.enclosingStyledLayerFrame(
                            containing: box.frame,
                            minHeight: 28,
                            maxHeight: 84,
                            maxWidth: maxToastWidth
                        )
                    }
                    if let okPill {
                        candidateRegions.append(okPill)
                    }
                    if let okBox {
                        let band = CGRect(
                            x: 0,
                            y: okBox.frame.minY - 24,
                            width: viewport.size.width,
                            height: okBox.frame.height + 48
                        ).intersection(viewportBounds)
                        if !band.isEmpty {
                            candidateRegions.append(band)
                        }
                    }
                    for layer in inspector.allLayers() {
                        let f = inspector.frameInRoot(of: layer)
                        guard f.height >= 28, f.height <= 84,
                              f.width >= 160, f.width <= maxToastWidth,
                              layer.cornerRadius >= 4 || layer.backgroundColor != nil else {
                            continue
                        }
                        if !candidateRegions.contains(where: { $0.equalTo(f) }) {
                            candidateRegions.append(f)
                        }
                    }

                    for candidate in candidateRegions {
                        for (level, langCorrection) in [
                            (VNRequestTextRecognitionLevel.accurate, true),
                            (VNRequestTextRecognitionLevel.fast, false),
                        ] {
                            let cropBoxes = inspector.recognizedTextBoxes(
                                in: image,
                                croppedTo: candidate.insetBy(dx: -8, dy: -8),
                                usesLanguageCorrection: langCorrection,
                                recognitionLevel: level
                            )
                            if let matched = inspector.firstTextBox(in: cropBoxes, containing: toastText) {
                                return toastFrame(for: matched.frame)
                            }
                        }
                    }

                    if let fallbackMsgFrame = inspector.recognizedTextBoxes(
                        in: image,
                        usesLanguageCorrection: false,
                        recognitionLevel: .fast
                    ).first(where: { $0.text.localizedCaseInsensitiveContains(toastText) })?.frame
                        ?? inspector.recognizedTextBoxes(
                            in: image,
                            usesLanguageCorrection: true,
                            recognitionLevel: .accurate
                        ).first(where: { $0.text.localizedCaseInsensitiveContains(toastText) })?.frame
                    {
                        return toastFrame(for: fallbackMsgFrame)
                    }

                    if appState.toastMessage == toastText, let okPill, okPill.width >= 160 {
                        return okPill
                    }

                    return try XCTUnwrap(
                        nil as CGRect?,
                        "ReviewScreen.\(phase)(\(viewport.name)): missing active toast message (ocr: \(textBoxes.map(\.text)))"
                    )
                }

                // State 1: Unrevealed (`Show answer` dock) + active toast
                // Retry briefly if ReviewScreen's async `.task` session load is still settling
                // on a loaded CI runner when the initial snapshot is taken.
                var currentUnrevealedImage = unrevealedImage
                var inspectorBefore = context.inspector
                var textBoxesBefore = inspectorBefore.recognizedTextBoxes(
                    in: currentUnrevealedImage,
                    recognitionLevel: .accurate
                )
                for _ in 0..<5 where inspectorBefore.firstTextBox(in: textBoxesBefore, containing: "Show answer") == nil {
                    await context.settle(200)
                    if appState.toastMessage == nil {
                        appState.toastMessage = toastText
                        await context.settle(120)
                    }
                    currentUnrevealedImage = context.captureImage(scale: 2.0)
                    inspectorBefore = context.inspector
                    textBoxesBefore = inspectorBefore.recognizedTextBoxes(
                        in: currentUnrevealedImage,
                        recognitionLevel: .accurate
                    )
                }
                let headerBefore = try findHeaderFrame(in: inspectorBefore)
                let toastBefore = try findToastFrame(
                    in: inspectorBefore,
                    image: currentUnrevealedImage,
                    textBoxes: textBoxesBefore,
                    phase: "unrevealed"
                )
                let showAnswerBox = try XCTUnwrap(
                    inspectorBefore.firstTextBox(in: textBoxesBefore, containing: "Show answer"),
                    "ReviewScreen.unrevealed(\(viewport.name)): missing Show answer button (ocr: \(textBoxesBefore.map(\.text)))"
                )
                let dockBefore = inspectorBefore.enclosingStyledLayerFrame(
                    containing: showAnswerBox.frame,
                    minHeight: 40,
                    maxHeight: 72
                ) ?? showAnswerBox.frame

                XCTAssertFalse(
                    toastBefore.intersects(dockBefore),
                    "ReviewScreen.unrevealed(\(viewport.name)): toast \(toastBefore) intersects Show answer dock \(dockBefore)"
                )
                XCTAssertLessThanOrEqual(
                    toastBefore.maxY,
                    dockBefore.minY,
                    "ReviewScreen.unrevealed(\(viewport.name)): toast must sit above Show answer dock"
                )
                XCTAssertFalse(
                    toastBefore.intersects(headerBefore),
                    "ReviewScreen.unrevealed(\(viewport.name)): toast \(toastBefore) intersects top header \(headerBefore)"
                )
                XCTAssertGreaterThanOrEqual(
                    toastBefore.minY,
                    headerBefore.maxY,
                    "ReviewScreen.unrevealed(\(viewport.name)): toast must sit below top header"
                )
                XCTAssertGreaterThanOrEqual(toastBefore.minX, 0)
                XCTAssertLessThanOrEqual(toastBefore.maxX, viewport.size.width)

                // Transition to State 2: Reveal answer by triggering ReviewScreen's Space keyboard shortcut
                let triggered = inspectorBefore.triggerKeyCommand(input: " ", from: context.controller)
                XCTAssertTrue(triggered, "ReviewScreen(\(viewport.name)): failed to trigger Space reveal shortcut")

                // Poll until async `studyReveal` FFI installs grade shortcuts ("1"..."4") and
                // the spring transition finishes rendering the 4-button grade dock.
                for _ in 0..<20 {
                    await context.settle(80)
                    let keyInputs = Set(context.inspector.findKeyCommands(from: context.controller).map(\.1.input))
                    if keyInputs.contains("1") && keyInputs.contains("4") {
                        break
                    }
                }
                await context.settle(240)

                // Keep toast active in case auto-dismiss fired, and retry capture briefly if
                // SwiftUI's reveal transition is still completing on a loaded CI runner.
                var revealedImage = context.captureImage(scale: 2.0)
                var inspectorAfter = context.inspector
                var textBoxesAfter: [(text: String, frame: CGRect)] = []
                for attempt in 0..<8 {
                    if appState.toastMessage == nil {
                        appState.toastMessage = toastText
                        await context.settle(180)
                    }
                    revealedImage = context.captureImage(scale: 2.0)
                    inspectorAfter = context.inspector
                    textBoxesAfter = inspectorAfter.recognizedTextBoxes(
                        in: revealedImage,
                        recognitionLevel: .accurate
                    )
                    let hasAgain = inspectorAfter.firstTextBox(in: textBoxesAfter, containing: "Again") != nil
                    let hasEasy = inspectorAfter.firstTextBox(in: textBoxesAfter, containing: "Easy") != nil
                    if hasAgain && hasEasy {
                        break
                    }
                    if attempt < 7 {
                        await context.settle(200)
                    }
                }
                _ = try self.inspectRenderedImage(
                    revealedImage,
                    expectedSize: viewport.size,
                    label: "ReviewToast.revealed(\(viewport.name),\(styleName))"
                )
                self.exportScreenshotIfConfigured(
                    revealedImage,
                    filename: "review-toast-revealed-\(viewport.name)-\(styleName).png"
                )

                let headerAfter = try findHeaderFrame(in: inspectorAfter)
                let toastAfter = try findToastFrame(
                    in: inspectorAfter,
                    image: revealedImage,
                    textBoxes: textBoxesAfter,
                    phase: "revealed"
                )

                @MainActor
                func findGradeButton(_ title: String) throws -> CGRect {
                    let textBox = try XCTUnwrap(
                        inspectorAfter.firstTextBox(in: textBoxesAfter) { text in
                            text.caseInsensitiveCompare(title) == .orderedSame
                                || text.localizedCaseInsensitiveContains(title)
                        },
                        "ReviewScreen.revealed(\(viewport.name)): missing grade button '\(title)' (found: \(textBoxesAfter.map(\.text)))"
                    )
                    return inspectorAfter.enclosingStyledLayerFrame(
                        containing: textBox.frame,
                        minHeight: 40,
                        maxHeight: 72,
                        maxWidth: viewport.size.width / 2.0
                    ) ?? textBox.frame
                }

                let againFrame = try findGradeButton("Again")
                let hardFrame = try findGradeButton("Hard")
                let goodFrame = try findGradeButton("Good")
                let easyFrame = try findGradeButton("Easy")
                let gradeDockFrame = againFrame
                    .union(hardFrame)
                    .union(goodFrame)
                    .union(easyFrame)

                // Grade dock buttons arranged cleanly left-to-right within viewport bounds.
                XCTAssertLessThanOrEqual(againFrame.maxX, hardFrame.minX + 1.0)
                XCTAssertLessThanOrEqual(hardFrame.maxX, goodFrame.minX + 1.0)
                XCTAssertLessThanOrEqual(goodFrame.maxX, easyFrame.minX + 1.0)
                XCTAssertGreaterThanOrEqual(gradeDockFrame.minX, 0)
                XCTAssertLessThanOrEqual(gradeDockFrame.maxX, viewport.size.width)
                XCTAssertLessThanOrEqual(gradeDockFrame.maxY, viewport.size.height)

                // Toast must not overlap or intersect the 4-button grade dock or top header.
                XCTAssertFalse(
                    toastAfter.intersects(gradeDockFrame),
                    "ReviewScreen.revealed(\(viewport.name)): toast \(toastAfter) intersects grade dock \(gradeDockFrame)"
                )
                XCTAssertLessThanOrEqual(
                    toastAfter.maxY,
                    gradeDockFrame.minY,
                    "ReviewScreen.revealed(\(viewport.name)): toast must sit above 4-button grade dock"
                )
                XCTAssertFalse(
                    toastAfter.intersects(headerAfter),
                    "ReviewScreen.revealed(\(viewport.name)): toast \(toastAfter) intersects top header \(headerAfter)"
                )
                XCTAssertGreaterThanOrEqual(
                    toastAfter.minY,
                    headerAfter.maxY,
                    "ReviewScreen.revealed(\(viewport.name)): toast must sit below top header"
                )
            }
        }
    }

    @MainActor
    func testReviewCardInfoSheetAndImageOcclusionEditorSheetAcrossSizes() async throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = RemStore.nowMs()
        let richCard = CardDto(
            id: "card-info-test",
            deckId: "deck-anatomy",
            front: "Which artery supplies the anterior compartment of the thigh?",
            back: "Femoral artery and its deep branch (profunda femoris).",
            tags: ["anatomy", "vascular", "lower-limb"],
            suspended: false,
            createdAt: now - 7 * 86_400_000,
            updatedAt: now - 86_400_000,
            due: now + 3 * 86_400_000,
            state: 2,
            reps: 14,
            lapses: 2,
            assetHashes: [],
            rationale: "Missed twice on anatomy block exam; reinforces arterial supply relationships.",
            sources: [
                DraftSourceDto(locator: "https://example.org/anatomy/thigh-vasculature", label: "Moore Clinically Oriented Anatomy"),
            ],
            proposedBy: "study-assistant",
            siblingGroupId: nil,
            clozeIndex: nil
        )

        // 1. ReviewCardInfoSheet across compact sheet, short Duo landscape, iPad, and popover geometry.
        let cardInfoViewports: [RenderViewport] = [
            .iphone,
            .duoLandscape,
            .ipadLandscape,
            RenderViewport(name: "popover-360x460", size: CGSize(width: 360, height: 460), horizontalSizeClass: .regular, verticalSizeClass: .regular),
        ]

        for viewport in cardInfoViewports {
            let lightImg = try await renderAndInspectWithHostingController(
                ReviewCardInfoSheet(card: richCard, deckName: "Anatomy::Lower Limb"),
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 300
            ) { context, image in
                let inspector = context.inspector
                let textBoxes = inspector.recognizedTextBoxes(in: image)

                let titleBox = try XCTUnwrap(
                    inspector.firstTextBox(in: textBoxes, containing: "Card Info"),
                    "ReviewCardInfoSheet(\(viewport.name)): missing Card Info navigation title"
                )
                // Vision OCR on a wide 1194pt Liquid Glass canvas can intermittently mis-orient
                // an isolated 4-letter word inside a trailing glass pill; verify via full-frame OCR,
                // top-right ROI OCR, and UIKit UINavigationBar trailing bar-button inspection.
                let trailingNavBarFrame: CGRect? = {
                    if let box = inspector.firstTextBox(in: textBoxes, containing: "Done") {
                        return box.frame
                    }
                    // Vision regionOfInterest uses normalized bottom-left origin; top-right strip is x: [0.65, 1], y: [0.80, 1].
                    let topRightBoxes = inspector.recognizedTextBoxes(
                        in: image,
                        regionOfInterest: CGRect(x: 0.65, y: 0.80, width: 0.35, height: 0.20),
                        usesLanguageCorrection: true,
                        recognitionLevel: .accurate
                    )
                    if let box = inspector.firstTextBox(in: topRightBoxes, containing: "Done") {
                        return box.frame
                    }
                    for navBar in inspector.views(ofType: UINavigationBar.self) {
                        let navFrame = inspector.frameInRoot(of: navBar)
                        let trailingItems = (navBar.topItem?.rightBarButtonItems ?? [])
                            + (navBar.topItem?.trailingItemGroups.flatMap(\.barButtonItems) ?? [])
                        if let doneItem = trailingItems.first(where: { item in
                            (item.title ?? "").caseInsensitiveCompare("Done") == .orderedSame
                                || (item.accessibilityLabel ?? "").caseInsensitiveCompare("Done") == .orderedSame
                        }), let customView = doneItem.customView {
                            let f = inspector.frameInRoot(of: customView)
                            if f.width > 0 && f.height > 0 { return f }
                        }
                        // Fallback: inspect visible trailing pill subview inside UINavigationBar.
                        let maxPillHeight = max(64.0, navFrame.height + 16.0)
                        for subview in inspector.allSubviews() where subview !== navBar && subview.isDescendant(of: navBar) {
                            let f = inspector.frameInRoot(of: subview)
                            let isTrailing = f.minX > titleBox.frame.maxX
                            let fitsSize = f.width >= 32 && f.width <= 160 && f.height >= 24 && f.height <= maxPillHeight
                            let fitsY = f.midY >= navFrame.minY - 8 && f.midY <= navFrame.maxY + 8
                            if isTrailing && fitsSize && fitsY {
                                return f
                            }
                        }
                    }
                    return nil
                }()
                let resolvedDoneFrame = try XCTUnwrap(
                    trailingNavBarFrame,
                    "ReviewCardInfoSheet(\(viewport.name)): missing Done button"
                )
                for (name, frame) in [("Card Info", titleBox.frame), ("Done", resolvedDoneFrame)] {
                    XCTAssertGreaterThanOrEqual(frame.minX, 0, "\(viewport.name): \(name) clipped left")
                    XCTAssertLessThanOrEqual(frame.maxX, viewport.size.width, "\(viewport.name): \(name) clipped right")
                    XCTAssertGreaterThanOrEqual(frame.minY, 0, "\(viewport.name): \(name) clipped top")
                    XCTAssertLessThanOrEqual(frame.maxY, viewport.size.height, "\(viewport.name): \(name) clipped bottom")
                }

                for cell in inspector.views(ofType: UICollectionViewCell.self) {
                    let frame = inspector.frameInRoot(of: cell)
                    guard frame.width > 10, frame.height > 10 else { continue }
                    XCTAssertGreaterThanOrEqual(frame.minX, -0.5, "\(viewport.name): CardInfo cell clipped left")
                    XCTAssertLessThanOrEqual(frame.maxX, viewport.size.width + 0.5, "\(viewport.name): CardInfo cell clipped right")
                }
            }
            let darkImg = await renderWithHostingController(
                ReviewCardInfoSheet(card: richCard, deckName: "Anatomy::Lower Limb"),
                viewport: viewport,
                interfaceStyle: .dark,
                settleMs: 220
            )
            let lightLum = try inspectRenderedImage(
                lightImg,
                expectedSize: viewport.size,
                label: "ReviewCardInfoSheet(\(viewport.name),light)"
            )
            let darkLum = try inspectRenderedImage(
                darkImg,
                expectedSize: viewport.size,
                label: "ReviewCardInfoSheet(\(viewport.name),dark)"
            )
            XCTAssertGreaterThan(lightLum, darkLum + 35)
            exportScreenshotIfConfigured(lightImg, filename: "review-card-info-\(viewport.name)-light.png")
        }

        // 2. ImageOcclusionEditorSheet across compact, short 669pt Duo landscape, Duo portrait, and iPad landscape.
        let diagramImage = Self.makeSyntheticDiagramImage()
        let diagramPng = try XCTUnwrap(diagramImage.pngData())
        let diagramHash = try await store.putAsset(mime: "image/png", bytes: diagramPng, nowMs: now)
        let cached = await AssetImageCache.shared.load(hash: diagramHash, store: store)
        XCTAssertNotNil(cached)

        let editorBlock = OcclusionBlock(
            v: 1,
            image: "asset:\(diagramHash)",
            mode: .hideAll,
            alt: "Heart Chambers",
            masks: [
                OcclusionMask(id: 1, type: .rect, x: 0.08, y: 0.14, w: 0.36, h: 0.28, label: "Right Atrium"),
                OcclusionMask(id: 2, type: .ellipse, x: 0.52, y: 0.50, w: 0.36, h: 0.30, label: "Left Ventricle"),
            ]
        )

        for viewport in RenderViewport.adaptiveMatrix {
            let lightImg = try await renderAndInspectWithHostingController(
                ImageOcclusionEditorSheet(
                    store: store,
                    initialHeader: "Heart Chambers",
                    initialBlock: editorBlock,
                    onCommit: { _, _ in }
                ),
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 280
            ) { context, image in
                let inspector = context.inspector
                let textBoxes = inspector.recognizedTextBoxes(in: image)

                let titleField = try XCTUnwrap(
                    inspector.views(ofType: UITextField.self).first,
                    "ImageOcclusionEditorSheet(\(viewport.name)): missing diagram title TextField"
                )
                let titleFrame = inspector.frameInRoot(of: titleField)
                XCTAssertGreaterThanOrEqual(titleFrame.minX, 0)
                XCTAssertLessThanOrEqual(titleFrame.maxX, viewport.size.width)

                // Verify bottom action controls sit cleanly inside viewport without vertical/horizontal overflow
                // (critical on short 669pt Duo landscape).
                let requiredBottomControls = ["Undo", "Group", "Delete"]
                var bottomStripBoxes: [(text: String, frame: CGRect)]?
                var bottomMinY = CGFloat.greatestFiniteMagnitude
                for controlLabel in requiredBottomControls {
                    var matchedBox = inspector.firstTextBox(in: textBoxes, containing: controlLabel)
                    if matchedBox == nil {
                        if bottomStripBoxes == nil {
                            // Vision regionOfInterest uses bottom-left origin; bottom 25% holds the action bar.
                            bottomStripBoxes = inspector.recognizedTextBoxes(
                                in: image,
                                regionOfInterest: CGRect(x: 0, y: 0, width: 1, height: 0.25),
                                recognitionLevel: .accurate
                            )
                        }
                        matchedBox = inspector.firstTextBox(in: bottomStripBoxes ?? [], containing: controlLabel)
                    }
                    let box = try XCTUnwrap(
                        matchedBox,
                        "ImageOcclusionEditorSheet(\(viewport.name)): missing bottom control '\(controlLabel)'"
                    )
                    let frame = inspector.enclosingStyledLayerFrame(
                        containing: box.frame,
                        minHeight: 24,
                        maxHeight: 56,
                        maxWidth: 160
                    ) ?? box.frame
                    XCTAssertGreaterThanOrEqual(frame.minX, 0, "\(viewport.name): '\(controlLabel)' clipped left")
                    XCTAssertLessThanOrEqual(frame.maxX, viewport.size.width, "\(viewport.name): '\(controlLabel)' clipped right")
                    XCTAssertGreaterThanOrEqual(frame.minY, 0, "\(viewport.name): '\(controlLabel)' clipped top")
                    XCTAssertLessThanOrEqual(frame.maxY, viewport.size.height, "\(viewport.name): '\(controlLabel)' overflowed bottom")
                    bottomMinY = min(bottomMinY, frame.minY)
                }

                // Canvas region between top chrome and bottom action bar must stay generous (no crushing).
                let availableCanvasHeight = bottomMinY - titleFrame.maxY
                XCTAssertGreaterThanOrEqual(
                    availableCanvasHeight,
                    220,
                    "ImageOcclusionEditorSheet(\(viewport.name)): canvas vertical space crushed to \(availableCanvasHeight)pt"
                )

                // On 951x669 short Duo landscape, isWideShortBar puts segmented controls inline with the title field.
                if viewport.name == RenderViewport.duoLandscape.name {
                    let segmentedControls = inspector.views(ofType: UISegmentedControl.self)
                    XCTAssertEqual(
                        segmentedControls.count,
                        2,
                        "ImageOcclusionEditorSheet(duo-landscape): expected Shape and Mode segmented controls"
                    )
                    for seg in segmentedControls {
                        let segFrame = inspector.frameInRoot(of: seg)
                        XCTAssertEqual(
                            segFrame.midY,
                            titleFrame.midY,
                            accuracy: 16.0,
                            "ImageOcclusionEditorSheet(duo-landscape): segmented control should share single-row wide short bar with title"
                        )
                        XCTAssertLessThanOrEqual(segFrame.maxX, viewport.size.width)
                    }
                }
            }

            let darkImg = await renderWithHostingController(
                ImageOcclusionEditorSheet(
                    store: store,
                    initialHeader: "Heart Chambers",
                    initialBlock: editorBlock,
                    onCommit: { _, _ in }
                ),
                viewport: viewport,
                interfaceStyle: .dark,
                settleMs: 260
            )
            let lightLum = try inspectRenderedImage(
                lightImg,
                expectedSize: viewport.size,
                label: "ImageOcclusionEditorSheet(\(viewport.name),light)"
            )
            let darkLum = try inspectRenderedImage(
                darkImg,
                expectedSize: viewport.size,
                label: "ImageOcclusionEditorSheet(\(viewport.name),dark)"
            )
            XCTAssertGreaterThan(lightLum, darkLum + 35)
            exportScreenshotIfConfigured(lightImg, filename: "image-occlusion-editor-\(viewport.name)-light.png")
            exportScreenshotIfConfigured(darkImg, filename: "image-occlusion-editor-\(viewport.name)-dark.png")
        }
    }

    @MainActor
    func testStatsViewDuoPortraitVsIpadLandscapeLayoutInvariants() async throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = RemStore.nowMs()
        let deckA = try await store.createDeck(name: "Algorithms", color: "#5a47e8", nowMs: now - 500)
        let deckB = try await store.createDeck(name: "Rust", color: "#1e9b5e", nowMs: now - 450)
        for i in 1...2 {
            _ = try await store.createCard(
                deckId: deckA.id,
                front: "Algorithm question #\(i)",
                back: "Algorithm answer #\(i)",
                tags: ["algo"],
                nowMs: now - Int64(400 - i * 10)
            )
            _ = try await store.createCard(
                deckId: deckB.id,
                front: "Rust question #\(i)",
                back: "Rust answer #\(i)",
                tags: ["rust"],
                nowMs: now - Int64(300 - i * 10)
            )
        }

        // Grade cards across both decks with Again/Hard/Good/Easy so KPIs, charts, grade dist, and by-deck all populate.
        let session = try await store.startStudy(deckId: nil, nowMs: now - 100)
        let grades: [GradeDto] = [.good, .hard, .easy, .again]
        for (idx, grade) in grades.enumerated() {
            let t = now - 90 + Int64(idx * 20)
            _ = try session.reveal(nowMs: t)
            _ = try session.grade(grade: grade, nowMs: t + 10)
        }

        let appState = AppState(store: store)
        await appState.refreshAll()

        @MainActor
        func kpiFrames(
            in inspector: ViewTreeInspector,
            textBoxes: [(text: String, frame: CGRect)],
            label prefix: String
        ) throws -> [String: CGRect] {
            let titles = ["Reviews", "Recall rate", "Current streak", "Active days"]
            var frames: [String: CGRect] = [:]
            for title in titles {
                let box = try XCTUnwrap(
                    inspector.firstTextBox(in: textBoxes, containing: title),
                    "\(prefix): missing KPI card label '\(title)'"
                )
                frames[title] = box.frame
            }
            return frames
        }

        // 1. Duo portrait (669x951, containerWidth < 720): 2x2 KPI grid + vertically stacked chart cards.
        let duoPortrait = RenderViewport.duoPortrait
        let duoLight = try await renderAndInspectWithHostingController(
            StatsView(appState: appState),
            viewport: duoPortrait,
            interfaceStyle: .light,
            settleMs: 350
        ) { context, image in
            let inspector = context.inspector
            let textBoxes = inspector.recognizedTextBoxes(in: image)
            let kpis = try kpiFrames(in: inspector, textBoxes: textBoxes, label: "StatsView(duo-portrait)")
            let reviews = try XCTUnwrap(kpis["Reviews"])
            let recall = try XCTUnwrap(kpis["Recall rate"])
            let streak = try XCTUnwrap(kpis["Current streak"])
            let activeDays = try XCTUnwrap(kpis["Active days"])

            for (name, frame) in kpis {
                XCTAssertGreaterThanOrEqual(frame.minX, 0, "duo-portrait: KPI '\(name)' clipped left")
                XCTAssertLessThanOrEqual(frame.maxX, duoPortrait.size.width, "duo-portrait: KPI '\(name)' clipped right")
                XCTAssertGreaterThanOrEqual(frame.width, 30, "duo-portrait: KPI '\(name)' truncated/collapsed")
            }

            // 2-column KPI grid on 669pt width: Row 1 (Reviews | Recall rate), Row 2 (Current streak | Active days).
            XCTAssertEqual(reviews.midY, recall.midY, accuracy: 10.0, "duo-portrait: Reviews and Recall rate should share row 1")
            XCTAssertEqual(streak.midY, activeDays.midY, accuracy: 10.0, "duo-portrait: Current streak and Active days should share row 2")
            XCTAssertGreaterThan(streak.minY, reviews.maxY, "duo-portrait: KPI row 2 should sit cleanly below row 1")
            XCTAssertLessThan(reviews.maxX, recall.minX, "duo-portrait: row 1 KPI labels must not overlap")
            XCTAssertLessThan(streak.maxX, activeDays.minX, "duo-portrait: row 2 KPI labels must not overlap")

            let activity = try XCTUnwrap(
                inspector.firstTextBox(in: textBoxes, containing: "Review activity"),
                "StatsView(duo-portrait): missing Review activity card"
            ).frame
            let upcoming = try XCTUnwrap(
                inspector.firstTextBox(in: textBoxes, containing: "Upcoming workload"),
                "StatsView(duo-portrait): missing Upcoming workload card"
            ).frame
            XCTAssertGreaterThan(
                upcoming.minY,
                activity.maxY,
                "StatsView(duo-portrait): charts should stack vertically at 669pt width"
            )
        }
        let duoDark = await renderWithHostingController(
            StatsView(appState: appState),
            viewport: duoPortrait,
            interfaceStyle: .dark,
            settleMs: 320
        )
        let duoLightLum = try inspectRenderedImage(duoLight, expectedSize: duoPortrait.size, label: "StatsView(duo-portrait,light)")
        let duoDarkLum = try inspectRenderedImage(duoDark, expectedSize: duoPortrait.size, label: "StatsView(duo-portrait,dark)")
        XCTAssertGreaterThan(duoLightLum, duoDarkLum + 35)
        exportScreenshotIfConfigured(duoLight, filename: "stats-duo-portrait-light.png")
        exportScreenshotIfConfigured(duoDark, filename: "stats-duo-portrait-dark.png")

        // 2. iPad Pro landscape (1194x834, containerWidth >= 720): 4-col single-row KPIs + 2-col wide dashboard.
        let ipadLandscape = RenderViewport.ipadLandscape
        let ipadLight = try await renderAndInspectWithHostingController(
            StatsView(appState: appState),
            viewport: ipadLandscape,
            interfaceStyle: .light,
            settleMs: 350
        ) { context, image in
            let inspector = context.inspector
            let textBoxes = inspector.recognizedTextBoxes(in: image)
            let kpis = try kpiFrames(in: inspector, textBoxes: textBoxes, label: "StatsView(ipad-landscape)")
            let reviews = try XCTUnwrap(kpis["Reviews"])
            let recall = try XCTUnwrap(kpis["Recall rate"])
            let streak = try XCTUnwrap(kpis["Current streak"])
            let activeDays = try XCTUnwrap(kpis["Active days"])

            for (name, frame) in kpis {
                XCTAssertGreaterThanOrEqual(frame.minX, 0, "ipad-landscape: KPI '\(name)' clipped left")
                XCTAssertLessThanOrEqual(frame.maxX, ipadLandscape.size.width, "ipad-landscape: KPI '\(name)' clipped right")
                XCTAssertGreaterThanOrEqual(frame.width, 30, "ipad-landscape: KPI '\(name)' truncated/collapsed")
            }

            // All 4 KPIs align on one single horizontal row left-to-right.
            let midYs = [reviews.midY, recall.midY, streak.midY, activeDays.midY]
            XCTAssertLessThanOrEqual(
                (midYs.max() ?? 0) - (midYs.min() ?? 0),
                10.0,
                "ipad-landscape: 4 KPI cards should align in a single row (midYs=\(midYs))"
            )
            XCTAssertLessThan(reviews.maxX, recall.minX)
            XCTAssertLessThan(recall.maxX, streak.minX)
            XCTAssertLessThan(streak.maxX, activeDays.minX)

            // Wide 2-column chart row: Review activity on left, Upcoming workload on right.
            let activity = try XCTUnwrap(
                inspector.firstTextBox(in: textBoxes, containing: "Review activity"),
                "StatsView(ipad-landscape): missing Review activity card"
            ).frame
            let upcoming = try XCTUnwrap(
                inspector.firstTextBox(in: textBoxes, containing: "Upcoming workload"),
                "StatsView(ipad-landscape): missing Upcoming workload card"
            ).frame
            XCTAssertEqual(
                activity.minY,
                upcoming.minY,
                accuracy: 16.0,
                "StatsView(ipad-landscape): Review activity and Upcoming workload should sit side-by-side"
            )
            XCTAssertGreaterThan(
                upcoming.minX,
                activity.maxX,
                "StatsView(ipad-landscape): Upcoming workload must sit cleanly to the right of Review activity"
            )
            XCTAssertLessThanOrEqual(upcoming.maxX, ipadLandscape.size.width)
        }
        let ipadDark = await renderWithHostingController(
            StatsView(appState: appState),
            viewport: ipadLandscape,
            interfaceStyle: .dark,
            settleMs: 320
        )
        let ipadLightLum = try inspectRenderedImage(ipadLight, expectedSize: ipadLandscape.size, label: "StatsView(ipad-landscape,light)")
        let ipadDarkLum = try inspectRenderedImage(ipadDark, expectedSize: ipadLandscape.size, label: "StatsView(ipad-landscape,dark)")
        XCTAssertGreaterThan(ipadLightLum, ipadDarkLum + 35)
        exportScreenshotIfConfigured(ipadLight, filename: "stats-ipad-landscape-light.png")
        exportScreenshotIfConfigured(ipadDark, filename: "stats-ipad-landscape-dark.png")
    }

    @MainActor
    func testRemViewportMetricsAndKeyboardClassifier() {
        // iPhone Portrait (393×852)
        let iPhone = RemViewportMetrics(width: 393, unobstructedHeight: 852)
        XCTAssertFalse(iPhone.isRegularWidth)
        XCTAssertFalse(iPhone.isNarrowSlideOver)
        XCTAssertFalse(iPhone.isShortViewport)
        XCTAssertFalse(iPhone.isUltraShortLandscape)
        XCTAssertEqual(iPhone.barHeight, 46)
        XCTAssertEqual(iPhone.outerBottomPadding, 6)
        XCTAssertEqual(iPhone.outerTopPadding, 4)

        // iPhone Landscape (852×393) -> flushes to sleek 38pt docked bar with 0pt cushion
        let iPhoneLandscape = RemViewportMetrics(width: 852, unobstructedHeight: 393)
        XCTAssertTrue(iPhoneLandscape.isRegularWidth)
        XCTAssertTrue(iPhoneLandscape.isShortViewport)
        XCTAssertTrue(iPhoneLandscape.isUltraShortLandscape)
        XCTAssertEqual(iPhoneLandscape.barHeight, 38)
        XCTAssertEqual(iPhoneLandscape.outerBottomPadding, 0)
        XCTAssertEqual(iPhoneLandscape.outerTopPadding, 0)
        XCTAssertEqual(iPhoneLandscape.reservedBottomChromeHeight, 38)

        // iPhone Duo wide-short (820×669) -> slim 40pt regular capsule
        let duoWide = RemViewportMetrics(width: 820, unobstructedHeight: 669)
        XCTAssertTrue(duoWide.isRegularWidth)
        XCTAssertTrue(duoWide.isShortViewport)
        XCTAssertFalse(duoWide.isUltraShortLandscape)
        XCTAssertEqual(duoWide.barHeight, 40)
        XCTAssertEqual(duoWide.outerBottomPadding, 4)
        XCTAssertEqual(duoWide.capsuleMaxWidth, 660)

        let duoPortrait = RemViewportMetrics(width: 820, unobstructedHeight: 960)
        XCTAssertTrue(duoPortrait.isRegularWidth)
        XCTAssertFalse(duoPortrait.isShortViewport)
        XCTAssertEqual(duoPortrait.barHeight, 46)

        let duoFolded = RemViewportMetrics(width: 375, unobstructedHeight: 812)
        XCTAssertFalse(duoFolded.isRegularWidth)
        XCTAssertFalse(duoFolded.isNarrowSlideOver)
        XCTAssertEqual(duoFolded.barHeight, 46)

        // iPad Slide Over (320×852)
        let slideOver = RemViewportMetrics(width: 320, unobstructedHeight: 852)
        XCTAssertFalse(slideOver.isRegularWidth)
        XCTAssertTrue(slideOver.isNarrowSlideOver)
        XCTAssertEqual(slideOver.barHeight, 46)

        // iPad Pro (1032×1376)
        let iPadPro = RemViewportMetrics(width: 1032, unobstructedHeight: 1376)
        XCTAssertTrue(iPadPro.isRegularWidth)
        XCTAssertFalse(iPadPro.isShortViewport)
        XCTAssertEqual(iPadPro.barHeight, 46)
        XCTAssertEqual(iPadPro.capsuleMaxWidth, 660)

        // KeyboardObserver software keyboard classification
        let phoneWindow = CGRect(x: 0, y: 0, width: 393, height: 852)
        let iPadWindow = CGRect(x: 0, y: 0, width: 1194, height: 834)

        // Docked iPhone software keyboard
        XCTAssertTrue(KeyboardObserver.classifySoftwareKeyboard(
            endFrame: CGRect(x: 0, y: 550, width: 393, height: 302),
            windowFrame: phoneWindow
        ))
        // Floating iPad software keyboard
        XCTAssertTrue(KeyboardObserver.classifySoftwareKeyboard(
            endFrame: CGRect(x: 680, y: 420, width: 320, height: 256),
            windowFrame: iPadWindow
        ))
        // Collapsed hardware keyboard shortcut pill (< 100pt)
        XCTAssertFalse(KeyboardObserver.classifySoftwareKeyboard(
            endFrame: CGRect(x: 0, y: 779, width: 1194, height: 55),
            windowFrame: iPadWindow
        ))
        // Off-screen / non-intersecting keyboard frame
        XCTAssertFalse(KeyboardObserver.classifySoftwareKeyboard(
            endFrame: CGRect(x: 0, y: 900, width: 393, height: 302),
            windowFrame: phoneWindow
        ))
        XCTAssertFalse(KeyboardObserver.classifySoftwareKeyboard(
            endFrame: .zero,
            windowFrame: phoneWindow
        ))
    }

    @MainActor
    func testMarkdownFieldControllerUndoSafeReplaceClozeEmojiAndSavedCaret() {
        let hostWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let tv = PlaceholderTextView(frame: CGRect(x: 0, y: 0, width: 353, height: 120))
        tv.inputAssistantItem.leadingBarButtonGroups = []
        tv.inputAssistantItem.trailingBarButtonGroups = []
        hostWindow.addSubview(tv)
        hostWindow.makeKeyAndVisible()
        defer {
            hostWindow.endEditing(true)
            tv.removeFromSuperview()
            hostWindow.isHidden = true
        }

        XCTAssertTrue(tv.inputAssistantItem.leadingBarButtonGroups.isEmpty)
        XCTAssertTrue(tv.inputAssistantItem.trailingBarButtonGroups.isEmpty)

        let controller = MarkdownFieldController()
        controller.textView = tv

        var text = "Brachial plexus"
        let binding = Binding<String>(get: { text }, set: { text = $0 })
        tv.text = text
        tv.becomeFirstResponder()

        // 1. Bold selection preserves native Undo / Redo
        tv.selectedRange = NSRange(location: 0, length: 8)
        controller.handleSelectionChanged(in: tv)
        controller.apply(.bold, binding: binding)
        XCTAssertEqual(text, "**Brachial** plexus")
        XCTAssertEqual(tv.text, "**Brachial** plexus")
        XCTAssertTrue(controller.canUndo)

        controller.undo(binding: binding)
        XCTAssertEqual(text, "Brachial plexus")
        XCTAssertTrue(controller.canRedo)

        controller.redo(binding: binding)
        XCTAssertEqual(text, "**Brachial** plexus")

        // 2. Cloze insertion with empty selection marks isProgrammaticSelection = true
        tv.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        controller.handleSelectionChanged(in: tv)
        controller.apply(.cloze(index: 1), binding: binding)
        XCTAssertTrue(text.hasSuffix("{{c1::answer}}"))
        XCTAssertTrue(controller.isProgrammaticSelection)

        // 3. UTF-16 emoji surrogate pair safety
        let emojiText = "🧠 cortex" as NSString
        let safeMidEmoji = MarkdownFormatter.safeComposedRange(in: emojiText, for: NSRange(location: 1, length: 0))
        XCTAssertTrue(safeMidEmoji.location == 0 || safeMidEmoji.location == 2)
        XCTAssertEqual(safeMidEmoji.length, 0)

        // 4. Saved caret insertion survives resignFirstResponder (PhotosPicker focus loss)
        text = "Header body"
        tv.text = text
        tv.selectedRange = NSRange(location: 6, length: 0)
        controller.handleSelectionChanged(in: tv)
        tv.resignFirstResponder()
        controller.insertTextAtSavedRange(" [img]", binding: binding)
        XCTAssertEqual(text, "Header [img] body")
    }

    @MainActor
    func testImageOcclusionEditorStateLifecycleMoveResizeAndCornerBadge() {
        let initialHash = String(repeating: "a", count: 64)
        let replacementHash = String(repeating: "b", count: 64)
        let initialBlock = OcclusionBlock(v: 1, image: "asset:\(initialHash)", mode: .hideAll, masks: [])
        let state = ImageOcclusionEditorState(block: initialBlock)

        XCTAssertFalse(state.canUndo)
        XCTAssertFalse(state.canRedo)
        XCTAssertFalse(state.canGroup)
        XCTAssertFalse(state.canUngroup)
        XCTAssertFalse(state.canDelete)

        // Tiny mask below minDrawExtent is ignored
        XCTAssertFalse(state.addMask(normalizedRect: CGRect(x: 0.1, y: 0.1, width: 0.01, height: 0.01)))
        XCTAssertEqual(state.maskCount, 0)

        // Add rect + ellipse masks
        XCTAssertTrue(state.addMask(normalizedRect: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.2), type: .rect))
        XCTAssertTrue(state.addMask(normalizedRect: CGRect(x: 0.5, y: 0.4, width: 0.25, height: 0.2), type: .ellipse))
        XCTAssertEqual(state.maskCount, 2)
        XCTAssertEqual(state.cardCount, 2)
        XCTAssertEqual(state.selectedIndices, [1])
        XCTAssertTrue(state.canUndo)

        // Multi-select + Group -> Ungroup
        state.toggleSelection(at: 0)
        XCTAssertTrue(state.canGroup)
        XCTAssertFalse(state.canUngroup)
        state.groupSelected()
        XCTAssertEqual(state.cardCount, 1)
        XCTAssertFalse(state.canGroup, "Already-grouped masks should disable Group")
        XCTAssertTrue(state.canUngroup)

        state.ungroupSelected()
        XCTAssertEqual(state.cardCount, 2)
        XCTAssertTrue(state.canGroup)
        XCTAssertFalse(state.canUngroup)

        // Move clamping to [0, 1]
        state.moveMask(at: 0, normalizedDelta: CGSize(width: 2.0, height: -2.0))
        XCTAssertEqual(state.block.masks[0].x, 0.7, accuracy: 0.001)
        XCTAssertEqual(state.block.masks[0].y, 0.0, accuracy: 0.001)

        // Resize clamping to minResizeExtent (0.025)
        state.resizeMask(at: 0, handle: .bottomRight, normalizedDelta: CGSize(width: -1.0, height: -1.0))
        XCTAssertEqual(state.block.masks[0].w, ImageOcclusionEditorState.minResizeExtent, accuracy: 0.001)
        XCTAssertEqual(state.block.masks[0].h, ImageOcclusionEditorState.minResizeExtent, accuracy: 0.001)

        // Replace image
        state.replaceImage(hash: replacementHash, alt: "Brachial plexus")
        XCTAssertEqual(state.block.image, "asset:\(replacementHash)")
        XCTAssertEqual(state.block.alt, "Brachial plexus")

        // Delete + Undo + Redo + Redo-clear on new mutation
        state.selectedIndices = [1]
        state.deleteSelected()
        XCTAssertEqual(state.maskCount, 1)
        XCTAssertTrue(state.selectedIndices.isEmpty)

        state.undo()
        XCTAssertEqual(state.maskCount, 2)
        XCTAssertTrue(state.canRedo)

        state.redo()
        XCTAssertEqual(state.maskCount, 1)

        state.setMode(.hideOne)
        XCTAssertEqual(state.block.mode, .hideOne)
        XCTAssertFalse(state.canRedo, "New mutation must clear redoStack")

        // Top-left corner badge clamping & small-mask centering
        let canvas = CGSize(width: 320, height: 220)
        let edgeBadge = OcclusionCornerMaskBadge.position(
            maskOrigin: CGPoint(x: 0, y: 0),
            maskSize: CGSize(width: 90, height: 40),
            canvasSize: canvas
        )
        XCTAssertGreaterThanOrEqual(edgeBadge.x, OcclusionCornerMaskBadge.diameter / 2.0)
        XCTAssertGreaterThanOrEqual(edgeBadge.y, OcclusionCornerMaskBadge.diameter / 2.0)

        let tinyBadge = OcclusionCornerMaskBadge.position(
            maskOrigin: CGPoint(x: 100, y: 80),
            maskSize: CGSize(width: 12, height: 12),
            canvasSize: canvas
        )
        XCTAssertEqual(tinyBadge.x, 106, accuracy: 0.5)
        XCTAssertEqual(tinyBadge.y, 86, accuracy: 0.5)
    }

    @MainActor
    func testUnifiedToolbarAndQuickCaptureRenderAcrossIPhoneDuoAndIPadLightAndDark() async throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = RemStore.nowMs()
        let deck = try await store.createDeck(name: "Anatomy", color: "#5a47e8", nowMs: now - 200)

        // Generate a crisp schematic diagram PNG asset for real occlusion rendering
        let diagramSize = CGSize(width: 640, height: 380)
        let diagramRenderer = UIGraphicsImageRenderer(size: diagramSize)
        let diagramUIImage = diagramRenderer.image { ctx in
            UIColor(hex: 0xFAF9F7).setFill()
            ctx.fill(CGRect(origin: .zero, size: diagramSize))
            UIColor(hex: 0xD9D6D2).setStroke()
            let strokePath = UIBezierPath()
            strokePath.lineWidth = 3
            strokePath.move(to: CGPoint(x: 110, y: 95))
            strokePath.addLine(to: CGPoint(x: 240, y: 95))
            strokePath.move(to: CGPoint(x: 110, y: 190))
            strokePath.addLine(to: CGPoint(x: 240, y: 190))
            strokePath.move(to: CGPoint(x: 110, y: 285))
            strokePath.addLine(to: CGPoint(x: 240, y: 285))
            strokePath.move(to: CGPoint(x: 410, y: 95))
            strokePath.addLine(to: CGPoint(x: 530, y: 190))
            strokePath.move(to: CGPoint(x: 410, y: 285))
            strokePath.addLine(to: CGPoint(x: 530, y: 190))
            strokePath.stroke()

            let labels = ["Superior", "Middle", "Inferior"]
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .semibold),
                .foregroundColor: UIColor(hex: 0x1C1917),
            ]
            for (idx, text) in labels.enumerated() {
                let y = CGFloat(75 + idx * 95)
                let box = CGRect(x: 240, y: y, width: 170, height: 44)
                UIColor.white.setFill()
                UIBezierPath(roundedRect: box, cornerRadius: 10).fill()
                UIColor(hex: 0xECEAE7).setStroke()
                UIBezierPath(roundedRect: box, cornerRadius: 10).stroke()
                (text as NSString).draw(at: CGPoint(x: 280, y: y + 9), withAttributes: attrs)
            }
        }
        let diagramData = try XCTUnwrap(diagramUIImage.pngData())
        let diagramHash = try await store.putAsset(mime: "image/png", bytes: diagramData)

        let clozeCard = try await store.createCard(
            deckId: deck.id,
            front: "The **brachial plexus** has three trunks: {{c1::superior (C5–C6)}}, {{c2::middle (C7)}}, and {{c3::inferior (C8–T1)}}.",
            back: "Superior trunk injury → *Erb–Duchenne palsy* (`waiter's tip`); inferior trunk → *Klumpke palsy*.",
            tags: ["neuro", "upper-limb"],
            nowMs: now - 100
        )

        let occBlock = OcclusionBlock(
            v: 1,
            image: "asset:\(diagramHash)",
            mode: .hideAll,
            alt: "Brachial plexus trunks",
            masks: [
                OcclusionMask(id: 1, type: .rect, x: 0.37, y: 0.19, w: 0.27, h: 0.13),
                OcclusionMask(id: 2, type: .rect, x: 0.37, y: 0.44, w: 0.27, h: 0.13),
                OcclusionMask(id: 3, type: .ellipse, x: 0.37, y: 0.69, w: 0.27, h: 0.13),
            ]
        )
        let occFront = ImageOcclusionParser.composeDocument(
            header: "Brachial plexus trunks",
            block: occBlock,
            syncAltFromHeader: true
        )
        let occCards = try await store.createCardOrCloze(
            deckId: deck.id,
            front: occFront,
            back: "C5–T1 roots converge into Superior, Middle, and Inferior trunks.",
            tags: ["anatomy"],
            nowMs: now - 50
        )
        let occCard = try XCTUnwrap(occCards.first)

        let appState = AppState(store: store)
        await appState.refreshAll()

        let iPhoneSize = CGSize(width: 393, height: 852)
        let duoWideSize = CGSize(width: 820, height: 669)
        let iPadPageSize = CGSize(width: 740, height: 834)

        // 1. QuickCaptureSheet (Card Edit Mode) across iPhone, Duo, and iPad
        let captureIPhoneLight = await renderWithHostingController(
            QuickCaptureSheet(appState: appState, initialDeckId: deck.id, editingCard: clozeCard, onSaved: nil),
            size: iPhoneSize,
            interfaceStyle: .light,
            settleMs: 320
        )
        let captureIPhoneDark = await renderWithHostingController(
            QuickCaptureSheet(appState: appState, initialDeckId: deck.id, editingCard: clozeCard, onSaved: nil),
            size: iPhoneSize,
            interfaceStyle: .dark,
            settleMs: 320
        )
        let lumPhoneLight = try inspectRenderedImage(captureIPhoneLight, expectedSize: iPhoneSize, label: "QuickCapture(iPhone,light)")
        let lumPhoneDark = try inspectRenderedImage(captureIPhoneDark, expectedSize: iPhoneSize, label: "QuickCapture(iPhone,dark)")
        XCTAssertGreaterThan(lumPhoneLight, lumPhoneDark + 80)
        exportScreenshotIfConfigured(captureIPhoneLight, filename: "swiftui-capture-iphone-light.png")
        exportScreenshotIfConfigured(captureIPhoneDark, filename: "swiftui-capture-iphone-dark.png")

        let captureDuoLight = await renderWithHostingController(
            QuickCaptureSheet(appState: appState, initialDeckId: deck.id, editingCard: occCard, onSaved: nil),
            size: duoWideSize,
            interfaceStyle: .light,
            settleMs: 320
        )
        _ = try inspectRenderedImage(captureDuoLight, expectedSize: duoWideSize, label: "QuickCapture(Duo,occlusion,light)")
        exportScreenshotIfConfigured(captureDuoLight, filename: "swiftui-capture-duo-occlusion-light.png")

        let captureIPadLight = await renderWithHostingController(
            QuickCaptureSheet(appState: appState, initialDeckId: deck.id, editingCard: occCard, onSaved: nil),
            size: iPadPageSize,
            interfaceStyle: .light,
            settleMs: 320
        )
        _ = try inspectRenderedImage(captureIPadLight, expectedSize: iPadPageSize, label: "QuickCapture(iPad,occlusion,light)")
        exportScreenshotIfConfigured(captureIPadLight, filename: "swiftui-capture-ipad-occlusion-light.png")

        // 2. Live ImageOcclusionInlineCanvasView + RemUnifiedCapsuleToolbar across iPhone, Duo, iPad (Light & Dark)
        let liveOcclusionState = ImageOcclusionEditorState(block: occBlock)
        liveOcclusionState.selectedIndices = [0]

        func occlusionCanvasHarness(metrics: RemViewportMetrics) -> some View {
            NavigationStack {
                ImageOcclusionInlineCanvasView(state: liveOcclusionState, store: store)
                    .background(RemColor.bg)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") {} }
                        ToolbarItem(placement: .principal) {
                            Text(liveOcclusionState.compactSummaryText)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(RemColor.bgInset)
                                .clipShape(Capsule())
                        }
                        ToolbarItem(placement: .confirmationAction) { Button("Done") {}.fontWeight(.semibold) }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        RemUnifiedCapsuleToolbar(metrics: metrics) {
                            RemToolbarIconButton(
                                systemName: "arrow.uturn.backward",
                                label: "Undo",
                                isDisabled: !liveOcclusionState.canUndo,
                                barHeight: metrics.barHeight
                            ) {}
                        } center: {
                            RemToolbarSegmentedToggle(
                                selection: Binding(get: { liveOcclusionState.shape }, set: { liveOcclusionState.shape = $0 }),
                                options: [
                                    RemToolbarSegmentedOption(value: .rect, systemImage: "rectangle", label: "Rect"),
                                    RemToolbarSegmentedOption(value: .ellipse, systemImage: "circle", label: "Ellipse"),
                                ],
                                showTitles: false,
                                barHeight: metrics.barHeight
                            )
                            RemToolbarPillButton(
                                title: "Hide all",
                                systemImage: "eye.slash",
                                accessibilityLabel: "Hide all, guess one",
                                style: .subtle,
                                barHeight: metrics.barHeight
                            ) {}
                        } trailing: {
                            RemToolbarIconButton(
                                systemName: "ellipsis",
                                label: "More",
                                barHeight: metrics.barHeight
                            ) {}
                        }
                    }
            }
            .tint(RemColor.accent)
        }

        let occIPhoneLight = await renderWithHostingController(
            occlusionCanvasHarness(metrics: RemViewportMetrics(size: iPhoneSize)),
            size: iPhoneSize,
            interfaceStyle: .light,
            settleMs: 320
        )
        _ = try inspectRenderedImage(occIPhoneLight, expectedSize: iPhoneSize, label: "InlineOcclusion(iPhone,light)")
        exportScreenshotIfConfigured(occIPhoneLight, filename: "swiftui-occlusion-iphone-light.png")

        let occDuoLight = await renderWithHostingController(
            occlusionCanvasHarness(metrics: RemViewportMetrics(size: duoWideSize)),
            size: duoWideSize,
            interfaceStyle: .light,
            settleMs: 320
        )
        let occDuoDark = await renderWithHostingController(
            occlusionCanvasHarness(metrics: RemViewportMetrics(size: duoWideSize)),
            size: duoWideSize,
            interfaceStyle: .dark,
            settleMs: 320
        )
        let lumDuoLight = try inspectRenderedImage(occDuoLight, expectedSize: duoWideSize, label: "InlineOcclusion(Duo,light)")
        let lumDuoDark = try inspectRenderedImage(occDuoDark, expectedSize: duoWideSize, label: "InlineOcclusion(Duo,dark)")
        XCTAssertGreaterThan(lumDuoLight, lumDuoDark + 50)
        exportScreenshotIfConfigured(occDuoLight, filename: "swiftui-occlusion-duo-light.png")
        exportScreenshotIfConfigured(occDuoDark, filename: "swiftui-occlusion-duo-dark.png")

        let occIPadLight = await renderWithHostingController(
            occlusionCanvasHarness(metrics: RemViewportMetrics(size: iPadPageSize)),
            size: iPadPageSize,
            interfaceStyle: .light,
            settleMs: 320
        )
        _ = try inspectRenderedImage(occIPadLight, expectedSize: iPadPageSize, label: "InlineOcclusion(iPad,light)")
        exportScreenshotIfConfigured(occIPadLight, filename: "swiftui-occlusion-ipad-light.png")
    }

    @MainActor
    func testDuoSearchExpandAndRandomTransitions() async throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = RemStore.nowMs()
        let deckA = try await store.createDeck(name: "Systems::Rust", color: "#5a47e8", nowMs: now - 200)
        let deckB = try await store.createDeck(name: "Medicine::Cardiology", color: "#d64545", nowMs: now - 150)
        _ = try await store.createCard(
            deckId: deckA.id,
            front: "What does Pin<P> guarantee?",
            back: "Pointee cannot move unless Unpin.",
            tags: ["rust"],
            nowMs: now - 100
        )
        _ = try await store.createCard(
            deckId: deckB.id,
            front: "Primary pacemaker?",
            back: "SA node.",
            tags: ["cardiology"],
            nowMs: now - 50
        )

        let appState = AppState(store: store)
        appState.hasDismissedOnboarding = true
        await appState.refreshAll()

        let compactSize = CGSize(width: 466, height: 678)
        let regularSize = CGSize(width: 669, height: 951)

        let driver = SizeClassTransitionDriver(horizontal: .compact, vertical: .regular)
        let hostView = SizeClassTransitionHost(appState: appState, driver: driver)
        let controller = UIHostingController(rootView: hostView)
        controller.traitOverrides.horizontalSizeClass = .compact
        controller.traitOverrides.verticalSizeClass = .regular

        let windowScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let window = windowScene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(origin: .zero, size: compactSize))
        window.frame = CGRect(origin: .zero, size: compactSize)
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.verticalSizeClass = .regular
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            controller.view.endEditing(true)
            window.isHidden = true
            window.rootViewController = nil
        }

        func settle(_ ms: UInt64 = 120) async {
            window.setNeedsLayout()
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(ms))
            window.layoutIfNeeded()
        }

        func setSizeClass(_ horizontal: UIUserInterfaceSizeClass, size: CGSize) async {
            driver.horizontal = horizontal == .regular ? .regular : .compact
            window.frame = CGRect(origin: .zero, size: size)
            window.traitOverrides.horizontalSizeClass = horizontal
            controller.traitOverrides.horizontalSizeClass = horizontal
            controller.view.traitOverrides.horizontalSizeClass = horizontal
            await settle(120)
        }

        await settle(120)

        // Scenario 1: Compact -> click Search -> activate search field -> expand to Regular (empty query)
        appState.selectedTab = .search
        await settle(150)
        // Find any UISearchBar and activate it like tapping the Search tab on Duo.
        func findViews<T: UIView>(ofType _: T.Type, in root: UIView) -> [T] {
            var out: [T] = []
            if let match = root as? T { out.append(match) }
            for sub in root.subviews { out.append(contentsOf: findViews(ofType: T.self, in: sub)) }
            return out
        }
        let compactSearchBars = findViews(ofType: UISearchBar.self, in: window)
        XCTAssertFalse(compactSearchBars.isEmpty, "Compact SearchView should present a native UISearchBar")
        for searchBar in compactSearchBars {
            _ = searchBar.becomeFirstResponder()
            _ = searchBar.searchTextField.becomeFirstResponder()
        }
        await settle(120)
        await setSizeClass(.regular, size: regularSize)
        await settle(150)
        XCTAssertEqual(
            appState.selectedTab,
            .search,
            "Expanding from compact Search tab to regular width should preserve selectedTab == .search"
        )
        let regularSearchBars = findViews(ofType: UISearchBar.self, in: window)
        XCTAssertFalse(regularSearchBars.isEmpty, "Regular-width SearchView should keep native UISearchBar mounted")

        // Scenario 2: Back to Compact -> Search with text -> expand to Regular
        await setSizeClass(.compact, size: compactSize)
        XCTAssertEqual(appState.selectedTab, .search, "Folding from regular Search tab should remain on Search tab")
        appState.globalSearchText = "Pin"
        await settle(150)
        await setSizeClass(.regular, size: regularSize)
        await settle(150)
        XCTAssertEqual(appState.globalSearchText, "Pin")
        XCTAssertEqual(appState.selectedTab, .search)

        // Scenario 3: Leave Search in Regular, navigate across tabs & nested decks, open/close Settings
        appState.globalSearchText = ""
        appState.selectedTab = .today
        await settle(200)
        for tab: RemTab in [.today, .decks, .stats, .search, .decks, .today] {
            appState.selectedTab = tab
            if tab == .decks {
                appState.compactDecksNavPath = [deckA.id]
                await settle(80)
                appState.compactDecksNavPath = [deckB.id]
            }
            await settle(80)
        }
        appState.openSettings()
        await settle(80)
        appState.showSettingsSheet = false
        await settle(80)

        // Scenario 4: Rapid compact <-> regular transitions while switching tabs/search/decks
        for step in 0..<6 {
            let toRegular = (step % 2 == 0)
            if toRegular {
                appState.selectedTab = .search
                appState.globalSearchText = step == 0 ? "" : "Cardio"
                await settle(100)
                await setSizeClass(.regular, size: regularSize)
                XCTAssertEqual(appState.selectedTab, .search)
            } else {
                appState.selectedTab = .decks
                appState.compactDecksNavPath = [deckA.id]
                await settle(100)
                await setSizeClass(.compact, size: compactSize)
                XCTAssertEqual(appState.selectedTab, .decks)
            }
        }
    }

    @MainActor
    func testAsyncRemStoreOpenAndGlobalSearchSheetRender() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rem-async-open-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("collection.sqlite3").path
        let store = try await RemStore.open(dbPath: dbPath, credentialStore: InMemoryCredentialStore())
        let now = RemStore.nowMs()
        let deck = try await store.createDeck(name: "Algorithms", color: "#5a47e8", nowMs: now)
        _ = try await store.createCard(
            deckId: deck.id,
            front: "What is Dijkstra's time complexity with a binary heap?",
            back: "O((V + E) log V).",
            tags: ["graphs"],
            nowMs: now + 1
        )

        let appState = AppState(store: store)
        await appState.refreshAll()
        appState.selectedTab = .search
        appState.globalSearchText = "Dijkstra"

        // Verify unified SearchView renders cleanly in both light and dark modes on regular width.
        let regularSize = RenderViewport.ipadPortrait.size
        let lightSearch = await renderWithHostingController(
            SearchView(appState: appState),
            size: regularSize,
            interfaceStyle: .light,
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular,
            settleMs: 250
        )
        let darkSearch = await renderWithHostingController(
            SearchView(appState: appState),
            size: regularSize,
            interfaceStyle: .dark,
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular,
            settleMs: 250
        )
        let lightLum = try inspectRenderedImage(lightSearch, expectedSize: regularSize, label: "SearchView(regular,light)")
        let darkLum = try inspectRenderedImage(darkSearch, expectedSize: regularSize, label: "SearchView(regular,dark)")
        XCTAssertGreaterThan(lightLum, darkLum + 40)

        // Verify compact <-> regular width sync preserves selectedTab == .search and query text.
        appState.globalSearchText = "Dijkstra"
        appState.selectedTab = .search
        appState.syncForRegularWidth()
        XCTAssertEqual(appState.selectedTab, .search)
        XCTAssertEqual(appState.globalSearchText, "Dijkstra")

        appState.syncForCompactWidth()
        XCTAssertEqual(appState.selectedTab, .search)
        XCTAssertEqual(appState.globalSearchText, "Dijkstra")
    }

    @MainActor
    func testRegularSplitViewSidebarCyclingAndGlobalSearchSheetNoCrash() async throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = RemStore.nowMs()
        let deckA = try await store.createDeck(name: "Systems::Rust", color: "#5a47e8", nowMs: now - 200)
        let deckB = try await store.createDeck(name: "Medicine::Cardiology", color: "#d64545", nowMs: now - 150)
        _ = try await store.createCard(
            deckId: deckA.id,
            front: "What does Pin<P> guarantee?",
            back: "Pointee cannot move unless Unpin.",
            tags: ["rust"],
            nowMs: now - 100
        )
        _ = try await store.createCard(
            deckId: deckB.id,
            front: "Primary pacemaker?",
            back: "SA node.",
            tags: ["cardiology"],
            nowMs: now - 50
        )

        let appState = AppState(store: store)
        appState.hasDismissedOnboarding = true
        await appState.refreshAll()

        // Verify Cmd+2 (`triggerKeyboardSelectTab(.decks)`) selects `.decks` without teleporting
        // to an unvisited deck or bouncing back to `.today`.
        appState.activeDeckId = nil
        appState.compactDecksNavPath = []
        appState.selectedTab = .today
        appState.triggerKeyboardSelectTab(.decks)
        XCTAssertEqual(appState.selectedTab, .decks)
        XCTAssertNil(appState.activeDeckId, "Cmd+2 must not teleport activeDeckId to an unvisited deck")
        XCTAssertTrue(appState.compactDecksNavPath.isEmpty, "Cmd+2 must not push an unvisited deck onto compactDecksNavPath")

        // Rapidly cycling all 4 unified tabs + pushing/popping DeckDetailView + presenting Settings
        // on regular width must never crash.
        let regularSize = RenderViewport.duoLandscape.size
        let driver = SizeClassTransitionDriver(horizontal: .regular, vertical: .regular)
        let controller = UIHostingController(rootView: SizeClassTransitionHost(appState: appState, driver: driver))
        controller.traitOverrides.horizontalSizeClass = .regular
        controller.traitOverrides.verticalSizeClass = .regular

        let windowScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let window = windowScene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(origin: .zero, size: regularSize))
        window.frame = CGRect(origin: .zero, size: regularSize)
        window.traitOverrides.horizontalSizeClass = .regular
        window.traitOverrides.verticalSizeClass = .regular
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            controller.view.endEditing(true)
            window.isHidden = true
            window.rootViewController = nil
        }

        func settle(_ ms: UInt64 = 150) async {
            window.setNeedsLayout()
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(ms))
            window.layoutIfNeeded()
        }

        await settle(250)

        let tabCycle: [RemTab] = [.today, .decks, .stats, .search, .decks, .today, .stats, .decks]
        for (idx, tab) in tabCycle.enumerated() {
            appState.selectedTab = tab
            if tab == .decks {
                appState.compactDecksNavPath = idx % 2 == 0 ? [deckA.id] : [deckB.id]
            }
            await settle(100)
        }
        appState.openSettings()
        await settle(120)
        appState.showSettingsSheet = false
        await settle(120)

        // Trigger Search via keyboard shortcut on regular width, query, and jump into deckA on Decks tab.
        let prevSearchToken = appState.searchFocusRequestToken
        appState.triggerKeyboardSearch()
        await settle(250)
        XCTAssertEqual(appState.selectedTab, .search)
        XCTAssertEqual(appState.searchFocusRequestToken, prevSearchToken + 1)
        appState.globalSearchText = "Pin"
        await settle(200)

        appState.selectedTab = .decks
        appState.compactDecksNavPath = [deckA.id]
        appState.activeDeckId = deckA.id
        appState.globalSearchText = ""
        await settle(250)
        XCTAssertEqual(appState.selectedTab, .decks)
        XCTAssertEqual(appState.compactDecksNavPath, [deckA.id])

        // Delete active deck -> stays on `.decks` tab (never bounces to `.today`),
        // prunes deleted deck from nav path, and clears activeDeckId.
        await appState.deleteDeck(id: deckA.id)
        await settle(150)
        XCTAssertEqual(appState.selectedTab, .decks)
        XCTAssertTrue(appState.compactDecksNavPath.isEmpty)
        XCTAssertNil(appState.activeDeckId)
    }

    // MARK: - PR #326 Regression & Large-Collection Invariant Tests

    @MainActor
    func testLargeCollectionRootTabViewFourTabsNoOverflowAndBadgeCap() async throws {
        // 1. Unit assertions for RootTabView.formatDueBadge capping.
        XCTAssertNil(RootTabView.formatDueBadge(0))
        XCTAssertNil(RootTabView.formatDueBadge(-5))
        XCTAssertEqual(RootTabView.formatDueBadge(1), "1")
        XCTAssertEqual(RootTabView.formatDueBadge(99), "99")
        XCTAssertEqual(RootTabView.formatDueBadge(100), "99+")
        XCTAssertEqual(RootTabView.formatDueBadge(1964), "99+")

        // 2. Seed realistic 188-deck / 1,420-due-card large collection and verify fast seeding.
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let seedStart = CFAbsoluteTimeGetCurrent()
        try await RemApp.seedLargeUITestFixture(store: store)
        let seedElapsed = CFAbsoluteTimeGetCurrent() - seedStart
        XCTAssertLessThan(seedElapsed, 5.0, "Large fixture seeding took \(seedElapsed)s (expected fast single-tx import)")

        let appState = AppState(store: store)
        appState.hasDismissedOnboarding = true
        appState.collapsedDeckPaths = []
        await appState.refreshAll()
        appState.selectedTab = .today

        XCTAssertEqual(appState.decks.count, 188, "Large fixture should seed 188 nested decks")
        XCTAssertEqual(appState.todaySummary?.totalDue, 1420, "Large fixture should have 1,420 due cards (>1,000)")
        XCTAssertEqual(RootTabView.formatDueBadge(Int(appState.todaySummary?.totalDue ?? 0)), "99+")

        // 3. Render RootTabView across compact and regular viewports (including iPad Portrait)
        //    and assert strictly 4 static tabs, zero dynamic deck tabs, zero More overflow, and capped badge.
        let viewports: [RenderViewport] = [
            .iphone,
            .duoPortrait,
            .ipadPortrait,
            .ipadLandscape,
        ]
        for viewport in viewports {
            let image = try await renderAndInspectWithHostingController(
                RootTabView(appState: appState),
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 320
            ) { context, _ in
                let tabControllers = context.allViewControllers().compactMap { $0 as? UITabBarController }
                XCTAssertFalse(
                    tabControllers.isEmpty,
                    "\(viewport.name): expected hosted UITabBarController inside RootTabView"
                )
                for tabController in tabControllers {
                    XCTAssertEqual(
                        tabController.tabs.count,
                        4,
                        "\(viewport.name): RootTabView with 188 decks must strictly have 4 tabs (found \(tabController.tabs.count))"
                    )
                    let tabTitles = tabController.tabs.map(\.title)
                    XCTAssertEqual(
                        tabTitles.prefix(3),
                        ["Today", "Decks", "Stats"],
                        "\(viewport.name): first 3 tabs must be Today, Decks, Stats"
                    )
                    let todayTab = tabController.tabs.first
                    XCTAssertEqual(
                        todayTab?.badgeValue,
                        "99+",
                        "\(viewport.name): Today tab badge must be capped at '99+' for 1,420 due cards"
                    )
                    let barItems = tabController.tabBar.items ?? []
                    XCTAssertLessThanOrEqual(
                        barItems.count,
                        4,
                        "\(viewport.name): UITabBar item count must never exceed 4 (found \(barItems.count))"
                    )
                    XCTAssertFalse(
                        barItems.contains { ($0.title ?? "").localizedCaseInsensitiveContains("More") },
                        "\(viewport.name): UITabBar must never show a 'More' overflow tab"
                    )
                    for item in barItems {
                        if let badge = item.badgeValue {
                            XCTAssertEqual(badge, "99+", "\(viewport.name): unexpected uncapped badge '\(badge)'")
                        }
                    }
                }
            }
            _ = try inspectRenderedImage(image, expectedSize: viewport.size, label: "LargeRootTabView(\(viewport.name))")
            exportScreenshotIfConfigured(image, filename: "large-root-\(viewport.name)-light.png")
        }
    }

    @MainActor
    func testDeckTreeBuilderPrecomputedCountsAndLargeTreeLatency() async throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        try await RemApp.seedLargeUITestFixture(store: store)
        let summary = try await store.getTodaySummary()
        XCTAssertEqual(summary.decks.count, 188)

        let roots = DeckTreeBuilder.build(from: summary.decks)
        XCTAssertEqual(roots.count, 4, "Expected 4 top-level roots (Anatomy, Physiology, Pharmacology, Systems)")

        let anatomyRoot = try XCTUnwrap(roots.first { $0.path == "Anatomy" })
        XCTAssertEqual(anatomyRoot.subtreeDeckCount, 87)
        XCTAssertEqual(anatomyRoot.subdeckCount, 86)
        XCTAssertEqual(anatomyRoot.dueCount, 720)

        let greysNode = try XCTUnwrap(anatomyRoot.children.first { $0.path == "Anatomy::Greys" })
        XCTAssertEqual(greysNode.subtreeDeckCount, 43)
        XCTAssertEqual(greysNode.subdeckCount, 42)
        XCTAssertEqual(greysNode.dueCount, 360)

        let greysBackNode = try XCTUnwrap(greysNode.children.first { $0.path == "Anatomy::Greys::back" })
        XCTAssertEqual(greysBackNode.subtreeDeckCount, 7)
        XCTAssertEqual(greysBackNode.subdeckCount, 6)
        XCTAssertEqual(greysBackNode.dueCount, 60)

        let greysMuscles = try XCTUnwrap(greysBackNode.children.first { $0.path == "Anatomy::Greys::back::muscles" })
        XCTAssertEqual(greysMuscles.subtreeDeckCount, 1)
        XCTAssertEqual(greysMuscles.subdeckCount, 0)
        XCTAssertEqual(greysMuscles.dueCount, 10)

        // Verify duplicate leaf names under separate parents coexist cleanly.
        let netterMuscles = try XCTUnwrap(
            DeckTreeBuilder.flatten(roots, collapsed: []).first { $0.path == "Anatomy::Netter::back::muscles" }
        )
        XCTAssertEqual(netterMuscles.label, "muscles")
        XCTAssertNotEqual(netterMuscles.id, greysMuscles.id)

        // Verify virtual folder nodes (node.deck == nil) have subtreeDeckCount == subdeckCount.
        let virtualSummaries = [
            DeckSummaryDto(
                id: "d1",
                name: "VirtualRoot::Branch::LeafA",
                color: "#5a47e8",
                icon: nil,
                totalCards: 5,
                dueCount: 2,
                newDueCount: 1,
                masteredRatio: 0.0,
                desiredRetention: 0.9
            ),
            DeckSummaryDto(
                id: "d2",
                name: "VirtualRoot::Branch::LeafB",
                color: "#5a47e8",
                icon: nil,
                totalCards: 7,
                dueCount: 3,
                newDueCount: 2,
                masteredRatio: 0.0,
                desiredRetention: 0.9
            ),
        ]
        let virtualRoots = DeckTreeBuilder.build(from: virtualSummaries)
        let virtualRoot = try XCTUnwrap(virtualRoots.first)
        XCTAssertNil(virtualRoot.deck)
        XCTAssertEqual(virtualRoot.subtreeDeckCount, 2)
        XCTAssertEqual(virtualRoot.subdeckCount, 2)
        XCTAssertEqual(virtualRoot.subtreeDeckIds.count, 2)

        // Latency budget: 50 full build + flatten passes on 188 nested decks must average < 50ms/pass.
        let iterations = 50
        let start = CFAbsoluteTimeGetCurrent()
        var totalFlattened = 0
        for _ in 0..<iterations {
            let built = DeckTreeBuilder.build(from: summary.decks)
            let flat = DeckTreeBuilder.flatten(built, collapsed: [])
            totalFlattened += flat.count
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        let avgMs = elapsedMs / Double(iterations)
        XCTAssertEqual(totalFlattened, 188 * iterations)
        XCTAssertLessThan(
            avgMs,
            50.0,
            "DeckTreeBuilder build+flatten on 188 decks averaged \(String(format: "%.2f", avgMs))ms (budget < 50ms)"
        )
    }

    @MainActor
    func testDeckDetailViewNoSearchControllerInlineFilterAndNoDuplicateSubtitle() async throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        try await RemApp.seedLargeUITestFixture(store: store)
        let appState = AppState(store: store)
        appState.hasDismissedOnboarding = true
        await appState.refreshAll()

        let parentDeck = try XCTUnwrap(appState.decks.first { $0.name == "Anatomy::Greys::back" })
        let leafDeck = try XCTUnwrap(appState.decks.first { $0.name == "Anatomy::Greys::back::muscles" })

        // 1. Parent deck with 0 direct cards (6 subdecks): inline filter must be HIDDEN,
        //    and ZERO UISearchControllers may be attached inside UITabBarController.
        appState.selectedTab = .decks
        appState.compactDecksNavPath = [parentDeck.id]
        appState.activeDeckId = parentDeck.id

        for viewport in [RenderViewport.duoPortrait, RenderViewport.ipadPortrait] {
            _ = try await renderAndInspectWithHostingController(
                RootTabView(appState: appState),
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 360
            ) { context, image in
                let attachedSearchControllers = context.allViewControllers().compactMap { $0.navigationItem.searchController }
                XCTAssertTrue(
                    attachedSearchControllers.isEmpty,
                    "DeckDetailView(0-direct-cards, \(viewport.name)): must never attach UISearchController inside UITabBarController"
                )
                let searchBars = context.inspector.views(ofType: UISearchBar.self)
                XCTAssertTrue(
                    searchBars.isEmpty,
                    "DeckDetailView(0-direct-cards, \(viewport.name)): inline card filter must stay hidden when deck has 0 direct cards (found \(searchBars.count))"
                )
                // Match the metadata subtitle pattern ("60 cards ·" / "60 due") rather than
                // the body note "All 60 cards live in the subdecks above."
                let textBoxes = context.inspector.recognizedTextBoxes(in: image)
                let duplicateSubtitles = textBoxes.filter { box in
                    box.text.localizedCaseInsensitiveContains("60 cards")
                        && box.text.localizedCaseInsensitiveContains("60 due")
                }
                XCTAssertLessThanOrEqual(
                    duplicateSubtitles.count,
                    1,
                    "DeckDetailView(0-direct-cards, \(viewport.name)): duplicate subtitle rendered \(duplicateSubtitles.count) times"
                )
            }
        }

        // 2. Leaf deck with 10 direct cards on regular widths (duoPortrait 669pt & ipadPortrait 834pt):
        //    native .searchable attaches 1 UISearchController + 1 UISearchBar, and no duplicate
        //    subtitle inside the detail pane (excluding the adjacent NavigationSplitView sidebar).
        appState.selectedTab = .decks
        appState.compactDecksNavPath = [leafDeck.id]
        appState.selectedDeckIdInDecksTab = leafDeck.id
        appState.activeDeckId = leafDeck.id

        for viewport in [RenderViewport.duoPortrait, RenderViewport.ipadPortrait] {
            _ = try await renderAndInspectWithHostingController(
                RootTabView(appState: appState),
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 360
            ) { context, image in
                let attachedSearchControllers = context.allViewControllers().compactMap { $0.navigationItem.searchController }
                XCTAssertEqual(
                    attachedSearchControllers.count,
                    1,
                    "DeckDetailView(leaf, \(viewport.name)): expected 1 native UISearchController for direct cards (found \(attachedSearchControllers.count))"
                )
                let searchBars = context.inspector.views(ofType: UISearchBar.self)
                XCTAssertEqual(
                    searchBars.count,
                    1,
                    "DeckDetailView(leaf, \(viewport.name)): expected 1 native search bar for direct cards (found \(searchBars.count))"
                )
                let textBoxes = context.inspector.recognizedTextBoxes(in: image)
                let subtitleMatches = textBoxes.filter { box in
                    box.text.localizedCaseInsensitiveContains("10 cards")
                        && box.text.localizedCaseInsensitiveContains("10 due")
                }
                XCTAssertLessThanOrEqual(
                    subtitleMatches.count,
                    1,
                    "DeckDetailView(leaf, \(viewport.name)): summary metadata subtitle rendered \(subtitleMatches.count) times in detail pane"
                )
            }
        }
    }

    @MainActor
    func testTodayViewRendersLargeCollectionLazilyWithoutHang() async throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        try await RemApp.seedLargeUITestFixture(store: store)
        let appState = AppState(store: store)
        appState.hasDismissedOnboarding = true
        appState.collapsedDeckPaths = []
        await appState.refreshAll()
        XCTAssertEqual(appState.decks.count, 188)

        for viewport in [RenderViewport.iphone, RenderViewport.ipadPortrait, RenderViewport.ipadLandscape] {
            let start = CFAbsoluteTimeGetCurrent()
            let lightImg = await renderWithHostingController(
                TodayView(appState: appState),
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 250
            )
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            XCTAssertLessThan(
                elapsed,
                5.0,
                "TodayView(\(viewport.name)) with 188 expanded decks took \(String(format: "%.2f", elapsed))s (possible eager layout/shadow hang)"
            )

            let darkImg = await renderWithHostingController(
                TodayView(appState: appState),
                viewport: viewport,
                interfaceStyle: .dark,
                settleMs: 250
            )
            let lightLum = try inspectRenderedImage(lightImg, expectedSize: viewport.size, label: "LargeTodayView(\(viewport.name),light)")
            let darkLum = try inspectRenderedImage(darkImg, expectedSize: viewport.size, label: "LargeTodayView(\(viewport.name),dark)")
            XCTAssertGreaterThan(lightLum, darkLum + 35)
            exportScreenshotIfConfigured(lightImg, filename: "large-today-\(viewport.name)-light.png")
        }
    }

    @MainActor
    func testAppStateNavigationInvariantsAndRegularSearchFocus() async throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = RemStore.nowMs()
        let parent = try await store.createDeck(name: "Bio", color: "#1e9b5e", nowMs: now - 300)
        let childA = try await store.createDeck(name: "Bio::Cells", color: "#1e9b5e", nowMs: now - 200)
        let childB = try await store.createDeck(name: "Bio::Genetics", color: "#1e9b5e", nowMs: now - 100)
        _ = try await store.createCard(deckId: childA.id, front: "Powerhouse?", back: "Mitochondria", tags: ["bio"], nowMs: now - 50)

        let appState = AppState(store: store)
        appState.hasDismissedOnboarding = true
        await appState.refreshAll()

        // 1. triggerKeyboardSelectTab(.decks) stays on .decks without teleporting activeDeckId or navPath.
        appState.selectedTab = .today
        appState.activeDeckId = nil
        appState.compactDecksNavPath = []
        appState.triggerKeyboardSelectTab(.decks)
        XCTAssertEqual(appState.selectedTab, .decks)
        XCTAssertNil(appState.activeDeckId)
        XCTAssertTrue(appState.compactDecksNavPath.isEmpty)

        // 2. Width sync preserves current tab across all 4 tabs.
        for tab: RemTab in [.today, .decks, .stats, .search] {
            appState.selectedTab = tab
            appState.syncForRegularWidth()
            XCTAssertEqual(appState.selectedTab, tab, "syncForRegularWidth must preserve \(tab)")
            appState.syncForCompactWidth()
            XCTAssertEqual(appState.selectedTab, tab, "syncForCompactWidth must preserve \(tab)")
        }

        // 3. Popping DecksView navPath back to root keeps selectedTab == .decks.
        appState.selectedTab = .decks
        appState.compactDecksNavPath = [childA.id]
        appState.activeDeckId = childA.id
        appState.compactDecksNavPath = []
        XCTAssertEqual(appState.selectedTab, .decks)

        // 4. Deleting a deck while on .decks keeps selectedTab == .decks and prunes deleted references.
        appState.selectedTab = .decks
        appState.compactDecksNavPath = [parent.id, childB.id]
        appState.activeDeckId = childB.id
        await appState.deleteDeck(id: childB.id)
        XCTAssertEqual(appState.selectedTab, .decks, "deleteDeck must not kick user off .decks tab")
        XCTAssertEqual(appState.compactDecksNavPath, [parent.id])
        XCTAssertNil(appState.activeDeckId)

        // 5. Deleting a deck tree while on .decks also keeps selectedTab == .decks.
        appState.selectedTab = .decks
        appState.compactDecksNavPath = [parent.id, childA.id]
        appState.activeDeckId = childA.id
        await appState.deleteDeckTree(path: "Bio")
        XCTAssertEqual(appState.selectedTab, .decks, "deleteDeckTree must not kick user off .decks tab")
        XCTAssertTrue(appState.compactDecksNavPath.isEmpty)
        XCTAssertNil(appState.activeDeckId)

        // 6. SearchView focuses on .regular width (no horizontalSizeClass != .regular guard).
        let searchDeck = try await store.createDeck(name: "Systems::Rust", color: "#5a47e8", nowMs: now)
        _ = try await store.createCard(deckId: searchDeck.id, front: "Pin<P>?", back: "Pinned memory.", tags: ["rust"], nowMs: now + 1)
        await appState.refreshAll()

        XCTAssertTrue(SearchView.shouldAutoFocusOnTabReturn(navPathIsEmpty: true))
        XCTAssertFalse(SearchView.shouldAutoFocusOnTabReturn(navPathIsEmpty: false))

        let tokenBefore = appState.searchFocusRequestToken
        appState.triggerKeyboardSearch()
        XCTAssertEqual(appState.selectedTab, .search)
        XCTAssertEqual(appState.searchFocusRequestToken, tokenBefore + 1)
        XCTAssertTrue(
            SearchView.shouldConsumeSearchFocus(
                selectedTab: appState.selectedTab,
                pendingToken: appState.searchFocusRequestToken,
                handledToken: tokenBefore
            )
        )

        // Host SearchView directly in a key window on regular width and confirm UISearchBar acquires focus.
        let regularSize = RenderViewport.ipadPortrait.size
        let hostController = UIHostingController(
            rootView: SearchView(appState: appState)
                .environment(\.horizontalSizeClass, .regular)
                .environment(\.verticalSizeClass, .regular)
        )
        hostController.traitOverrides.horizontalSizeClass = .regular
        hostController.traitOverrides.verticalSizeClass = .regular
        let windowScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = windowScene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(origin: .zero, size: regularSize))
        window.frame = CGRect(origin: .zero, size: regularSize)
        window.traitOverrides.horizontalSizeClass = .regular
        window.traitOverrides.verticalSizeClass = .regular
        window.rootViewController = hostController
        window.makeKeyAndVisible()
        defer {
            hostController.view.endEditing(true)
            window.isHidden = true
            window.rootViewController = nil
        }

        window.setNeedsLayout()
        window.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(350))
        window.layoutIfNeeded()

        let inspector = ViewTreeInspector(root: window)
        let searchBars = inspector.views(ofType: UISearchBar.self)
        let searchBar = try XCTUnwrap(searchBars.first, "SearchView on regular width must render RemNativeSearchBar")
        XCTAssertTrue(
            searchBar.isFirstResponder || searchBar.searchTextField.isFirstResponder,
            "SearchView on regular width should auto-focus its UISearchBar after triggerKeyboardSearch()"
        )
    }

    // MARK: - Deck Emoji Icons

    func testDeckIconInputSingleGraphemeValidationExtractionAndPatching() {
        XCTAssertEqual(DeckIconInput.maxUtf8Bytes, 64)

        // Single-grapheme validation: basic emoji, ZWJ family, 35-byte skin-toned Kiss ZWJ,
        // subdivision flag, regional flag, skin tone, keycaps, and VS16 symbols.
        XCTAssertTrue(DeckIconInput.isValidIcon("🦀"))
        XCTAssertTrue(DeckIconInput.isValidIcon("  📚  "))
        XCTAssertTrue(DeckIconInput.isValidIcon("\u{000B}🦀\u{000C}"))
        XCTAssertTrue(DeckIconInput.isValidIcon("👨‍👩‍👧‍👦"))
        let kissSkinTones = "👩🏽‍❤️‍💋‍👨🏾"
        XCTAssertEqual(kissSkinTones.utf8.count, 35)
        XCTAssertTrue(DeckIconInput.isValidIcon(kissSkinTones))
        let familySkinTones = "👨🏽‍👩🏽‍👧🏽‍👦🏽"
        XCTAssertEqual(familySkinTones.utf8.count, 41)
        XCTAssertTrue(DeckIconInput.isValidIcon(familySkinTones))
        XCTAssertTrue(DeckIconInput.isValidIcon("☝🏽"))
        XCTAssertTrue(DeckIconInput.isValidIcon("🏴󠁧󠁢󠁥󠁮󠁧󠁿"))
        XCTAssertTrue(DeckIconInput.isValidIcon("🇯🇵"))
        XCTAssertTrue(DeckIconInput.isValidIcon("👍🏽"))
        XCTAssertTrue(DeckIconInput.isValidIcon("❤️"))
        XCTAssertTrue(DeckIconInput.isValidIcon("©️"))
        XCTAssertTrue(DeckIconInput.isValidIcon("®️"))
        XCTAssertTrue(DeckIconInput.isValidIcon("✏️"))
        XCTAssertTrue(DeckIconInput.isValidIcon("☀️"))
        XCTAssertTrue(DeckIconInput.isValidIcon("1️⃣"))
        XCTAssertTrue(DeckIconInput.isValidIcon("#️⃣"))
        XCTAssertTrue(DeckIconInput.isValidIcon("0\u{20E3}"))

        // Verify every curated quick-pick and all 152 desktop catalog emojis pass.
        for item in DeckEmojiQuickPickItem.curated {
            XCTAssertTrue(DeckIconInput.isValidIcon(item.emoji), "Curated emoji \(item.emoji) must be valid")
        }
        let allCatalogEmojis = [
            "📚", "📖", "📓", "📝", "✏️", "🖋️", "🧠", "💡", "🔬", "🧬", "⚗️", "🧪", "🔭", "📐", "🧮", "💻", "🖥️", "⌨️",
            "⚙️", "🔧", "🩺", "💊", "🦴", "⚖️", "🏛️", "🎨", "🎵", "🎹", "🎸", "🎬", "📷", "🎙️", "📊", "📈", "🔑", "🧩",
            "🦀", "🐍", "🐳", "🦊", "🦉", "🐝", "🦋", "🐙", "🐢", "🐬", "🦅", "🦁", "🐻", "🐱", "🐶", "🐸", "🌱", "🌿",
            "🌳", "🌲", "🌸", "🌻", "🍄", "🌍", "🌎", "🌏", "🌙", "☀️", "⭐", "🔥", "🌊", "🏔️",
            "🇯🇵", "🇪🇸", "🇫🇷", "🇩🇪", "🇮🇹", "🇰🇷", "🇨🇳", "🇹🇼", "🇧🇷", "🇵🇹", "🇬🇧", "🇺🇸", "🇮🇳", "🇷🇺", "🇸🇦", "🇬🇷",
            "🇹🇷", "🇳🇱", "🇸🇪", "🇵🇱", "🇻🇳", "🇹🇭", "🇲🇽", "🗺️", "🧭", "✈️", "🚀", "⛩️", "🗼", "🗽", "🏰", "🌐",
            "⚡", "✨", "🎯", "🏆", "💎", "❤️", "🧡", "💛", "💚", "💙", "💜", "🖤", "🤍", "⚛️", "♾️", "☯️", "♻️", "✅",
            "🔖", "🏷️", "📌", "🚩", "🔴", "🟠", "🟡", "🟢", "🔵", "🟣",
            "😀", "😊", "😎", "🤔", "🤓", "🧐", "🥳", "🤯", "😴", "👩‍💻", "👨‍🔬", "👩‍⚕️", "👩‍🏫", "🎓", "✍️", "💪",
            "🧘", "🏃", "👀", "🗣️", "👏", "👍", "🙌", "🤝",
        ]
        XCTAssertEqual(allCatalogEmojis.count, 152)
        for emoji in allCatalogEmojis {
            XCTAssertTrue(DeckIconInput.isValidIcon(emoji), "Catalog emoji \(emoji) must pass DeckIconInput.isValidIcon")
        }

        // Rejected: empty/whitespace, plain ASCII, bare text symbols, multi-grapheme, controls,
        // BiDi/invisible/format scalars, Zalgo, PUA, tag smuggling, and > 64 UTF-8 bytes.
        XCTAssertFalse(DeckIconInput.isValidIcon(""))
        XCTAssertFalse(DeckIconInput.isValidIcon("   \n\t "))
        XCTAssertFalse(DeckIconInput.isValidIcon("a"))
        XCTAssertFalse(DeckIconInput.isValidIcon("b"))
        XCTAssertFalse(DeckIconInput.isValidIcon("1"))
        XCTAssertFalse(DeckIconInput.isValidIcon("?"))
        XCTAssertFalse(DeckIconInput.isValidIcon("<"))
        XCTAssertFalse(DeckIconInput.isValidIcon("©"))
        XCTAssertFalse(DeckIconInput.isValidIcon("®"))
        XCTAssertFalse(DeckIconInput.isValidIcon("™"))
        XCTAssertFalse(DeckIconInput.isValidIcon("1\u{FE0F}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🦀📚"))
        XCTAssertFalse(DeckIconInput.isValidIcon("ab"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{0000}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{001B}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{0085}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🦀\u{0085}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{0085}🦀"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🏽"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🦀\u{FE0E}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🦀\u{200D}\u{200D}🔥"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{200B}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{200C}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{200D}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{200E}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{200F}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{202E}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{2066}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{FEFF}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{00AD}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{034F}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{3164}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{FE0F}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("\u{E000}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("a\u{0301}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🦀\u{0301}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🦀\u{200B}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🦀\u{202E}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🦀\u{200D}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🦀\u{E0041}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🏴\u{E007F}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🏴\u{E0067}\u{E007F}\u{E007F}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🏴\u{200D}🦀\u{E007F}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🦀\u{20E3}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🦀\u{FF9E}"))
        XCTAssertFalse(DeckIconInput.isValidIcon("🦀\u{0E33}"))
        let oversizedGrapheme = "a" + String(repeating: "\u{0301}", count: 35)
        XCTAssertEqual(oversizedGrapheme.count, 1)
        XCTAssertGreaterThan(oversizedGrapheme.utf8.count, DeckIconInput.maxUtf8Bytes)
        XCTAssertFalse(DeckIconInput.isValidIcon(oversizedGrapheme))
        let oversizedEmoji = Array(repeating: "👩", count: 12).joined(separator: "\u{200D}")
        XCTAssertEqual(oversizedEmoji.count, 1)
        XCTAssertGreaterThan(oversizedEmoji.utf8.count, DeckIconInput.maxUtf8Bytes)
        XCTAssertFalse(DeckIconInput.isValidIcon(oversizedEmoji))

        // Extraction picks the latest valid emoji grapheme cluster and ignores plain ASCII / invalid text.
        XCTAssertEqual(DeckIconInput.extractSingleIcon(from: "🦀"), "🦀")
        XCTAssertEqual(DeckIconInput.extractSingleIcon(from: "  🚀  "), "🚀")
        XCTAssertEqual(DeckIconInput.extractSingleIcon(from: "🔥📚"), "📚")
        XCTAssertEqual(DeckIconInput.extractSingleIcon(from: "🦀👨‍👩‍👧‍👦 "), "👨‍👩‍👧‍👦")
        XCTAssertEqual(DeckIconInput.extractSingleIcon(from: kissSkinTones), kissSkinTones)
        XCTAssertEqual(DeckIconInput.extractSingleIcon(from: "crab🦀"), "🦀")
        XCTAssertEqual(DeckIconInput.extractSingleIcon(from: "🇯🇵\(oversizedGrapheme)"), "🇯🇵")
        XCTAssertNil(DeckIconInput.extractSingleIcon(from: "crab"))
        XCTAssertNil(DeckIconInput.extractSingleIcon(from: "rocket"))
        XCTAssertNil(DeckIconInput.extractSingleIcon(from: "a"))
        XCTAssertNil(DeckIconInput.extractSingleIcon(from: "123"))
        XCTAssertNil(DeckIconInput.extractSingleIcon(from: "©®"))
        XCTAssertNil(DeckIconInput.extractSingleIcon(from: "\u{200B}\u{202E}\u{FEFF}"))
        XCTAssertNil(DeckIconInput.extractSingleIcon(from: "   \n"))
        XCTAssertNil(DeckIconInput.extractSingleIcon(from: "\u{0007}"))
        XCTAssertNil(DeckIconInput.extractSingleIcon(from: oversizedGrapheme))

        // Shared DeckIconView normalization (also used by widget accenting).
        XCTAssertFalse(DeckIconView.hasCustomIcon(nil))
        XCTAssertFalse(DeckIconView.hasCustomIcon(""))
        XCTAssertFalse(DeckIconView.hasCustomIcon("   \n\t "))
        XCTAssertTrue(DeckIconView.hasCustomIcon("🦀"))
        XCTAssertEqual(DeckIconView.normalizedIcon("  🔬 "), "🔬")

        // Patch calculation: unchanged -> nil, set/change -> .set, cleared -> .clear.
        XCTAssertNil(DeckIconInput.iconPatch(initial: nil, current: nil))
        XCTAssertNil(DeckIconInput.iconPatch(initial: nil, current: "   "))
        XCTAssertNil(DeckIconInput.iconPatch(initial: "🦀", current: "🦀"))
        XCTAssertEqual(DeckIconInput.iconPatch(initial: nil, current: "🦀"), .set(icon: "🦀"))
        XCTAssertEqual(DeckIconInput.iconPatch(initial: "🦀", current: "📚"), .set(icon: "📚"))
        XCTAssertEqual(DeckIconInput.iconPatch(initial: "🦀", current: nil), .clear)
        XCTAssertEqual(DeckIconInput.iconPatch(initial: "🦀", current: "  "), .clear)
    }

    @MainActor
    func testEmojiKeyboardFieldCoordinatorInputImeDeleteReturnAndFocusFailure() async {
        final class StubTextField: UITextField {
            var stubHasMarkedText = false
            var allowFirstResponder = true

            override var markedTextRange: UITextRange? {
                if stubHasMarkedText {
                    return textRange(from: beginningOfDocument, to: endOfDocument)
                }
                return nil
            }

            override var canBecomeFirstResponder: Bool {
                allowFirstResponder
            }
        }

        var icon: String? = nil
        var isFocused = true
        var returnCount = 0
        var focusFailedCount = 0
        var browseRequestedCount = 0

        let fieldView = EmojiKeyboardField(
            icon: Binding(get: { icon }, set: { icon = $0 }),
            isFocused: Binding(get: { isFocused }, set: { isFocused = $0 }),
            onReturn: { returnCount += 1 },
            onFocusFailed: { focusFailedCount += 1 },
            onRequestFallbackPicker: { browseRequestedCount += 1 }
        )
        let coordinator = fieldView.makeCoordinator()
        let stubField = StubTextField(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        coordinator.textField = stubField

        // 1. Accessory toolbar dynamically toggles Remove button based on icon presence.
        let toolbar = coordinator.makeAccessoryToolbar(hasIcon: false)
        XCTAssertEqual(toolbar.items?.count, 3)
        XCTAssertFalse(toolbar.items?.contains { $0.accessibilityIdentifier == "deckEmoji.toolbarRemoveButton" } ?? true)
        XCTAssertTrue(toolbar.items?.contains { $0.accessibilityIdentifier == "deckEmoji.toolbarDoneButton" } ?? false)
        XCTAssertTrue(toolbar.items?.contains { $0.accessibilityIdentifier == "deckEmoji.toolbarBrowseButton" } ?? false)

        // 2. Valid emoji updates icon, clears buffer, and shows Remove button.
        stubField.text = "🔬"
        coordinator.textDidChange(stubField)
        XCTAssertEqual(icon, "🔬")
        XCTAssertEqual(stubField.text, "")
        XCTAssertTrue(toolbar.items?.contains { $0.accessibilityIdentifier == "deckEmoji.toolbarRemoveButton" } ?? false)

        // 3. Plain ASCII text never overwrites icon.
        stubField.text = "crab"
        coordinator.textDidChange(stubField)
        XCTAssertEqual(icon, "🔬")
        XCTAssertEqual(stubField.text, "")

        // 4. IME composition (`markedTextRange != nil`) defers extraction and guards deleteBackward.
        stubField.stubHasMarkedText = true
        stubField.text = "🚀"
        coordinator.textDidChange(stubField)
        XCTAssertEqual(icon, "🔬")
        XCTAssertEqual(stubField.text, "🚀")

        coordinator.handleDeleteBackward(for: stubField)
        XCTAssertEqual(icon, "🔬", "deleteBackward must not clear icon during active IME composition")

        // 5. Non-empty uncommitted buffer guards deleteBackward.
        stubField.stubHasMarkedText = false
        stubField.text = "x"
        coordinator.handleDeleteBackward(for: stubField)
        XCTAssertEqual(icon, "🔬", "deleteBackward must not clear icon when text buffer is non-empty")

        // 6. Empty field with no marked text clears icon on deleteBackward.
        stubField.text = ""
        coordinator.handleDeleteBackward(for: stubField)
        XCTAssertNil(icon)
        XCTAssertFalse(toolbar.items?.contains { $0.accessibilityIdentifier == "deckEmoji.toolbarRemoveButton" } ?? true)

        // 7. Toolbar Remove / Done / Browse actions work cleanly.
        stubField.text = "👩🏽‍❤️‍💋‍👨🏾"
        coordinator.textDidChange(stubField)
        XCTAssertEqual(icon, "👩🏽‍❤️‍💋‍👨🏾")
        coordinator.handleRemoveTapped()
        XCTAssertNil(icon)

        coordinator.handleDoneTapped()
        XCTAssertFalse(isFocused)

        isFocused = true
        coordinator.handleBrowseTapped()
        XCTAssertFalse(isFocused)
        XCTAssertEqual(browseRequestedCount, 1)

        // 8. Return key resigns, resets isFocused, and invokes onReturn.
        isFocused = true
        XCTAssertFalse(coordinator.textFieldShouldReturn(stubField))
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(isFocused)
        XCTAssertEqual(returnCount, 1)

        // 9. becomeFirstResponder() failure resets isFocused and triggers onFocusFailed.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.addSubview(stubField)
        defer {
            stubField.removeFromSuperview()
            window.isHidden = true
        }
        stubField.allowFirstResponder = false
        isFocused = true
        coordinator.focusIfNeeded(stubField)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(isFocused, "Failed becomeFirstResponder() must reset isFocused so state never wedges true")
        XCTAssertEqual(focusFailedCount, 1)
    }

    @MainActor
    func testDeckEmojiCreateEditClearAndPropagationAcrossDTOs() async throws {
        let (_, store) = try makeTempStore()
        let appState = AppState(store: store)
        let now: Int64 = 1_765_000_000_000

        // 1. Create deck with emoji (color auto-populated by core) and deck without emoji.
        let createdEmojiDeck = await appState.createDeck(name: "Languages::Japanese", icon: "🇯🇵")
        let emojiDeck = try XCTUnwrap(createdEmojiDeck)
        XCTAssertEqual(emojiDeck.icon, "🇯🇵")
        XCTAssertFalse(emojiDeck.color.isEmpty)

        let createdPlainDeck = await appState.createDeck(name: "Systems::Rust", icon: nil)
        let plainDeck = try XCTUnwrap(createdPlainDeck)
        XCTAssertNil(plainDeck.icon)
        XCTAssertFalse(plainDeck.color.isEmpty)

        // 2. Verify icon propagates to TodaySummary, Search hits, and Stats byDeck.
        _ = try await store.createCard(
            deckId: emojiDeck.id,
            front: "What is 食べる?",
            back: "To eat",
            tags: ["jlpt"],
            nowMs: now
        )
        let session = try await store.startStudy(deckId: emojiDeck.id, nowMs: now + 10)
        _ = try await store.studyReveal(session: session, nowMs: now + 15)
        _ = try await store.studyGrade(session: session, grade: .easy, nowMs: now + 20)

        await appState.refreshAll()
        XCTAssertEqual(
            appState.todaySummary?.decks.first(where: { $0.id == emojiDeck.id })?.icon,
            "🇯🇵"
        )
        XCTAssertNil(
            appState.todaySummary?.decks.first(where: { $0.id == plainDeck.id })?.icon
        )

        let hits = try await store.searchCards(query: "食べる")
        XCTAssertEqual(hits.first?.deckIcon, "🇯🇵")

        let stats = try await store.getStats(deckId: nil, days: 30, nowMs: now + 30)
        XCTAssertEqual(stats.reviews, 1, "Expected 1 review in stats; byDeck=\(stats.byDeck)")
        let deckStat = try XCTUnwrap(stats.byDeck.first(where: { $0.deckId == emojiDeck.id }), "Missing deck in byDeck=\(stats.byDeck)")
        XCTAssertEqual(deckStat.deckIcon, "🇯🇵")

        // 3. Edit deck: nil patch preserves existing icon, .set updates icon, .clear removes icon.
        let preservedDeck = await appState.updateDeck(id: emojiDeck.id, name: "Languages::Japanese N5", icon: nil)
        let preserved = try XCTUnwrap(preservedDeck)
        XCTAssertEqual(preserved.icon, "🇯🇵")

        let updatedDeck = await appState.updateDeck(id: emojiDeck.id, icon: .set(icon: "🎌"))
        let updated = try XCTUnwrap(updatedDeck)
        XCTAssertEqual(updated.icon, "🎌")
        XCTAssertEqual(appState.decks.first(where: { $0.id == emojiDeck.id })?.icon, "🎌")

        let clearedDeck = await appState.updateDeck(id: emojiDeck.id, icon: .clear)
        let cleared = try XCTUnwrap(clearedDeck)
        XCTAssertNil(cleared.icon)
        XCTAssertNil(appState.decks.first(where: { $0.id == emojiDeck.id })?.icon)
        XCTAssertNil(appState.todaySummary?.decks.first(where: { $0.id == emojiDeck.id })?.icon)

        // 4. Rejecting invalid multi-grapheme icon surfaces toast error and preserves persisted state.
        let rejected = await appState.updateDeck(id: plainDeck.id, icon: .set(icon: "🦀🔥"))
        XCTAssertNil(rejected)
        XCTAssertNotNil(appState.toastMessage)
        let fetchedPlain = try await store.getDeck(id: plainDeck.id)
        XCTAssertNil(fetchedPlain?.icon)
    }

    @MainActor
    func testDeckEmojiViewsRenderCleanlyInLightAndDark() async throws {
        let (_, store) = try makeTempStore()
        let appState = AppState(store: store)
        let d1 = await appState.createDeck(name: "Systems::Rust", icon: "🦀")
        let d2 = await appState.createDeck(name: "Medicine::Cardiology", icon: nil)
        let d3 = await appState.createDeck(name: "Languages::Japanese", icon: "🇯🇵")
        _ = try XCTUnwrap(d1)
        _ = try XCTUnwrap(d2)
        _ = try XCTUnwrap(d3)
        await appState.refreshAll()

        let phoneSize = CGSize(width: 393, height: 852)

        let decksLight = await renderWithHostingController(DecksView(appState: appState), size: phoneSize, interfaceStyle: .light)
        let decksDark = await renderWithHostingController(DecksView(appState: appState), size: phoneSize, interfaceStyle: .dark)
        let lightLum = try inspectRenderedImage(decksLight, expectedSize: phoneSize, label: "DecksView.emoji(light)")
        let darkLum = try inspectRenderedImage(decksDark, expectedSize: phoneSize, label: "DecksView.emoji(dark)")
        XCTAssertGreaterThan(lightLum, darkLum + 40)
        exportScreenshotIfConfigured(decksLight, filename: "ios-decks-emoji-light.png")
        exportScreenshotIfConfigured(decksDark, filename: "ios-decks-emoji-dark.png")

        let newDeckLight = await renderWithHostingController(NewDeckSheet(appState: appState), size: phoneSize, interfaceStyle: .light)
        let newDeckDark = await renderWithHostingController(NewDeckSheet(appState: appState), size: phoneSize, interfaceStyle: .dark)
        _ = try inspectRenderedImage(newDeckLight, expectedSize: phoneSize, label: "NewDeckSheet.emoji(light)")
        _ = try inspectRenderedImage(newDeckDark, expectedSize: phoneSize, label: "NewDeckSheet.emoji(dark)")
        exportScreenshotIfConfigured(newDeckLight, filename: "ios-new-deck-emoji-light.png")
        exportScreenshotIfConfigured(newDeckDark, filename: "ios-new-deck-emoji-dark.png")

        if let rustDeck = d1 {
            let optionsLight = await renderWithHostingController(
                DeckOptionsSheet(appState: appState, deckId: rustDeck.id, onDeleted: nil),
                size: phoneSize,
                interfaceStyle: .light
            )
            _ = try inspectRenderedImage(optionsLight, expectedSize: phoneSize, label: "DeckOptionsSheet.emoji(light)")
            exportScreenshotIfConfigured(optionsLight, filename: "ios-deck-options-emoji-light.png")
        }

        // Render DeckIconView for both emoji and neutral SF symbol variants.
        let iconStrip = HStack(spacing: 16) {
            DeckIconView(icon: "🦀", hasSubdecks: false, size: 16, slotWidth: 20)
            DeckIconView(icon: nil, hasSubdecks: false, size: 16, slotWidth: 20)
            DeckIconView(icon: nil, hasSubdecks: true, size: 16, slotWidth: 20)
            DeckIconView(icon: "👨‍👩‍👧‍👦", hasSubdecks: true, size: 16, slotWidth: 20)
        }
        .padding(20)
        .background(RemColor.surface)
        let stripImage = renderWithImageRenderer(iconStrip, size: CGSize(width: 240, height: 64), colorScheme: .light)
        _ = try inspectRenderedImage(stripImage, expectedSize: CGSize(width: 240, height: 64), label: "DeckIconView")
    }
}

@MainActor
@Observable
private final class SizeClassTransitionDriver {
    var horizontal: UserInterfaceSizeClass
    var vertical: UserInterfaceSizeClass
    init(horizontal: UserInterfaceSizeClass, vertical: UserInterfaceSizeClass) {
        self.horizontal = horizontal
        self.vertical = vertical
    }
}

private struct SizeClassTransitionHost: View {
    @Bindable var appState: AppState
    @Bindable var driver: SizeClassTransitionDriver
    var body: some View {
        RootContainerView(appState: appState)
            .environment(\.horizontalSizeClass, driver.horizontal)
            .environment(\.verticalSizeClass, driver.vertical)
    }
}

@MainActor
private final class SizeClassProbeState {
    var horizontal: UserInterfaceSizeClass?
    var vertical: UserInterfaceSizeClass?
}

private struct SizeClassProbeView: View {
    let state: SizeClassProbeState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        let _ = {
            state.horizontal = horizontalSizeClass
            state.vertical = verticalSizeClass
        }()
        VStack(spacing: 8) {
            Text("H: \(horizontalSizeClass == .regular ? "regular" : "compact")")
                .font(.headline)
                .foregroundStyle(RemColor.text)
            Text("V: \(verticalSizeClass == .regular ? "regular" : "compact")")
                .font(.subheadline)
                .foregroundStyle(RemColor.muted)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RemColor.bg)
    }
}

@MainActor
@Observable
private final class SheetPresentationTestDriver {
    var showCustomStudy: Bool = false
    var showPaywall: Bool = false
}

private struct SheetPresentationTestHost: View {
    @Bindable var appState: AppState
    @Bindable var driver: SheetPresentationTestDriver
    let customStudyDeckName: String

    var body: some View {
        RootTabView(appState: appState)
            .sheet(isPresented: $appState.showNewDeckSheet) {
                NewDeckSheet(appState: appState)
            }
            .sheet(item: $appState.editingDeckRequest) { request in
                DeckOptionsSheet(
                    appState: appState,
                    deckId: request.deckId,
                    onDeleted: request.onDeleted
                )
            }
            .sheet(item: $appState.captureRequest) { request in
                QuickCaptureSheet(
                    appState: appState,
                    initialDeckId: request.deckId,
                    editingCard: request.editingCard,
                    onSaved: request.onSaved
                )
            }
            .sheet(isPresented: $driver.showCustomStudy) {
                CustomStudySheet(deckName: customStudyDeckName) { _ in }
            }
            .sheet(isPresented: $driver.showPaywall) {
                PremiumPaywallSheet(appState: appState)
            }
    }
}
