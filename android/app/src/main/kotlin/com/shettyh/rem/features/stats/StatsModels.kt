package com.shettyh.rem.features.stats

import com.shettyh.rem.ffi.DailyActivityModel
import com.shettyh.rem.ffi.DeckModel
import com.shettyh.rem.ffi.ForecastDayModel
import com.shettyh.rem.ffi.GradeModel
import com.shettyh.rem.ffi.StatsModel
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.roundToInt

enum class StatsRange(val days: UInt, val label: String) {
    Days7(7u, "7D"),
    Days30(30u, "30D"),
    Days90(90u, "90D"),
}

data class ActivityChartPoint(
    val id: String,
    val date: LocalDate?,
    val shortLabel: String,
    val accessibleDateLabel: String,
    val count: Int,
)

data class ForecastChartPoint(
    val id: String,
    val date: LocalDate?,
    val label: String,
    val fullDateLabel: String,
    val count: Int,
    val isToday: Boolean,
)

data class GradeDistributionItem(
    val grade: GradeModel,
    val label: String,
    val count: UInt,
    val percent: Int,
    val fraction: Float,
)

data class DeckFilterOption(
    val id: String,
    val rawName: String,
    val displayPath: String,
    val leafName: String,
    val depth: Int,
    val color: String,
    val icon: String?,
)

data class StatsUiState(
    val range: StatsRange = StatsRange.Days30,
    val selectedDeckId: String? = null,
    val decks: List<DeckFilterOption> = emptyList(),
    val stats: StatsModel? = null,
    val activityPoints: List<ActivityChartPoint> = emptyList(),
    val forecastPoints: List<ForecastChartPoint> = emptyList(),
    val gradeDistribution: List<GradeDistributionItem> = emptyList(),
    val selectedActivityIndex: Int? = null,
    val selectedForecastIndex: Int? = null,
    val isLoading: Boolean = true,
    val errorMessage: String? = null,
) {
    val selectedDeck: DeckFilterOption?
        get() = selectedDeckId?.let { id -> decks.firstOrNull { it.id == id } }

    val selectedDeckDisplayName: String
        get() = selectedDeck?.displayPath ?: "All decks"

    val upcomingTotal: Int
        get() = forecastPoints.sumOf { it.count }

    val selectedActivityPoint: ActivityChartPoint?
        get() = selectedActivityIndex?.let { activityPoints.getOrNull(it) }

    val selectedForecastPoint: ForecastChartPoint?
        get() = selectedForecastIndex?.let { forecastPoints.getOrNull(it) }
}

object StatsFormatter {
    private val SHORT_MONTH_DAY: DateTimeFormatter =
        DateTimeFormatter.ofPattern("MMM d", Locale.US)
    private val SHORT_WEEKDAY: DateTimeFormatter =
        DateTimeFormatter.ofPattern("EEE", Locale.US)

    /**
     * Converts nested Anki/rem deck path syntax (`Parent::Child`) into human-readable
     * breadcrumb syntax (`Parent / Child`), matching iOS `DeckTreeBuilder.displayPath`.
     */
    fun formatDeckDisplayPath(rawName: String): String {
        val segments = splitDeckSegments(rawName)
        return if (segments.isEmpty()) rawName.trim() else segments.joinToString(" / ")
    }

    fun splitDeckSegments(rawName: String): List<String> =
        rawName.split("::")
            .map { it.trim() }
            .filter { it.isNotEmpty() }

    /**
     * Returns true when [candidateDeckName] is equal to [selectedDeckPath] or is a nested
     * descendant (`<selectedDeckPath>::...`).
     */
    fun matchesDeckSubtree(candidateDeckName: String, selectedDeckPath: String): Boolean {
        val candidateSegments = splitDeckSegments(candidateDeckName)
        val filterSegments = splitDeckSegments(selectedDeckPath)
        if (filterSegments.isEmpty() || candidateSegments.size < filterSegments.size) return false
        return filterSegments.indices.all { i ->
            candidateSegments[i].equals(filterSegments[i], ignoreCase = true)
        }
    }

    /**
     * Builds a hierarchically sorted list of deck filter options preserving `Parent::Child`
     * nesting order and indentation depth.
     */
    fun buildDeckFilterOptions(decks: List<DeckModel>): List<DeckFilterOption> {
        return decks
            .map { deck ->
                val segments = splitDeckSegments(deck.name)
                val normalizedSegments = if (segments.isEmpty()) listOf(deck.name.trim()) else segments
                Triple(deck, normalizedSegments, normalizedSegments.map { it.lowercase(Locale.ROOT) })
            }
            .sortedWith { a, b ->
                val segA = a.third
                val segB = b.third
                val common = minOf(segA.size, segB.size)
                for (i in 0 until common) {
                    val cmp = segA[i].compareTo(segB[i])
                    if (cmp != 0) return@sortedWith cmp
                }
                segA.size.compareTo(segB.size)
            }
            .map { (deck, segments, _) ->
                DeckFilterOption(
                    id = deck.id,
                    rawName = deck.name,
                    displayPath = segments.joinToString(" / "),
                    leafName = segments.last(),
                    depth = (segments.size - 1).coerceAtLeast(0),
                    color = deck.color,
                    icon = deck.icon?.trim()?.takeIf { it.isNotEmpty() },
                )
            }
    }

