use chrono::{Local, TimeZone};
use rem_core::{
    CardPatch, Collection, CustomStudyMode, DeckPatch, DeckSettings, FsrsState, Grade,
    StudyGradeOutcome, StudyRequest, StudySession,
};
use tempfile::tempdir;

const NOW: i64 = 1_699_963_200_000; // 2023-11-14 12:00:00 UTC

fn local_day(now: i64) -> String {
    Local
        .timestamp_millis_opt(now)
        .single()
        .unwrap()
        .format("%Y-%m-%d")
        .to_string()
}

fn collection() -> (tempfile::TempDir, Collection) {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("collection.sqlite3")).unwrap();
    (temp, collection)
}

fn scheduling(state: u8, due: i64) -> FsrsState {
    FsrsState {
        state,
        due,
        reps: u32::from(state != 0),
        stability: if state == 0 { 0.0 } else { 5.0 },
        difficulty: if state == 0 { 0.0 } else { 5.0 },
        last_review: (state != 0).then_some(NOW - 86_400_000),
        ..FsrsState::initial(due)
    }
}

fn set_scheduling(collection: &Collection, card_id: &str, scheduling: FsrsState) {
    collection
        .update_card(
            card_id,
            CardPatch {
                scheduling: Some(scheduling),
                ..CardPatch::default()
            },
            NOW - 1,
        )
        .unwrap();
}

#[test]
fn study_session_reveals_grades_and_persists_one_due_card() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Rust", NOW - 100).unwrap();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    learn_steps: String::new(),
                    ..deck.settings.clone()
                }),
                ..DeckPatch::default()
            },
            NOW - 90,
        )
        .unwrap();
    let card = collection
        .create_card(
            &deck.id,
            "What owns review behavior?",
            "StudySession",
            vec![],
            NOW - 80,
        )
        .unwrap();

    let mut session =
        StudySession::start(&collection, StudyRequest::deck(deck.id.clone()), NOW).unwrap();
    let initial = session.view();
    assert_eq!(initial.current.as_ref().unwrap().id, card.id);
    assert!(!initial.revealed);
    assert!(initial.next_states.is_none());
    assert_eq!((initial.reviewed, initial.remaining), (0, 1));

    let revealed = session.reveal(NOW + 1).unwrap();
    assert!(revealed.revealed);
    assert!(revealed.next_states.is_some());

    let outcome = session.grade(&collection, Grade::Good, NOW + 2).unwrap();
    let StudyGradeOutcome::Graded { view } = outcome else {
        panic!("the unchanged card should grade successfully");
    };
    assert!(view.current.is_none());
    assert_eq!((view.reviewed, view.remaining), (1, 0));

    let stored = collection.get_card(&card.id).unwrap().unwrap();
    assert_eq!(stored.scheduling.state, 2);
    assert_eq!(stored.scheduling.reps, 1);
    assert_eq!(collection.list_review_logs(&deck.id).unwrap().len(), 1);
    assert_eq!(
        collection
            .get_daily_stat(&deck.id, &local_day(NOW))
            .unwrap(),
        (1, 0)
    );
}

#[test]
fn normal_session_orders_in_progress_and_reviews_before_capped_new_cards() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Order", NOW - 100).unwrap();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    new_per_day: 1,
                    max_reviews: 1,
                    ..deck.settings.clone()
                }),
                ..DeckPatch::default()
            },
            NOW - 90,
        )
        .unwrap();

    let learning = collection
        .create_card(&deck.id, "learning", "a", vec![], NOW - 80)
        .unwrap();
    set_scheduling(&collection, &learning.id, scheduling(1, NOW - 30));
    let early_review = collection
        .create_card(&deck.id, "early review", "a", vec![], NOW - 70)
        .unwrap();
    set_scheduling(&collection, &early_review.id, scheduling(2, NOW - 20));
    let late_review = collection
        .create_card(&deck.id, "late review", "a", vec![], NOW - 60)
        .unwrap();
    set_scheduling(&collection, &late_review.id, scheduling(2, NOW - 10));
    collection
        .create_card(&deck.id, "first new", "a", vec![], NOW - 50)
        .unwrap();
    collection
        .create_card(&deck.id, "second new", "a", vec![], NOW - 40)
        .unwrap();

    let session = StudySession::start(&collection, StudyRequest::deck(deck.id), NOW).unwrap();
    let view = session.view();
    assert_eq!(view.current.unwrap().id, learning.id);
    assert_eq!(view.remaining, 3); // learning + earliest review + first new
}

