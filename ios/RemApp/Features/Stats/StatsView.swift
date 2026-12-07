import Charts
import SwiftUI

struct StatsView: View {
    private struct ActivityPoint: Identifiable {
        let id: String
        let date: Date
        let count: Int
    }

    struct ForecastPoint: Identifiable, Equatable {
        let id: String
        let date: Date
        let label: String
        let count: Int
        let isToday: Bool
    }

    static func parseIsoDay(
        _ day: String,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Date? {
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let dayNum = Int(parts[2]) else {
            return nil
        }
        var cal = calendar
        if cal.timeZone != calendar.timeZone {
            cal.timeZone = calendar.timeZone
        }
        var comps = DateComponents()
        comps.calendar = cal
        comps.timeZone = cal.timeZone
        comps.year = year
        comps.month = month
        comps.day = dayNum
        return cal.date(from: comps)
    }

    static func isoDayString(
        for date: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    private static func formatShortDay(
        _ date: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    private static func formatShortWeekday(
        _ date: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    static func makeForecastPoints(
        from entries: [ForecastDayDto],
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> [ForecastPoint] {
        let todayIso = isoDayString(for: now, calendar: calendar)
        return entries.map { entry in
            let date = parseIsoDay(entry.day, calendar: calendar)
                ?? Date(timeIntervalSince1970: TimeInterval(entry.timestampMs) / 1000.0)
            let isToday = entry.day == todayIso
            let label = isToday ? "Today" : formatShortWeekday(date, calendar: calendar)
            return ForecastPoint(
                id: entry.day,
                date: date,
                label: label,
                count: Int(entry.count),
                isToday: isToday
            )
        }
    }

    @Bindable var appState: AppState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var rangeDays: UInt32 = 30
    @State private var selectedDeckId: String? = nil
    @State private var stats: StatsDto?
    @State private var selectedActivityDate: Date? = nil
    @State private var selectedForecastDayId: String? = nil
    @State private var containerWidth: CGFloat = 0

    private static let wideLayoutThreshold: CGFloat = 720
    private static let wideDashboardMeasure: CGFloat = 960

    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular
    }

    private var isWideLayout: Bool {
        containerWidth >= Self.wideLayoutThreshold
    }

    private var activeContentMeasure: CGFloat {
        isWideLayout ? Self.wideDashboardMeasure : RemLayout.wideContentMeasure
    }

    private var selectedDeck: DeckDto? {
        guard let selectedDeckId else { return nil }
        return appState.decks.first(where: { $0.id == selectedDeckId })
    }

    private var selectedDeckName: String {
        selectedDeck?.name ?? "All decks"
    }

    private var activityPoints: [ActivityPoint] {
        guard let stats else { return [] }
        let calendar = Calendar.autoupdatingCurrent
        return stats.dailyActivity.compactMap { entry in
            guard let date = Self.parseIsoDay(entry.day, calendar: calendar) else { return nil }
            return ActivityPoint(id: entry.day, date: date, count: Int(entry.count))
        }
    }

    private var forecastPoints: [ForecastPoint] {
        guard let stats else { return [] }
        return Self.makeForecastPoints(from: stats.upcoming7d)
    }

    private var selectedActivityPoint: ActivityPoint? {
        guard let selectedActivityDate else { return nil }
        return activityPoints.first {
            Calendar.autoupdatingCurrent.isDate($0.date, inSameDayAs: selectedActivityDate)
        }
    }

    private var selectedForecastPoint: ForecastPoint? {
        guard let selectedForecastDayId else { return nil }
        return forecastPoints.first { $0.id == selectedForecastDayId }
    }

    private var xAxisStrideDays: Int {
        switch rangeDays {
        case ...7: return 2
        case ...30: return 7
        default: return 28
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerControlsRow

                    if let stats {
                        let upcomingTotal = forecastPoints.reduce(0) { $0 + $1.count }
                        if stats.reviews == 0 {
                            emptyHistoryCard(hasUpcoming: upcomingTotal > 0)
                            if upcomingTotal > 0 {
                                upcomingForecastCard(points: forecastPoints, matchRowHeight: false)
                            }
                        } else {
                            let kpiColumns = isWideLayout
                                ? Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)
                                : Array(repeating: GridItem(.flexible(), spacing: 10), count: 2)
                            LazyVGrid(columns: kpiColumns, spacing: 10) {
                                kpiCard(value: "\(stats.reviews)", label: "Reviews")
                                kpiCard(value: stats.recallRatePercent.map { "\($0)%" } ?? "—", label: "Recall rate")
                                kpiCard(value: "\(stats.currentStreakDays) \(stats.currentStreakDays == 1 ? "day" : "days")", label: "Current streak")
                                kpiCard(value: "\(stats.activeDays)", label: "Active days")
                            }

                            if isWideLayout && !forecastPoints.isEmpty {
                                Grid(alignment: .top, horizontalSpacing: 14, verticalSpacing: 14) {
                                    GridRow {
                                        reviewActivityCard(stats: stats, matchRowHeight: true)
                                        upcomingForecastCard(points: forecastPoints, matchRowHeight: true)
                                    }
                                }
                            } else {
                                reviewActivityCard(stats: stats, matchRowHeight: false)
                                if !forecastPoints.isEmpty {
                                    upcomingForecastCard(points: forecastPoints, matchRowHeight: false)
                                }
                            }

                            if isWideLayout && selectedDeckId == nil && !stats.byDeck.isEmpty {
                                Grid(alignment: .top, horizontalSpacing: 14, verticalSpacing: 14) {
                                    GridRow {
                                        gradeDistributionCard(stats: stats, matchRowHeight: true)
                                        byDeckCard(items: stats.byDeck, matchRowHeight: true)
                                    }
                                }
                            } else {
                                gradeDistributionCard(stats: stats, matchRowHeight: false)
                                if selectedDeckId == nil && !stats.byDeck.isEmpty {
                                    byDeckCard(items: stats.byDeck, matchRowHeight: false)
                                }
                            }
                        }
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 160)
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, 28)
                .remReadableMeasure(activeContentMeasure)
                .padding(.horizontal, isWideLayout ? 24 : 18)
            }
            .onGeometryChange(for: Int.self) { proxy in
                Int(proxy.size.width.rounded())
            } action: { width in
                let next = CGFloat(width)
                if containerWidth != next {
                    containerWidth = next
                }
            }
            .background(RemColor.groupedBg.ignoresSafeArea())
            .navigationTitle("Stats")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !appState.decks.isEmpty {
                        Menu {
                            Button {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    selectedDeckId = nil
                                }
                            } label: {
                                if selectedDeckId == nil {
                                    Label("All decks", systemImage: "checkmark")
                                } else {
                                    Text("All decks")
                                }
                            }
                            Divider()
                            ForEach(appState.decks, id: \.id) { deck in
                                Button {
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        selectedDeckId = deck.id
                                    }
                                } label: {
                                    let displayName = DeckTreeBuilder.displayPath(deck.name)
                                    let normalizedIcon = DeckIconInput.normalized(deck.icon)
                                    let label = normalizedIcon.map { "\($0) \(displayName)" } ?? displayName
                                    if selectedDeckId == deck.id {
                                        Label(label, systemImage: "checkmark")
                                    } else if normalizedIcon != nil {
                                        Text(label)
                                    } else {
                                        Label(displayName, systemImage: "rectangle.stack")
                                    }
                                }
                            }
                        } label: {
                            Image(
                                systemName: selectedDeckId == nil
                                    ? "line.3.horizontal.decrease"
                                    : "line.3.horizontal.decrease.circle.fill"
                            )
                        }
                        .tint(selectedDeckId == nil ? .primary : RemColor.accent)
                        .accessibilityLabel("Filter stats by deck")
                        .accessibilityValue(selectedDeckName)
                        .accessibilityIdentifier("stats.deckFilterMenu")
                    }

                    RemSettingsToolbarButton(appState: appState)
                }
            }
            .task(id: "\(rangeDays)-\(selectedDeckId ?? "all")-\(appState.dataVersion)") { await loadStats() }
        }
    }

    @ViewBuilder
    private var headerControlsRow: some View {
        HStack(alignment: .center, spacing: 12) {
            if let deck = selectedDeck {
                HStack(spacing: 6) {
                    DeckIconView(
                        icon: deck.icon,
                        size: 13,
                        slotWidth: nil,
                        fallbackColor: RemColor.muted
                    )
                    Text(DeckTreeBuilder.displayPath(deck.name))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(RemColor.text)
                        .lineLimit(1)
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            selectedDeckId = nil
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(RemColor.muted)
                            .padding(4)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("Clear deck filter")
                    .accessibilityIdentifier("stats.clearDeckFilterButton")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RemColor.surface)
                .clipShape(Capsule())
                .overlay(
                    Capsule().strokeBorder(RemColor.border.opacity(0.7), lineWidth: 0.5)
                )
            } else if isWideLayout {
                Text("All decks")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(RemColor.muted)
            }

            if isWideLayout || selectedDeck != nil {
                Spacer(minLength: 8)
            }

            Picker("Range", selection: $rangeDays) {
                Text("7D").tag(UInt32(7))
                Text("30D").tag(UInt32(30))
                Text("90D").tag(UInt32(90))
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: isWideLayout ? 210 : (selectedDeck != nil ? 174 : .infinity))
            .hoverEffect(.highlight)
            .accessibilityIdentifier("stats.rangePicker")
        }
    }

    private func emptyHistoryCard(hasUpcoming: Bool) -> some View {
        let isFiltered = selectedDeckId != nil || hasUpcoming
        let title = isFiltered ? "No activity in this range" : "No review history yet"
        let message = isFiltered
            ? "Try a longer range or another deck."
            : "Complete reviews to start tracking your recall rate and daily momentum."
        return RemCardSurface(padding: 16) {
            ContentUnavailableView {
                Label(title, systemImage: "chart.bar")
            } description: {
                Text(message)
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("stats.emptyHistoryCard")
    }
    private func reviewActivityCard(stats: StatsDto, matchRowHeight: Bool) -> some View {
        let points = activityPoints
        let maxCount = points.map(\.count).max() ?? 0
        let yUpperBound = max(4, maxCount)
        let selected = selectedActivityPoint

        return RemCardSurface(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Review activity")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RemColor.text)
                        if let selected {
                            Text("\(Self.formatShortDay(selected.date)) · \(selected.count) \(selected.count == 1 ? "review" : "reviews")")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RemColor.accent)
                        } else if stats.reviews == 0 {
                            Text("No reviews in the last \(rangeDays) days")
                                .font(.caption)
                                .foregroundStyle(RemColor.muted)
                        } else {
                            Text("Drag to inspect daily reviews")
                                .font(.caption)
                                .foregroundStyle(RemColor.muted)
                        }
                    }
                    Spacer()
                    Text("last \(rangeDays) days")
                        .font(.caption)
                        .foregroundStyle(RemColor.muted)
                }

                Chart {
                    if let selected {
                        RuleMark(x: .value("Selected", selected.date, unit: .day))
                            .foregroundStyle(RemColor.accent.opacity(0.25))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }

                    ForEach(points) { point in
                        BarMark(
                            x: .value("Day", point.date, unit: .day),
                            y: .value("Reviews", point.count)
                        )
                        .foregroundStyle(
                            selected == nil || selected?.id == point.id
                                ? RemColor.accent
                                : RemColor.accent.opacity(0.32)
                        )
                        .cornerRadius(3)
                        .accessibilityLabel(Self.formatShortDay(point.date))
                        .accessibilityValue("\(point.count) \(point.count == 1 ? "review" : "reviews")")
                    }
                }
                .chartXSelection(value: $selectedActivityDate)
                .chartYScale(domain: 0...yUpperBound)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: xAxisStrideDays)) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(RemColor.border.opacity(0.5))
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day(), centered: false)
                            .font(.caption2)
                            .foregroundStyle(RemColor.faint)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(RemColor.border)
                        AxisValueLabel()
                            .font(.caption2)
                            .foregroundStyle(RemColor.faint)
                    }
                }
                .frame(height: isWideLayout ? 192 : 136)
            }
            .frame(maxWidth: .infinity, maxHeight: matchRowHeight ? .infinity : nil, alignment: .top)
        }
        .accessibilityIdentifier("stats.reviewActivityCard")
    }

    private func gradeDistributionCard(stats: StatsDto, matchRowHeight: Bool) -> some View {
        RemCardSurface(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Grade distribution")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RemColor.text)

                let total = max(1, stats.reviews)
                gradeRow("Again", count: stats.againCount, total: total, color: RemColor.again)
                gradeRow("Hard", count: stats.hardCount, total: total, color: RemColor.hard)
                gradeRow("Good", count: stats.goodCount, total: total, color: RemColor.good)
                gradeRow("Easy", count: stats.easyCount, total: total, color: RemColor.easy)
            }
            .frame(maxWidth: .infinity, maxHeight: matchRowHeight ? .infinity : nil, alignment: .topLeading)
        }
        .accessibilityIdentifier("stats.gradeDistributionCard")
    }

    private func byDeckCard(items: [DeckStatsDto], matchRowHeight: Bool) -> some View {
        RemCardSurface(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("By deck")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RemColor.text)

                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.deckId) { idx, item in
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                selectedDeckId = item.deckId
                            }
                        } label: {
                            HStack(spacing: 8) {
                                DeckIconView(
                                    icon: item.deckIcon,
                                    size: 14,
                                    slotWidth: 18,
                                    fallbackColor: RemColor.muted
                                )
                                Text(DeckTreeBuilder.displayPath(item.deckName))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(RemColor.text)
                                    .lineLimit(1)
                                Spacer()
                                Text("\(item.reviews)")
                                    .font(.footnote.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(RemColor.text)
                                    .fixedSize(horizontal: true, vertical: false)
                                Text(item.recallRatePercent.map { "\($0)%" } ?? "—")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(RemColor.muted)
                                    .frame(minWidth: 40, alignment: .trailing)
                                    .fixedSize(horizontal: true, vertical: false)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(RemColor.faint)
                            }
                            .padding(.horizontal, 4)
                            .padding(.vertical, 8)
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)

                        if idx < items.count - 1 {
                            Divider()
                                .overlay(RemColor.border.opacity(0.6))
                                .padding(.leading, 30)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: matchRowHeight ? .infinity : nil, alignment: .topLeading)
        }
    }

    private func upcomingForecastCard(points: [ForecastPoint], matchRowHeight: Bool) -> some View {
        let upcomingTotal = points.reduce(0) { $0 + $1.count }
        let maxCount = points.map(\.count).max() ?? 0
        let yUpperBound = max(4, maxCount + max(1, maxCount / 4))
        let selected = selectedForecastPoint
        let pointsById = Dictionary(uniqueKeysWithValues: points.map { ($0.id, $0) })

        return RemCardSurface(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Upcoming workload")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RemColor.text)
                        if let selected {
                            let datePart = Self.formatShortDay(selected.date)
                            let cardWord = selected.count == 1 ? "card" : "cards"
                            Text("\(selected.label) (\(datePart)) · \(selected.count) \(cardWord) due")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RemColor.accent)
                        } else if upcomingTotal == 0 {
                            Text("No scheduled reviews due in the next 7 days")
                                .font(.caption)
                                .foregroundStyle(RemColor.muted)
                        } else {
                            Text("Scheduled reviews due over the next 7 days")
                                .font(.caption)
                                .foregroundStyle(RemColor.muted)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("\(upcomingTotal)")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(RemColor.text)
                        Text("next 7 days")
                            .font(.caption2)
                            .foregroundStyle(RemColor.muted)
                    }
                }

                Chart {
                    ForEach(points) { point in
                        BarMark(
                            x: .value("Day", point.id),
                            y: .value("Due", point.count)
                        )
                        .foregroundStyle(forecastBarColor(for: point, selected: selected))
                        .cornerRadius(5)
                        .annotation(position: .top, spacing: 4) {
                            if point.count > 0 || selected?.id == point.id {
                                Text("\(point.count)")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(
                                        selected?.id == point.id || (selected == nil && point.isToday)
                                            ? RemColor.accent
                                            : RemColor.muted
                                    )
                            }
                        }
                        .accessibilityLabel(
                            point.isToday
                                ? "Today, \(Self.formatShortDay(point.date))"
                                : "\(point.label), \(Self.formatShortDay(point.date))"
                        )
                        .accessibilityValue("\(point.count) \(point.count == 1 ? "card" : "cards") due")
                    }
                }
                .chartXSelection(value: $selectedForecastDayId)
                .chartYScale(domain: 0...yUpperBound)
                .chartXAxis {
                    AxisMarks(values: points.map(\.id)) { value in
                        if let id = value.as(String.self), let point = pointsById[id] {
                            AxisValueLabel {
                                Text(point.label)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(point.isToday ? RemColor.text : RemColor.muted)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(RemColor.border)
                        AxisValueLabel()
                            .font(.caption2)
                            .foregroundStyle(RemColor.faint)
                    }
                }
                .frame(height: isWideLayout ? 192 : 144)
            }
            .frame(maxWidth: .infinity, maxHeight: matchRowHeight ? .infinity : nil, alignment: .top)
        }
        .accessibilityIdentifier("stats.upcomingForecastCard")
    }

    private func forecastBarColor(for point: ForecastPoint, selected: ForecastPoint?) -> Color {
        if let selected {
            return selected.id == point.id ? RemColor.accent : RemColor.accent.opacity(0.26)
        }
        if point.count == 0 {
            return RemColor.border
        }
        return point.isToday ? RemColor.accent : RemColor.accent.opacity(0.62)
    }

    private func kpiCard(value: String, label: String) -> some View {
        RemCardSurface(padding: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(value)
                    .font(.title2.weight(.bold).monospacedDigit())
                    .tracking(-0.5)
                    .foregroundStyle(RemColor.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(label)
                    .font(.caption)
                    .foregroundStyle(RemColor.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("stats.kpi.\(label.lowercased().replacingOccurrences(of: " ", with: "_"))")
    }

    private func gradeRow(_ label: String, count: UInt32, total: UInt32, color: Color) -> some View {
        let pct = Int((Double(count) / Double(total) * 100.0).rounded())
        return HStack(spacing: 10) {
            Text(label)
                .font(.footnote)
                .foregroundStyle(RemColor.text)
                .frame(minWidth: 44, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(RemColor.bgInset)
                    Capsule()
                        .fill(color)
                        .frame(width: geo.size.width * CGFloat(count) / CGFloat(total))
                }
            }
            .frame(height: 6)
            Text("\(pct)%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(RemColor.muted)
                .frame(minWidth: 38, alignment: .trailing)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func loadStats() async {
        selectedActivityDate = nil
        selectedForecastDayId = nil
        do {
            let loaded = try await appState.store.getStats(deckId: selectedDeckId, days: rangeDays)
            guard !Task.isCancelled else { return }
            self.stats = loaded
        } catch {
            guard !Task.isCancelled else { return }
            appState.showToast(error.remDisplayMessage)
        }
    }
}
