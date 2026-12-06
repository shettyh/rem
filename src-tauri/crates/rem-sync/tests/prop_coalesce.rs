use std::collections::HashSet;

use proptest::prelude::*;
use rem_core::{
    CardProvenance, DeckSettings, FsrsState, Grade, Hlc, OutboxOp, SnapshotReducer, SyncOp,
};
use rem_sync::coalesce_outbox_batch;

fn make_hlc(idx: usize) -> String {
    Hlc::new(1_700_000_000_000 + idx as u64, 0, "dev00001")
        .unwrap()
        .to_string()
}

#[derive(Debug, Clone)]
enum Action {
    DeckUpsert {
        deck: usize,
        name_ver: u8,
    },
    DeckDelete {
        deck: usize,
    },
    CardCreate {
        card: usize,
        deck: usize,
        ver: u8,
    },
    CardContentPatch {
        card: usize,
        ver: u8,
    },
    CardSuspendPatch {
        card: usize,
        suspended: bool,
    },
    CardReviewLearning {
        card: usize,
        deck: usize,
        reps: u32,
        leech_tag: bool,
        leech_suspend: bool,
    },
    CardReviewLogged {
        card: usize,
        deck: usize,
        reps: u32,
        grade: Grade,
        log_idx: u8,
        leech_tag: bool,
        leech_suspend: bool,
    },
    CardReviewUndo {
        card: usize,
        deck: usize,
        remove_leech: bool,
        restore_suspended: Option<bool>,
        removed_log: Option<u8>,
    },
    CardDelete {
        card: usize,
    },
}

fn arb_grade() -> impl Strategy<Value = Grade> {
    prop_oneof![
        Just(Grade::Again),
        Just(Grade::Hard),
        Just(Grade::Good),
        Just(Grade::Easy),
    ]
}

fn arb_action() -> impl Strategy<Value = Action> {
    prop_oneof![
        3 => (0usize..3, 0u8..5).prop_map(|(deck, name_ver)| Action::DeckUpsert { deck, name_ver }),
        1 => (0usize..3).prop_map(|deck| Action::DeckDelete { deck }),
        4 => (0usize..4, 0usize..3, 0u8..4)
            .prop_map(|(card, deck, ver)| Action::CardCreate { card, deck, ver }),
        4 => (0usize..4, 0u8..8).prop_map(|(card, ver)| Action::CardContentPatch { card, ver }),
        3 => (0usize..4, any::<bool>())
            .prop_map(|(card, suspended)| Action::CardSuspendPatch { card, suspended }),
        4 => (0usize..4, 0usize..3, 1u32..10, any::<bool>(), any::<bool>()).prop_map(
            |(card, deck, reps, leech_tag, leech_suspend)| Action::CardReviewLearning {
                card,
                deck,
                reps,
                leech_tag,
                leech_suspend,
            },
        ),
        3 => (
            0usize..4,
            0usize..3,
            1u32..10,
            arb_grade(),
            0u8..6,
            any::<bool>(),
            any::<bool>(),
        )
            .prop_map(
                |(card, deck, reps, grade, log_idx, leech_tag, leech_suspend)| {
                    Action::CardReviewLogged {
                        card,
                        deck,
                        reps,
                        grade,
                        log_idx,
                        leech_tag,
                        leech_suspend,
                    }
                },
            ),
        2 => (
            0usize..4,
            0usize..3,
            any::<bool>(),
            prop::option::of(any::<bool>()),
            prop::option::of(0u8..6),
        )
            .prop_map(
                |(card, deck, remove_leech, restore_suspended, removed_log)| {
                    Action::CardReviewUndo {
                        card,
                        deck,
                        remove_leech,
                        restore_suspended,
                        removed_log,
                    }
                },
            ),
        1 => (0usize..4).prop_map(|card| Action::CardDelete { card }),
    ]
}