#[test]
fn a_new_card_again_uses_learning_steps_and_requeues_within_learn_ahead() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Learning", NOW - 100).unwrap();
    let card = collection
        .create_card(&deck.id, "Q", "A", vec![], NOW - 80)
        .unwrap();
    let mut session =
        StudySession::start(&collection, StudyRequest::deck(deck.id.clone()), NOW).unwrap();

    let revealed = session.reveal(NOW).unwrap();
    let next = revealed.next_states.unwrap();
    assert_eq!(
        (next.again.state, next.again.step, next.again.due),
        (1, 0, NOW + 60_000)
    );
    assert_eq!(
        (next.hard.state, next.hard.step, next.hard.due),
        (1, 0, NOW + 330_000)
    );
    assert_eq!(
        (next.good.state, next.good.step, next.good.due),
        (1, 1, NOW + 600_000)
    );

    let StudyGradeOutcome::Graded { view } =
        session.grade(&collection, Grade::Again, NOW + 1).unwrap()
    else {
        panic!("the unchanged card should grade successfully");
    };
    assert_eq!(view.current.as_ref().unwrap().id, card.id);
    assert_eq!((view.reviewed, view.remaining), (1, 1));
    assert_eq!(collection.list_review_logs(&deck.id).unwrap(), vec![]);
    assert_eq!(
        collection
            .get_daily_stat(&deck.id, &local_day(NOW))
            .unwrap(),
        (1, 0)
    );
}

#[test]
fn hard_on_single_relearn_step_uses_one_and_a_half_times_step_and_later_step_repeats() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Steps", NOW - 100).unwrap();

    // Relearning step 0 with single default step "10m": Hard = 1.5x (15m), Again = 10m.
    let relearn = collection
        .create_card(&deck.id, "Relearn Q", "Relearn A", vec![], NOW - 80)
        .unwrap();
    set_scheduling(&collection, &relearn.id, scheduling(3, NOW - 10));

    let mut session =
        StudySession::start(&collection, StudyRequest::deck(deck.id.clone()), NOW).unwrap();
    let next = session.reveal(NOW).unwrap().next_states.unwrap();
    assert_eq!(
        (next.again.state, next.again.step, next.again.due),
        (3, 0, NOW + 600_000)
    );
    assert_eq!(
        (next.hard.state, next.hard.step, next.hard.due),
        (3, 0, NOW + 900_000)
    );

    // Learning step 1 of default "1m 10m": Hard repeats current step (10m).
    let learning = collection
        .create_card(&deck.id, "Learn Q", "Learn A", vec![], NOW - 70)
        .unwrap();
    set_scheduling(
        &collection,
        &learning.id,
        FsrsState {
            step: 1,
            ..scheduling(1, NOW - 20)
        },
    );
    let mut learn_session =
        StudySession::start(&collection, StudyRequest::deck(deck.id), NOW).unwrap();
    let learn_next = learn_session.reveal(NOW).unwrap().next_states.unwrap();
    assert_eq!(
        (
            learn_next.hard.state,
            learn_next.hard.step,
            learn_next.hard.due
        ),
        (1, 1, NOW + 600_000)
    );
}

#[test]
fn a_completed_new_card_consumes_the_days_next_session_allowance() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Daily cap", NOW - 100).unwrap();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    new_per_day: 1,
                    learn_steps: String::new(),
                    ..deck.settings.clone()
                }),
                ..DeckPatch::default()
            },
            NOW - 90,
        )
        .unwrap();
    collection
        .create_card(&deck.id, "first", "A", vec![], NOW - 80)
        .unwrap();
    collection
        .create_card(&deck.id, "second", "A", vec![], NOW - 70)
        .unwrap();

    let request = StudyRequest::deck(deck.id.clone());
    let mut first = StudySession::start(&collection, request.clone(), NOW).unwrap();
    assert_eq!(first.view().remaining, 1);
    first.reveal(NOW).unwrap();
    first.grade(&collection, Grade::Good, NOW + 1).unwrap();

    let second = StudySession::start(&collection, request, NOW + 2).unwrap();
    assert!(second.view().current.is_none());
    assert_eq!(second.view().remaining, 0);
}

#[test]
fn study_ahead_forces_future_review_cards_into_the_session() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Ahead", NOW - 100).unwrap();
    let future = collection
        .create_card(&deck.id, "tomorrow", "a", vec![], NOW - 80)
        .unwrap();
    set_scheduling(&collection, &future.id, scheduling(2, NOW + 86_400_000));
    let too_late = collection
        .create_card(&deck.id, "later", "a", vec![], NOW - 70)
        .unwrap();
    set_scheduling(
        &collection,
        &too_late.id,
        scheduling(2, NOW + 3 * 86_400_000),
    );

    let session = StudySession::start(
        &collection,
        StudyRequest::custom(deck.id, CustomStudyMode::StudyAhead, 2),
        NOW,
    )
    .unwrap();
    let view = session.view();
    assert_eq!(view.current.unwrap().id, future.id);
    assert_eq!(view.remaining, 1);
}

