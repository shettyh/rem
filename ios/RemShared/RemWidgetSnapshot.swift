import Foundation

/// Lightweight deck summary embedded inside `widget-snapshot.json` for Home Screen medium widgets.
public struct WidgetDeckSummary: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let color: String
    public let icon: String?
    public let dueCount: Int
    public let newDueCount: Int
    public let totalCards: Int

    public init(
        id: String,
        name: String,
        color: String,
        icon: String? = nil,
        dueCount: Int,
        newDueCount: Int,
        totalCards: Int
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.icon = icon
        self.dueCount = dueCount
        self.newDueCount = newDueCount
        self.totalCards = totalCards
    }
}

/// Lightweight atomic snapshot written by `RemApp` and read by `RemWidgets`.
/// Keeps WidgetKit memory usage minimal (well below the ~30 MB ceiling) and avoids
/// opening SQLite from the widget process.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let generatedAtMs: Int64
    /// User-local calendar day (`YYYY-MM-DD`) when this snapshot was produced.
    public let calendarDay: String
    public let totalDue: Int
    public let newDue: Int
    public let reviewDue: Int
    public let estimatedMinutes: Int
    public let reviewedToday: Int
    public let recallTodayPercent: Int?
    public let currentStreakDays: Int
    public let totalDecks: Int
    public let topDecks: [WidgetDeckSummary]

    public init(
        schemaVersion: Int = WidgetSnapshot.currentSchemaVersion,
        generatedAtMs: Int64,
        calendarDay: String,
        totalDue: Int,
        newDue: Int,
        reviewDue: Int,
        estimatedMinutes: Int,
        reviewedToday: Int,
        recallTodayPercent: Int?,
        currentStreakDays: Int,
        totalDecks: Int,
        topDecks: [WidgetDeckSummary]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAtMs = generatedAtMs
        self.calendarDay = calendarDay
        self.totalDue = totalDue
        self.newDue = newDue
        self.reviewDue = reviewDue
        self.estimatedMinutes = estimatedMinutes
        self.reviewedToday = reviewedToday
        self.recallTodayPercent = recallTodayPercent
        self.currentStreakDays = currentStreakDays
        self.totalDecks = totalDecks
        self.topDecks = topDecks
    }

    public var generatedDate: Date {
        Date(timeIntervalSince1970: TimeInterval(generatedAtMs) / 1000.0)
    }

    public var isCaughtUp: Bool {
        totalDecks > 0 && totalDue == 0
    }

    public static func localDayString(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let year = comps.year ?? 1970
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    public func isFromToday(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        calendarDay == Self.localDayString(for: now, calendar: calendar)
    }

    /// Returns `true` if the snapshot belongs to an earlier local calendar day or exceeds `maxAgeSeconds`.
    public func isStale(
        now: Date = Date(),
        maxAgeSeconds: TimeInterval = 6 * 3600,
        calendar: Calendar = .current
    ) -> Bool {
        if !isFromToday(now: now, calendar: calendar) {
            return true
        }
        return now.timeIntervalSince(generatedDate) > maxAgeSeconds
    }

    /// Reviewed count adjusted for calendar day rollover so widgets never display yesterday's
    /// reviewed count after midnight.
    public func effectiveReviewedToday(now: Date = Date(), calendar: Calendar = .current) -> Int {
        isFromToday(now: now, calendar: calendar) ? reviewedToday : 0
    }

    /// Computes the next local midnight rollover (+5s buffer) safely across DST transitions.
    public static func nextMidnightRolloverDate(after now: Date, calendar: Calendar = .current) -> Date {
        let startOfToday = calendar.startOfDay(for: now)
        if let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) {
            return startOfTomorrow.addingTimeInterval(5)
        }
        return now.addingTimeInterval(6 * 3600)
    }

    /// Streak days adjusted across calendar day boundaries: if the snapshot is from yesterday,
    /// preserve the streak only when at least one card was reviewed yesterday (`reviewedToday > 0`).
    public func effectiveStreakDays(now: Date = Date(), calendar: Calendar = .current) -> Int {
        guard currentStreakDays > 0 else { return 0 }
        let today = Self.localDayString(for: now, calendar: calendar)
        if calendarDay == today {
            return currentStreakDays
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendarDay == Self.localDayString(for: yesterday, calendar: calendar)
        {
            return reviewedToday > 0 ? currentStreakDays : 0
        }
        return 0
    }

    public static func empty(now: Date = Date(), calendar: Calendar = .current) -> WidgetSnapshot {
        WidgetSnapshot(
            generatedAtMs: Int64(now.timeIntervalSince1970 * 1000),
            calendarDay: localDayString(for: now, calendar: calendar),
            totalDue: 0,
            newDue: 0,
            reviewDue: 0,
            estimatedMinutes: 0,
            reviewedToday: 0,
            recallTodayPercent: nil,
            currentStreakDays: 0,
            totalDecks: 0,
            topDecks: []
        )
    }

    public static var placeholder: WidgetSnapshot {
        let now = Date()
        return WidgetSnapshot(
            generatedAtMs: Int64(now.timeIntervalSince1970 * 1000),
            calendarDay: localDayString(for: now),
            totalDue: 18,
            newDue: 6,
            reviewDue: 12,
            estimatedMinutes: 4,
            reviewedToday: 14,
            recallTodayPercent: 92,
            currentStreakDays: 12,
            totalDecks: 3,
            topDecks: [
                WidgetDeckSummary(id: "preview-1", name: "Systems", color: "#5a47e8", icon: "🦀", dueCount: 10, newDueCount: 4, totalCards: 84),
                WidgetDeckSummary(id: "preview-2", name: "Japanese", color: "#1e9b5e", icon: "🇯🇵", dueCount: 8, newDueCount: 2, totalCards: 120),
            ]
        )
    }
}

