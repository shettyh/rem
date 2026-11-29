import Foundation
import SQLite3

/// Outcome of resolving/migrating the iOS SQLite collection path into the App Group container.
public enum RemDatabaseMigrationOutcome: Equatable, Sendable {
    /// Neither a legacy DB nor an App Group DB existed yet; the App Group path is ready for creation.
    case freshInstall(destinationPath: String)
    /// The App Group DB already existed; no migration work performed (strictly idempotent).
    case alreadyMigrated(destinationPath: String)
    /// Migrated legacy Application Support SQLite (+ WAL) atomically into the App Group container.
    case migratedFromLegacy(destinationPath: String, legacyPath: String)
    /// App Group container was unavailable; fell back safely to legacy Application Support path.
    case fellBackToLegacy(legacyPath: String)
}

public enum RemDatabaseMigrationError: Error, LocalizedError, Equatable {
    case sqliteOpenFailed(code: Int32, path: String)
    case checkpointFailed(code: Int32, detail: String)
    case journalModeSwitchFailed(actualMode: String)
    case integrityCheckFailed(detail: String)
    case sharedContainerUnavailableAfterMigration(legacyPath: String)

    public var errorDescription: String? {
        switch self {
        case .sqliteOpenFailed(let code, let path):
            return "Could not open staged SQLite database at \(path) (SQLite error \(code))."
        case .checkpointFailed(let code, let detail):
            return "Could not checkpoint SQLite WAL during migration (SQLite error \(code)): \(detail)."
        case .journalModeSwitchFailed(let actualMode):
            return "Could not switch staged SQLite database to DELETE journal mode (got \(actualMode))."
        case .integrityCheckFailed(let detail):
            return "Migrated SQLite database failed integrity verification: \(detail)."
        case .sharedContainerUnavailableAfterMigration(let legacyPath):
            return "Shared App Group container is unavailable after prior migration from \(legacyPath); refusing to open stale legacy storage."
        }
    }
}

/// Safe, one-time, idempotent migrator from the legacy Application Support SQLite collection
/// (`<AppSupport>/rem/collection.sqlite3`) into the shared App Group container
/// (`<AppGroup>/rem/collection.sqlite3`).
///
/// Safety guarantees:
/// 1. **Never mutates legacy files in place before destination verification.** Copies
///    `collection.sqlite3` and any `-wal` sidecar (never `-shm`, which SQLite safely rebuilds
///    from `-wal`) into a private staging directory on the destination volume.
/// 2. **Strict WAL-safe checkpointing.** Runs `sqlite3_wal_checkpoint_v2(..., SQLITE_CHECKPOINT_TRUNCATE)`,
///    asserts `logFrames == -1 || checkpointedFrames == logFrames`, transitions to `DELETE`
///    journal mode (verifying the returned mode string is `"delete"`), checks `PRAGMA quick_check`,
///    closes the handle, and asserts the staged `-wal` sidecar is absent or 0 bytes before move.
/// 3. **Legacy retirement & split-brain protection.** After atomic move and post-move `quick_check`
///    on the destination DB, writes a migration sentinel in Application Support and retires the
///    legacy DB + sidecars (preventing 2× disk/iCloud Backup bloat). If the App Group container
///    ever resolves to `nil` after a prior migration, throws instead of silently opening a stale
///    or empty legacy DB. Unsigned simulator/CI environments with no prior migration still fall
///    back cleanly to the legacy path.
/// 4. **Strictly idempotent & crash-resilient.** Once `<AppGroup>/rem/collection.sqlite3` exists,
///    subsequent launches immediately return `.alreadyMigrated` without overwriting it.
public enum RemDatabaseMigrator {
    private static let stagingPrefix = ".migration-staging-"
    private static let sentinelFilename = ".migrated-to-app-group"

    public static func migrationSentinelURL(forLegacyDatabaseURL legacyDatabaseURL: URL) -> URL {
        legacyDatabaseURL
            .deletingLastPathComponent()
            .appendingPathComponent(sentinelFilename, isDirectory: false)
    }

    public static func resolveDatabasePath(
        legacyDatabaseURL: URL,
        sharedContainer: RemSharedContainer?,
        fileManager: FileManager = .default
    ) throws -> (path: String, outcome: RemDatabaseMigrationOutcome) {
        let sentinelURL = migrationSentinelURL(forLegacyDatabaseURL: legacyDatabaseURL)

        guard let sharedContainer else {
            if fileManager.fileExists(atPath: sentinelURL.path) {
                throw RemDatabaseMigrationError.sharedContainerUnavailableAfterMigration(
                    legacyPath: legacyDatabaseURL.path
                )
            }
            let legacyParent = legacyDatabaseURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: legacyParent, withIntermediateDirectories: true)
            return (legacyDatabaseURL.path, .fellBackToLegacy(legacyPath: legacyDatabaseURL.path))
        }