#[test]
fn increase_new_starts_after_the_normal_new_allowance() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("More new", NOW - 100).unwrap();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    new_per_day: 1,
                    ..deck.settings.clone()
                }),
                ..DeckPatch::default()
            },
            NOW - 90,
        )
        .unwrap();
    let mut cards = Vec::new();
    for (index, front) in ["n1", "n2", "n3", "n4"].into_iter().enumerate() {
        cards.push(
            collection
                .create_card(&deck.id, front, "a", vec![], NOW - 80 + index as i64)
                .unwrap(),
        );
    }

    let session = StudySession::start(
        &collection,
        StudyRequest::custom(deck.id, CustomStudyMode::IncreaseNew, 2),
        NOW,
    )
    .unwrap();
    let view = session.view();
    assert_eq!(view.current.unwrap().id, cards[1].id);
    assert_eq!(view.remaining, 2);
}

#[test]
fn review_forgotten_orders_recent_again_cards_newest_first() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Forgotten", NOW - 100).unwrap();
    let older = collection
        .create_card(&deck.id, "older", "a", vec![], NOW - 80)
        .unwrap();
    let recent = collection
        .create_card(&deck.id, "recent", "a", vec![], NOW - 70)
        .unwrap();
    for (card, last_again_at) in [(&older, NOW - 86_400_000), (&recent, NOW - 1)] {
        collection
            .update_card(
                &card.id,
                CardPatch {
                    last_again_at: Some(Some(last_again_at)),
                    scheduling: Some(scheduling(2, NOW + 10 * 86_400_000)),
                    ..CardPatch::default()
                },
                NOW - 1,
            )
            .unwrap();
    }

    let session = StudySession::start(
        &collection,
        StudyRequest::custom(deck.id, CustomStudyMode::ReviewForgotten, 2),
        NOW,
    )
    .unwrap();
    let view = session.view();
    assert_eq!(view.current.unwrap().id, recent.id);
    assert_eq!(view.remaining, 2);
}

#[test]
fn preview_new_reveals_and_advances_without_persistence() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Preview", NOW - 100).unwrap();
    let card = collection
        .create_card(&deck.id, "new", "answer", vec![], NOW - 80)
        .unwrap();
    let revision = collection.sync_revision().unwrap();
    let mut session = StudySession::start(
        &collection,
        StudyRequest::custom(deck.id.clone(), CustomStudyMode::PreviewNew, 1),
        NOW,
    )
    .unwrap();

    let revealed = session.reveal(NOW).unwrap();
    assert!(revealed.preview);
    assert!(revealed.revealed);
    assert!(revealed.next_states.is_none());
    let finished = session.advance_preview(NOW + 1).unwrap();
    assert!(finished.current.is_none());
    assert_eq!((finished.reviewed, finished.remaining), (1, 0));
    assert_eq!(collection.get_card(&card.id).unwrap(), Some(card));
    assert_eq!(collection.sync_revision().unwrap(), revision);
    assert_eq!(
        collection
            .get_daily_stat(&deck.id, &local_day(NOW))
            .unwrap(),
        (0, 0)
    );
}

#[test]
fn a_review_lapse_suspends_a_new_leech_and_does_not_requeue_it() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Leeches", NOW - 100).unwrap();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    leech_threshold: 1,
                    leech_action: rem_core::LeechAction::Suspend,
                    relearn_steps: "1m".into(),
                    ..deck.settings.clone()
                }),
                ..DeckPatch::default()
            },
            NOW - 90,
        )
        .unwrap();
    let card = collection
        .create_card(&deck.id, "hard", "a", vec![], NOW - 80)
        .unwrap();
    set_scheduling(&collection, &card.id, scheduling(2, NOW - 1));
    let mut session =
        StudySession::start(&collection, StudyRequest::deck(deck.id.clone()), NOW).unwrap();
    session.reveal(NOW).unwrap();

    let StudyGradeOutcome::Graded { view } =
        session.grade(&collection, Grade::Again, NOW + 1).unwrap()
    else {
        panic!("the unchanged card should grade successfully");
    };
    assert_eq!(view.notice, Some(rem_core::LeechAction::Suspend));
    assert!(view.current.is_none());
    assert_eq!(
        collection.get_card(&card.id).unwrap().unwrap().tags,
        vec!["leech"]
    );
    assert!(collection.get_card(&card.id).unwrap().unwrap().suspended);
    assert_eq!(collection.list_review_logs(&deck.id).unwrap().len(), 1);
    assert_eq!(
        collection
            .get_daily_stat(&deck.id, &local_day(NOW))
            .unwrap(),
        (0, 1)
    );
}

