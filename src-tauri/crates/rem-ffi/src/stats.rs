use rem_core::{Collection, CollectionError};

use crate::types::{
    DailyActivityDto, DeckStatsDto, DeckSummaryDto, ForecastDayDto, GradeIntervalsDto, StatsDto,
    TodaySummaryDto,
};

const MS_PER_MINUTE: i64 = 60_000;
const MS_PER_HOUR: i64 = 3_600_000;
const MS_PER_DAY: i64 = 86_400_000;

pub(crate) fn compute_today_summary(
    collection: &Collection,
    now_ms: i64,
) -> Result<TodaySummaryDto, CollectionError> {
    let summary = collection.compute_today_summary(now_ms)?;
    Ok(TodaySummaryDto {
        total_due: summary.total_due,
        new_due: summary.new_due,
        review_due: summary.review_due,
        estimated_minutes: summary.estimated_minutes,
        reviewed_today: summary.reviewed_today,
        recall_today_percent: summary.recall_today_percent,
        current_streak_days: summary.current_streak_days,
        decks: summary
            .decks
            .into_iter()
            .map(|deck| DeckSummaryDto {
                id: deck.id,
                name: deck.name,
                color: deck.color,
                icon: deck.icon,
                total_cards: deck.total_cards,
                due_count: deck.due_count,
                new_due_count: deck.new_due_count,
                mastered_ratio: deck.mastered_ratio,
                desired_retention: deck.desired_retention,
            })
            .collect(),
    })
}

pub(crate) fn compute_stats(
    collection: &Collection,
    deck_id: Option<&str>,
    days: u32,
    now_ms: i64,
) -> Result<StatsDto, CollectionError> {
    let stats = collection.compute_stats(deck_id, days, now_ms)?;
    Ok(StatsDto {
        reviews: stats.total_reviews,
        recall_rate_percent: stats.recall_rate.map(|r| (r * 100.0).round() as u32),
        current_streak_days: stats.current_streak_days,
        active_days: stats.active_days,
        daily_activity: stats
            .daily
            .into_iter()
            .map(|day| DailyActivityDto {
                day: day.day,
                count: day.count,
            })
            .collect(),
        again_count: stats.grades.again,
        hard_count: stats.grades.hard,
        good_count: stats.grades.good,
        easy_count: stats.grades.easy,
        by_deck: stats
            .by_deck
            .into_iter()
            .map(|entry| DeckStatsDto {
                deck_id: entry.deck_id,
                deck_name: entry.deck_name,
                deck_color: entry.deck_color,
                deck_icon: entry.deck_icon,
                reviews: entry.reviews,
                recall_rate_percent: Some((entry.recall_rate * 100.0).round() as u32),
            })
            .collect(),
        upcoming_7d: stats
            .upcoming_7d
            .into_iter()
            .map(|day| ForecastDayDto {
                day: day.day,
                timestamp_ms: day.timestamp_ms,
                count: day.count,
            })
            .collect(),
    })
}

pub(crate) fn format_intervals(next: &rem_core::StudyNextStates, now_ms: i64) -> GradeIntervalsDto {
    GradeIntervalsDto {
        again: format_duration(next.again.due.saturating_sub(now_ms)),
        hard: format_duration(next.hard.due.saturating_sub(now_ms)),
        good: format_duration(next.good.due.saturating_sub(now_ms)),
        easy: format_duration(next.easy.due.saturating_sub(now_ms)),
    }
}