    fun parseIsoDay(day: String): LocalDate? {
        val trimmed = day.trim()
        val parts = trimmed.split('-')
        if (parts.size != 3) return null
        val year = parts[0].toIntOrNull() ?: return null
        val month = parts[1].toIntOrNull() ?: return null
        val dayOfMonth = parts[2].toIntOrNull() ?: return null
        return runCatching { LocalDate.of(year, month, dayOfMonth) }.getOrNull()
    }

    fun formatShortDay(date: LocalDate): String = date.format(SHORT_MONTH_DAY)

    fun formatShortWeekday(date: LocalDate): String = date.format(SHORT_WEEKDAY)

    fun buildActivityPoints(entries: List<DailyActivityModel>): List<ActivityChartPoint> =
        entries.map { entry ->
            val date = parseIsoDay(entry.day)
            val shortLabel = date?.let(::formatShortDay) ?: entry.day
            ActivityChartPoint(
                id = entry.day,
                date = date,
                shortLabel = shortLabel,
                accessibleDateLabel = shortLabel,
                count = entry.count.toInt().coerceAtLeast(0),
            )
        }

    fun buildForecastPoints(
        entries: List<ForecastDayModel>,
        today: LocalDate,
        zoneId: ZoneId = ZoneId.systemDefault(),
    ): List<ForecastChartPoint> = entries.map { entry ->
        val date = parseIsoDay(entry.day)
            ?: Instant.ofEpochMilli(entry.timestampMs).atZone(zoneId).toLocalDate()
        val isToday = date == today
        val label = if (isToday) "Today" else formatShortWeekday(date)
        ForecastChartPoint(
            id = entry.day,
            date = date,
            label = label,
            fullDateLabel = formatShortDay(date),
            count = entry.count.toInt().coerceAtLeast(0),
            isToday = isToday,
        )
    }

    fun buildGradeDistribution(stats: StatsModel): List<GradeDistributionItem> {
        val gradeSum = stats.againCount + stats.hardCount + stats.goodCount + stats.easyCount
        val total = maxOf(stats.reviews, gradeSum)
        val rows = listOf(
            Triple(GradeModel.Again, "Again", stats.againCount),
            Triple(GradeModel.Hard, "Hard", stats.hardCount),
            Triple(GradeModel.Good, "Good", stats.goodCount),
            Triple(GradeModel.Easy, "Easy", stats.easyCount),
        )
        return rows.map { (grade, label, count) ->
            val fraction = if (total == 0u) {
                0f
            } else {
                (count.toDouble() / total.toDouble()).toFloat().coerceIn(0f, 1f)
            }
            val percent = if (total == 0u) {
                0
            } else {
                ((count.toDouble() / total.toDouble()) * 100.0).roundToInt().coerceIn(0, 100)
            }
            GradeDistributionItem(
                grade = grade,
                label = label,
                count = count,
                percent = percent,
                fraction = fraction,
            )
        }
    }

    fun formatRecallRate(recallRatePercent: UInt?): String =
        recallRatePercent?.let { "$it%" } ?: "—"

    fun formatStreak(days: UInt): String =
        if (days == 1u) "1 day" else "$days days"

    fun xAxisTickIndices(pointCount: Int, range: StatsRange): List<Int> {
        if (pointCount <= 0) return emptyList()
        if (pointCount == 1) return listOf(0)
        val stride = when (range) {
            StatsRange.Days7 -> 2
            StatsRange.Days30 -> 7
            StatsRange.Days90 -> 28
        }
        val indices = mutableListOf<Int>()
        var idx = 0
        while (idx < pointCount) {
            indices.add(idx)
            idx += stride
        }
        val last = pointCount - 1
        if (indices.last() != last && (last - indices.last()) >= maxOf(1, stride / 2)) {
            indices.add(last)
        }
        return indices
    }

    fun buildActivityChartDescription(
        points: List<ActivityChartPoint>,
        range: StatsRange,
        totalReviews: UInt,
        activeDays: UInt,
    ): String {
        if (points.isEmpty() || totalReviews == 0u) {
            return "Daily review activity chart for last ${range.days} days. No reviews recorded."
        }
        val peak = points.maxByOrNull { it.count }
        val peakPart = if (peak != null && peak.count > 0) {
            val word = if (peak.count == 1) "review" else "reviews"
            " Peak: ${peak.count} $word on ${peak.accessibleDateLabel}."
        } else {
            ""
        }
        val dayWord = if (activeDays == 1u) "day" else "days"
        return "Daily review activity chart for last ${range.days} days. $totalReviews reviews across $activeDays active $dayWord.$peakPart"
    }

    fun buildForecastChartDescription(points: List<ForecastChartPoint>): String {
        val total = points.sumOf { it.count }
        if (points.isEmpty() || total == 0) {
            return "Upcoming 7-day workload forecast. No scheduled reviews due."
        }
        val breakdown = points.joinToString(", ") { point ->
            "${point.label}: ${point.count}"
        }
        val cardWord = if (total == 1) "card" else "cards"
        return "Upcoming 7-day workload forecast. $total $cardWord due total. $breakdown."
    }
}
