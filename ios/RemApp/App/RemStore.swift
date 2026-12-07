import Foundation
import WidgetKit

enum ShareCaptureIngestionError: LocalizedError, Equatable {
    case invalidAttachmentFilename(String)
    case missingOrUnreadableAttachment(String)
    case emptyAttachment(String)

    var errorDescription: String? {
        switch self {
        case .invalidAttachmentFilename(let name):
            return "Invalid shared image attachment path: \(name)"
        case .missingOrUnreadableAttachment(let name):
            return "Shared image attachment could not be read: \(name)"
        case .emptyAttachment(let name):
            return "Shared image attachment is empty: \(name)"
        }
    }
}

/// Serial background actor wrapping Rust's `RemClient` so all SQLite and sync I/O stays off `@MainActor`.
actor RemStore {
    private struct WidgetSnapshotFingerprint: Equatable {
        let schemaVersion: Int
        let calendarDay: String
        let totalDue: Int
        let newDue: Int
        let reviewDue: Int
        let estimatedMinutes: Int
        let reviewedToday: Int
        let recallTodayPercent: Int?
        let currentStreakDays: Int
        let totalDecks: Int
        let topDecks: [WidgetDeckSummary]

        init(_ snapshot: WidgetSnapshot) {
            self.schemaVersion = snapshot.schemaVersion
            self.calendarDay = snapshot.calendarDay
            self.totalDue = snapshot.totalDue
            self.newDue = snapshot.newDue
            self.reviewDue = snapshot.reviewDue
            self.estimatedMinutes = snapshot.estimatedMinutes
            self.reviewedToday = snapshot.reviewedToday
            self.recallTodayPercent = snapshot.recallTodayPercent
            self.currentStreakDays = snapshot.currentStreakDays
            self.totalDecks = snapshot.totalDecks
            self.topDecks = snapshot.topDecks
        }
    }

    private struct DeckListSnapshotFingerprint: Equatable {
        let schemaVersion: Int
        let defaultDeckId: String?
        let decks: [SharedDeckOption]

        init(_ snapshot: DeckListSnapshot) {
            self.schemaVersion = snapshot.schemaVersion
            self.defaultDeckId = snapshot.defaultDeckId
            self.decks = snapshot.decks
        }
    }

    private let client: RemClient
    private let dbPath: String
    private var lastPublishedWidgetSnapshots: [URL: (fingerprint: WidgetSnapshotFingerprint, generatedAt: Date)] = [:]
    private var lastPublishedDeckListFingerprints: [URL: DeckListSnapshotFingerprint] = [:]
    private var ingestedShareCaptureIds: [String]?
    private var cachedLiveSharedContainer: RemSharedContainer?? = nil

    private static let maxTrackedIngestedCaptureIds = 500
    private static let snapshotTimestampRefreshInterval: TimeInterval = 3 * 3600

    init(dbPath: String, credentialStore: FfiCredentialStore = KeychainCredentialStore()) throws {
        self.dbPath = dbPath
        self.client = try RemClient.open(dbPath: dbPath, credentialStore: credentialStore)
    }

    /// Opens a `RemStore` at `dbPath` off `@MainActor` so SQLite open, WAL initialization,
    /// schema migrations, and Keychain setup never trigger main-thread I/O diagnostics.
    static func open(
        dbPath: String,
        credentialStore: FfiCredentialStore = KeychainCredentialStore()
    ) async throws -> RemStore {
        try await Task.detached(priority: .userInitiated) {
            try RemStore(dbPath: dbPath, credentialStore: credentialStore)
        }.value
    }

    /// Resolves/migrates the default SQLite collection path and opens `RemStore` off `@MainActor`.
    static func openDefault(
        credentialStore: FfiCredentialStore = KeychainCredentialStore()
    ) async throws -> RemStore {
        try await Task.detached(priority: .userInitiated) {
            let dbPath = try RemStore.defaultDatabasePath()
            return try RemStore(dbPath: dbPath, credentialStore: credentialStore)
        }.value
    }

    private func resolveLiveSharedContainer() -> RemSharedContainer? {
        if let cached = cachedLiveSharedContainer {
            return cached
        }
        let resolved = RemSharedContainer.live()
        cachedLiveSharedContainer = resolved
        return resolved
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

    func createDeck(
        name: String,
        color: String? = nil,
        icon: String? = nil,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> DeckDto {
        try client.createDeck(name: name, color: color, icon: icon, nowMs: nowMs)
    }

    func updateDeck(
        id: String,
        name: String? = nil,
        color: String? = nil,
        icon: DeckIconPatchDto? = nil,
        settings: DeckSettingsPatchDto? = nil,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> DeckDto {
        try client.updateDeck(
            id: id,
            name: name,
            color: color,
            icon: icon,
            settings: settings,
            nowMs: nowMs
        )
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
    /// into the shared App Group container and reloads WidgetKit timelines when semantic widget fields
    /// change (avoiding redundant reloads against WidgetKit's daily budget).
    ///
    /// Returns `true` when widget snapshot content changed (and timelines were reloaded if `reloadWidgets`).
    @discardableResult
    func publishSharedSnapshots(
        summary: TodaySummaryDto,
        decks: [DeckDto],
        defaultDeckId: String?,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        reloadWidgets: Bool = true
    ) -> Bool {
        publishSharedSnapshots(
            summary: summary,
            decks: decks,
            defaultDeckId: defaultDeckId,
            container: resolveLiveSharedContainer(),
            now: now,
            calendar: calendar,
            reloadWidgets: reloadWidgets
        )
    }

    @discardableResult
    func publishSharedSnapshots(
        summary: TodaySummaryDto,
        decks: [DeckDto],
        defaultDeckId: String?,
        container: RemSharedContainer?,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent,
        reloadWidgets: Bool = true
    ) -> Bool {
        guard let container else { return false }

        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let topDecks = summary.decks
            .sorted { lhs, rhs in
                if lhs.dueCount != rhs.dueCount {
                    return lhs.dueCount > rhs.dueCount
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            .prefix(6)
            .map { deck in
                WidgetDeckSummary(
                    id: deck.id,
                    name: deck.name,
                    color: deck.color,
                    icon: deck.icon,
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
            .map { SharedDeckOption(id: $0.id, name: $0.name, color: $0.color, icon: $0.icon) }
        let deckListSnapshot = DeckListSnapshot(
            generatedAtMs: nowMs,
            defaultDeckId: defaultDeckId,
            decks: deckOptions
        )

        let containerKey = container.rootDirectory.standardizedFileURL
        let widgetFingerprint = WidgetSnapshotFingerprint(widgetSnapshot)
        let priorWidget: (fingerprint: WidgetSnapshotFingerprint, generatedAt: Date)? = {
            if let cached = lastPublishedWidgetSnapshots[containerKey] {
                return cached
            }
            if let onDisk = WidgetSnapshotStore.read(from: container) {
                let entry = (WidgetSnapshotFingerprint(onDisk), onDisk.generatedDate)
                lastPublishedWidgetSnapshots[containerKey] = entry
                return entry
            }
            return nil
        }()

        let widgetSemanticChanged = priorWidget?.fingerprint != widgetFingerprint
        let widgetNeedsTimestampRefresh: Bool = {
            guard let prior = priorWidget else { return true }
            return abs(now.timeIntervalSince(prior.generatedAt)) >= Self.snapshotTimestampRefreshInterval
        }()

        if widgetSemanticChanged || widgetNeedsTimestampRefresh {
            if (try? WidgetSnapshotStore.write(widgetSnapshot, to: container)) != nil {
                lastPublishedWidgetSnapshots[containerKey] = (widgetFingerprint, now)
            }
        }

        let deckListFingerprint = DeckListSnapshotFingerprint(deckListSnapshot)
        let priorDeckList: DeckListSnapshotFingerprint? = {
            if let cached = lastPublishedDeckListFingerprints[containerKey] {
                return cached
            }
            if let onDisk = DeckListSnapshotStore.read(from: container) {
                let fp = DeckListSnapshotFingerprint(onDisk)
                lastPublishedDeckListFingerprints[containerKey] = fp
                return fp
            }
            return nil
        }()

        if priorDeckList != deckListFingerprint {
            if (try? DeckListSnapshotStore.write(deckListSnapshot, to: container)) != nil {
                lastPublishedDeckListFingerprints[containerKey] = deckListFingerprint
            }
        }

        if widgetSemanticChanged && reloadWidgets {
            WidgetCenter.shared.reloadAllTimelines()
        }
        return widgetSemanticChanged
    }

    /// Drains any queued captures written by `RemShareExtension` into SQLite cleanly and
    /// removes each queue entry (and its sidecar media files) only after card creation succeeds.
    ///
    /// - Missing/unreadable attachment files fail and quarantine the capture rather than silently dropping images.
    /// - Any assets uploaded before a failure are swept via `sweepOrphanAssets()`.
    /// - Capture IDs are recorded persistently next to the DB to prevent duplicate cards on retry.
    /// - Stale orphan media left in `pending-captures/media/` is swept after draining.
    func ingestPendingShareCaptures(
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> ShareCaptureIngestionResult {
        try ingestPendingShareCaptures(from: resolveLiveSharedContainer(), nowMs: nowMs)
    }

    func ingestPendingShareCaptures(
        from container: RemSharedContainer?,
        nowMs: Int64 = RemStore.nowMs()
    ) throws -> ShareCaptureIngestionResult {
        guard let container else { return .empty }
        defer { _ = ShareCaptureQueue.sweepOrphanMedia(in: container) }
        let pending = ShareCaptureQueue.listPending(in: container)
        guard !pending.isEmpty else { return .empty }

        var existingDecks = try client.listDecks()
        var ingestedCaptures = 0
        var createdCards = 0
        var failedCaptures = 0

        for capture in pending {
            if hasIngestedCapture(id: capture.id) {
                ShareCaptureQueue.remove(capture: capture, in: container)
                continue
            }

            var uploadedAssets: [(hash: String, altText: String?, placement: ShareAttachmentPlacement)] = []
            do {
                let targetDeckId = try resolveDeckId(
                    preferredId: capture.deckId,
                    preferredName: capture.deckName,
                    existingDecks: &existingDecks,
                    nowMs: nowMs
                )

                for attachment in capture.attachments {
                    guard let mediaURL = ShareCaptureQueue.mediaURL(for: attachment, in: container) else {
                        throw ShareCaptureIngestionError.invalidAttachmentFilename(attachment.filename)
                    }
                    let data: Data
                    do {
                        data = try Data(contentsOf: mediaURL)
                    } catch {
                        throw ShareCaptureIngestionError.missingOrUnreadableAttachment(attachment.filename)
                    }
                    guard !data.isEmpty else {
                        throw ShareCaptureIngestionError.emptyAttachment(attachment.filename)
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
                recordIngestedCapture(id: capture.id)
                createdCards += cards.count
                ingestedCaptures += 1
                ShareCaptureQueue.remove(capture: capture, in: container)
            } catch {
                if !uploadedAssets.isEmpty {
                    _ = try? client.sweepOrphanAssets()
                }
                ShareCaptureQueue.quarantine(
                    capture: capture,
                    reason: error.localizedDescription,
                    in: container
                )
                failedCaptures += 1
            }
        }

        return ShareCaptureIngestionResult(
            ingestedCaptures: ingestedCaptures,
            createdCards: createdCards,
            failedCaptures: failedCaptures
        )
    }

    private var ingestedCaptureLedgerURL: URL? {
        guard !dbPath.isEmpty, dbPath != ":memory:" else { return nil }
        return URL(fileURLWithPath: dbPath)
            .deletingLastPathComponent()
            .appendingPathComponent(".rem-ingested-share-ids.json", isDirectory: false)
    }

    private func ensureIngestedCaptureIdsLoaded() -> [String] {
        if let loaded = ingestedShareCaptureIds {
            return loaded
        }
        guard let url = ingestedCaptureLedgerURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String].self, from: data)
        else {
            ingestedShareCaptureIds = []
            return []
        }
        ingestedShareCaptureIds = decoded
        return decoded
    }

    private func hasIngestedCapture(id: String) -> Bool {
        ensureIngestedCaptureIdsLoaded().contains(id)
    }

    private func recordIngestedCapture(id: String) {
        var ids = ensureIngestedCaptureIdsLoaded()
        if !ids.contains(id) {
            ids.append(id)
            if ids.count > Self.maxTrackedIngestedCaptureIds {
                ids.removeFirst(ids.count - Self.maxTrackedIngestedCaptureIds)
            }
            ingestedShareCaptureIds = ids
            if let url = ingestedCaptureLedgerURL,
               let data = try? JSONEncoder().encode(ids) {
                try? data.write(to: url, options: .atomic)
            }
        }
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
        let created = try client.createDeck(name: createdName, color: nil, icon: nil, nowMs: nowMs)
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