        try sharedContainer.ensureDirectoriesExist(fileManager: fileManager)
        sweepStaleStagingDirectories(in: sharedContainer.rootDirectory, fileManager: fileManager)

        let destinationURL = sharedContainer.databaseURL
        if fileManager.fileExists(atPath: destinationURL.path) {
            if fileManager.fileExists(atPath: legacyDatabaseURL.path) {
                if (try? verifyQuickCheck(databasePath: destinationURL.path)) != nil {
                    writeMigrationSentinel(at: sentinelURL, destinationPath: destinationURL.path, fileManager: fileManager)
                    retireLegacyDatabase(at: legacyDatabaseURL, fileManager: fileManager)
                }
            }
            return (destinationURL.path, .alreadyMigrated(destinationPath: destinationURL.path))
        }

        guard fileManager.fileExists(atPath: legacyDatabaseURL.path) else {
            return (destinationURL.path, .freshInstall(destinationPath: destinationURL.path))
        }

        try migrateLegacyDatabase(
            from: legacyDatabaseURL,
            to: destinationURL,
            in: sharedContainer.rootDirectory,
            sentinelURL: sentinelURL,
            fileManager: fileManager
        )
        return (
            destinationURL.path,
            .migratedFromLegacy(destinationPath: destinationURL.path, legacyPath: legacyDatabaseURL.path)
        )
    }

    private static func migrateLegacyDatabase(
        from legacyURL: URL,
        to destinationURL: URL,
        in containerRoot: URL,
        sentinelURL: URL,
        fileManager: FileManager
    ) throws {
        let stagingDir = containerRoot.appendingPathComponent(
            "\(stagingPrefix)\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: stagingDir) }

        let stagedDB = stagingDir.appendingPathComponent(destinationURL.lastPathComponent, isDirectory: false)
        try fileManager.copyItem(at: legacyURL, to: stagedDB)

        // Copy only `-wal` alongside the main database; never copy `-shm`, which SQLite safely
        // reconstructs from `-wal` when opening the staged copy (copying a live `-shm` risks
        // stale memory-mapped index headers).
        let legacyWal = URL(fileURLWithPath: legacyURL.path + "-wal")
        let stagedWal = URL(fileURLWithPath: stagedDB.path + "-wal")
        if fileManager.fileExists(atPath: legacyWal.path) {
            try fileManager.copyItem(at: legacyWal, to: stagedWal)
        }

        try checkpointAndVerify(databasePath: stagedDB.path, fileManager: fileManager)

        // Remove any orphaned destination sidecars before atomically moving the verified DB into place.
        // Fail loudly if removal fails so an old WAL cannot be replayed onto the migrated DB.
        let destinationWal = URL(fileURLWithPath: destinationURL.path + "-wal")
        let destinationShm = URL(fileURLWithPath: destinationURL.path + "-shm")
        if fileManager.fileExists(atPath: destinationWal.path) {
            try fileManager.removeItem(at: destinationWal)
        }
        if fileManager.fileExists(atPath: destinationShm.path) {
            try fileManager.removeItem(at: destinationShm)
        }

        try fileManager.moveItem(at: stagedDB, to: destinationURL)

        // Verify the moved database directly at its final App Group path before retiring legacy files.
        try verifyQuickCheck(databasePath: destinationURL.path)

        writeMigrationSentinel(at: sentinelURL, destinationPath: destinationURL.path, fileManager: fileManager)
        retireLegacyDatabase(at: legacyURL, fileManager: fileManager)
    }

    private static func checkpointAndVerify(databasePath: String, fileManager: FileManager) throws {
        do {
            var db: OpaquePointer?
            let openResult = sqlite3_open_v2(
                databasePath,
                &db,
                SQLITE_OPEN_READWRITE,
                nil
            )
            guard openResult == SQLITE_OK, let db else {
                if let db { sqlite3_close_v2(db) }
                throw RemDatabaseMigrationError.sqliteOpenFailed(code: openResult, path: databasePath)
            }
            defer { sqlite3_close_v2(db) }

            sqlite3_busy_timeout(db, 5_000)

            var logFrames: Int32 = 0
            var checkpointedFrames: Int32 = 0
            let checkpointResult = sqlite3_wal_checkpoint_v2(
                db,
                nil,
                SQLITE_CHECKPOINT_TRUNCATE,
                &logFrames,
                &checkpointedFrames
            )
            if checkpointResult != SQLITE_OK {
                let detail = sqlite3_errmsg(db).map { String(cString: $0) } ?? "unknown error"
                throw RemDatabaseMigrationError.checkpointFailed(code: checkpointResult, detail: detail)
            }
            guard logFrames == -1 || checkpointedFrames == logFrames else {
                throw RemDatabaseMigrationError.checkpointFailed(
                    code: checkpointResult,
                    detail: "Incomplete WAL checkpoint (\(checkpointedFrames)/\(logFrames) frames checkpointed)."
                )
            }

            // Transition the staged copy out of WAL mode so all data is self-contained in the
            // single `.sqlite3` file (safe for atomic rename without sidecars). `rem-core`
            // re-enables `PRAGMA journal_mode=WAL` when opening the migrated collection.
            var modeStmt: OpaquePointer?
            let modePrepare = sqlite3_prepare_v2(db, "PRAGMA journal_mode=DELETE;", -1, &modeStmt, nil)
            guard modePrepare == SQLITE_OK, let modeStmt else {
                let detail = sqlite3_errmsg(db).map { String(cString: $0) } ?? "prepare failed"
                throw RemDatabaseMigrationError.checkpointFailed(code: modePrepare, detail: detail)
            }
            defer { sqlite3_finalize(modeStmt) }

            guard sqlite3_step(modeStmt) == SQLITE_ROW,
                  let modeCStr = sqlite3_column_text(modeStmt, 0)
            else {
                throw RemDatabaseMigrationError.journalModeSwitchFailed(actualMode: "empty")
            }
            let actualMode = String(cString: modeCStr)
            guard actualMode.lowercased() == "delete" else {
                throw RemDatabaseMigrationError.journalModeSwitchFailed(actualMode: actualMode)
            }

            try runQuickCheck(on: db)
        }

        // After closing the staged DB connection, verify that no non-empty `-wal` sidecar remains.
        let stagedWalPath = databasePath + "-wal"
        if fileManager.fileExists(atPath: stagedWalPath) {
            let walSize = (try? fileManager.attributesOfItem(atPath: stagedWalPath)[.size] as? NSNumber)?.int64Value ?? -1
            guard walSize == 0 else {
                throw RemDatabaseMigrationError.checkpointFailed(
                    code: SQLITE_ERROR,
                    detail: "Staged WAL sidecar still contains \(walSize) bytes after DELETE journal mode transition."
                )
            }
        }
    }

    private static func verifyQuickCheck(databasePath: String) throws {
        var db: OpaquePointer?
        let openResult = sqlite3_open_v2(
            databasePath,
            &db,
            SQLITE_OPEN_READONLY,
            nil
        )
        guard openResult == SQLITE_OK, let db else {
            if let db { sqlite3_close_v2(db) }
            throw RemDatabaseMigrationError.sqliteOpenFailed(code: openResult, path: databasePath)
        }
        defer { sqlite3_close_v2(db) }

        sqlite3_busy_timeout(db, 5_000)
        try runQuickCheck(on: db)
    }

    private static func runQuickCheck(on db: OpaquePointer) throws {
        var stmt: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(db, "PRAGMA quick_check(1);", -1, &stmt, nil)
        guard prepareResult == SQLITE_OK, let stmt else {
            let detail = sqlite3_errmsg(db).map { String(cString: $0) } ?? "prepare failed"
            throw RemDatabaseMigrationError.integrityCheckFailed(detail: detail)
        }
        defer { sqlite3_finalize(stmt) }

        guard sqlite3_step(stmt) == SQLITE_ROW,
              let cString = sqlite3_column_text(stmt, 0)
        else {
            throw RemDatabaseMigrationError.integrityCheckFailed(detail: "empty quick_check result")
        }

        let checkValue = String(cString: cString)
        guard checkValue.lowercased() == "ok" else {
            throw RemDatabaseMigrationError.integrityCheckFailed(detail: checkValue)
        }
    }

    private static func writeMigrationSentinel(
        at sentinelURL: URL,
        destinationPath: String,
        fileManager: FileManager
    ) {
        let parent = sentinelURL.deletingLastPathComponent()
        try? fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let body = "migrated_to=\(destinationPath)\nmigrated_at_ms=\(Int64(Date().timeIntervalSince1970 * 1000))\n"
        try? Data(body.utf8).write(
            to: sentinelURL,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    private static func retireLegacyDatabase(at legacyURL: URL, fileManager: FileManager) {
        let legacyFiles = [
            legacyURL,
            URL(fileURLWithPath: legacyURL.path + "-wal"),
            URL(fileURLWithPath: legacyURL.path + "-shm"),
        ]
        for fileURL in legacyFiles where fileManager.fileExists(atPath: fileURL.path) {
            do {
                try fileManager.removeItem(at: fileURL)
            } catch {
                // If an unexpected filesystem error prevents deletion, exclude the legacy copy from
                // iCloud Backup so it cannot permanently bloat backups.
                var mutableURL = fileURL
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? mutableURL.setResourceValues(values)
            }
        }
    }

    private static func sweepStaleStagingDirectories(in root: URL, fileManager: FileManager) {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return
        }
        for url in entries where url.lastPathComponent.hasPrefix(stagingPrefix) {
            try? fileManager.removeItem(at: url)
        }
    }
}
