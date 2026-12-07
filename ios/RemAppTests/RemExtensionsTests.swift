import Foundation
import SQLite3
import XCTest
@testable import rem

final class RemExtensionsTests: XCTestCase {
    private func makeTempDirectory(prefix: String = "rem-ext-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTempStore(in dir: URL) throws -> RemStore {
        let dbPath = dir.appendingPathComponent("collection.sqlite3").path
        return try RemStore(dbPath: dbPath, credentialStore: InMemoryCredentialStore())
    }

    // MARK: - App Group SQLite Migration

    func testFreshInstallAndFallbackWhenAppGroupUnavailable() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let legacyDB = root.appendingPathComponent("legacy/rem/collection.sqlite3")
        let sharedContainer = RemSharedContainer(
            rootDirectory: root.appendingPathComponent("group/rem", isDirectory: true)
        )

        // Fresh install: neither legacy nor App Group DB exists -> prepares App Group path.
        let fresh = try RemDatabaseMigrator.resolveDatabasePath(
            legacyDatabaseURL: legacyDB,
            sharedContainer: sharedContainer
        )
        XCTAssertEqual(fresh.path, sharedContainer.databaseURL.path)
        XCTAssertEqual(fresh.outcome, .freshInstall(destinationPath: sharedContainer.databaseURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedContainer.rootDirectory.path))