fn build_outbox(actions: Vec<Action>) -> Vec<OutboxOp> {
    actions
        .into_iter()
        .enumerate()
        .map(|(i, action)| {
            let seq = (i + 1) as i64;
            let op_id = format!("op-{seq}");
            let hlc = make_hlc(i + 1);
            let ts = 1_700_000_000_000 + seq;
            let payload = match action {
                Action::DeckUpsert { deck, name_ver } => SyncOp::DeckUpsert {
                    id: format!("d{deck}"),
                    name: format!("Deck {deck} v{name_ver}"),
                    color: "#7e6cff".into(),
                    settings: DeckSettings::default(),
                    created_at: 1_700_000_000_000,
                    hlc,
                },
                Action::DeckDelete { deck } => SyncOp::DeckDelete {
                    id: format!("d{deck}"),
                    hlc,
                },
                Action::CardCreate { card, deck, ver } => SyncOp::CardCreate {
                    id: format!("c{card}"),
                    deck_id: format!("d{deck}"),
                    front: format!("Q{card}-{ver}"),
                    back: format!("A{card}-{ver}"),
                    tags: vec![format!("t{ver}")],
                    created_at: ts,
                    initial_due: ts,
                    provenance: CardProvenance::default(),
                    sibling_group_id: None,
                    cloze_index: None,
                    hlc,
                },
                Action::CardContentPatch { card, ver } => SyncOp::CardContentPatch {
                    id: format!("c{card}"),
                    front: format!("Q{card}-edit-{ver}"),
                    back: format!("A{card}-edit-{ver}"),
                    tags: vec![format!("tag{ver}")],
                    hlc,
                },
                Action::CardSuspendPatch { card, suspended } => SyncOp::CardSuspendPatch {
                    id: format!("c{card}"),
                    suspended,
                    hlc,
                },
                Action::CardReviewLearning {
                    card,
                    deck,
                    reps,
                    leech_tag,
                    leech_suspend,
                } => SyncOp::CardReview {
                    card_id: format!("c{card}"),
                    deck_id: format!("d{deck}"),
                    reviewed_at: ts,
                    grade: None,
                    scheduling: FsrsState {
                        reps,
                        state: FsrsState::STATE_LEARNING,
                        stability: reps as f32,
                        difficulty: 5.0,
                        last_review: Some(ts),
                        due: ts + 60_000,
                        ..FsrsState::initial(ts)
                    },
                    last_again_at: None,
                    leech_suspended: leech_suspend,
                    leech_tag_added: leech_tag,
                    review_log_id: None,
                    hlc,
                },
                Action::CardReviewLogged {
                    card,
                    deck,
                    reps,
                    grade,
                    log_idx,
                    leech_tag,
                    leech_suspend,
                } => SyncOp::CardReview {
                    card_id: format!("c{card}"),
                    deck_id: format!("d{deck}"),
                    reviewed_at: ts,
                    grade: Some(grade),
                    scheduling: FsrsState {
                        reps,
                        state: FsrsState::STATE_REVIEW,
                        stability: reps as f32 * 2.0,
                        difficulty: 4.5,
                        last_review: Some(ts),
                        due: ts + 86_400_000,
                        ..FsrsState::initial(ts)
                    },
                    last_again_at: (grade == Grade::Again).then_some(ts),
                    leech_suspended: leech_suspend,
                    leech_tag_added: leech_tag,
                    review_log_id: Some(format!("log-{log_idx}")),
                    hlc,
                },
                Action::CardReviewUndo {
                    card,
                    deck,
                    remove_leech,
                    restore_suspended,
                    removed_log,
                } => SyncOp::CardReviewUndo {
                    card_id: format!("c{card}"),
                    deck_id: format!("d{deck}"),
                    undone_at: ts,
                    scheduling: FsrsState::initial(ts),
                    last_again_at: None,
                    remove_leech_tag: remove_leech,
                    restore_suspended,
                    removed_review_log_id: removed_log.map(|id| format!("log-{id}")),
                    hlc,
                },
                Action::CardDelete { card } => SyncOp::CardDelete {
                    id: format!("c{card}"),
                    hlc,
                },
            };
            OutboxOp {
                id: seq,
                op_id,
                payload,
                created_at: ts,
            }
        })
        .collect()
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(128))]

    #[test]
    fn coalescing_preserves_exact_reduced_snapshot_and_ack_bijection(
        actions in prop::collection::vec(arb_action(), 1..=45)
    ) {
        let pending = build_outbox(actions);
        let raw_ids: Vec<String> = pending.iter().map(|o| o.op_id.clone()).collect();

        // Reduce raw ops without coalescing (ignore snapshot_seq since wire count shrinks)
        let mut raw_reducer = SnapshotReducer::new();
        for op in &pending {
            raw_reducer.apply_op(None, &op.payload).unwrap();
        }
        let raw_snap = raw_reducer.finish();

        let batch = coalesce_outbox_batch(pending);
        prop_assert_eq!(batch.raw_count, raw_ids.len());
        prop_assert!(batch.ops.len() <= raw_ids.len());

        let mut coalesced_reducer = SnapshotReducer::new();
        for wire in &batch.ops {
            coalesced_reducer.apply_op(None, &wire.payload).unwrap();
        }
        let coalesced_snap = coalesced_reducer.finish();

        // Coalescing may drop superseded earlier ops whose HLCs were strictly smaller than a
        // later op on the same entity; compare everything except max_hlc if a dropped op had a
        // smaller HLC (in our strictly increasing HLC stream, max_hlc should also match unless
        // the last op was dropped — which never happens since later ops supersede earlier ones!).
        prop_assert_eq!(coalesced_snap, raw_snap);

        // Ack bijection: expanding all wire op_ids covers every raw op_id exactly once
        let wire_ids: Vec<String> = batch.ops.iter().map(|o| o.op_id.clone()).collect();
        let expanded = batch.expand_acked_ids(&wire_ids);
        let expanded_set: HashSet<&str> = expanded.iter().map(String::as_str).collect();
        let raw_set: HashSet<&str> = raw_ids.iter().map(String::as_str).collect();
        prop_assert_eq!(expanded.len(), expanded_set.len(), "no duplicate expanded acks");
        prop_assert_eq!(expanded_set, raw_set, "every raw op_id must be acked");
    }
}

#[test]
fn expand_acked_ids_passes_through_unknown_ids_and_deduplicates() {
    let batch = coalesce_outbox_batch(vec![]);
    let expanded = batch.expand_acked_ids(&["ext-1".into(), "ext-1".into(), "ext-2".into()]);
    assert_eq!(expanded, vec!["ext-1".to_owned(), "ext-2".to_owned()]);
}
