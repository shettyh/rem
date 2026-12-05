import Foundation

/// App Group constants, shared filesystem layout, and deep-link routing shared across
/// `RemApp`, `RemWidgets`, and `RemShareExtension`.
///
/// Architecture & extension memory discipline:
/// - The canonical SQLite collection (`collection.sqlite3` in WAL mode) lives inside the
///   shared App Group container (`group.com.shettyh.rem`) so it is positioned safely for
///   both the main app and any future direct read-only extension access.
/// - To stay well below iOS extension memory ceilings (~30 MB for WidgetKit, ~120 MB for
///   Share Extensions) and eliminate SQLite lock contention with the main app, extensions
///   read lightweight atomic JSON snapshots (`widget-snapshot.json`, `decks-snapshot.json`)
///   and enqueue Share Sheet captures as atomic JSON + sidecar media files in
///   `pending-captures/`, which the main app ingests cleanly into SQLite on launch/foreground.
public enum RemAppGroup {
    public static let identifier = "group.com.shettyh.rem"
    public static let lastShareDeckIdKey = "rem.share.lastDeckId"
    public static let appearanceKey = "rem.shared.appearance"

    public static func sharedContainerURL(fileManager: FileManager = .default) -> URL? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    public static var sharedDefaults: UserDefaults? {
        UserDefaults(suiteName: identifier)
    }

    /// Formats nested `Parent::Child` deck paths as `Parent / Child` across extensions.
    public static func formatDeckDisplayPath(_ name: String) -> String {
        let parts = name.components(separatedBy: "::")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.count > 1 ? parts.joined(separator: " / ") : (parts.first ?? name)
    }
}

/// Encapsulates all file paths under `<AppGroup>/rem/` (or an isolated test root directory).
public struct RemSharedContainer: Equatable, Sendable {
    public let rootDirectory: URL

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    /// Returns the live App Group container rooted at `<AppGroup>/rem`, or `nil` when the
    /// App Group entitlement is unavailable (for example, unsigned Simulator/CI contexts).
    public static func live(fileManager: FileManager = .default) -> RemSharedContainer? {
        guard let groupURL = RemAppGroup.sharedContainerURL(fileManager: fileManager) else {
            return nil
        }
        return RemSharedContainer(
            rootDirectory: groupURL.appendingPathComponent("rem", isDirectory: true)
        )
    }

    public var databaseURL: URL {
        rootDirectory.appendingPathComponent("collection.sqlite3", isDirectory: false)
    }

    public var widgetSnapshotURL: URL {
        rootDirectory.appendingPathComponent("widget-snapshot.json", isDirectory: false)
    }

    public var decksSnapshotURL: URL {
        rootDirectory.appendingPathComponent("decks-snapshot.json", isDirectory: false)
    }

    public var pendingCapturesDirectory: URL {
        rootDirectory.appendingPathComponent("pending-captures", isDirectory: true)
    }

    public var pendingCapturesMediaDirectory: URL {
        pendingCapturesDirectory.appendingPathComponent("media", isDirectory: true)
    }

    public var failedCapturesDirectory: URL {
        pendingCapturesDirectory.appendingPathComponent("failed", isDirectory: true)
    }

    public func ensureDirectoriesExist(fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: pendingCapturesDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: pendingCapturesMediaDirectory, withIntermediateDirectories: true)
    }
}

/// Supported widget and app deep links (`rem://today`, `rem://review`, `rem://review?deck=<id>`).
public enum RemDeepLink: Equatable, Sendable {
    case today
    case review(deckId: String?)

    public static let todayURL = URL(string: "rem://today")!
    public static let reviewURL = URL(string: "rem://review")!

    public static func reviewURL(deckId: String) -> URL {
        var components = URLComponents()
        components.scheme = "rem"
        components.host = "review"
        components.queryItems = [URLQueryItem(name: "deck", value: deckId)]
        return components.url ?? reviewURL
    }

    /// Parses `rem://today` and `rem://review` URLs.
    /// Explicitly returns `nil` for OAuth callbacks (`rem://auth/...`) and non-`rem` URLs
    /// (such as `file://` `.apkg` handoffs) so other URL handlers remain unaffected.
    public static func parse(_ url: URL) -> RemDeepLink? {
        guard let scheme = url.scheme?.lowercased(), scheme == "rem" else {
            return nil
        }
        let host = (url.host ?? "").lowercased()
        switch host {
        case "today":
            return .today
        case "review":
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            if let queryDeck = components?.queryItems?.first(where: { $0.name == "deck" || $0.name == "deckId" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !queryDeck.isEmpty
            {
                return .review(deckId: queryDeck)
            }
            let pathDeck = url.pathComponents
                .filter { $0 != "/" && !$0.isEmpty }
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let pathDeck, !pathDeck.isEmpty {
                return .review(deckId: pathDeck)
            }
            return .review(deckId: nil)
        case "auth":
            return nil
        default:
            return nil
        }
    }
}