public enum WidgetSnapshotStore {
    public static func write(
        _ snapshot: WidgetSnapshot,
        to container: RemSharedContainer,
        fileManager: FileManager = .default
    ) throws {
        try container.ensureDirectoriesExist(fileManager: fileManager)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(
            to: container.widgetSnapshotURL,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    public static func read(
        from container: RemSharedContainer,
        fileManager: FileManager = .default
    ) -> WidgetSnapshot? {
        guard fileManager.fileExists(atPath: container.widgetSnapshotURL.path),
              let data = try? Data(contentsOf: container.widgetSnapshotURL),
              let decoded = try? JSONDecoder().decode(WidgetSnapshot.self, from: data),
              decoded.schemaVersion == WidgetSnapshot.currentSchemaVersion
        else {
            return nil
        }
        return decoded
    }
}

/// Lightweight deck option stored in `decks-snapshot.json` for `RemShareExtension`'s two-tap deck picker.
public struct SharedDeckOption: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let color: String
    public let icon: String?

    public init(id: String, name: String, color: String, icon: String? = nil) {
        self.id = id
        self.name = name
        self.color = color
        self.icon = icon
    }
}

public struct DeckListSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let generatedAtMs: Int64
    public let defaultDeckId: String?
    public let decks: [SharedDeckOption]

    public init(
        schemaVersion: Int = DeckListSnapshot.currentSchemaVersion,
        generatedAtMs: Int64,
        defaultDeckId: String?,
        decks: [SharedDeckOption]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAtMs = generatedAtMs
        self.defaultDeckId = defaultDeckId
        self.decks = decks
    }
}

public enum DeckListSnapshotStore {
    public static func write(
        _ snapshot: DeckListSnapshot,
        to container: RemSharedContainer,
        fileManager: FileManager = .default
    ) throws {
        try container.ensureDirectoriesExist(fileManager: fileManager)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(
            to: container.decksSnapshotURL,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    public static func read(
        from container: RemSharedContainer,
        fileManager: FileManager = .default
    ) -> DeckListSnapshot? {
        guard fileManager.fileExists(atPath: container.decksSnapshotURL.path),
              let data = try? Data(contentsOf: container.decksSnapshotURL),
              let decoded = try? JSONDecoder().decode(DeckListSnapshot.self, from: data),
              decoded.schemaVersion == DeckListSnapshot.currentSchemaVersion
        else {
            return nil
        }
        return decoded
    }
}