#[test]
fn relearning_steps_requeue_without_a_daily_counter_or_optimizer_log() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Relearning", NOW - 100).unwrap();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    relearn_steps: "1m 10m".into(),
                    ..deck.settings.clone()
                }),
                ..DeckPatch::default()
            },
            NOW - 90,
        )
        .unwrap();
    let card = collection
        .create_card(&deck.id, "Q", "A", vec![], NOW - 80)
        .unwrap();
    let mut state = scheduling(3, NOW - 1);
    state.reps = 4;
    state.lapses = 1;
    set_scheduling(&collection, &card.id, state);
    let mut session =
        StudySession::start(&collection, StudyRequest::deck(deck.id.clone()), NOW).unwrap();

    let next = session.reveal(NOW).unwrap().next_states.unwrap();
    assert_eq!(
        (next.again.state, next.again.step, next.again.due),
        (3, 0, NOW + 60_000)
    );
    assert_eq!(
        (next.good.state, next.good.step, next.good.due),
        (3, 1, NOW + 600_000)
    );
    let StudyGradeOutcome::Graded { view } =
        session.grade(&collection, Grade::Good, NOW + 1).unwrap()
    else {
        panic!("the unchanged card should grade successfully");
    };
    assert_eq!(view.current.unwrap().id, card.id);
    assert!(collection.list_review_logs(&deck.id).unwrap().is_empty());
    assert_eq!(
        collection
            .get_daily_stat(&deck.id, &local_day(NOW))
            .unwrap(),
        (0, 0)
    );
}

#[test]
fn all_decks_studies_each_decks_capped_queue() {
    let (_temp, collection) = collection();
    let mut expected = Vec::new();
    for name in ["One", "Two"] {
        let deck = collection.create_deck(name, NOW - 100).unwrap();
        collection
            .update_deck(
                &deck.id,
                DeckPatch {
                    settings: Some(DeckSettings {
                        learn_steps: String::new(),
                        new_per_day: 1,
                        ..deck.settings.clone()
                    }),
                    ..DeckPatch::default()
                },
                NOW - 90,
            )
            .unwrap();
        expected.push(
            collection
                .create_card(&deck.id, name, "A", vec![], NOW - 80)
                .unwrap()
                .id,
        );
        collection
            .create_card(&deck.id, "capped", "A", vec![], NOW - 70)
            .unwrap();
    }

    let mut session = StudySession::start(&collection, StudyRequest::all(), NOW).unwrap();
    assert_eq!(session.view().remaining, 2);
    let mut studied = Vec::new();
    while let Some(card) = session.view().current {
        studied.push(card.id);
        session.reveal(NOW).unwrap();
        assert!(matches!(
            session.grade(&collection, Grade::Good, NOW + 1).unwrap(),
            StudyGradeOutcome::Graded { .. }
        ));
    }
    studied.sort();
    expected.sort();
    assert_eq!(studied, expected);
}

#[test]
fn a_tagged_leech_remains_active_for_its_relearning_step() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Tagged", NOW - 100).unwrap();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    leech_threshold: 1,
                    leech_action: rem_core::LeechAction::Tag,
                    relearn_steps: "1m".into(),
                    ..deck.settings.clone()
                }),
                ..DeckPatch::default()
            },
            NOW - 90,
        )
        .unwrap();
    let card = collection
        .create_card(&deck.id, "hard", "A", vec![], NOW - 80)
        .unwrap();
    set_scheduling(&collection, &card.id, scheduling(2, NOW - 1));
    let mut session = StudySession::start(&collection, StudyRequest::deck(deck.id), NOW).unwrap();
    session.reveal(NOW).unwrap();

    let StudyGradeOutcome::Graded { view } =
        session.grade(&collection, Grade::Again, NOW + 1).unwrap()
    else {
        panic!("the unchanged card should grade successfully");
    };
    assert_eq!(view.notice, Some(rem_core::LeechAction::Tag));
    assert_eq!(view.current.unwrap().id, card.id);
    assert!(!collection.get_card(&card.id).unwrap().unwrap().suspended);
}

#[test]
fn a_deleted_session_card_is_reported_as_a_conflict() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Deleted", NOW - 100).unwrap();
    let card = collection
        .create_card(&deck.id, "Q", "A", vec![], NOW - 80)
        .unwrap();
    let mut session =
        StudySession::start(&collection, StudyRequest::deck(deck.id.clone()), NOW).unwrap();
    session.reveal(NOW).unwrap();
    collection.delete_card(&card.id, NOW + 1).unwrap();

    assert!(matches!(
        session.grade(&collection, Grade::Good, NOW + 2).unwrap(),
        StudyGradeOutcome::Conflict { card_id, .. } if card_id == card.id
    ));
    assert!(collection.list_review_logs(&deck.id).unwrap().is_empty());
    assert_eq!(
        collection
            .get_daily_stat(&deck.id, &local_day(NOW))
            .unwrap(),
        (0, 0)
    );
}

