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

        // Compute the next local midnight safely across DST transitions.
        let nextMidnight = WidgetSnapshot.nextMidnightRolloverDate(after: now, calendar: Calendar.current)

        // Schedule an automatic rollover entry at local midnight so yesterday's counts or
        // "All caught up" state never linger on the Home or Lock Screen.
        if nextMidnight > now {
            entries.append(RemWidgetEntry(date: nextMidnight, snapshot: snapshot, isPlaceholder: false))
        }

        completion(Timeline(entries: entries, policy: .after(nextMidnight)))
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
            .systemLarge,
            .systemExtraLarge,
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
        ])
    }
}

struct RemDueWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: RemWidgetEntry

    private var snapshot: WidgetSnapshot { entry.snapshot }
    private var isFullColor: Bool { renderingMode == .fullColor }
    private var isStaleAcrossMidnight: Bool {
        !entry.isPlaceholder && !snapshot.isFromToday(now: entry.date)
    }
    private var reviewedToday: Int { snapshot.effectiveReviewedToday(now: entry.date) }
    private var streakDays: Int { snapshot.effectiveStreakDays(now: entry.date) }
    private var primaryDestination: URL {
        (!isStaleAcrossMidnight && snapshot.totalDue > 0) ? RemDeepLink.reviewURL : RemDeepLink.todayURL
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
        case .systemLarge:
            largeView
                .widgetURL(RemDeepLink.todayURL)
                .containerBackground(RemSharedColor.bg, for: .widget)
        case .systemExtraLarge:
            extraLargeView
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
                logoMark(size: 18)
                Text("rem")
                    .font(.system(size: 13, weight: .semibold, design: .serif))
                    .foregroundStyle(RemSharedColor.text)
                Spacer(minLength: 4)
                if streakDays > 0 {
                    streakPill(compact: true)
                }
            }

            Spacer(minLength: 8)

            if isStaleAcrossMidnight {
                statusIconBadge(
                    systemName: "sun.max.fill",
                    size: 30,
                    cornerRadius: 9,
                    iconSize: 14,
                    tint: RemSharedColor.accent,
                    bg: RemSharedColor.accentTint
                )
                .padding(.bottom, 6)

                Text("New day")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(RemSharedColor.text)
                    .lineLimit(1)

                Text("Tap to check due")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(RemSharedColor.muted)
                    .lineLimit(1)
            } else if snapshot.totalDue > 0 {
                Text("\(snapshot.totalDue)")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(RemSharedColor.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                Text(snapshot.totalDue == 1 ? "card due" : "cards due")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RemSharedColor.muted)

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    Image(systemName: "play.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(RemSharedColor.accent)
                        .widgetAccentable()
                    Text(smallFooterText)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(RemSharedColor.muted)
                        .lineLimit(1)
                }
            } else if snapshot.isCaughtUp {
                statusIconBadge(
                    systemName: "checkmark",
                    size: 30,
                    cornerRadius: 9,
                    iconSize: 14,
                    tint: RemSharedColor.good,
                    bg: RemSharedColor.goodBg
                )
                .padding(.bottom, 6)

                Text("All caught up")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(RemSharedColor.text)
                    .lineLimit(1)

                Text(reviewedToday > 0 ? "\(reviewedToday) reviewed today" : "Nothing due today")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(RemSharedColor.muted)
                    .lineLimit(1)
            } else {
                Text("Quiet study")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(RemSharedColor.text)
                Text("Open rem to add or import a deck.")
                    .font(.caption2)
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
                    logoMark(size: 18)
                    Text("rem")
                        .font(.system(size: 13, weight: .semibold, design: .serif))
                        .foregroundStyle(RemSharedColor.text)
                    if streakDays > 0 {
                        Spacer(minLength: 4)
                        streakPill(compact: true)
                    }
                }

                Spacer(minLength: 6)

                if isStaleAcrossMidnight {
                    Text("New day")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(RemSharedColor.text)
                        .lineLimit(1)
                    Text("Tap to check due")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(RemSharedColor.muted)
                        .lineLimit(2)
                        .padding(.top, 2)

                    Spacer(minLength: 8)

                    secondaryActionPill(title: "Open rem", destination: RemDeepLink.todayURL, compact: true)
                } else if snapshot.totalDue > 0 {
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

                    primaryReviewPill(title: "Review", compact: true)
                } else if snapshot.isCaughtUp {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(RemSharedColor.good)
                            .widgetAccentable()
                        Text("All caught up")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(RemSharedColor.text)
                    }
                    Text(reviewedToday > 0 ? "\(reviewedToday) reviewed today" : "Ready when you are")
                        .font(.system(size: 11.5))
                        .foregroundStyle(RemSharedColor.muted)
                        .padding(.top, 3)

                    Spacer(minLength: 8)

                    secondaryActionPill(title: "Open Today", destination: RemDeepLink.todayURL, compact: true)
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
                .fill(dividerColor)
                .frame(width: 1)
                .padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 8) {
                Text("DECKS")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(RemSharedColor.faint)

                if isStaleAcrossMidnight {
                    Spacer(minLength: 0)
                    Text("Open rem to refresh today’s due counts.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(RemSharedColor.muted)
                        .lineLimit(3)
                    Spacer(minLength: 0)
                } else if snapshot.topDecks.isEmpty {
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
                                DeckIconView(
                                    icon: deck.icon,
                                    size: 12,
                                    slotWidth: 16,
                                    fallbackColor: RemSharedColor.muted
                                )
                                .widgetAccentable(!DeckIconView.hasCustomIcon(deck.icon))
                                Text(RemAppGroup.formatDeckDisplayPath(deck.name))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(RemSharedColor.text)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text("\(deck.dueCount)")
                                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(deck.dueCount > 0 ? RemSharedColor.accent : RemSharedColor.faint)
                                    .widgetAccentable(deck.dueCount > 0)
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

    // MARK: - Home Screen (.systemLarge)

    private var largeView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                logoMark(size: 20)
                Text("rem")
                    .font(.system(size: 14.5, weight: .semibold, design: .serif))
                    .foregroundStyle(RemSharedColor.text)
                if streakDays > 0 {
                    streakPill(compact: false)
                }
                Spacer(minLength: 6)
                widgetPrimaryActionLink(compact: true)
            }

            if isStaleAcrossMidnight {
                HStack(spacing: 10) {
                    statusIconBadge(
                        systemName: "sun.max.fill",
                        size: 34,
                        cornerRadius: 10,
                        iconSize: 15,
                        tint: RemSharedColor.accent,
                        bg: RemSharedColor.accentTint
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("New day · Open rem")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(RemSharedColor.text)
                        Text("Tap to check today’s due cards")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(RemSharedColor.muted)
                            .lineLimit(1)
                    }
                }
            } else if snapshot.totalDue > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(snapshot.totalDue)")
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(RemSharedColor.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text(snapshot.totalDue == 1 ? "card due" : "cards due")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(RemSharedColor.muted)
                    }

                    Text(largeSummarySubtitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(RemSharedColor.faint)
                        .lineLimit(1)
                }
            } else if snapshot.isCaughtUp {
                HStack(spacing: 10) {
                    statusIconBadge(
                        systemName: "checkmark",
                        size: 34,
                        cornerRadius: 10,
                        iconSize: 15,
                        tint: RemSharedColor.good,
                        bg: RemSharedColor.goodBg
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("All caught up")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(RemSharedColor.text)
                        Text(caughtUpSubtitle)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(RemSharedColor.muted)
                            .lineLimit(1)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Quiet study")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(RemSharedColor.text)
                    Text("Open rem to add or import your first deck.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(RemSharedColor.muted)
                        .lineLimit(2)
                }
            }

            Rectangle()
                .fill(dividerColor)
                .frame(height: 1)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("DECKS")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(RemSharedColor.faint)
                    Spacer()
                    if snapshot.totalDecks > 0 {
                        Text("\(snapshot.totalDecks) \(snapshot.totalDecks == 1 ? "deck" : "decks")")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(RemSharedColor.faint)
                    }
                }

                if isStaleAcrossMidnight {
                    Spacer(minLength: 4)
                    Text(
                        snapshot.totalDecks > 0
                            ? "Open rem to refresh today’s due counts across \(snapshot.totalDecks) \(snapshot.totalDecks == 1 ? "deck" : "decks")."
                            : "Open rem to check your decks."
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(RemSharedColor.muted)
                    .lineLimit(3)
                    Spacer(minLength: 4)
                } else if snapshot.topDecks.isEmpty {
                    Spacer(minLength: 4)
                    Text(snapshot.totalDecks == 0 ? "Your decks will appear here with direct review links." : "No cards due across \(snapshot.totalDecks) decks.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(RemSharedColor.muted)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                } else {
                    VStack(spacing: 6) {
                        ForEach(snapshot.topDecks.prefix(5)) { deck in
                            largeDeckRow(deck, showDetailMetadata: false)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - iPad Home Screen (.systemExtraLarge)

    private var extraLargeView: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    logoMark(size: 22)
                    Text("rem")
                        .font(.system(size: 15.5, weight: .semibold, design: .serif))
                        .foregroundStyle(RemSharedColor.text)
                    Spacer(minLength: 6)
                    if streakDays > 0 {
                        streakPill(compact: false)
                    }
                }

                Spacer(minLength: 10)

                if isStaleAcrossMidnight {
                    HStack(spacing: 10) {
                        statusIconBadge(
                            systemName: "sun.max.fill",
                            size: 40,
                            cornerRadius: 12,
                            iconSize: 18,
                            tint: RemSharedColor.accent,
                            bg: RemSharedColor.accentTint
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("New day")
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(RemSharedColor.text)
                            Text("Tap to check due")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(RemSharedColor.muted)
                                .lineLimit(1)
                        }
                    }

                    Text("Open rem to refresh today’s schedule.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(RemSharedColor.muted)
                        .lineLimit(2)
                        .padding(.top, 10)
                } else if snapshot.totalDue > 0 {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("\(snapshot.totalDue)")
                            .font(.system(size: 46, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(RemSharedColor.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text(snapshot.totalDue == 1 ? "card due" : "cards due")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(RemSharedColor.muted)
                    }

                    Text("~\(max(1, snapshot.estimatedMinutes)) min estimated")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(RemSharedColor.faint)
                        .padding(.top, 2)

                    HStack(spacing: 8) {
                        widgetStatTile(value: "\(snapshot.newDue)", label: "New")
                        widgetStatTile(value: "\(snapshot.reviewDue)", label: "Review")
                        if let recall = snapshot.recallTodayPercent, reviewedToday > 0 {
                            widgetStatTile(value: "\(recall)%", label: "Recall")
                        } else {
                            widgetStatTile(value: "\(reviewedToday)", label: "Done")
                        }
                    }
                    .padding(.top, 14)
                } else if snapshot.isCaughtUp {
                    HStack(spacing: 10) {
                        statusIconBadge(
                            systemName: "checkmark",
                            size: 40,
                            cornerRadius: 12,
                            iconSize: 18,
                            tint: RemSharedColor.good,
                            bg: RemSharedColor.goodBg
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("All caught up")
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(RemSharedColor.text)
                            Text(caughtUpSubtitle)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(RemSharedColor.muted)
                                .lineLimit(1)
                        }
                    }

                    HStack(spacing: 8) {
                        widgetStatTile(value: "\(reviewedToday)", label: "Reviewed")
                        if let recall = snapshot.recallTodayPercent, reviewedToday > 0 {
                            widgetStatTile(value: "\(recall)%", label: "Recall")
                        }
                        widgetStatTile(value: "\(snapshot.totalDecks)", label: "Decks")
                    }
                    .padding(.top, 14)
                } else {
                    Text("Quiet study")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(RemSharedColor.text)
                    Text("Open rem to create or import a deck.")
                        .font(.system(size: 13))
                        .foregroundStyle(RemSharedColor.muted)
                        .lineLimit(2)
                        .padding(.top, 4)
                }

                Spacer(minLength: 12)

                widgetPrimaryActionLink(compact: false)
            }
            .frame(maxWidth: 256, maxHeight: .infinity, alignment: .leading)

            Rectangle()
                .fill(dividerColor)
                .frame(width: 1)
                .padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("DECKS")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(RemSharedColor.faint)
                    Spacer()
                    if snapshot.totalDecks > 0 {
                        Text("\(snapshot.totalDecks) \(snapshot.totalDecks == 1 ? "deck" : "decks")")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(RemSharedColor.faint)
                    }
                }

                if isStaleAcrossMidnight {
                    Spacer(minLength: 0)
                    Text("Open rem to refresh today’s due counts across your decks.")
                        .font(.system(size: 13))
                        .foregroundStyle(RemSharedColor.muted)
                        .lineLimit(3)
                    Spacer(minLength: 0)
                } else if snapshot.topDecks.isEmpty {
                    Spacer(minLength: 0)
                    Text(snapshot.totalDecks == 0 ? "Your decks will appear here with direct review links." : "No cards due across \(snapshot.totalDecks) decks.")
                        .font(.system(size: 13))
                        .foregroundStyle(RemSharedColor.muted)
                        .lineLimit(3)
                    Spacer(minLength: 0)
                } else {
                    VStack(spacing: 7) {
                        ForEach(snapshot.topDecks.prefix(6)) { deck in
                            largeDeckRow(deck, showDetailMetadata: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var largeSummarySubtitle: String {
        var parts = ["~\(max(1, snapshot.estimatedMinutes)) min"]
        if snapshot.newDue > 0 {
            parts.append("\(snapshot.newDue) new")
        }
        if snapshot.reviewDue > 0 {
            parts.append("\(snapshot.reviewDue) review")
        }
        if reviewedToday > 0 {
            parts.append("\(reviewedToday) done")
        }
        return parts.joined(separator: " · ")
    }

    private var caughtUpSubtitle: String {
        if reviewedToday > 0 {
            if let recall = snapshot.recallTodayPercent {
                return "\(reviewedToday) reviewed today · \(recall)% recall"
            }
            return "\(reviewedToday) reviewed today"
        }
        return "Nothing due today"
    }

    @ViewBuilder
    private func widgetPrimaryActionLink(compact: Bool) -> some View {
        if isStaleAcrossMidnight {
            secondaryActionPill(title: "Open rem", destination: RemDeepLink.todayURL, compact: compact)
        } else if snapshot.totalDue > 0 {
            primaryReviewPill(title: compact ? "Review" : "Start review", compact: compact)
        } else {
            secondaryActionPill(
                title: snapshot.totalDecks == 0 ? "Open rem" : "Open Today",
                destination: RemDeepLink.todayURL,
                compact: compact
            )
        }
    }

    private func primaryReviewPill(title: String, compact: Bool) -> some View {
        Link(destination: RemDeepLink.reviewURL) {
            HStack(spacing: compact ? 5 : 6) {
                Image(systemName: "play.fill")
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .bold))
                Text(title)
                    .font(.system(size: compact ? 12 : 13, weight: .semibold))
            }
            .foregroundStyle(isFullColor ? Color.white : RemSharedColor.accent)
            .frame(maxWidth: compact ? nil : .infinity)
            .padding(.horizontal, compact ? 12 : 16)
            .padding(.vertical, compact ? 6 : 9)
            .background(isFullColor ? RemSharedColor.accent : RemSharedColor.accent.opacity(0.18))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        isFullColor ? Color.clear : RemSharedColor.accent.opacity(0.75),
                        lineWidth: 1.2
                    )
            )
            .widgetAccentable(!isFullColor)
        }
    }

    private func secondaryActionPill(title: String, destination: URL, compact: Bool) -> some View {
        Link(destination: destination) {
            Text(title)
                .font(.system(size: compact ? 11.5 : 13, weight: .semibold))
                .foregroundStyle(RemSharedColor.accent)
                .frame(maxWidth: compact ? nil : .infinity)
                .padding(.horizontal, compact ? 11 : 16)
                .padding(.vertical, compact ? 5.5 : 9)
                .background(isFullColor ? RemSharedColor.accentTint : RemSharedColor.accent.opacity(0.14))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(
                            isFullColor ? Color.clear : RemSharedColor.accent.opacity(0.55),
                            lineWidth: 1
                        )
                )
                .widgetAccentable()
        }
    }

    private func statusIconBadge(
        systemName: String,
        size: CGFloat,
        cornerRadius: CGFloat,
        iconSize: CGFloat,
        tint: Color,
        bg: Color
    ) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(isFullColor ? bg : tint.opacity(0.16))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(isFullColor ? Color.clear : tint.opacity(0.55), lineWidth: 1)
                )
                .frame(width: size, height: size)
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .bold))
                .foregroundStyle(tint)
        }
        .widgetAccentable()
    }

    private func logoMark(size: CGFloat) -> some View {
        RemSharedLogoMark(size: size, isAccented: !isFullColor)
            .widgetAccentable(!isFullColor)
    }

    private var surfaceFill: Color {
        isFullColor ? RemSharedColor.bgInset : Color.primary.opacity(0.10)
    }

    private var surfaceStroke: Color {
        isFullColor ? Color.clear : Color.primary.opacity(0.18)
    }

    private var dividerColor: Color {
        isFullColor ? RemSharedColor.border : Color.primary.opacity(0.2)
    }

    private func widgetStatTile(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(RemSharedColor.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(RemSharedColor.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(surfaceFill)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(surfaceStroke, lineWidth: 0.75)
        )
    }

    private func largeDeckRow(_ deck: WidgetDeckSummary, showDetailMetadata: Bool) -> some View {
        let destination = deck.dueCount > 0
            ? RemDeepLink.reviewURL(deckId: deck.id)
            : RemDeepLink.todayURL

        return Link(destination: destination) {
            HStack(spacing: 9) {
                DeckIconView(
                    icon: deck.icon,
                    size: 13.5,
                    slotWidth: 18,
                    fallbackColor: RemSharedColor.muted
                )
                .widgetAccentable(!DeckIconView.hasCustomIcon(deck.icon))

                VStack(alignment: .leading, spacing: 1) {
                    Text(RemAppGroup.formatDeckDisplayPath(deck.name))
                        .font(.system(size: showDetailMetadata ? 13 : 12.5, weight: .semibold))
                        .foregroundStyle(RemSharedColor.text)
                        .lineLimit(1)

                    if showDetailMetadata {
                        Text(deckDetailCaption(deck))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(RemSharedColor.faint)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                if deck.dueCount > 0 {
                    Text("\(deck.dueCount) due")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(RemSharedColor.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(isFullColor ? RemSharedColor.accentTint : RemSharedColor.accent.opacity(0.14))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    isFullColor ? Color.clear : RemSharedColor.accent.opacity(0.5),
                                    lineWidth: 0.9
                                )
                        )
                        .widgetAccentable()
                } else {
                    Text("Done")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(RemSharedColor.faint)
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(RemSharedColor.faint)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, showDetailMetadata ? 7 : 6)
            .background(surfaceFill)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(surfaceStroke, lineWidth: 0.75)
            )
        }
    }

    private func deckDetailCaption(_ deck: WidgetDeckSummary) -> String {
        if deck.newDueCount > 0 {
            return "\(deck.newDueCount) new · \(deck.totalCards) cards"
        }
        return "\(deck.totalCards) \(deck.totalCards == 1 ? "card" : "cards")"
    }

    // MARK: - Lock Screen (.accessoryCircular)

    private var accessoryCircularView: some View {
        let totalWork = max(1, reviewedToday + snapshot.totalDue)
        let progress: Double
        if isStaleAcrossMidnight || snapshot.totalDecks == 0 {
            progress = 0.0
        } else {
            progress = snapshot.totalDue == 0 ? 1.0 : Double(reviewedToday) / Double(totalWork)
        }

        return Gauge(value: progress) {
            Text("rem")
        } currentValueLabel: {
            if isStaleAcrossMidnight {
                VStack(spacing: -1) {
                    Image(systemName: "sun.max")
                        .font(.system(size: 13, weight: .semibold))
                    Text("rem")
                        .font(.system(size: 8.5, weight: .semibold, design: .serif))
                }
            } else if snapshot.totalDue > 0 {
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

            if isStaleAcrossMidnight {
                Text("New day · Open rem")
                    .font(.headline.weight(.bold))
                    .lineLimit(1)
                Text("Tap to check due")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if snapshot.totalDue > 0 {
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
            if isStaleAcrossMidnight {
                if streakDays > 0 {
                    Label("New day · \(streakDays)d · Open rem", systemImage: "sun.max")
                } else {
                    Label("New day · Open rem", systemImage: "sun.max")
                }
            } else if snapshot.totalDue > 0 {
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
                .widgetAccentable()
            Text("\(streakDays)d")
                .font(.system(size: compact ? 10.5 : 11.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(RemSharedColor.text)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(surfaceFill)
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .strokeBorder(surfaceStroke, lineWidth: 0.75)
        )
    }
}
