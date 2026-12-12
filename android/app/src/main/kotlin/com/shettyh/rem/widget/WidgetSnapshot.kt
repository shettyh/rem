package com.shettyh.rem.widget

import android.net.Uri
import com.shettyh.rem.ffi.TodaySummaryModel
import com.shettyh.rem.ui.navigation.RemRoutes
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/**
 * Lightweight deck summary embedded inside [WidgetSnapshot] for Medium Glance widgets.
 */
@Serializable
data class WidgetDeckSummary(
    val id: String,
    val name: String,
    val color: String,
    val icon: String? = null,
    val dueCount: Int,
    val newDueCount: Int,
    val totalCards: Int,
)

/**
 * Atomic snapshot persisted for Jetpack Glance Home Screen widgets.
 * Stores [calendarDay] (`YYYY-MM-DD` in user-local timezone) so stale yesterday counts
 * or "All caught up" badges are never displayed after local midnight.
 */
@Serializable
data class WidgetSnapshot(
    val schemaVersion: Int = CURRENT_SCHEMA_VERSION,
    val generatedAtMs: Long,
    val calendarDay: String,
    val totalDue: Int,
    val newDue: Int,
    val reviewDue: Int,
    val estimatedMinutes: Int,
    val reviewedToday: Int,
    val recallTodayPercent: Int? = null,
    val currentStreakDays: Int,
    val totalDecks: Int,
    val topDecks: List<WidgetDeckSummary>,
) {
    val isCaughtUp: Boolean
        get() = totalDecks > 0 && totalDue == 0

    fun isFromToday(
        nowMs: Long = System.currentTimeMillis(),
        zoneId: ZoneId = ZoneId.systemDefault(),
    ): Boolean = calendarDay == localDayString(nowMs, zoneId)

    fun isStale(
        nowMs: Long = System.currentTimeMillis(),
        maxAgeMs: Long = DEFAULT_MAX_AGE_MS,
        zoneId: ZoneId = ZoneId.systemDefault(),
    ): Boolean {
        if (!isFromToday(nowMs, zoneId)) return true
        return (nowMs - generatedAtMs) > maxAgeMs
    }

    /**
     * Reviewed count adjusted for local midnight rollover so yesterday's count never lingers.
     */
    fun effectiveReviewedToday(
        nowMs: Long = System.currentTimeMillis(),
        zoneId: ZoneId = ZoneId.systemDefault(),
    ): Int = if (isFromToday(nowMs, zoneId)) reviewedToday else 0

    /**
     * Streak days adjusted across midnight boundaries: preserves yesterday's streak only when
     * at least one card was reviewed yesterday (`reviewedToday > 0`), and resets to 0 once two
     * or more local calendar days have elapsed without an update.
     */
    fun effectiveStreakDays(
        nowMs: Long = System.currentTimeMillis(),
        zoneId: ZoneId = ZoneId.systemDefault(),
    ): Int {
        if (currentStreakDays <= 0) return 0
        val today = Instant.ofEpochMilli(nowMs).atZone(zoneId).toLocalDate()
        if (calendarDay == today.toString()) {
            return currentStreakDays
        }
        val yesterday = today.minusDays(1)
        if (calendarDay == yesterday.toString()) {
            return if (reviewedToday > 0) currentStreakDays else 0
        }
        return 0
    }

    companion object {
        const val CURRENT_SCHEMA_VERSION = 1
        const val DEFAULT_MAX_AGE_MS = 6L * 3_600_000L
        const val MIDNIGHT_BUFFER_SECONDS = 5L
        const val MEDIUM_MAX_DECKS = 3
        private const val STORED_TOP_DECKS = 6

        private val json = Json {
            ignoreUnknownKeys = true
            encodeDefaults = true
        }

        fun localDayString(
            nowMs: Long,
            zoneId: ZoneId = ZoneId.systemDefault(),
        ): String = Instant.ofEpochMilli(nowMs).atZone(zoneId).toLocalDate().toString()

        /**
         * Computes the next local midnight rollover (`startOfTomorrow + 5s`) safely across
         * Daylight Saving Time transitions.
         */
        fun nextMidnightRolloverAtMs(
            nowMs: Long,
            zoneId: ZoneId = ZoneId.systemDefault(),
        ): Long {
            val localToday: LocalDate = Instant.ofEpochMilli(nowMs).atZone(zoneId).toLocalDate()
            val startOfTomorrow = localToday.plusDays(1).atStartOfDay(zoneId)
            return startOfTomorrow.plusSeconds(MIDNIGHT_BUFFER_SECONDS).toInstant().toEpochMilli()
        }

        fun formatDeckDisplayPath(name: String): String =
            name.split("::")
                .map { it.trim() }
                .filter { it.isNotEmpty() }
                .joinToString(" / ")
                .ifEmpty { name }

        fun fromTodaySummary(
            summary: TodaySummaryModel,
            nowMs: Long = System.currentTimeMillis(),
            zoneId: ZoneId = ZoneId.systemDefault(),
        ): WidgetSnapshot {
            val rankedDecks = summary.decks
                .filter { it.dueCount > 0u }
                .sortedWith(
                    compareByDescending<com.shettyh.rem.ffi.DeckSummaryModel> { it.dueCount }
                        .thenBy { it.name.lowercase() },
                )
                .take(STORED_TOP_DECKS)
                .map { deck ->
                    WidgetDeckSummary(
                        id = deck.id,
                        name = deck.name,
                        color = deck.color,
                        icon = deck.icon,
                        dueCount = deck.dueCount.toInt(),
                        newDueCount = deck.newDueCount.toInt(),
                        totalCards = deck.totalCards.toInt(),
                    )
                }

            return WidgetSnapshot(
                schemaVersion = CURRENT_SCHEMA_VERSION,
                generatedAtMs = nowMs,
                calendarDay = localDayString(nowMs, zoneId),
                totalDue = summary.totalDue.toInt(),
                newDue = summary.newDue.toInt(),
                reviewDue = summary.reviewDue.toInt(),
                estimatedMinutes = summary.estimatedMinutes.toInt(),
                reviewedToday = summary.reviewedToday.toInt(),
                recallTodayPercent = summary.recallTodayPercent?.toInt(),
                currentStreakDays = summary.currentStreakDays.toInt(),
                totalDecks = summary.decks.size,
                topDecks = rankedDecks,
            )
        }

        fun empty(
            nowMs: Long = System.currentTimeMillis(),
            zoneId: ZoneId = ZoneId.systemDefault(),
        ): WidgetSnapshot = WidgetSnapshot(
            schemaVersion = CURRENT_SCHEMA_VERSION,
            generatedAtMs = nowMs,
            calendarDay = localDayString(nowMs, zoneId),
            totalDue = 0,
            newDue = 0,
            reviewDue = 0,
            estimatedMinutes = 0,
            reviewedToday = 0,
            recallTodayPercent = null,
            currentStreakDays = 0,
            totalDecks = 0,
            topDecks = emptyList(),
        )

        fun encode(snapshot: WidgetSnapshot): String = json.encodeToString(snapshot)

        fun decode(raw: String?): WidgetSnapshot? {
            if (raw.isNullOrBlank()) return null
            return runCatching {
                val decoded = json.decodeFromString<WidgetSnapshot>(raw)
                decoded.takeIf { it.schemaVersion == CURRENT_SCHEMA_VERSION }
            }.getOrNull()
        }
    }
}

