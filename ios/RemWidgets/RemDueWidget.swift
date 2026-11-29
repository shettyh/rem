import SwiftUI
import WidgetKit

/// Timeline entry backed by the lightweight `widget-snapshot.json` written atomically
/// by `RemApp` into the shared App Group container (`group.com.shettyh.rem`).
/// Reading the JSON snapshot keeps `RemWidgets` well under iOS's ~30 MB widget ceiling
/// and avoids opening SQLite from the extension process.
struct RemWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let isPlaceholder: Bool
}

struct RemWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> RemWidgetEntry {
        RemWidgetEntry(date: Date(), snapshot: .placeholder, isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (RemWidgetEntry) -> Void) {
        let now = Date()
        let snapshot: WidgetSnapshot
        if context.isPreview {
            snapshot = Self.loadLiveSnapshot() ?? .placeholder
        } else {
            snapshot = Self.loadLiveSnapshot() ?? .empty(now: now)
        }
        completion(RemWidgetEntry(date: now, snapshot: snapshot, isPlaceholder: false))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RemWidgetEntry>) -> Void) {
        let now = Date()
        let snapshot = Self.loadLiveSnapshot() ?? .empty(now: now)
        var entries = [RemWidgetEntry(date: now, snapshot: snapshot, isPlaceholder: false)]

        let calendar = Calendar.current
        let nextMidnight = calendar.nextDate(
            after: now,
            matching: DateComponents(hour: 0, minute: 0, second: 5),
            matchingPolicy: .nextTime
        ) ?? now.addingTimeInterval(6 * 3600)

        // Schedule an automatic rollover entry at local midnight so yesterday's reviewed count
        // never lingers on the Home or Lock Screen.
        if nextMidnight > now {
            entries.append(RemWidgetEntry(date: nextMidnight, snapshot: snapshot, isPlaceholder: false))
        }

        let fourHoursLater = now.addingTimeInterval(4 * 3600)
        let reloadDate = min(nextMidnight, fourHoursLater)
        completion(Timeline(entries: entries, policy: .after(reloadDate)))
    }

    private static func loadLiveSnapshot() -> WidgetSnapshot? {
        guard let container = RemSharedContainer.live() else {
            return nil
        }
        return WidgetSnapshotStore.read(from: container)
    }
}

struct RemDueWidget: Widget {
    static let kind = "com.shettyh.rem.widgets.due"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: RemWidgetProvider()) { entry in
            RemDueWidgetView(entry: entry)
        }
        .configurationDisplayName("Due & Streak")
        .description("See cards due today, your review streak, and jump straight into study.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
        ])
    }
}