pub(crate) fn format_duration(delta_ms: i64) -> String {
    let clamped = delta_ms.max(0);
    if clamped < MS_PER_MINUTE {
        let secs = (clamped / 1_000).max(1);
        return format!("{secs}s");
    }
    let mins = (clamped as f64 / MS_PER_MINUTE as f64).round().max(1.0) as i64;
    if mins < 60 {
        return format!("{mins}m");
    }
    let hours = (clamped as f64 / MS_PER_HOUR as f64).round().max(1.0) as i64;
    if hours < 24 {
        return format!("{hours}h");
    }
    let days = (clamped as f64 / MS_PER_DAY as f64).round().max(1.0) as i64;
    if days < 30 {
        return format!("{days}d");
    }
    if days < 365 {
        let months = ((days as f64) / 30.0).round().max(1.0) as i64;
        return format!("{months}mo");
    }
    let years = (days as f64) / 365.0;
    if (years - years.round()).abs() < 0.05 {
        format!("{}y", years.round() as i64)
    } else {
        format!("{years:.1}y")
    }
}

#[cfg(test)]
mod tests {
    use rem_core::{FsrsState, StudyNextStates};

    use super::*;

    #[test]
    fn format_duration_respects_canonical_unit_boundaries() {
        // Sub-minute values use integer second truncation, so 60s is never emitted.
        assert_eq!(format_duration(i64::MIN), "1s");
        assert_eq!(format_duration(-1_000), "1s");
        assert_eq!(format_duration(0), "1s");
        assert_eq!(format_duration(999), "1s");
        assert_eq!(format_duration(1_000), "1s");
        assert_eq!(format_duration(59_500), "59s");
        assert_eq!(format_duration(59_999), "59s");
        assert_eq!(format_duration(MS_PER_MINUTE), "1m");

        // Minute -> hour boundary checked after rounding (59.5m..60m -> "1h", never "60m").
        assert_eq!(format_duration(59 * MS_PER_MINUTE + 29_999), "59m");
        assert_eq!(format_duration(59 * MS_PER_MINUTE + 30_000), "1h");
        assert_eq!(format_duration(MS_PER_HOUR - 1), "1h");
        assert_eq!(format_duration(MS_PER_HOUR), "1h");

        // Hour -> day boundary checked after rounding (23.5h..24h -> "1d", never "24h").
        assert_eq!(
            format_duration(23 * MS_PER_HOUR + 29 * MS_PER_MINUTE + 59_999),
            "23h"
        );
        assert_eq!(format_duration(23 * MS_PER_HOUR + 30 * MS_PER_MINUTE), "1d");
        assert_eq!(format_duration(MS_PER_DAY - 1), "1d");
        assert_eq!(format_duration(MS_PER_DAY), "1d");

        // Day -> month -> year boundaries.
        assert_eq!(format_duration(29 * MS_PER_DAY + MS_PER_DAY / 2 - 1), "29d");
        assert_eq!(format_duration(29 * MS_PER_DAY + MS_PER_DAY / 2), "1mo");
        assert_eq!(format_duration(344 * MS_PER_DAY), "11mo");
        assert_eq!(format_duration(345 * MS_PER_DAY), "12mo");
        assert_eq!(format_duration(364 * MS_PER_DAY), "12mo");
        assert_eq!(format_duration(365 * MS_PER_DAY), "1y");

        // Extreme positive delta does not panic or overflow.
        let max_label = format_duration(i64::MAX);
        assert!(
            max_label.ends_with('y'),
            "unexpected max label: {max_label}"
        );
    }

    #[test]
    fn format_intervals_saturates_extreme_timestamps() {
        let mut negative_state = FsrsState::initial(0);
        negative_state.due = -1_000_000_000_000;
        let mut positive_state = FsrsState::initial(0);
        positive_state.due = 1_000_000_000_000;

        let next = StudyNextStates {
            again: negative_state.clone(),
            hard: negative_state,
            good: positive_state.clone(),
            easy: positive_state,
        };

        let at_max = format_intervals(&next, i64::MAX);
        assert_eq!(at_max.again, "1s");
        assert_eq!(at_max.hard, "1s");
        assert_eq!(at_max.good, "1s");
        assert_eq!(at_max.easy, "1s");

        let at_min = format_intervals(&next, i64::MIN);
        assert!(at_min.again.ends_with('y'));
        assert!(at_min.easy.ends_with('y'));
    }
}