#[test]
fn a_second_session_cannot_grade_a_stale_card() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Concurrency", NOW - 100).unwrap();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    learn_steps: String::new(),
                    ..deck.settings.clone()
                }),
                ..DeckPatch::default()
            },
            NOW - 90,
        )
        .unwrap();
    let card = collection
        .create_card(&deck.id, "Q", "A", vec![], NOW - 80)
        .unwrap();
    let request = StudyRequest::deck(deck.id.clone());
    let mut first = StudySession::start(&collection, request.clone(), NOW).unwrap();
    let mut second = StudySession::start(&collection, request, NOW).unwrap();
    first.reveal(NOW).unwrap();
    second.reveal(NOW).unwrap();

    assert!(matches!(
        first.grade(&collection, Grade::Good, NOW + 1).unwrap(),
        StudyGradeOutcome::Graded { .. }
    ));
    let StudyGradeOutcome::Conflict { card_id, view } =
        second.grade(&collection, Grade::Good, NOW + 2).unwrap()
    else {
        panic!("the second grade must report a stale-card conflict");
    };
    assert_eq!(card_id, card.id);
    assert!(view.current.is_none());
    assert_eq!((view.reviewed, view.remaining), (0, 0));
    assert_eq!(collection.list_review_logs(&deck.id).unwrap().len(), 1);
    assert_eq!(
        collection
            .get_daily_stat(&deck.id, &local_day(NOW))
            .unwrap(),
        (1, 0)
    );
}

#[test]
fn undo_last_grade_removes_review_log_decrements_daily_stats_and_restores_leech_state() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Undo", NOW - 100).unwrap();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    learn_steps: String::new(),
                    relearn_steps: String::new(),
                    leech_threshold: 1,
                    leech_action: rem_core::LeechAction::Suspend,
                    ..deck.settings.clone()
                }),
                ..DeckPatch::default()
            },
            NOW - 90,
        )
        .unwrap();

    // 1. New card: grade Good, then undo -> review log removed and new_introduced decremented.
    let new_card = collection
        .create_card(&deck.id, "New Q", "New A", vec![], NOW - 80)
        .unwrap();
    let mut session =
        StudySession::start(&collection, StudyRequest::deck(deck.id.clone()), NOW).unwrap();
    session.reveal(NOW).unwrap();
    assert!(matches!(
        session.grade(&collection, Grade::Good, NOW + 1).unwrap(),
        StudyGradeOutcome::Graded { .. }
    ));
    assert_eq!(collection.list_review_logs(&deck.id).unwrap().len(), 1);
    assert_eq!(
        collection
            .get_daily_stat(&deck.id, &local_day(NOW))
            .unwrap(),
        (1, 0)
    );

    let undone = session.undo_last_grade(&collection, NOW + 2).unwrap();
    assert_eq!(undone.reviewed, 0);
    assert_eq!(undone.current.as_ref().unwrap().id, new_card.id);
    assert_eq!(undone.current.as_ref().unwrap().scheduling.reps, 0);
    assert!(collection.list_review_logs(&deck.id).unwrap().is_empty());
    assert_eq!(
        collection
            .get_daily_stat(&deck.id, &local_day(NOW))
            .unwrap(),
        (0, 0)
    );

    // Re-grading after undo records exactly one review log with the corrected grade.
    session.reveal(NOW + 3).unwrap();
    assert!(matches!(
        session.grade(&collection, Grade::Easy, NOW + 4).unwrap(),
        StudyGradeOutcome::Graded { .. }
    ));
    let logs = collection.list_review_logs(&deck.id).unwrap();
    assert_eq!(logs.len(), 1);
    assert_eq!(logs[0].grade, Grade::Easy);
    assert_eq!(
        collection
            .get_daily_stat(&deck.id, &local_day(NOW))
            .unwrap(),
        (1, 0)
    );

    // 2. Mature review card triggering leech suspend: undo restores tags, suspended, reviews_done, and removes log.
    let review_card = collection
        .create_card(
            &deck.id,
            "Mature Q",
            "Mature A",
            vec!["rust".into()],
            NOW - 70,
        )
        .unwrap();
    set_scheduling(&collection, &review_card.id, scheduling(2, NOW - 1));
    let mut review_session =
        StudySession::start(&collection, StudyRequest::deck(deck.id.clone()), NOW + 10).unwrap();
    review_session.reveal(NOW + 10).unwrap();
    let StudyGradeOutcome::Graded { view } = review_session
        .grade(&collection, Grade::Again, NOW + 11)
        .unwrap()
    else {
        panic!("expected leech grade to succeed");
    };
    assert_eq!(view.notice, Some(rem_core::LeechAction::Suspend));
    let after_leech = collection.get_card(&review_card.id).unwrap().unwrap();
    assert!(after_leech.suspended);
    assert!(after_leech.tags.iter().any(|t| t == "leech"));
    assert_eq!(collection.list_review_logs(&deck.id).unwrap().len(), 2);
    assert_eq!(
        collection
            .get_daily_stat(&deck.id, &local_day(NOW + 11))
            .unwrap(),
        (1, 1)
    );

    let undone_leech = review_session
        .undo_last_grade(&collection, NOW + 12)
        .unwrap();
    assert_eq!(undone_leech.notice, None);
    let restored = collection.get_card(&review_card.id).unwrap().unwrap();
    assert!(!restored.suspended);
    assert_eq!(restored.tags, vec!["rust"]);
    assert_eq!(restored.last_again_at, None);
    assert_eq!(collection.list_review_logs(&deck.id).unwrap().len(), 1);
    assert_eq!(
        collection
            .get_daily_stat(&deck.id, &local_day(NOW + 11))
            .unwrap(),
        (1, 0)
    );
}