struct RemDueWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: RemWidgetEntry

    private var snapshot: WidgetSnapshot { entry.snapshot }
    private var reviewedToday: Int { snapshot.effectiveReviewedToday(now: entry.date) }
    private var streakDays: Int { snapshot.effectiveStreakDays(now: entry.date) }
    private var primaryDestination: URL {
        snapshot.totalDue > 0 ? RemDeepLink.reviewURL : RemDeepLink.todayURL
    }

    var body: some View {
        switch family {
        case .systemSmall:
            smallView
                .widgetURL(primaryDestination)
                .containerBackground(RemSharedColor.bg, for: .widget)
        case .systemMedium:
            mediumView
                .widgetURL(RemDeepLink.todayURL)
                .containerBackground(RemSharedColor.bg, for: .widget)
        case .accessoryCircular:
            accessoryCircularView
                .widgetURL(primaryDestination)
                .containerBackground(.fill.tertiary, for: .widget)
        case .accessoryRectangular:
            accessoryRectangularView
                .widgetURL(primaryDestination)
                .containerBackground(.fill.tertiary, for: .widget)
        case .accessoryInline:
            accessoryInlineView
                .widgetURL(primaryDestination)
                .containerBackground(.fill.tertiary, for: .widget)
        default:
            smallView
                .widgetURL(primaryDestination)
                .containerBackground(RemSharedColor.bg, for: .widget)
        }
    }

    // MARK: - Home Screen (.systemSmall)

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                RemSharedLogoMark(size: 18)
                Text("rem")
                    .font(.system(size: 13, weight: .semibold, design: .serif))
                    .foregroundStyle(RemSharedColor.text)
                Spacer(minLength: 4)
                if streakDays > 0 {
                    streakPill(compact: true)
                }
            }

            Spacer(minLength: 8)

            if snapshot.totalDue > 0 {
                Text("\(snapshot.totalDue)")
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(RemSharedColor.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                Text(snapshot.totalDue == 1 ? "card due" : "cards due")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(RemSharedColor.muted)

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(RemSharedColor.accent)
                    Text(smallFooterText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(RemSharedColor.faint)
                        .lineLimit(1)
                }
            } else if snapshot.isCaughtUp {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(RemSharedColor.goodBg)
                        .frame(width: 30, height: 30)
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(RemSharedColor.good)
                }
                .padding(.bottom, 6)

                Text("All caught up")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(RemSharedColor.text)
                    .lineLimit(1)

                Text(reviewedToday > 0 ? "\(reviewedToday) reviewed today" : "Nothing due today")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(RemSharedColor.muted)
                    .lineLimit(1)
            } else {
                Text("Quiet study")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(RemSharedColor.text)
                Text("Open rem to add or import a deck.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(RemSharedColor.muted)
                    .lineLimit(2)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var smallFooterText: String {
        let minutes = max(1, snapshot.estimatedMinutes)
        if snapshot.newDue > 0 {
            return "~\(minutes)m · \(snapshot.newDue) new"
        }
        return "~\(minutes)m · Review"
    }

    // MARK: - Home Screen (.systemMedium)

    private var mediumView: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    RemSharedLogoMark(size: 18)
                    Text("rem")
                        .font(.system(size: 13, weight: .semibold, design: .serif))
                        .foregroundStyle(RemSharedColor.text)
                    if streakDays > 0 {
                        Spacer(minLength: 4)
                        streakPill(compact: true)
                    }
                }

                Spacer(minLength: 6)

                if snapshot.totalDue > 0 {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("\(snapshot.totalDue)")
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(RemSharedColor.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text("due")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(RemSharedColor.muted)
                    }

                    Text("~\(max(1, snapshot.estimatedMinutes)) min · \(reviewedToday) done")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(RemSharedColor.faint)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Link(destination: RemDeepLink.reviewURL) {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("Review")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(RemSharedColor.accent)
                        .clipShape(Capsule())
                    }
                } else if snapshot.isCaughtUp {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(RemSharedColor.good)
                        Text("All caught up")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(RemSharedColor.text)
                    }
                    Text(reviewedToday > 0 ? "\(reviewedToday) reviewed today" : "Ready when you are")
                        .font(.system(size: 11.5))
                        .foregroundStyle(RemSharedColor.muted)
                        .padding(.top, 3)

                    Spacer(minLength: 8)

                    Link(destination: RemDeepLink.todayURL) {
                        Text("Open Today")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(RemSharedColor.accent)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(RemSharedColor.accentTint)
                            .clipShape(Capsule())
                    }
                } else {
                    Text("No decks yet")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(RemSharedColor.text)
                    Text("Create or import a deck in rem.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(RemSharedColor.muted)
                        .lineLimit(2)
                        .padding(.top, 2)
                    Spacer(minLength: 4)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            Rectangle()
                .fill(RemSharedColor.border)
                .frame(width: 1)
                .padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 8) {
                Text("DECKS")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(RemSharedColor.faint)

                if snapshot.topDecks.isEmpty {
                    Spacer(minLength: 0)
                    Text(snapshot.totalDecks == 0 ? "Your decks will appear here." : "No cards due across \(snapshot.totalDecks) decks.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(RemSharedColor.muted)
                        .lineLimit(3)
                    Spacer(minLength: 0)
                } else {
                    ForEach(snapshot.topDecks.prefix(3)) { deck in
                        let destination = deck.dueCount > 0
                            ? RemDeepLink.reviewURL(deckId: deck.id)
                            : RemDeepLink.todayURL
                        Link(destination: destination) {
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(RemSharedColor.fromHex(deck.color))
                                    .frame(width: 7, height: 7)
                                Text(deck.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(RemSharedColor.text)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text("\(deck.dueCount)")
                                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(deck.dueCount > 0 ? RemSharedColor.accent : RemSharedColor.faint)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    // MARK: - Lock Screen (.accessoryCircular)

    private var accessoryCircularView: some View {
        let totalWork = max(1, reviewedToday + snapshot.totalDue)
        let progress = snapshot.totalDecks == 0
            ? 0.0
            : (snapshot.totalDue == 0 ? 1.0 : Double(reviewedToday) / Double(totalWork))

        return Gauge(value: progress) {
            Text("rem")
        } currentValueLabel: {
            if snapshot.totalDue > 0 {
                VStack(spacing: -2) {
                    Text("\(snapshot.totalDue)")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.6)
                    Text("due")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            } else if snapshot.isCaughtUp {
                Image(systemName: "checkmark")
                    .font(.system(size: 16, weight: .bold))
            } else {
                Text("rem")
                    .font(.system(size: 13, weight: .semibold, design: .serif))
            }
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .widgetAccentable()
    }

    // MARK: - Lock Screen (.accessoryRectangular)

    private var accessoryRectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("rem")
                    .font(.caption2.weight(.bold))
                    .widgetAccentable()
                if streakDays > 0 {
                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Image(systemName: "flame.fill")
                        .font(.system(size: 9))
                    Text("\(streakDays)d")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }

            if snapshot.totalDue > 0 {
                Text("\(snapshot.totalDue) \(snapshot.totalDue == 1 ? "card" : "cards") due")
                    .font(.headline.weight(.bold))
                    .monospacedDigit()
                    .lineLimit(1)
                Text("~\(max(1, snapshot.estimatedMinutes))m · \(reviewedToday) reviewed")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if snapshot.isCaughtUp {
                Text("All caught up")
                    .font(.headline.weight(.bold))
                    .lineLimit(1)
                Text(reviewedToday > 0 ? "\(reviewedToday) reviewed today" : "No cards due")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text("Ready to study")
                    .font(.headline.weight(.bold))
                    .lineLimit(1)
                Text("Open rem to begin")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Lock Screen (.accessoryInline)

    private var accessoryInlineView: some View {
        Group {
            if snapshot.totalDue > 0 {
                if streakDays > 0 {
                    Label("\(snapshot.totalDue) due · \(streakDays)d streak", systemImage: "rectangle.stack.fill")
                } else {
                    Label("\(snapshot.totalDue) due in rem", systemImage: "rectangle.stack.fill")
                }
            } else if snapshot.isCaughtUp {
                if streakDays > 0 {
                    Label("Caught up · \(streakDays)d", systemImage: "checkmark.circle.fill")
                } else {
                    Label("rem caught up", systemImage: "checkmark.circle.fill")
                }
            } else {
                Label("rem", systemImage: "rectangle.stack")
            }
        }
    }

    // MARK: - Helpers

    private func streakPill(compact: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "flame.fill")
                .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                .foregroundStyle(RemSharedColor.hard)
            Text("\(streakDays)d")
                .font(.system(size: compact ? 10.5 : 11.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(RemSharedColor.text)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(RemSharedColor.bgInset)
        .clipShape(Capsule())
    }
}
