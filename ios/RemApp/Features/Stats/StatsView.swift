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

    private static let isoDayParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar.current
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let shortDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        return formatter
    }()

    private static let shortWeekdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE"
        return formatter
    }()

    static func makeForecastPoints(from entries: [ForecastDayDto]) -> [ForecastPoint] {
        entries.enumerated().map { index, entry in
            let date = isoDayParser.date(from: entry.day)
                ?? Date(timeIntervalSince1970: TimeInterval(entry.timestampMs) / 1000.0)
            let label = index == 0 ? "Today" : shortWeekdayFormatter.string(from: date)
            return ForecastPoint(
                id: entry.day,
                date: date,
                label: label,
                count: Int(entry.count),
                isToday: index == 0
            )
        }
    }

    @Bindable var appState: AppState
    @State private var rangeDays: UInt32 = 30
    @State private var selectedDeckId: String? = nil
    @State private var stats: StatsDto?
    @State private var selectedActivityDate: Date? = nil
    @State private var selectedForecastLabel: String? = nil
    @State private var containerWidth: CGFloat = 0

    private static let wideLayoutThreshold: CGFloat = 720
    private static let wideDashboardMeasure: CGFloat = 960

    private var isWideLayout: Bool {
        containerWidth >= Self.wideLayoutThreshold
    }

    private var selectedDeckName: String {
        guard let selectedDeckId,
              let deck = appState.decks.first(where: { $0.id == selectedDeckId })
        else { return "All decks" }
        return deck.name
    }

    private var activityPoints: [ActivityPoint] {
        guard let stats else { return [] }
        return stats.dailyActivity.compactMap { entry in
            guard let date = Self.isoDayParser.date(from: entry.day) else { return nil }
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
            Calendar.current.isDate($0.date, inSameDayAs: selectedActivityDate)
        }
    }

    private var selectedForecastPoint: ForecastPoint? {
        guard let selectedForecastLabel else { return nil }
        return forecastPoints.first { $0.label == selectedForecastLabel }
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
                    HStack {
                        if !appState.decks.isEmpty {
                            Menu {
                                Button {
                                    selectedDeckId = nil
                                } label: {
                                    Label("All decks", systemImage: selectedDeckId == nil ? "checkmark" : "")
                                }
                                Divider()
                                ForEach(appState.decks, id: \.id) { deck in
                                    Button {
                                        selectedDeckId = deck.id
                                    } label: {
                                        Label(deck.name, systemImage: selectedDeckId == deck.id ? "checkmark" : "")
                                    }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Text(selectedDeckName)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(RemColor.text)
                                        .lineLimit(1)
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(RemColor.muted)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(RemColor.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(RemColor.border, lineWidth: 1)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .hoverEffect(.highlight)
                            }
                        }

                        Spacer()

                        Picker("Range", selection: $rangeDays) {
                            Text("7D").tag(UInt32(7))
                            Text("30D").tag(UInt32(30))
                            Text("90D").tag(UInt32(90))
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 162)
                        .hoverEffect(.highlight)
                    }

                    if let stats {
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
                            HStack(alignment: .top, spacing: 14) {
                                gradeDistributionCard(stats: stats)
                                    .frame(maxWidth: .infinity)
                                byDeckCard(items: stats.byDeck)
                                    .frame(maxWidth: .infinity)
                            }
                        } else {
                            gradeDistributionCard(stats: stats)
                            if selectedDeckId == nil && !stats.byDeck.isEmpty {
                                byDeckCard(items: stats.byDeck)
                            }
                        }
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 160)
                    }
                }
                .padding(.horizontal, isWideLayout ? 24 : 18)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .remReadableMeasure(isWideLayout ? Self.wideDashboardMeasure : RemLayout.wideContentMeasure)
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                containerWidth = width
            }
            .background(RemColor.groupedBg)
            .navigationTitle("Stats")
            .task(id: "\(rangeDays)-\(selectedDeckId ?? "all")-\(appState.dataVersion)") { await loadStats() }
        }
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
                            Text("\(Self.shortDayFormatter.string(from: selected.date)) · \(selected.count) \(selected.count == 1 ? "review" : "reviews")")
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
    }

    private func gradeDistributionCard(stats: StatsDto) -> some View {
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
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func byDeckCard(items: [DeckStatsDto]) -> some View {
        RemCardSurface(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("By deck")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RemColor.text)

                ForEach(items, id: \.deckId) { item in
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            selectedDeckId = item.deckId
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(Color(hexString: item.deckColor))
                                .frame(width: 7, height: 7)
                            Text(item.deckName)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(RemColor.text)
                                .lineLimit(1)
                            Spacer()
                            Text("\(item.reviews)")
                                .font(.footnote.weight(.semibold).monospacedDigit())
                                .foregroundStyle(RemColor.text)
                            Text(item.recallRatePercent.map { "\($0)%" } ?? "—")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(RemColor.muted)
                                .frame(width: 40, alignment: .trailing)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(RemColor.faint)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func upcomingForecastCard(points: [ForecastPoint], matchRowHeight: Bool) -> some View {
        let upcomingTotal = points.reduce(0) { $0 + $1.count }
        let maxCount = points.map(\.count).max() ?? 0
        let yUpperBound = max(4, maxCount + max(1, maxCount / 4))
        let selected = selectedForecastPoint

        return RemCardSurface(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Upcoming workload")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RemColor.text)
                        if let selected {
                            let datePart = Self.shortDayFormatter.string(from: selected.date)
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
                            x: .value("Day", point.label),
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
                    }
                }
                .chartXSelection(value: $selectedForecastLabel)
                .chartYScale(domain: 0...yUpperBound)
                .chartXAxis {
                    AxisMarks(values: points.map(\.label)) { value in
                        AxisValueLabel()
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(
                                value.as(String.self) == "Today" ? RemColor.text : RemColor.muted
                            )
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
    }

    private func gradeRow(_ label: String, count: UInt32, total: UInt32, color: Color) -> some View {
        let pct = Int((Double(count) / Double(total) * 100.0).rounded())
        return HStack(spacing: 10) {
            Text(label)
                .font(.footnote)
                .foregroundStyle(RemColor.text)
                .frame(width: 44, alignment: .leading)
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
                .frame(width: 38, alignment: .trailing)
        }
    }

    private func loadStats() async {
        selectedActivityDate = nil
        selectedForecastLabel = nil
        do {
            self.stats = try await appState.store.getStats(deckId: selectedDeckId, days: rangeDays)
        } catch {
            appState.showToast(error.localizedDescription)
        }
    }
}