#[test]
fn grading_and_undo_update_preexisting_uuid_keyed_daily_stats_row_without_unique_conflict() {
    let temp = tempdir().unwrap();
    let db_path = temp.path().join("collection.sqlite3");
    let collection = Collection::open(&db_path).unwrap();
    let deck = collection
        .create_deck("Medicine::Cardiology", NOW - 100)
        .unwrap();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    learn_steps: String::new(),
                    relearn_steps: String::new(),
                    ..deck.settings.clone()
                }),
                ..DeckPatch::default()
            },
            NOW - 90,
        )
        .unwrap();

    let new_card_1 = collection
        .create_card(
            &deck.id,
            "Frank-Starling Law?",
            "SV increases with preload",
            vec![],
            NOW - 80,
        )
        .unwrap();
    let new_card_2 = collection
        .create_card(&deck.id, "SA node rate?", "60-100 bpm", vec![], NOW - 70)
        .unwrap();
    let review_card_1 = collection
        .create_card(
            &deck.id,
            "AV node delay?",
            "Allows ventricular filling",
            vec![],
            NOW - 60,
        )
        .unwrap();
    let review_card_2 = collection
        .create_card(
            &deck.id,
            "Purkinje fibers?",
            "Fastest conduction",
            vec![],
            NOW - 50,
        )
        .unwrap();
    set_scheduling(&collection, &review_card_1.id, scheduling(2, NOW - 10));
    set_scheduling(&collection, &review_card_2.id, scheduling(2, NOW - 5));

    // Pre-populate daily_stats with a UUID primary key (not "{deck_id}:{day}")
    // matching seeded/migrated/external collections.
    let today = local_day(NOW);
    {
        let conn = rusqlite::Connection::open(&db_path).unwrap();
        conn.execute(
            "INSERT INTO daily_stats(id, deck_id, day, new_introduced, reviews_done)
             VALUES (?1, ?2, ?3, 2, 2)",
            rusqlite::params!["121bd9e6-283f-4359-85c7-3b6d5fc666f1", &deck.id, &today],
        )
        .unwrap();
    }

    let mut session =
        StudySession::start(&collection, StudyRequest::deck(deck.id.clone()), NOW).unwrap();
    let mut graded_ids = Vec::new();
    for step in 0..4 {
        let now = NOW + step * 10;
        let view = session.reveal(now).unwrap();
        graded_ids.push(view.current.as_ref().unwrap().id.clone());
        let outcome = session.grade(&collection, Grade::Good, now + 1).unwrap();
        assert!(matches!(outcome, StudyGradeOutcome::Graded { .. }));
    }

    assert_eq!(graded_ids.len(), 4);
    assert!(graded_ids.contains(&new_card_1.id));
    assert!(graded_ids.contains(&new_card_2.id));
    assert!(graded_ids.contains(&review_card_1.id));
    assert!(graded_ids.contains(&review_card_2.id));
    assert_eq!(collection.get_daily_stat(&deck.id, &today).unwrap(), (4, 4));

    // Undoing the last graded card must decrement the same UUID-keyed row.
    let last_id = graded_ids.last().unwrap();
    let last_was_new = last_id == &new_card_1.id || last_id == &new_card_2.id;
    let undone = session.undo_last_grade(&collection, NOW + 100).unwrap();
    assert_eq!(undone.reviewed, 3);
    assert_eq!(
        collection.get_daily_stat(&deck.id, &today).unwrap(),
        if last_was_new { (3, 4) } else { (4, 3) }
    );
}