        // Unavailable App Group container -> safe fallback to legacy Application Support path.
        let fallback = try RemDatabaseMigrator.resolveDatabasePath(
            legacyDatabaseURL: legacyDB,
            sharedContainer: nil
        )
        XCTAssertEqual(fallback.path, legacyDB.path)
        XCTAssertEqual(fallback.outcome, .fellBackToLegacy(legacyPath: legacyDB.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyDB.deletingLastPathComponent().path))
    }

    func testLegacyToAppGroupMigrationPreservesWalTransactionsAndIsIdempotent() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let legacyDir = root.appendingPathComponent("legacy/rem", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let legacyDB = legacyDir.appendingPathComponent("collection.sqlite3")

        // Create a WAL-mode legacy SQLite DB with uncommitted-to-main-file WAL frames
        // (wal_autocheckpoint = 0 + open connection during snapshot, or keeping WAL frames uncheckpointed).
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(legacyDB.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        guard let legacyConn = db else {
            XCTFail("Failed to open legacy SQLite database")
            return
        }

        XCTAssertEqual(sqlite3_exec(legacyConn, "PRAGMA journal_mode=WAL;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(legacyConn, "PRAGMA wal_autocheckpoint=0;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(
            sqlite3_exec(legacyConn, "CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL);", nil, nil, nil),
            SQLITE_OK
        )
        XCTAssertEqual(
            sqlite3_exec(legacyConn, "INSERT INTO notes (id, body) VALUES (1, 'base-row');", nil, nil, nil),
            SQLITE_OK
        )
        // Checkpoint once so the table exists in the main file, then disable autocheckpoint and write a WAL-only row.
        var logFrames: Int32 = 0
        var checkpointedFrames: Int32 = 0
        XCTAssertEqual(
            sqlite3_wal_checkpoint_v2(legacyConn, nil, SQLITE_CHECKPOINT_TRUNCATE, &logFrames, &checkpointedFrames),
            SQLITE_OK
        )
        XCTAssertEqual(
            sqlite3_exec(legacyConn, "INSERT INTO notes (id, body) VALUES (2, 'wal-only-row');", nil, nil, nil),
            SQLITE_OK
        )

        // Verify -wal sidecar exists and is non-empty while connection is still open, then snapshot
        // the uncheckpointed main + WAL files into `legacyDir` and close the writer connection
        // (simulating an app crash/force-kill prior to launch-time migration without holding open fds).
        let legacyWalPath = legacyDB.path + "-wal"
        let walSize = (try? FileManager.default.attributesOfItem(atPath: legacyWalPath)[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(walSize, 0, "Expected WAL sidecar to hold uncommitted-to-main frames")

        let snapshotDir = root.appendingPathComponent("legacy-snapshot/rem", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        let snapshotDB = snapshotDir.appendingPathComponent("collection.sqlite3")
        try FileManager.default.copyItem(at: legacyDB, to: snapshotDB)
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: legacyWalPath),
            to: URL(fileURLWithPath: snapshotDB.path + "-wal")
        )
        sqlite3_close_v2(legacyConn)

        let sharedContainer = RemSharedContainer(
            rootDirectory: root.appendingPathComponent("group/rem", isDirectory: true)
        )
        // Plant a stale staging directory to confirm it gets swept cleanly.
        let staleStaging = sharedContainer.rootDirectory.appendingPathComponent(".migration-staging-old", isDirectory: true)
        try FileManager.default.createDirectory(at: staleStaging, withIntermediateDirectories: true)

        let first = try RemDatabaseMigrator.resolveDatabasePath(
            legacyDatabaseURL: snapshotDB,
            sharedContainer: sharedContainer
        )

        XCTAssertEqual(
            first.outcome,
            .migratedFromLegacy(destinationPath: sharedContainer.databaseURL.path, legacyPath: snapshotDB.path)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleStaging.path))
        // Legacy DB + sidecars are retired after verified migration, and sentinel is written.
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotDB.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotDB.path + "-wal"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotDB.path + "-shm"))
        let sentinelURL = RemDatabaseMigrator.migrationSentinelURL(forLegacyDatabaseURL: snapshotDB)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sentinelURL.path))

        // Verify both base-row AND wal-only-row exist in the migrated App Group database.
        XCTAssertEqual(
            try queryNoteBodies(at: sharedContainer.databaseURL.path),
            ["base-row", "wal-only-row"]
        )

        // Mutate migrated DB and plant a stale legacy DB, then re-run migration -> MUST be strictly idempotent.
        try executeSQL("INSERT INTO notes (id, body) VALUES (3, 'post-migration-row');", at: sharedContainer.databaseURL.path)
        try Data("stale-legacy".utf8).write(to: snapshotDB)

        let second = try RemDatabaseMigrator.resolveDatabasePath(
            legacyDatabaseURL: snapshotDB,
            sharedContainer: sharedContainer
        )
        XCTAssertEqual(second.outcome, .alreadyMigrated(destinationPath: sharedContainer.databaseURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotDB.path), "Leftover legacy DB should be retired on alreadyMigrated")
        XCTAssertEqual(
            try queryNoteBodies(at: sharedContainer.databaseURL.path),
            ["base-row", "wal-only-row", "post-migration-row"]
        )

        // If App Group container ever becomes nil AFTER a prior migration, fail loudly instead of split-brain fallback.
        XCTAssertThrowsError(
            try RemDatabaseMigrator.resolveDatabasePath(
                legacyDatabaseURL: snapshotDB,
                sharedContainer: nil
            )
        ) { error in
            XCTAssertEqual(
                error as? RemDatabaseMigrationError,
                .sharedContainerUnavailableAfterMigration(legacyPath: snapshotDB.path)
            )
        }
    }

    func testMigrationIgnoresCorruptShmAndClearsOrphanedDestinationSidecars() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let legacyDir = root.appendingPathComponent("legacy/rem", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let legacyDB = legacyDir.appendingPathComponent("collection.sqlite3")

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(legacyDB.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        guard let legacyConn = db else {
            XCTFail("Failed to open legacy SQLite database")
            return
        }
        XCTAssertEqual(sqlite3_exec(legacyConn, "PRAGMA journal_mode=WAL;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(legacyConn, "PRAGMA wal_autocheckpoint=0;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(legacyConn, "CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL);", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(legacyConn, "INSERT INTO notes (id, body) VALUES (1, 'row-1');", nil, nil, nil), SQLITE_OK)
        var logFrames: Int32 = 0
        var checkpointedFrames: Int32 = 0
        XCTAssertEqual(sqlite3_wal_checkpoint_v2(legacyConn, nil, SQLITE_CHECKPOINT_TRUNCATE, &logFrames, &checkpointedFrames), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(legacyConn, "INSERT INTO notes (id, body) VALUES (2, 'wal-row-2');", nil, nil, nil), SQLITE_OK)

        // Copy raw main + wal files to simulate a crash snapshot with a corrupted `-shm` sidecar.
        let crashDir = root.appendingPathComponent("crash/rem", isDirectory: true)
        try FileManager.default.createDirectory(at: crashDir, withIntermediateDirectories: true)
        let crashDB = crashDir.appendingPathComponent("collection.sqlite3")
        try FileManager.default.copyItem(at: legacyDB, to: crashDB)
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: legacyDB.path + "-wal"),
            to: URL(fileURLWithPath: crashDB.path + "-wal")
        )
        try Data(repeating: 0xFF, count: 4096).write(to: URL(fileURLWithPath: crashDB.path + "-shm"))
        sqlite3_close_v2(legacyConn)

        let sharedContainer = RemSharedContainer(
            rootDirectory: root.appendingPathComponent("group/rem", isDirectory: true)
        )
        try sharedContainer.ensureDirectoriesExist()
        // Plant orphaned destination sidecars that must be removed before moveItem.
        let orphanDestWal = URL(fileURLWithPath: sharedContainer.databaseURL.path + "-wal")
        let orphanDestShm = URL(fileURLWithPath: sharedContainer.databaseURL.path + "-shm")
        try Data("orphan-wal".utf8).write(to: orphanDestWal)
        try Data("orphan-shm".utf8).write(to: orphanDestShm)

        let resolved = try RemDatabaseMigrator.resolveDatabasePath(
            legacyDatabaseURL: crashDB,
            sharedContainer: sharedContainer
        )
        XCTAssertEqual(
            resolved.outcome,
            .migratedFromLegacy(destinationPath: sharedContainer.databaseURL.path, legacyPath: crashDB.path)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanDestWal.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanDestShm.path))
        XCTAssertEqual(try queryNoteBodies(at: sharedContainer.databaseURL.path), ["row-1", "wal-row-2"])
    }

    func testMigrationRejectsCorruptLegacyDatabaseWithoutPoisoningDestination() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let legacyDir = root.appendingPathComponent("legacy/rem", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let legacyDB = legacyDir.appendingPathComponent("collection.sqlite3")
        try Data("not a valid sqlite database".utf8).write(to: legacyDB)

        let sharedContainer = RemSharedContainer(
            rootDirectory: root.appendingPathComponent("group/rem", isDirectory: true)
        )

        XCTAssertThrowsError(
            try RemDatabaseMigrator.resolveDatabasePath(
                legacyDatabaseURL: legacyDB,
                sharedContainer: sharedContainer
            )
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: sharedContainer.databaseURL.path))
    }

    func testRemStoreMigratesRealCollectionIntoAppGroupAndReopensCleanly() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let legacyDir = root.appendingPathComponent("legacy/rem", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let legacyDB = legacyDir.appendingPathComponent("collection.sqlite3")

        // Populate a real RemStore collection at the legacy path.
        let nowMs: Int64 = 1_764_600_000_000
        do {
            let legacyStore = try RemStore(dbPath: legacyDB.path, credentialStore: InMemoryCredentialStore())
            let deck = try await legacyStore.createDeck(name: "Algorithms", color: "#5a47e8", nowMs: nowMs)
            _ = try await legacyStore.createCard(
                deckId: deck.id,
                front: "Time complexity of binary search?",
                back: "$O(\\log n)$",
                tags: ["cs"],
                nowMs: nowMs + 1
            )
        }

        let sharedContainer = RemSharedContainer(
            rootDirectory: root.appendingPathComponent("group/rem", isDirectory: true)
        )
        let migrated = try RemDatabaseMigrator.resolveDatabasePath(
            legacyDatabaseURL: legacyDB,
            sharedContainer: sharedContainer
        )
        XCTAssertEqual(
            migrated.outcome,
            .migratedFromLegacy(destinationPath: sharedContainer.databaseURL.path, legacyPath: legacyDB.path)
        )

        // Open RemStore at the new App Group path (which re-enables WAL mode) and confirm all data migrated.
        let groupStore = try RemStore(dbPath: migrated.path, credentialStore: InMemoryCredentialStore())
        let decks = try await groupStore.listDecks()
        XCTAssertEqual(decks.map(\.name), ["Algorithms"])
        let cards = try await groupStore.listCards(deckId: try XCTUnwrap(decks.first?.id))
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards.first?.front, "Time complexity of binary search?")
    }

    // MARK: - Widget Snapshot Serialization & Freshness

    func testWidgetSnapshotSerializationFreshnessAndMidnightRollover() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let container = RemSharedContainer(rootDirectory: root)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day1Noon = calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 12, minute: 0))!
        let day1Evening = calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 20, minute: 0))!
        let day2Morning = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 8, minute: 0))!
        let day3Morning = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 8, minute: 0))!

        let snapshot = WidgetSnapshot(
            generatedAtMs: Int64(day1Noon.timeIntervalSince1970 * 1000),
            calendarDay: WidgetSnapshot.localDayString(for: day1Noon, calendar: calendar),
            totalDue: 14,
            newDue: 4,
            reviewDue: 10,
            estimatedMinutes: 3,
            reviewedToday: 22,
            recallTodayPercent: 91,
            currentStreakDays: 9,
            totalDecks: 2,
            topDecks: [
                WidgetDeckSummary(id: "d1", name: "Systems", color: "#5a47e8", dueCount: 9, newDueCount: 2, totalCards: 40),
                WidgetDeckSummary(id: "d2", name: "Japanese", color: "#1e9b5e", dueCount: 5, newDueCount: 2, totalCards: 60),
            ]
        )

        try WidgetSnapshotStore.write(snapshot, to: container)
        let loaded = try XCTUnwrap(WidgetSnapshotStore.read(from: container))
        XCTAssertEqual(loaded, snapshot)
        XCTAssertEqual(loaded.calendarDay, "2026-11-29")

        // Same day within maxAge: fresh, reviewedToday and streak preserved.
        XCTAssertTrue(loaded.isFromToday(now: day1Noon.addingTimeInterval(3600), calendar: calendar))
        XCTAssertFalse(loaded.isStale(now: day1Noon.addingTimeInterval(3600), maxAgeSeconds: 6 * 3600, calendar: calendar))
        XCTAssertEqual(loaded.effectiveReviewedToday(now: day1Evening, calendar: calendar), 22)
        XCTAssertEqual(loaded.effectiveStreakDays(now: day1Evening, calendar: calendar), 9)

        // Same day past maxAge (8h > 6h): stale.
        XCTAssertTrue(loaded.isStale(now: day1Evening, maxAgeSeconds: 6 * 3600, calendar: calendar))

        // Next calendar day: stale, reviewedToday rolls over to 0, streak preserved ONLY when reviewedToday > 0.
        XCTAssertFalse(loaded.isFromToday(now: day2Morning, calendar: calendar))
        XCTAssertTrue(loaded.isStale(now: day2Morning, calendar: calendar))
        XCTAssertEqual(loaded.effectiveReviewedToday(now: day2Morning, calendar: calendar), 0)
        XCTAssertEqual(loaded.effectiveStreakDays(now: day2Morning, calendar: calendar), 9)

        // Yesterday snapshot with reviewedToday == 0 must expire streak to 0 after midnight.
        let unreviewedYesterday = WidgetSnapshot(
            generatedAtMs: Int64(day1Noon.timeIntervalSince1970 * 1000),
            calendarDay: WidgetSnapshot.localDayString(for: day1Noon, calendar: calendar),
            totalDue: 14,
            newDue: 4,
            reviewDue: 10,
            estimatedMinutes: 3,
            reviewedToday: 0,
            recallTodayPercent: nil,
            currentStreakDays: 9,
            totalDecks: 2,
            topDecks: []
        )
        XCTAssertEqual(unreviewedYesterday.effectiveStreakDays(now: day1Evening, calendar: calendar), 9)
        XCTAssertEqual(unreviewedYesterday.effectiveStreakDays(now: day2Morning, calendar: calendar), 0)

        // Two days later: streak expired to 0.
        XCTAssertEqual(loaded.effectiveStreakDays(now: day3Morning, calendar: calendar), 0)

        // Corrupt snapshot JSON fails safely to nil.
        try Data("{not valid json".utf8).write(to: container.widgetSnapshotURL)
        XCTAssertNil(WidgetSnapshotStore.read(from: container))
    }

    func testNextMidnightRolloverDateHandlesDstTransitions() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))

        // Spring-forward day (2026-03-08 is 23 hours long in America/Los_Angeles).
        let springDay = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 10, minute: 30)))
        let springRollover = WidgetSnapshot.nextMidnightRolloverDate(after: springDay, calendar: calendar)
        let springComps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: springRollover)
        XCTAssertEqual(springComps.year, 2026)
        XCTAssertEqual(springComps.month, 3)
        XCTAssertEqual(springComps.day, 9)
        XCTAssertEqual(springComps.hour, 0)
        XCTAssertEqual(springComps.minute, 0)
        XCTAssertEqual(springComps.second, 5)

        // Fall-back day (2026-11-01 is 25 hours long in America/Los_Angeles).
        let fallDay = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 14, minute: 15)))
        let fallRollover = WidgetSnapshot.nextMidnightRolloverDate(after: fallDay, calendar: calendar)
        let fallComps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fallRollover)
        XCTAssertEqual(fallComps.year, 2026)
        XCTAssertEqual(fallComps.month, 11)
        XCTAssertEqual(fallComps.day, 2)
        XCTAssertEqual(fallComps.hour, 0)
        XCTAssertEqual(fallComps.minute, 0)
        XCTAssertEqual(fallComps.second, 5)
    }

    func testStorePublishesLiveWidgetAndDeckSnapshots() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try makeTempStore(in: root)
        let container = RemSharedContainer(rootDirectory: root.appendingPathComponent("shared", isDirectory: true))
        let nowMs: Int64 = 1_764_300_000_000

        let zeta = try await store.createDeck(name: "Zeta", color: "#1e9b5e", nowMs: nowMs)
        let alpha = try await store.createDeck(name: "Alpha", color: "#5a47e8", nowMs: nowMs + 1)
        _ = try await store.createCard(deckId: zeta.id, front: "Z1", back: "A", tags: [], nowMs: nowMs + 2)
        _ = try await store.createCard(deckId: zeta.id, front: "Z2", back: "B", tags: [], nowMs: nowMs + 3)
        _ = try await store.createCard(deckId: alpha.id, front: "A1", back: "C", tags: [], nowMs: nowMs + 4)

        let summary = try await store.getTodaySummary(nowMs: nowMs + 100)
        let decks = try await store.listDecks()

        await store.publishSharedSnapshots(
            summary: summary,
            decks: decks,
            defaultDeckId: zeta.id,
            container: container,
            now: Date(timeIntervalSince1970: TimeInterval(nowMs + 100) / 1000.0),
            reloadWidgets: false
        )

        let widgetSnapshot = try XCTUnwrap(WidgetSnapshotStore.read(from: container))
        XCTAssertEqual(widgetSnapshot.totalDue, 3)
        XCTAssertEqual(widgetSnapshot.totalDecks, 2)
        XCTAssertEqual(widgetSnapshot.topDecks.map(\.name), ["Zeta", "Alpha"])
        XCTAssertEqual(widgetSnapshot.topDecks.first?.dueCount, 2)

        let deckList = try XCTUnwrap(DeckListSnapshotStore.read(from: container))
        XCTAssertEqual(deckList.defaultDeckId, zeta.id)
        XCTAssertEqual(deckList.decks.map(\.name), ["Alpha", "Zeta"])
    }

    func testWidgetAndDeckListSnapshotsPersistDeckIconsAndDecodeLegacyV1WithoutIcon() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try makeTempStore(in: root)
        let container = RemSharedContainer(rootDirectory: root.appendingPathComponent("shared", isDirectory: true))
        let nowMs: Int64 = 1_765_100_000_000
        let nowDate = Date(timeIntervalSince1970: TimeInterval(nowMs + 100) / 1000.0)

        let rust = try await store.createDeck(name: "Rust", color: nil, icon: "🦀", nowMs: nowMs)
        let math = try await store.createDeck(name: "Math", color: nil, icon: nil, nowMs: nowMs + 1)
        _ = try await store.createCard(deckId: rust.id, front: "Pin?", back: "Pinned", tags: [], nowMs: nowMs + 2)
        _ = try await store.createCard(deckId: math.id, front: "2+2?", back: "4", tags: [], nowMs: nowMs + 3)

        let summary1 = try await store.getTodaySummary(nowMs: nowMs + 100)
        let decks1 = try await store.listDecks()
        let changed1 = await store.publishSharedSnapshots(
            summary: summary1,
            decks: decks1,
            defaultDeckId: rust.id,
            container: container,
            now: nowDate,
            reloadWidgets: false
        )
        XCTAssertTrue(changed1)

        let widgetSnap1 = try XCTUnwrap(WidgetSnapshotStore.read(from: container))
        XCTAssertEqual(widgetSnap1.topDecks.first(where: { $0.id == rust.id })?.icon, "🦀")
        XCTAssertNil(widgetSnap1.topDecks.first(where: { $0.id == math.id })?.icon)

        let deckList1 = try XCTUnwrap(DeckListSnapshotStore.read(from: container))
        XCTAssertEqual(deckList1.decks.first(where: { $0.id == rust.id })?.icon, "🦀")
        XCTAssertNil(deckList1.decks.first(where: { $0.id == math.id })?.icon)

        // Updating a deck's icon invalidates the widget snapshot fingerprint and updates both JSON files.
        _ = try await store.updateDeck(id: math.id, icon: .set(icon: "📐"), nowMs: nowMs + 200)
        let summary2 = try await store.getTodaySummary(nowMs: nowMs + 200)
        let decks2 = try await store.listDecks()
        let changed2 = await store.publishSharedSnapshots(
            summary: summary2,
            decks: decks2,
            defaultDeckId: rust.id,
            container: container,
            now: nowDate.addingTimeInterval(5),
            reloadWidgets: false
        )
        XCTAssertTrue(changed2, "Changing a deck's emoji icon must trigger widget snapshot refresh")
        let widgetSnap2 = try XCTUnwrap(WidgetSnapshotStore.read(from: container))
        XCTAssertEqual(widgetSnap2.topDecks.first(where: { $0.id == math.id })?.icon, "📐")
        let deckList2 = try XCTUnwrap(DeckListSnapshotStore.read(from: container))
        XCTAssertEqual(deckList2.decks.first(where: { $0.id == math.id })?.icon, "📐")

        // Backward compatibility: legacy JSON snapshots written without the `"icon"` key still decode cleanly.
        let legacyWidgetJSON = """
        {
          "schemaVersion": 1,
          "generatedAtMs": 1765100000000,
          "calendarDay": "2026-12-06",
          "totalDue": 5,
          "newDue": 2,
          "reviewDue": 3,
          "estimatedMinutes": 2,
          "reviewedToday": 1,
          "recallTodayPercent": 100,
          "currentStreakDays": 3,
          "totalDecks": 1,
          "topDecks": [
            { "id": "legacy-1", "name": "Legacy", "color": "#5a47e8", "dueCount": 5, "newDueCount": 2, "totalCards": 10 }
          ]
        }
        """
        let decodedLegacyWidget = try JSONDecoder().decode(WidgetSnapshot.self, from: Data(legacyWidgetJSON.utf8))
        XCTAssertEqual(decodedLegacyWidget.topDecks.count, 1)
        XCTAssertNil(decodedLegacyWidget.topDecks[0].icon)

        let legacyDeckListJSON = """
        {
          "schemaVersion": 1,
          "generatedAtMs": 1765100000000,
          "defaultDeckId": "legacy-1",
          "decks": [
            { "id": "legacy-1", "name": "Legacy", "color": "#5a47e8" }
          ]
        }
        """
        let decodedLegacyDecks = try JSONDecoder().decode(DeckListSnapshot.self, from: Data(legacyDeckListJSON.utf8))
        XCTAssertEqual(decodedLegacyDecks.decks.count, 1)
        XCTAssertNil(decodedLegacyDecks.decks[0].icon)
    }

    // MARK: - Deep-Link Routing

    func testDeepLinkParsingHandlesTodayReviewAndIgnoresOAuthAndFiles() {
        XCTAssertEqual(RemDeepLink.parse(RemDeepLink.todayURL), .today)
        XCTAssertEqual(RemDeepLink.parse(URL(string: "REM://TODAY")!), .today)
        XCTAssertEqual(RemDeepLink.parse(RemDeepLink.reviewURL), .review(deckId: nil))
        XCTAssertEqual(
            RemDeepLink.parse(RemDeepLink.reviewURL(deckId: "deck-42")),
            .review(deckId: "deck-42")
        )
        XCTAssertEqual(
            RemDeepLink.parse(URL(string: "rem://review/deck-99")!),
            .review(deckId: "deck-99")
        )

        // Must ignore OAuth callback URLs and non-rem URLs (like .apkg file handoffs).
        XCTAssertNil(RemDeepLink.parse(URL(string: "rem://auth/callback?code=abc&state=xyz")!))
        XCTAssertNil(RemDeepLink.parse(URL(string: "file:///tmp/japanese.apkg")!))
        XCTAssertNil(RemDeepLink.parse(URL(string: "https://rem-sync.shettyh.fyi/today")!))
        XCTAssertNil(RemDeepLink.parse(URL(string: "rem://unknown")!))
    }

    @MainActor
    func testAppStateDeepLinkRoutingColdStartWarmStartAndCaughtUp() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try makeTempStore(in: root)
        let nowMs = RemStore.nowMs()
        let deck = try await store.createDeck(name: "Physics", color: "#5a47e8", nowMs: nowMs)
        _ = try await store.createCard(deckId: deck.id, front: "F = ?", back: "m * a", tags: [], nowMs: nowMs + 1)

        let appState = AppState(store: store)
        XCTAssertTrue(appState.isLoading)

        // Cold start: deep link arrives before initial load completes -> queued and flushed on refreshAll().
        XCTAssertTrue(appState.handleDeepLink(RemDeepLink.reviewURL(deckId: deck.id)))
        XCTAssertEqual(appState.pendingDeepLink, .review(deckId: deck.id))
        XCTAssertNil(appState.studyLaunch)

        await appState.refreshAll()
        XCTAssertNil(appState.pendingDeepLink)
        XCTAssertEqual(appState.selectedTab, .today)
        XCTAssertEqual(appState.studyLaunch?.deckId, deck.id)

        // Dismiss review, switch tab away, then verify rem://today returns to Today tab.
        appState.studyLaunch = nil
        appState.selectedTab = .stats
        XCTAssertTrue(appState.handleDeepLink(RemDeepLink.todayURL))
        XCTAssertEqual(appState.selectedTab, .today)
        XCTAssertNil(appState.studyLaunch)

        // Non-deep-link URLs return false and do not alter state.
        XCTAssertFalse(appState.handleDeepLink(URL(string: "rem://auth/callback?code=1&state=2")!))

        // Grade the only card so totalDue becomes 0; rem://review shows caught-up toast without launching empty session.
        let session = try await store.startStudy(deckId: deck.id, nowMs: nowMs + 100)
        _ = try session.reveal(nowMs: nowMs + 150)
        _ = try session.grade(grade: .easy, nowMs: nowMs + 200)
        await appState.refreshAll()
        XCTAssertEqual(appState.todaySummary?.totalDue, 0)

        XCTAssertTrue(appState.handleDeepLink(RemDeepLink.reviewURL))
        XCTAssertNil(appState.studyLaunch)
        XCTAssertEqual(appState.toastMessage, "All caught up for today")
    }

    // MARK: - Share Sheet Capture Queue & Ingestion

    func testShareCaptureDraftFormatterHandlesTextQuoteUrlAndImage() {
        let textOnly = ShareCaptureDraftFormatter.buildInitialDraft(
            text: "  What is Raft consensus?  ",
            url: nil,
            pageTitle: nil,
            hasImage: false
        )
        XCTAssertEqual(textOnly.front, "What is Raft consensus?")
        XCTAssertEqual(textOnly.back, "")
        XCTAssertNil(textOnly.sourceURL)

        let quoteWithUrl = ShareCaptureDraftFormatter.buildInitialDraft(
            text: "Raft decomposes consensus into leader election and log replication.",
            url: URL(string: "https://raft.github.io")!,
            pageTitle: "The Raft Consensus Algorithm",
            hasImage: false
        )
        XCTAssertEqual(quoteWithUrl.front, "The Raft Consensus Algorithm")
        XCTAssertEqual(quoteWithUrl.back, "> Raft decomposes consensus into leader election and log replication.")
        XCTAssertEqual(quoteWithUrl.sourceURL, "https://raft.github.io")
        XCTAssertEqual(quoteWithUrl.sourceTitle, "The Raft Consensus Algorithm")

        // When includeSourceLink == false (sourceURL omitted), the URL is absent from composed Markdown.
        let withoutLink = ShareCaptureDraftFormatter.composeCardMarkdown(
            front: quoteWithUrl.front,
            back: quoteWithUrl.back,
            sourceURL: nil,
            sourceTitle: nil,
            uploadedAssets: []
        )
        XCTAssertFalse(withoutLink.back.contains("raft.github.io"))

        // When includeSourceLink == true, composeCardMarkdown appends a properly escaped CommonMark link.
        let withParensUrl = ShareCaptureDraftFormatter.composeCardMarkdown(
            front: "Raft",
            back: "> Quote",
            sourceURL: "https://en.wikipedia.org/wiki/Raft_(algorithm)",
            sourceTitle: "Raft [Paper]\nSummary",
            uploadedAssets: []
        )
        XCTAssertEqual(
            withParensUrl.back,
            "> Quote\n\nSource: [Raft \\[Paper\\] Summary](<https://en.wikipedia.org/wiki/Raft_(algorithm)>)"
        )

        let urlOnly = ShareCaptureDraftFormatter.buildInitialDraft(
            text: nil,
            url: URL(string: "https://sqlite.org/wal.html")!,
            pageTitle: "SQLite WAL",
            hasImage: false
        )
        XCTAssertEqual(urlOnly.front, "SQLite WAL")
        XCTAssertEqual(urlOnly.back, "")
        XCTAssertEqual(urlOnly.sourceURL, "https://sqlite.org/wal.html")
        XCTAssertEqual(urlOnly.sourceTitle, "SQLite WAL")

        let imageOnly = ShareCaptureDraftFormatter.buildInitialDraft(
            text: nil,
            url: nil,
            pageTitle: nil,
            hasImage: true
        )
        XCTAssertEqual(imageOnly.front, "Captured image")
        XCTAssertEqual(imageOnly.back, "")
    }

    func testShareCaptureQueuePathTraversalQuarantineAndOrphanMediaSweep() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let container = RemSharedContainer(rootDirectory: root.appendingPathComponent("shared", isDirectory: true))
        try container.ensureDirectoriesExist()

        // Path-traversal and empty capture IDs must be rejected by envelopeURL and enqueue.
        for badId in ["", ".", "..", "../escape", "dir/file", "dir\\file", ".hidden"] {
            XCTAssertNil(ShareCaptureQueue.envelopeURL(forId: badId, in: container), "Expected nil for \(badId)")
            XCTAssertThrowsError(
                try ShareCaptureQueue.enqueue(
                    front: "Test",
                    back: "",
                    deckId: nil,
                    deckName: nil,
                    in: container,
                    id: badId
                )
            )
        }

        // Valid capture with media + mismatched-id envelope + corrupt envelope.
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let valid = try ShareCaptureQueue.enqueue(
            front: "Valid",
            back: "Back",
            deckId: nil,
            deckName: "Inbox",
            images: [ShareImagePayload(data: pngBytes, mimeType: "image/png", altText: "A")],
            in: container,
            id: "valid-1",
            nowMs: 100
        )

        let mismatched = PendingShareCapture(
            id: "real-id",
            createdAtMs: 200,
            deckId: nil,
            deckName: nil,
            front: "Mismatched",
            back: ""
        )
        let mismatchedData = try JSONEncoder().encode(mismatched)
        let mismatchedURL = container.pendingCapturesDirectory.appendingPathComponent("wrong-name.json")
        try mismatchedData.write(to: mismatchedURL)

        let corruptURL = container.pendingCapturesDirectory.appendingPathComponent("corrupt-env.json")
        try Data("not-json".utf8).write(to: corruptURL)

        let pending = ShareCaptureQueue.listPending(in: container)
        XCTAssertEqual(pending.map(\.id), ["valid-1"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: mismatchedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: corruptURL.path))

        let failedFiles = try FileManager.default.contentsOfDirectory(
            at: container.failedCapturesDirectory,
            includingPropertiesForKeys: nil
        ).map(\.lastPathComponent)
        XCTAssertTrue(failedFiles.contains("wrong-name.json"))
        XCTAssertTrue(failedFiles.contains("corrupt-env.json"))

        // Orphan media sweep: keep referenced media and fresh orphan, remove stale orphan.
        let now = Date()
        let oldOrphan = container.pendingCapturesMediaDirectory.appendingPathComponent("orphan-old.jpg")
        let freshOrphan = container.pendingCapturesMediaDirectory.appendingPathComponent("orphan-fresh.jpg")
        try Data([0xFF, 0xD8]).write(to: oldOrphan)
        try Data([0xFF, 0xD8]).write(to: freshOrphan)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-7200)],
            ofItemAtPath: oldOrphan.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-60)],
            ofItemAtPath: freshOrphan.path
        )

        let swept = ShareCaptureQueue.sweepOrphanMedia(in: container, olderThan: 3600, now: now)
        XCTAssertEqual(swept, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldOrphan.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshOrphan.path))
        let referencedMedia = try XCTUnwrap(ShareCaptureQueue.mediaURL(for: valid.attachments[0], in: container))
        XCTAssertTrue(FileManager.default.fileExists(atPath: referencedMedia.path))

        // Explicit quarantine moves envelope + attachment into failed/ with an error reason file.
        ShareCaptureQueue.quarantine(capture: valid, reason: "Missing asset test", in: container)
        XCTAssertTrue(ShareCaptureQueue.listPending(in: container).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: referencedMedia.path))
        let failedAfterQuarantine = try FileManager.default.contentsOfDirectory(
            at: container.failedCapturesDirectory,
            includingPropertiesForKeys: nil
        ).map(\.lastPathComponent)
        XCTAssertTrue(failedAfterQuarantine.contains("valid-1.json"))
        XCTAssertTrue(failedAfterQuarantine.contains("valid-1-0.png"))
        XCTAssertTrue(failedAfterQuarantine.contains("valid-1.error.txt"))
    }

    func testShareCaptureQueueAndStoreIngestionSupportsTextUrlClozeAndImages() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try makeTempStore(in: root)
        let container = RemSharedContainer(rootDirectory: root.appendingPathComponent("shared", isDirectory: true))
        let nowMs: Int64 = 1_764_400_000_000

        let systems = try await store.createDeck(name: "Systems", color: "#5a47e8", nowMs: nowMs)
        let languages = try await store.createDeck(name: "Languages", color: "#1e9b5e", nowMs: nowMs + 1)

        // 1. Text + URL payload targeting exact deck ID
        try ShareCaptureQueue.enqueue(
            front: "Why WAL mode in SQLite?",
            back: "Concurrent readers do not block writers.",
            deckId: systems.id,
            deckName: systems.name,
            tags: ["sqlite"],
            sourceURL: "https://sqlite.org/wal.html",
            sourceTitle: "SQLite WAL",
            in: container,
            id: "cap-1",
            nowMs: nowMs + 10
        )

        // 2. Cloze text payload targeting deck by name when deckId is missing
        try ShareCaptureQueue.enqueue(
            front: "Capital of Japan is {{c1::Tokyo}} and currency is {{c2::Yen}}.",
            back: "",
            deckId: nil,
            deckName: "languages",
            tags: ["geo"],
            in: container,
            id: "cap-2",
            nowMs: nowMs + 20
        )

        // 3. Image payload (front PNG + back JPEG)
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        try ShareCaptureQueue.enqueue(
            front: "Identify this diagram",
            back: "B-Tree split step",
            deckId: systems.id,
            deckName: systems.name,
            tags: ["diagram"],
            images: [
                ShareImagePayload(data: pngBytes, mimeType: "image/png", altText: "Prompt", placement: .front),
                ShareImagePayload(data: jpegBytes, mimeType: "image/jpeg", altText: "Solution", placement: .back),
            ],
            in: container,
            id: "cap-3",
            nowMs: nowMs + 30
        )

        // Plant a corrupt queue file to verify valid captures still ingest cleanly.
        try Data("broken".utf8).write(to: container.pendingCapturesDirectory.appendingPathComponent("corrupt.json"))

        // Verify path-traversal attachment names are rejected.
        let unsafeAttachment = PendingShareAttachment(filename: "../escape.png", mimeType: "image/png")
        XCTAssertNil(ShareCaptureQueue.mediaURL(for: unsafeAttachment, in: container))

        let queued = ShareCaptureQueue.listPending(in: container)
        XCTAssertEqual(queued.map(\.id), ["cap-1", "cap-2", "cap-3"])

        let result = try await store.ingestPendingShareCaptures(from: container, nowMs: nowMs + 100)
        XCTAssertEqual(result.ingestedCaptures, 3)
        // cap-1 (1 card) + cap-2 (2 cloze siblings) + cap-3 (1 card) = 4 cards.
        XCTAssertEqual(result.createdCards, 4)
        XCTAssertEqual(result.failedCaptures, 0)

        // Queue and media files must be cleaned up after successful ingestion.
        XCTAssertTrue(ShareCaptureQueue.listPending(in: container).isEmpty)
        let remainingMedia = (try? FileManager.default.contentsOfDirectory(
            at: container.pendingCapturesMediaDirectory,
            includingPropertiesForKeys: nil
        )) ?? []
        XCTAssertTrue(remainingMedia.isEmpty)

        // Inspect ingested cards in Systems deck
        let systemCards = try await store.listCards(deckId: systems.id)
        XCTAssertEqual(systemCards.count, 2)

        let urlCard = try XCTUnwrap(systemCards.first(where: { $0.front.contains("Why WAL mode") }))
        XCTAssertTrue(urlCard.back.contains("Concurrent readers do not block writers."))
        XCTAssertTrue(urlCard.back.contains("[SQLite WAL](<https://sqlite.org/wal.html>)"))
        XCTAssertEqual(urlCard.tags, ["sqlite"])

        let imageCard = try XCTUnwrap(systemCards.first(where: { $0.front.contains("Identify this diagram") }))
        XCTAssertEqual(imageCard.assetHashes.count, 2)
        XCTAssertTrue(imageCard.front.contains("![Prompt](asset:"))
        XCTAssertTrue(imageCard.back.contains("![Solution](asset:"))
        for hash in imageCard.assetHashes {
            let asset = try await store.getAsset(hash: hash)
            XCTAssertNotNil(asset)
            XCTAssertTrue(asset?.bytes == pngBytes || asset?.bytes == jpegBytes)
        }

        // Inspect ingested cloze cards in Languages deck
        let languageCards = try await store.listCards(deckId: languages.id)
        XCTAssertEqual(languageCards.count, 2)
        XCTAssertEqual(Set(languageCards.compactMap(\.clozeIndex)), Set([1, 2]))
    }

    func testShareCaptureIngestionCreatesInboxDeckWhenCollectionHasNoDecks() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try makeTempStore(in: root)
        let container = RemSharedContainer(rootDirectory: root.appendingPathComponent("shared", isDirectory: true))
        let nowMs: Int64 = 1_764_500_000_000

        try ShareCaptureQueue.enqueue(
            front: "First card from Safari",
            back: "Captured before creating any deck",
            deckId: nil,
            deckName: "Inbox",
            in: container,
            id: "inbox-1",
            nowMs: nowMs
        )

        let result = try await store.ingestPendingShareCaptures(from: container, nowMs: nowMs + 10)
        XCTAssertEqual(result.ingestedCaptures, 1)
        XCTAssertEqual(result.createdCards, 1)

        let decks = try await store.listDecks()
        XCTAssertEqual(decks.map(\.name), ["Inbox"])
        let cards = try await store.listCards(deckId: try XCTUnwrap(decks.first?.id))
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards.first?.front, "First card from Safari")
    }

    // MARK: - SQLite Test Helpers

    private func queryNoteBodies(at path: String) throws -> [String] {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { if let db { sqlite3_close_v2(db) } }
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT body FROM notes ORDER BY id ASC;", -1, &stmt, nil), SQLITE_OK)
        defer { if let stmt { sqlite3_finalize(stmt) } }
        var results: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0) {
                results.append(String(cString: cStr))
            }
        }
        return results
    }

    private func executeSQL(_ sql: String, at path: String) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { if let db { sqlite3_close_v2(db) } }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }
}
