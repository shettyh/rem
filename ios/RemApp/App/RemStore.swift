import Foundation
import WidgetKit

/// Serial background actor wrapping Rust's `RemClient` so all SQLite and sync I/O stays off `@MainActor`.
actor RemStore {
    private let client: RemClient

    init(dbPath: String, credentialStore: FfiCredentialStore = KeychainCredentialStore()) throws {
        self.client = try RemClient.open(dbPath: dbPath, credentialStore: credentialStore)
    }

    static func legacyDatabaseURL(fileManager: FileManager = .default) throws -> URL {
        let appSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = appSupport.appendingPathComponent("rem", isDirectory: true)
        return dir.appendingPathComponent("collection.sqlite3", isDirectory: false)
    }

    /// Resolves the SQLite database path inside the shared App Group container (`group.com.shettyh.rem`),
    /// running a safe, one-time, idempotent WAL-preserving migration from legacy Application Support
    /// when needed. Falls back to the legacy path if the App Group container is unavailable.
    static func defaultDatabasePath(
        sharedContainer: RemSharedContainer? = RemSharedContainer.live(),
        fileManager: FileManager = .default
    ) throws -> String {
        let legacyURL = try legacyDatabaseURL(fileManager: fileManager)
        let resolved = try RemDatabaseMigrator.resolveDatabasePath(
            legacyDatabaseURL: legacyURL,
            sharedContainer: sharedContainer,
            fileManager: fileManager
        )
        return resolved.path
    }

    static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    func defaultCloudServerUrl() -> String {
        client.defaultCloudServerUrl()
    }

    func getTodaySummary(nowMs: Int64 = RemStore.nowMs()) throws -> TodaySummaryDto {
        try client.getTodaySummary(nowMs: nowMs)
    }

    func listDecks() throws -> [DeckDto] {
        try client.listDecks()
    }

    func getDeck(id: String) throws -> DeckDto? {
        try client.getDeck(id: id)
    }

    func createDeck(name: String, color: String?, nowMs: Int64 = RemStore.nowMs()) throws -> DeckDto {
        try client.createDeck(name: name, color: color, nowMs: nowMs)
    }

    func updateDeck(
        id: String,
        name: String?,
        color: String?,
        settings: DeckSettingsPatchDto? = nil,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> DeckDto {
        try client.updateDeck(id: id, name: name, color: color, settings: settings, nowMs: nowMs)
    }

    func getDeckFsrsStatus(deckId: String) throws -> DeckFsrsStatusDto {
        try client.getDeckFsrsStatus(deckId: deckId)
    }

    func optimizeDeckFsrs(deckId: String, nowMs: Int64 = RemStore.nowMs()) throws -> DeckDto {
        try client.optimizeDeckFsrs(deckId: deckId, nowMs: nowMs)
    }

    func resetDeckFsrs(deckId: String, nowMs: Int64 = RemStore.nowMs()) throws -> DeckDto {
        try client.resetDeckFsrs(deckId: deckId, nowMs: nowMs)
    }

    func deleteDeck(id: String, nowMs: Int64 = RemStore.nowMs()) throws {
        try client.deleteDeck(id: id, nowMs: nowMs)
    }

    func deleteDeckTree(path: String, nowMs: Int64 = RemStore.nowMs()) throws -> [String] {
        try client.deleteDeckTree(path: path, nowMs: nowMs)
    }

    @discardableResult
    func sweepOrphanAssets() throws -> UInt64 {
        try client.sweepOrphanAssets()
    }

    func listCards(deckId: String) throws -> [CardDto] {
        try client.listCards(deckId: deckId)
    }

    func searchCards(
        query: String,
        deckId: String? = nil,
        limit: UInt32 = 50
    ) throws -> [CardSearchHitDto] {
        try client.searchCards(query: query, deckId: deckId, limit: limit)
    }

    func getCard(id: String) throws -> CardDto? {
        try client.getCard(id: id)
    }

    func createCard(
        deckId: String,
        front: String,
        back: String,
        tags: [String],
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> CardDto {
        try client.createCard(deckId: deckId, front: front, back: back, tags: tags, nowMs: nowMs)
    }

    func createCardOrCloze(
        deckId: String,
        front: String,
        back: String,
        tags: [String],
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> [CardDto] {
        try client.createCardOrCloze(deckId: deckId, front: front, back: back, tags: tags, nowMs: nowMs)
    }

    func updateClozeNote(
        cardId: String,
        front: String,
        back: String,
        tags: [String],
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> [CardDto] {
        try client.updateClozeNote(cardId: cardId, front: front, back: back, tags: tags, nowMs: nowMs)
    }

    func updateCard(
        id: String,
        front: String?,
        back: String?,
        tags: [String]?,
        suspended: Bool?,
        nowMs: Int64 = RemStore.nowMs()
    ) throws {
        try client.updateCard(
            id: id,
            front: front,
            back: back,
            tags: tags,
            suspended: suspended,
            nowMs: nowMs
        )
    }

    func deleteCard(id: String, nowMs: Int64 = RemStore.nowMs()) throws {
        try client.deleteCard(id: id, nowMs: nowMs)
    }

    func putAsset(mime: String, bytes: Data, nowMs: Int64 = RemStore.nowMs()) throws -> String {
        try client.putAsset(mime: mime, bytes: bytes, nowMs: nowMs)
    }

    func getAsset(hash: String) throws -> AssetDataDto? {
        try client.getAsset(hash: hash)
    }

    func startStudy(deckId: String?, nowMs: Int64 = RemStore.nowMs()) throws -> RemStudySession {
        try client.startStudy(deckId: deckId, nowMs: nowMs)
    }

    func startCustomStudy(
        deckId: String,
        mode: CustomStudyModeDto,
        amount: UInt32,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> RemStudySession {
        try client.startCustomStudy(deckId: deckId, mode: mode, amount: amount, nowMs: nowMs)
    }

    func studyCurrentView(
        session: RemStudySession,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> StudyViewDto {
        try session.currentView(nowMs: nowMs)
    }

    func studyReveal(
        session: RemStudySession,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> StudyViewDto {
        try session.reveal(nowMs: nowMs)
    }

    func studyGrade(
        session: RemStudySession,
        grade: GradeDto,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> StudyGradeOutcomeDto {
        try session.grade(grade: grade, nowMs: nowMs)
    }

    func studyAdvancePreview(
        session: RemStudySession,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> StudyViewDto {
        try session.advancePreview(nowMs: nowMs)
    }

    func studyUndoLastGrade(
        session: RemStudySession,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> StudyViewDto {
        try session.undoLastGrade(nowMs: nowMs)
    }

    func studySuspendCurrent(
        session: RemStudySession,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> StudyViewDto {
        try session.suspendCurrent(nowMs: nowMs)
    }

    func studyReloadCurrent(
        session: RemStudySession,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> StudyViewDto {
        try session.reloadCurrent(nowMs: nowMs)
    }

    func getStats(deckId: String?, days: UInt32, nowMs: Int64 = RemStore.nowMs()) throws -> StatsDto {
        try client.getStats(deckId: deckId, days: days, nowMs: nowMs)
    }

    func getStorageSummary() throws -> StorageSummaryDto {
        try client.getStorageSummary()
    }

    func exportBackupJson() throws -> String {
        try client.exportBackupJson()
    }

    func previewBackupJson(json: String) throws -> BackupPreviewDto {
        try client.previewBackupJson(json: json)
    }

    func importBackupJson(json: String, nowMs: Int64 = RemStore.nowMs()) throws -> ImportResultDto {
        try client.importBackupJson(json: json, nowMs: nowMs)
    }

    func previewApkg(data: Data, nowMs: Int64 = RemStore.nowMs()) throws -> ApkgImportPreviewDto {
        try client.previewApkg(bytes: data, nowMs: nowMs)
    }

    func importApkg(data: Data, nowMs: Int64 = RemStore.nowMs()) throws -> ApkgImportResultDto {
        try client.importApkg(bytes: data, nowMs: nowMs)
    }

    nonisolated func previewApkgPath(path: String, nowMs: Int64 = RemStore.nowMs()) async throws -> ApkgImportPreviewDto {
        let client = self.client
        return try await Task.detached(priority: .userInitiated) {
            try client.previewApkgPath(path: path, nowMs: nowMs)
        }.value
    }

    nonisolated func importApkgPath(path: String, nowMs: Int64 = RemStore.nowMs()) async throws -> ApkgImportResultDto {
        let client = self.client
        return try await Task.detached(priority: .userInitiated) {
            try client.importApkgPath(path: path, nowMs: nowMs)
        }.value
    }

    func fetchAuthProviders(serverUrl: String) throws -> AuthProvidersDto {
        try client.fetchAuthProviders(serverUrl: serverUrl)
    }

    func beginOauth(serverUrl: String, provider: OAuthProviderDto) throws -> OAuthStartDto {
        try client.beginOauth(serverUrl: serverUrl, provider: provider)
    }

    func finishOauth(
        serverUrl: String,
        code: String,
        pkceVerifier: String,
        resetExistingBinding: Bool,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> ConnectResultDto {
        try client.finishOauth(
            serverUrl: serverUrl,
            code: code,
            pkceVerifier: pkceVerifier,
            resetExistingBinding: resetExistingBinding,
            nowMs: nowMs
        )
    }

    func finishAppleNativeAuth(
        serverUrl: String,
        identityToken: String,
        authorizationCode: String?,
        nonce: String,
        email: String?,
        resetExistingBinding: Bool,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> ConnectResultDto {
        try client.finishAppleNativeAuth(
            serverUrl: serverUrl,
            identityToken: identityToken,
            authorizationCode: authorizationCode,
            nonce: nonce,
            email: email,
            resetExistingBinding: resetExistingBinding,
            nowMs: nowMs
        )
    }

    func syncStatus() throws -> SyncStatusDto {
        try client.syncStatus()
    }

    func syncNow(nowMs: Int64 = RemStore.nowMs()) throws -> SyncReportDto {
        try client.syncNow(nowMs: nowMs)
    }

    func preparePokeAuth(
        forceRefresh: Bool = false,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> PokeAuthDto {
        try client.preparePokeAuth(nowMs: nowMs, forceRefresh: forceRefresh)
    }

    func fetchAccount(nowMs: Int64 = RemStore.nowMs()) throws -> AccountProfileDto {
        try client.fetchAccount(nowMs: nowMs)
    }

    func startTrial(nowMs: Int64 = RemStore.nowMs()) throws -> AccountProfileDto {
        try client.startTrial(nowMs: nowMs)
    }

    func verifyAppleTransaction(
        signedTransactionInfo: String,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> AccountProfileDto {
        try client.verifyAppleTransaction(
            signedTransactionInfo: signedTransactionInfo,
            nowMs: nowMs
        )
    }

    func signOut() throws {
        try client.signOut()
    }

    func deleteCloudAccount(nowMs: Int64 = RemStore.nowMs()) throws {
        try client.deleteCloudAccount(nowMs: nowMs)
    }

    // MARK: - App Group Widget Snapshots & Share Extension Ingestion

    /// Publishes lightweight atomic JSON snapshots (`widget-snapshot.json` and `decks-snapshot.json`)
    /// into the shared App Group container and reloads WidgetKit timelines so extensions never need
    /// to open SQLite directly or exceed iOS extension memory ceilings.
    func publishSharedSnapshots(
        summary: TodaySummaryDto,
        decks: [DeckDto],
        defaultDeckId: String?,
        container: RemSharedContainer? = RemSharedContainer.live(),
        now: Date = Date(),
        calendar: Calendar = .current,
        reloadWidgets: Bool = true
    ) {
        guard let container else { return }

        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let topDecks = summary.decks
            .sorted { lhs, rhs in
                if lhs.dueCount != rhs.dueCount {
                    return lhs.dueCount > rhs.dueCount
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            .prefix(4)
            .map { deck in
                WidgetDeckSummary(
                    id: deck.id,
                    name: deck.name,
                    color: deck.color,
                    dueCount: Int(deck.dueCount),
                    newDueCount: Int(deck.newDueCount),
                    totalCards: Int(deck.totalCards)
                )
            }

        let widgetSnapshot = WidgetSnapshot(
            generatedAtMs: nowMs,
            calendarDay: WidgetSnapshot.localDayString(for: now, calendar: calendar),
            totalDue: Int(summary.totalDue),
            newDue: Int(summary.newDue),
            reviewDue: Int(summary.reviewDue),
            estimatedMinutes: Int(summary.estimatedMinutes),
            reviewedToday: Int(summary.reviewedToday),
            recallTodayPercent: summary.recallTodayPercent.map(Int.init),
            currentStreakDays: Int(summary.currentStreakDays),
            totalDecks: decks.count,
            topDecks: Array(topDecks)
        )

        let deckOptions = decks
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { SharedDeckOption(id: $0.id, name: $0.name, color: $0.color) }
        let deckListSnapshot = DeckListSnapshot(
            generatedAtMs: nowMs,
            defaultDeckId: defaultDeckId,
            decks: deckOptions
        )

        try? WidgetSnapshotStore.write(widgetSnapshot, to: container)
        try? DeckListSnapshotStore.write(deckListSnapshot, to: container)

        if reloadWidgets {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// Drains any queued captures written by `RemShareExtension` into SQLite cleanly and
    /// removes each queue entry (and its sidecar media files) only after card creation succeeds.
    func ingestPendingShareCaptures(
        from container: RemSharedContainer? = RemSharedContainer.live(),
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> ShareCaptureIngestionResult {
        guard let container else { return .empty }
        let pending = ShareCaptureQueue.listPending(in: container)
        guard !pending.isEmpty else { return .empty }

        var existingDecks = try client.listDecks()
        var ingestedCaptures = 0
        var createdCards = 0
        var failedCaptures = 0

        for capture in pending {
            do {
                let targetDeckId = try resolveDeckId(
                    preferredId: capture.deckId,
                    preferredName: capture.deckName,
                    existingDecks: &existingDecks,
                    nowMs: nowMs
                )

                var uploadedAssets: [(hash: String, altText: String?, placement: ShareAttachmentPlacement)] = []
                for attachment in capture.attachments {
                    guard let mediaURL = ShareCaptureQueue.mediaURL(for: attachment, in: container),
                          let data = try? Data(contentsOf: mediaURL),
                          !data.isEmpty
                    else {
                        continue
                    }
                    let hash = try client.putAsset(mime: attachment.mimeType, bytes: data, nowMs: nowMs)
                    uploadedAssets.append((hash: hash, altText: attachment.altText, placement: attachment.placement))
                }

                let composed = ShareCaptureDraftFormatter.composeCardMarkdown(
                    front: capture.front,
                    back: capture.back,
                    sourceURL: capture.sourceURL,
                    sourceTitle: capture.sourceTitle,
                    uploadedAssets: uploadedAssets
                )

                let cards = try client.createCardOrCloze(
                    deckId: targetDeckId,
                    front: composed.front,
                    back: composed.back,
                    tags: capture.tags,
                    nowMs: nowMs
                )
                createdCards += cards.count
                ingestedCaptures += 1
                ShareCaptureQueue.remove(capture: capture, in: container)
            } catch {
                failedCaptures += 1
            }
        }

        return ShareCaptureIngestionResult(
            ingestedCaptures: ingestedCaptures,
            createdCards: createdCards,
            failedCaptures: failedCaptures
        )
    }

    private func resolveDeckId(
        preferredId: String?,
        preferredName: String?,
        existingDecks: inout [DeckDto],
        nowMs: Int64
    ) throws -> String {
        if let preferredId, existingDecks.contains(where: { $0.id == preferredId }) {
            return preferredId
        }
        if let preferredName = preferredName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preferredName.isEmpty,
           let matched = existingDecks.first(where: { $0.name.caseInsensitiveCompare(preferredName) == .orderedSame })
        {
            return matched.id
        }
        if let first = existingDecks.first {
            return first.id
        }
        let fallbackName = preferredName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let createdName = (fallbackName?.isEmpty == false) ? fallbackName! : "Inbox"
        let created = try client.createDeck(name: createdName, color: "#5a47e8", nowMs: nowMs)
        existingDecks.append(created)
        return created.id
    }
}

extension Error {
    /// Clean human-readable message for UI surfaces (avoids UniFFI's default `String(reflecting:)` enum dump).
    var remDisplayMessage: String {
        if let ffi = self as? RemFfiError {
            switch ffi {
            case .Storage(let message),
                 .InvalidInput(let message),
                 .NotFound(let message),
                 .Conflict(let message),
                 .NotConfigured(let message),
                 .NotAuthenticated(let message),
                 .Network(let message),
                 .CredentialStore(let message),
                 .Sync(let message):
                return message
            case .AccountMismatch(let boundServerUrl, let boundAccountId, _, _):
                return "This device is bound to another account (\(boundAccountId.prefix(8))…) on \(boundServerUrl)."
            case .SubscriptionRequired(let message, _):
                return message
            }
        }
        return localizedDescription
    }
}