#[test]
fn compute_stats_handles_extreme_timestamps_without_panicking() {
    let (_temp, collection) = collection();

    let near_min_ms: i64 = -8_334_599_425_581_210;
    let underflow = collection.compute_stats(None, 365, near_min_ms);
    assert!(
        matches!(underflow, Err(rem_core::CollectionError::InvalidInput(_))),
        "expected InvalidInput on NaiveDate underflow, got {underflow:?}"
    );

    let near_max_ms: i64 = 8_210_266_362_400_816;
    let overflow = collection.compute_stats(None, 1, near_max_ms);
    assert!(
        matches!(overflow, Err(rem_core::CollectionError::InvalidInput(_))),
        "expected InvalidInput on NaiveDate overflow, got {overflow:?}"
    );

    // `compute_today_summary` (and `compute_streak`) must also never panic near NaiveDate::MIN.
    let summary_min = collection.compute_today_summary(near_min_ms);
    assert!(
        summary_min.is_ok()
            || matches!(summary_min, Err(rem_core::CollectionError::InvalidInput(_))),
        "unexpected error near NaiveDate::MIN: {summary_min:?}"
    );
}

#[test]
fn reload_current_skips_deleted_and_suspended_queued_cards_and_refreshes_siblings() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Reload", NOW - 100).unwrap();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    bury_related: false,
                    learn_steps: String::new(),
                    ..deck.settings.clone()
                }),
                ..DeckPatch::default()
            },
            NOW - 95,
        )
        .unwrap();

    // Case 1: current and next queued card are both externally deleted.
    let card_a = collection
        .create_card(&deck.id, "Q1", "A1", vec![], NOW - 90)
        .unwrap();
    let card_b = collection
        .create_card(&deck.id, "Q2", "A2", vec![], NOW - 89)
        .unwrap();
    let mut session =
        StudySession::start(&collection, StudyRequest::deck(deck.id.clone()), NOW).unwrap();
    assert_eq!(session.view().current.as_ref().unwrap().id, card_a.id);
    collection.delete_card(&card_a.id, NOW + 1).unwrap();
    collection.delete_card(&card_b.id, NOW + 2).unwrap();
    let view = session.reload_current(&collection, NOW + 3).unwrap();
    assert!(view.current.is_none());
    assert_eq!(view.remaining, 0);

    // Case 2: current is deleted, next queued card is externally suspended, third card is live.
    let card_c = collection
        .create_card(&deck.id, "Q3", "A3", vec![], NOW - 80)
        .unwrap();
    let card_d = collection
        .create_card(&deck.id, "Q4", "A4", vec![], NOW - 79)
        .unwrap();
    let card_e = collection
        .create_card(&deck.id, "Q5", "A5", vec![], NOW - 78)
        .unwrap();
    let mut session =
        StudySession::start(&collection, StudyRequest::deck(deck.id.clone()), NOW + 10).unwrap();
    assert_eq!(session.view().current.as_ref().unwrap().id, card_c.id);
    collection.delete_card(&card_c.id, NOW + 11).unwrap();
    collection
        .update_card(
            &card_d.id,
            CardPatch {
                suspended: Some(true),
                ..CardPatch::default()
            },
            NOW + 12,
        )
        .unwrap();
    let view = session.reload_current(&collection, NOW + 13).unwrap();
    assert_eq!(view.current.as_ref().unwrap().id, card_e.id);
    assert_eq!(view.remaining, 1);

    // Case 3: suspending or deleting current cloze card via `update_cloze_note` still refreshes
    // remaining queued siblings even when an unrelated card is promoted to current first.
    let cloze_deck = collection.create_deck("ClozeReload", NOW - 100).unwrap();
    collection
        .update_deck(
            &cloze_deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    bury_related: false,
                    learn_steps: String::new(),
                    ..cloze_deck.settings.clone()
                }),
                ..DeckPatch::default()
            },
            NOW - 95,
        )
        .unwrap();
    let clozes = collection
        .create_card_or_cloze(
            &cloze_deck.id,
            "{{c1::Alpha}} and {{c2::Beta}}",
            "Before",
            vec![],
            NOW - 70,
        )
        .unwrap();
    let unrelated = collection
        .create_card(&cloze_deck.id, "Middle", "Ans", vec![], NOW - 60)
        .unwrap();
    // Put c1 as Learning (first, reps=1 -> suspended on cloze removal), unrelated as Review
    // (second), c2 as New (third).
    set_scheduling(&collection, &clozes[0].id, scheduling(1, NOW - 20));
    set_scheduling(&collection, &unrelated.id, scheduling(2, NOW - 10));

    let mut cloze_session = StudySession::start(
        &collection,
        StudyRequest::deck(cloze_deck.id.clone()),
        NOW + 20,
    )
    .unwrap();
    assert_eq!(
        cloze_session.view().current.as_ref().unwrap().id,
        clozes[0].id
    );
    // Remove c1 (suspends reviewed c1) and update c2's content/revision in one `update_cloze_note` call.
    collection
        .update_cloze_note(
            &clozes[1].id,
            "Plain Alpha and {{c2::Beta Updated}}",
            "After",
            vec![],
            NOW + 21,
        )
        .unwrap();
    assert!(
        collection
            .get_card(&clozes[0].id)
            .unwrap()
            .unwrap()
            .suspended
    );

    let reloaded = cloze_session.reload_current(&collection, NOW + 22).unwrap();
    assert_eq!(reloaded.current.as_ref().unwrap().id, unrelated.id);

    // Grade unrelated -> next current is c2, which must have refreshed content & revision.
    cloze_session.reveal(NOW + 23).unwrap();
    let StudyGradeOutcome::Graded { view } = cloze_session
        .grade(&collection, Grade::Good, NOW + 24)
        .unwrap()
    else {
        panic!("expected unrelated card to grade cleanly");
    };
    let c2 = view.current.as_ref().unwrap();
    assert_eq!(c2.id, clozes[1].id);
    assert_eq!(c2.back, "After");
    cloze_session.reveal(NOW + 25).unwrap();
    assert!(matches!(
        cloze_session
            .grade(&collection, Grade::Good, NOW + 26)
            .unwrap(),
        StudyGradeOutcome::Graded { .. }
    ));

    // Case 4: unreviewed cloze deletion via `update_cloze_note` deletes current and still refreshes
    // remaining queued siblings.
    let del_deck = collection
        .create_deck("ClozeDeleteReload", NOW - 100)
        .unwrap();
    collection
        .update_deck(
            &del_deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    bury_related: false,
                    learn_steps: String::new(),
                    ..del_deck.settings.clone()
                }),
                ..DeckPatch::default()
            },
            NOW - 95,
        )
        .unwrap();
    let unreviewed = collection
        .create_card_or_cloze(
            &del_deck.id,
            "{{c1::One}} and {{c2::Two}}",
            "Initial",
            vec![],
            NOW - 70,
        )
        .unwrap();
    let mut del_session =
        StudySession::start(&collection, StudyRequest::deck(del_deck.id), NOW + 30).unwrap();
    assert_eq!(
        del_session.view().current.as_ref().unwrap().id,
        unreviewed[0].id
    );
    collection
        .update_cloze_note(
            &unreviewed[1].id,
            "Plain One and {{c2::Two Edited}}",
            "Edited",
            vec![],
            NOW + 31,
        )
        .unwrap();
    assert!(collection.get_card(&unreviewed[0].id).unwrap().is_none());

    let del_reloaded = del_session.reload_current(&collection, NOW + 32).unwrap();
    let promoted = del_reloaded.current.as_ref().unwrap();
    assert_eq!(promoted.id, unreviewed[1].id);
    assert_eq!(promoted.back, "Edited");
    del_session.reveal(NOW + 33).unwrap();
    assert!(matches!(
        del_session
            .grade(&collection, Grade::Good, NOW + 34)
            .unwrap(),
        StudyGradeOutcome::Graded { .. }
    ));
}