/**
 * Pure deep-link URI builders shared by Glance widgets and unit tests.
 */
object WidgetDeepLinks {
    fun todayUri(): Uri = Uri.Builder()
        .scheme(RemRoutes.DEEP_LINK_SCHEME)
        .authority(RemRoutes.DEEP_LINK_HOST_TODAY)
        .build()

    fun reviewUri(deckId: String? = null): Uri {
        val builder = Uri.Builder()
            .scheme(RemRoutes.DEEP_LINK_SCHEME)
            .authority(RemRoutes.DEEP_LINK_HOST_REVIEW)
        if (!deckId.isNullOrBlank()) {
            builder.appendQueryParameter(RemRoutes.DEEP_LINK_QUERY_DECK, deckId)
        }
        return builder.build()
    }
}

/**
 * Resolved view state for rendering [GlanceDueWidget] at a given instant [nowMs].
 * Encapsulates midnight staleness suppression so both Compose/Glance UI and JVM unit tests
 * share a single source of truth.
 */
sealed class WidgetDisplayState {
    abstract val streakDays: Int
    abstract val primaryUri: Uri

    data class StaleAcrossMidnight(
        override val streakDays: Int,
        val totalDecks: Int,
    ) : WidgetDisplayState() {
        override val primaryUri: Uri = WidgetDeepLinks.todayUri()
    }

    data class DueCards(
        val totalDue: Int,
        val newDue: Int,
        val reviewDue: Int,
        val estimatedMinutes: Int,
        val reviewedToday: Int,
        override val streakDays: Int,
        val topDecks: List<WidgetDeckSummary>,
    ) : WidgetDisplayState() {
        override val primaryUri: Uri = WidgetDeepLinks.reviewUri()
    }

    data class CaughtUp(
        val reviewedToday: Int,
        val totalDecks: Int,
        override val streakDays: Int,
    ) : WidgetDisplayState() {
        override val primaryUri: Uri = WidgetDeepLinks.todayUri()
    }

    data class EmptyCollection(
        override val streakDays: Int = 0,
    ) : WidgetDisplayState() {
        override val primaryUri: Uri = WidgetDeepLinks.todayUri()
    }

    companion object {
        fun resolve(
            snapshot: WidgetSnapshot?,
            nowMs: Long = System.currentTimeMillis(),
            zoneId: ZoneId = ZoneId.systemDefault(),
        ): WidgetDisplayState {
            if (snapshot == null) {
                return EmptyCollection()
            }
            val streak = snapshot.effectiveStreakDays(nowMs, zoneId)
            if (!snapshot.isFromToday(nowMs, zoneId)) {
                return StaleAcrossMidnight(
                    streakDays = streak,
                    totalDecks = snapshot.totalDecks,
                )
            }
            val reviewedToday = snapshot.effectiveReviewedToday(nowMs, zoneId)
            return when {
                snapshot.totalDue > 0 -> DueCards(
                    totalDue = snapshot.totalDue,
                    newDue = snapshot.newDue,
                    reviewDue = snapshot.reviewDue,
                    estimatedMinutes = snapshot.estimatedMinutes.coerceAtLeast(1),
                    reviewedToday = reviewedToday,
                    streakDays = streak,
                    topDecks = snapshot.topDecks
                        .filter { it.dueCount > 0 }
                        .take(WidgetSnapshot.MEDIUM_MAX_DECKS),
                )
                snapshot.isCaughtUp -> CaughtUp(
                    reviewedToday = reviewedToday,
                    totalDecks = snapshot.totalDecks,
                    streakDays = streak,
                )
                else -> EmptyCollection(streakDays = streak)
            }
        }
    }
}
