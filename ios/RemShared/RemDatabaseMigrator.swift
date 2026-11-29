import Foundation
import SQLite3

/// Outcome of resolving/migrating the iOS SQLite collection path into the App Group container.
public enum RemDatabaseMigrationOutcome: Equatable, Sendable {
    /// Neither a legacy DB nor an App Group DB existed yet; the App Group path is ready for creation.
    case freshInstall(destinationPath: String)
    /// The App Group DB already existed; no migration work performed (strictly idempotent).
    case alreadyMigrated(destinationPath: String)
    /// Migrated legacy Application Support SQLite (+ WAL/SHM) atomically into the App Group container.
    case migratedFromLegacy(destinationPath: String, legacyPath: String)
    /// App Group container was unavailable; fell back safely to legacy Application Support path.
    case fellBackToLegacy(legacyPath: String)
}

public enum RemDatabaseMigrationError: Error, LocalizedError, Equatable {
    case sqliteOpenFailed(code: Int32, path: String)
    case checkpointFailed(code: Int32, detail: String)
    case integrityCheckFailed(detail: String)

    public var errorDescription: String? {
        switch self {
        case .sqliteOpenFailed(let code, let path):
            return "Could not open staged SQLite database at \(path) (SQLite error \(code))."
        case .checkpointFailed(let code, let detail):
            return "Could not checkpoint SQLite WAL during migration (SQLite error \(code)): \(detail)."
        case .integrityCheckFailed(let detail):
            return "Migrated SQLite database failed integrity verification: \(detail)."
        }
    }
}

/// Safe, one-time, idempotent migrator from the legacy Application Support SQLite collection
/// (`<AppSupport>/rem/collection.sqlite3`) into the shared App Group container
/// (`<AppGroup>/rem/collection.sqlite3`).
///
/// Safety guarantees:
/// 1. **Never mutates legacy files in place.** Copies `collection.sqlite3` along with any
///    `-wal` and `-shm` sidecars into a private staging directory on the destination volume.
/// 2. **WAL-safe checkpointing.** Runs `sqlite3_wal_checkpoint_v2(..., SQLITE_CHECKPOINT_TRUNCATE)`
///    on the staged copy so all uncommitted WAL frames are folded into the main database file,
///    then verifies `PRAGMA quick_check` returns `"ok"` before moving the staged file atomically
///    into place.
/// 3. **Strictly idempotent.** Once `<AppGroup>/rem/collection.sqlite3` exists, subsequent
///    launches immediately return `.alreadyMigrated` without touching or overwriting it.
/// 4. **Crash-resilient.** If the process terminates mid-copy, the staging directory is ignored
///    and swept on the next run while legacy data remains 100% intact.
public enum RemDatabaseMigrator {
    private static let stagingPrefix = ".migration-staging-"

    public static func resolveDatabasePath(
        legacyDatabaseURL: URL,
        sharedContainer: RemSharedContainer?,
        fileManager: FileManager = .default
    ) throws -> (path: String, outcome: RemDatabaseMigrationOutcome) {
        guard let sharedContainer else {
            let legacyParent = legacyDatabaseURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: legacyParent, withIntermediateDirectories: true)
            return (legacyDatabaseURL.path, .fellBackToLegacy(legacyPath: legacyDatabaseURL.path))
        }

        try sharedContainer.ensureDirectoriesExist(fileManager: fileManager)
        sweepStaleStagingDirectories(in: sharedContainer.rootDirectory, fileManager: fileManager)

        let destinationURL = sharedContainer.databaseURL
        if fileManager.fileExists(atPath: destinationURL.path) {
            return (destinationURL.path, .alreadyMigrated(destinationPath: destinationURL.path))
        }

        guard fileManager.fileExists(atPath: legacyDatabaseURL.path) else {
            return (destinationURL.path, .freshInstall(destinationPath: destinationURL.path))
        }

        try migrateLegacyDatabase(
            from: legacyDatabaseURL,
            to: destinationURL,
            in: sharedContainer.rootDirectory,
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

        let legacyWal = URL(fileURLWithPath: legacyURL.path + "-wal")
        let stagedWal = URL(fileURLWithPath: stagedDB.path + "-wal")
        if fileManager.fileExists(atPath: legacyWal.path) {
            try fileManager.copyItem(at: legacyWal, to: stagedWal)
        }

        let legacyShm = URL(fileURLWithPath: legacyURL.path + "-shm")
        let stagedShm = URL(fileURLWithPath: stagedDB.path + "-shm")
        if fileManager.fileExists(atPath: legacyShm.path) {
            try fileManager.copyItem(at: legacyShm, to: stagedShm)
        }

        try checkpointAndVerify(databasePath: stagedDB.path)

        // Remove any orphaned destination sidecars before atomically moving the verified DB into place.
        let destinationWal = URL(fileURLWithPath: destinationURL.path + "-wal")
        let destinationShm = URL(fileURLWithPath: destinationURL.path + "-shm")
        if fileManager.fileExists(atPath: destinationWal.path) {
            try? fileManager.removeItem(at: destinationWal)
        }
        if fileManager.fileExists(atPath: destinationShm.path) {
            try? fileManager.removeItem(at: destinationShm)
        }

        try fileManager.moveItem(at: stagedDB, to: destinationURL)
    }

    private static func checkpointAndVerify(databasePath: String) throws {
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

        // Transition the staged copy out of WAL mode so all data is self-contained in the
        // single `.sqlite3` file (safe for read-only inspection and atomic rename without
        // sidecars). `rem-core` re-enables `PRAGMA journal_mode=WAL` when opening the file.
        let deleteJournalResult = sqlite3_exec(db, "PRAGMA journal_mode=DELETE;", nil, nil, nil)
        if deleteJournalResult != SQLITE_OK {
            let detail = sqlite3_errmsg(db).map { String(cString: $0) } ?? "unknown error"
            throw RemDatabaseMigrationError.checkpointFailed(code: deleteJournalResult, detail: detail)
        }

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