#[test]
fn reveal_before_midnight_grade_after_midnight_keeps_sibling_buried() {
    let day2_midnight_ms = Local
        .from_local_datetime(
            &chrono::NaiveDate::from_ymd_opt(2025, 10, 15)
                .unwrap()
                .and_hms_opt(0, 0, 0)
                .unwrap(),
        )
        .earliest()
        .unwrap()
        .timestamp_millis();
    let t_create = day2_midnight_ms - 86_400_000;
    let t_reveal = day2_midnight_ms - 1_000;
    let t_grade = day2_midnight_ms + 1_000;
    let t_check = day2_midnight_ms + 2_000;

    let (_temp, collection) = collection();
    let deck = collection.create_deck("ClozeMidnight", t_create).unwrap();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    learn_steps: "30m".into(),
                    bury_related: true,
                    ..DeckSettings::default()
                }),
                ..DeckPatch::default()
            },
            t_create,
        )
        .unwrap();
    collection
        .create_card_or_cloze(&deck.id, "{{c1::alpha}} {{c2::beta}}", "", vec![], t_create)
        .unwrap();

    let mut session =
        StudySession::start(&collection, StudyRequest::deck(deck.id.clone()), t_reveal).unwrap();
    session.reveal(t_reveal).unwrap();
    let StudyGradeOutcome::Graded { view } =
        session.grade(&collection, Grade::Hard, t_grade).unwrap()
    else {
        panic!("expected learning-step grade to succeed");
    };
    assert_eq!(view.remaining, 0);

    // 1 second later on the same Day 2: sibling c2 must remain buried in both new sessions and summary.
    let fresh =
        StudySession::start(&collection, StudyRequest::deck(deck.id.clone()), t_check).unwrap();
    let summary = collection.compute_today_summary(t_check).unwrap();
    assert_eq!((fresh.view().remaining, summary.total_due), (0, 0));
}
