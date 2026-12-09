use std::collections::HashSet;

use proptest::prelude::*;
use rem_core::{
    CardProvenance, DeckSettings, FsrsState, Grade, Hlc, OutboxOp, SnapshotReducer, SyncOp,
};
use rem_sync::coalesce_outbox_batch;

fn make_hlc(ms: u64) -> String {
    Hlc::new(ms, 0, "dev00001").unwrap().to_string()
}

fn deck_for_card(card: usize) -> usize {
    card % 3
}

fn deck_color(idx: u8) -> String {
    const COLORS: [&str; 4] = ["#7e6cff", "#e05a47", "#2ea043", "#d29922"];
    COLORS[(idx as usize) % COLORS.len()].to_owned()
}

fn deck_settings(ver: u8) -> DeckSettings {
    match ver % 4 {
        0 => DeckSettings::default(),
        1 => DeckSettings {
            new_per_day: 35,
            max_reviews: 200,
            learn_steps: "1m 5m 15m".into(),
            bury_related: false,
            show_timer: true,
            desired_retention: 0.85,
            ..DeckSettings::default()
        },
        2 => DeckSettings {
            new_per_day: 10,
            max_reviews: 500,
            leech_threshold: 4,
            minimum_interval: 2,
            desired_retention: 0.93,
            ..DeckSettings::default()
        },
        _ => DeckSettings {
            new_per_day: 50,
            relearn_steps: "5m 20m".into(),
            show_timer: true,
            desired_retention: 0.88,
            ..DeckSettings::default()
        },
    }
}

#[derive(Debug, Clone)]
enum HlcStep {
    Advance(u64),
    Equal,
    StepBack(u64),
}

#[derive(Debug, Clone)]
enum Action {
    DeckUpsert {
        deck: usize,
        name_ver: u8,
        color_idx: u8,
        icon_mode: u8,
        settings_ver: u8,
    },
    DeckDelete {
        deck: usize,
    },
    CardCreate {
        card: usize,
        ver: u8,
    },
    CardContentPatch {
        card: usize,
        ver: u8,
        meta_mode: u8,
    },
    CardSuspendPatch {
        card: usize,
        suspended: bool,
    },
    CardReviewLearning {
        card: usize,
        reps: u32,
        leech_tag: bool,
        leech_suspend: bool,
    },
    CardReviewLogged {
        card: usize,
        reps: u32,
        grade: Grade,
        log_idx: u8,
        leech_tag: bool,
        leech_suspend: bool,
    },
    CardReviewUndo {
        card: usize,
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

fn arb_hlc_step() -> impl Strategy<Value = HlcStep> {
    prop_oneof![
        5 => (1u64..=3).prop_map(HlcStep::Advance),
        2 => Just(HlcStep::Equal),
        2 => (1u64..=8).prop_map(HlcStep::StepBack),
    ]
}

fn arb_learning_leech_flags() -> impl Strategy<Value = (bool, bool)> {
    // ~80% non-leech so learning_review_idx folding and invalidation are heavily stressed.
    prop_oneof![
        16 => Just((false, false)),
        2 => Just((true, false)),
        1 => Just((false, true)),
        1 => Just((true, true)),
    ]
}

fn arb_action() -> impl Strategy<Value = Action> {
    prop_oneof![
        3 => (0usize..3, 0u8..5, 0u8..4, 0u8..4, 0u8..4).prop_map(
            |(deck, name_ver, color_idx, icon_mode, settings_ver)| Action::DeckUpsert {
                deck,
                name_ver,
                color_idx,
                icon_mode,
                settings_ver,
            },
        ),
        1 => (0usize..3).prop_map(|deck| Action::DeckDelete { deck }),
        4 => (0usize..4, 0u8..4).prop_map(|(card, ver)| Action::CardCreate { card, ver }),
        4 => (0usize..4, 0u8..8, 0u8..4).prop_map(|(card, ver, meta_mode)| {
            Action::CardContentPatch {
                card,
                ver,
                meta_mode,
            }
        }),
        3 => (0usize..4, any::<bool>())
            .prop_map(|(card, suspended)| Action::CardSuspendPatch { card, suspended }),
        5 => (0usize..4, 1u32..10, arb_learning_leech_flags()).prop_map(
            |(card, reps, (leech_tag, leech_suspend))| Action::CardReviewLearning {
                card,
                reps,
                leech_tag,
                leech_suspend,
            },
        ),
        3 => (
            0usize..4,
            1u32..10,
            arb_grade(),
            0u8..6,
            any::<bool>(),
            any::<bool>(),
        )
            .prop_map(
                |(card, reps, grade, log_idx, leech_tag, leech_suspend)| Action::CardReviewLogged {
                    card,
                    reps,
                    grade,
                    log_idx,
                    leech_tag,
                    leech_suspend,
                },
            ),
        2 => (
            0usize..4,
            any::<bool>(),
            prop::option::of(any::<bool>()),
            prop::option::of(0u8..6),
        )
            .prop_map(
                |(card, remove_leech, restore_suspended, removed_log)| Action::CardReviewUndo {
                    card,
                    remove_leech,
                    restore_suspended,
                    removed_log,
                },
            ),
        1 => (0usize..4).prop_map(|card| Action::CardDelete { card }),
    ]
}

fn build_outbox(deck_created_at: [i64; 3], steps: Vec<(Action, HlcStep)>) -> Vec<OutboxOp> {
    let mut cursor_ms: u64 = 1_700_000_000_020;
    steps
        .into_iter()
        .enumerate()
        .map(|(i, (action, hlc_step))| {
            let seq = (i + 1) as i64;
            let op_id = format!("op-{seq}");
            let hlc_ms = match hlc_step {
                HlcStep::Advance(delta) => {
                    cursor_ms += delta;
                    cursor_ms
                }
                HlcStep::Equal => cursor_ms,
                HlcStep::StepBack(delta) => cursor_ms.saturating_sub(delta),
            };
            let hlc = make_hlc(hlc_ms);
            let ts = 1_700_000_000_000 + seq;
            let payload = match action {
                Action::DeckUpsert {
                    deck,
                    name_ver,
                    color_idx,
                    icon_mode,
                    settings_ver,
                } => SyncOp::DeckUpsert {
                    id: format!("d{deck}"),
                    name: format!("Deck {deck} v{name_ver}"),
                    color: deck_color(color_idx),
                    icon: match icon_mode % 4 {
                        0 => None,
                        1 => Some(None),
                        2 => Some(Some("🦀".into())),
                        _ => Some(Some("🔥".into())),
                    },
                    settings: deck_settings(settings_ver),
                    created_at: deck_created_at[deck],
                    hlc,
                },
                Action::DeckDelete { deck } => SyncOp::DeckDelete {
                    id: format!("d{deck}"),
                    hlc,
                },
                Action::CardCreate { card, ver } => SyncOp::CardCreate {
                    id: format!("c{card}"),
                    deck_id: format!("d{}", deck_for_card(card)),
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
                Action::CardContentPatch {
                    card,
                    ver,
                    meta_mode,
                } => SyncOp::CardContentPatch {
                    id: format!("c{card}"),
                    front: format!("Q{card}-edit-{ver}"),
                    back: format!("A{card}-edit-{ver}"),
                    tags: vec![format!("tag{ver}")],
                    sibling_group_id: match meta_mode % 4 {
                        0 => None,
                        1 => Some(None),
                        2 => Some(Some(format!("grp-{card}"))),
                        _ => Some(Some(format!("grp-alt-{card}"))),
                    },
                    cloze_index: match meta_mode % 4 {
                        0 => None,
                        1 => Some(None),
                        2 => Some(Some(1)),
                        _ => Some(Some(2)),
                    },
                    hlc,
                },
                Action::CardSuspendPatch { card, suspended } => SyncOp::CardSuspendPatch {
                    id: format!("c{card}"),
                    suspended,
                    hlc,
                },
                Action::CardReviewLearning {
                    card,
                    reps,
                    leech_tag,
                    leech_suspend,
                } => SyncOp::CardReview {
                    card_id: format!("c{card}"),
                    deck_id: format!("d{}", deck_for_card(card)),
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
                    reps,
                    grade,
                    log_idx,
                    leech_tag,
                    leech_suspend,
                } => SyncOp::CardReview {
                    card_id: format!("c{card}"),
                    deck_id: format!("d{}", deck_for_card(card)),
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
                    remove_leech,
                    restore_suspended,
                    removed_log,
                } => SyncOp::CardReviewUndo {
                    card_id: format!("c{card}"),
                    deck_id: format!("d{}", deck_for_card(card)),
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

fn reduce_ops<'a>(ops: impl IntoIterator<Item = &'a SyncOp>) -> rem_core::CompactedSnapshot {
    let mut reducer = SnapshotReducer::new();
    for op in ops {
        reducer.apply_op(None, op).unwrap();
    }
    reducer.finish()
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(256))]

    #[test]
    fn coalescing_preserves_exact_reduced_snapshot_and_ack_bijection(
        deck_created_at in proptest::array::uniform3(1_699_999_999_980i64..=1_700_000_000_060i64),
        steps in prop::collection::vec((arb_action(), arb_hlc_step()), 1..=50),
    ) {
        let pending = build_outbox(deck_created_at, steps);
        let raw_ids: Vec<String> = pending.iter().map(|o| o.op_id.clone()).collect();
        let raw_snap = reduce_ops(pending.iter().map(|o| &o.payload));

        let batch = coalesce_outbox_batch(pending);
        prop_assert_eq!(batch.raw_count, raw_ids.len());
        prop_assert!(batch.ops.len() <= raw_ids.len());
        prop_assert_eq!(batch.ack_map.len(), batch.ops.len());

        let coalesced_snap = reduce_ops(batch.ops.iter().map(|w| &w.payload));

        // Coalescing only drops an earlier op when a surviving later op has a strictly greater HLC,
        // so the full CompactedSnapshot — including max_hlc — must match identically even under
        // non-monotonic and equal HLC streams.
        prop_assert_eq!(coalesced_snap, raw_snap);

        // Strong ack partition invariant: every wire op_id is a key in ack_map containing itself,
        // per-wire-ID expanded sets are pairwise disjoint, and their union equals raw_ids.
        let mut seen_union: HashSet<&str> = HashSet::with_capacity(raw_ids.len());
        for wire in &batch.ops {
            let mapped = batch
                .ack_map
                .get(&wire.op_id)
                .expect("every wire op_id must exist in ack_map");
            prop_assert!(
                mapped.contains(&wire.op_id),
                "ack_map entry for wire op must contain itself"
            );
            let single_expanded = batch.expand_acked_ids(std::slice::from_ref(&wire.op_id));
            prop_assert_eq!(&single_expanded, mapped);
            for local_id in mapped {
                prop_assert!(
                    seen_union.insert(local_id.as_str()),
                    "local op_id {} appeared in multiple wire ack_map entries",
                    local_id
                );
            }
        }
        let raw_set: HashSet<&str> = raw_ids.iter().map(String::as_str).collect();
        prop_assert_eq!(&seen_union, &raw_set, "union of ack_map entries must equal raw_ids");

        let wire_ids: Vec<String> = batch.ops.iter().map(|o| o.op_id.clone()).collect();
        let all_expanded = batch.expand_acked_ids(&wire_ids);
        let all_set: HashSet<&str> = all_expanded.iter().map(String::as_str).collect();
        prop_assert_eq!(all_expanded.len(), raw_ids.len());
        prop_assert_eq!(&all_set, &raw_set);
    }
}

#[test]
fn coalesce_shrinks_coalescable_batch_and_partial_acks_expand_exact_slices() {
    let steps = vec![
        (
            Action::DeckUpsert {
                deck: 0,
                name_ver: 0,
                color_idx: 0,
                icon_mode: 0,
                settings_ver: 0,
            },
            HlcStep::Advance(1),
        ),
        (Action::CardCreate { card: 0, ver: 0 }, HlcStep::Advance(1)),
        (
            Action::DeckUpsert {
                deck: 0,
                name_ver: 2,
                color_idx: 2,
                icon_mode: 0,
                settings_ver: 2,
            },
            HlcStep::Advance(1),
        ),
        (
            Action::CardContentPatch {
                card: 0,
                ver: 1,
                meta_mode: 1,
            },
            HlcStep::Advance(1),
        ),
        (
            Action::CardContentPatch {
                card: 0,
                ver: 2,
                meta_mode: 1,
            },
            HlcStep::Advance(1),
        ),
        (
            Action::CardSuspendPatch {
                card: 0,
                suspended: true,
            },
            HlcStep::Advance(1),
        ),
        (
            Action::CardSuspendPatch {
                card: 0,
                suspended: false,
            },
            HlcStep::Advance(1),
        ),
        (
            Action::CardReviewLearning {
                card: 0,
                reps: 1,
                leech_tag: false,
                leech_suspend: false,
            },
            HlcStep::Advance(1),
        ),
        (
            Action::CardReviewLearning {
                card: 0,
                reps: 2,
                leech_tag: false,
                leech_suspend: false,
            },
            HlcStep::Advance(1),
        ),
        (
            Action::CardReviewLogged {
                card: 0,
                reps: 3,
                grade: Grade::Good,
                log_idx: 1,
                leech_tag: false,
                leech_suspend: false,
            },
            HlcStep::Advance(1),
        ),
    ];

    let pending = build_outbox([1_700_000_000_000; 3], steps);
    let raw_snap = reduce_ops(pending.iter().map(|o| &o.payload));

    let batch = coalesce_outbox_batch(pending);
    assert_eq!(batch.raw_count, 10);
    // 10 raw ops fold down to 5 wire ops: DeckUpsert(op-3), CardCreate(op-2),
    // CardContentPatch(op-5), CardSuspendPatch(op-7), CardReviewLogged(op-10).
    let wire_ids: Vec<&str> = batch.ops.iter().map(|o| o.op_id.as_str()).collect();
    assert_eq!(wire_ids, vec!["op-3", "op-2", "op-5", "op-7", "op-10"]);
    assert_eq!(reduce_ops(batch.ops.iter().map(|w| &w.payload)), raw_snap);

    // Partial acks expand only the folded local IDs for the acknowledged wire ops.
    assert_eq!(
        batch.expand_acked_ids(&["op-3".into(), "op-10".into()]),
        vec!["op-1", "op-3", "op-8", "op-9", "op-10"]
    );
}

#[test]
fn equal_and_decreasing_hlcs_do_not_fold_and_preserve_snapshot_reducer_semantics() {
    let steps = vec![
        // DeckUpsert equal HLC tie: first write wins in SnapshotReducer, so op-2 must not fold op-1.
        (
            Action::DeckUpsert {
                deck: 0,
                name_ver: 1,
                color_idx: 0,
                icon_mode: 0,
                settings_ver: 0,
            },
            HlcStep::Advance(10),
        ),
        (
            Action::DeckUpsert {
                deck: 0,
                name_ver: 2,
                color_idx: 1,
                icon_mode: 0,
                settings_ver: 1,
            },
            HlcStep::Equal,
        ),
        // Decreasing HLC on DeckUpsert must also not fold.
        (
            Action::DeckUpsert {
                deck: 0,
                name_ver: 3,
                color_idx: 2,
                icon_mode: 0,
                settings_ver: 2,
            },
            HlcStep::StepBack(5),
        ),
        (Action::CardCreate { card: 0, ver: 0 }, HlcStep::Advance(1)),
        // CardContentPatch equal HLC tie
        (
            Action::CardContentPatch {
                card: 0,
                ver: 1,
                meta_mode: 1,
            },
            HlcStep::Advance(5),
        ),
        (
            Action::CardContentPatch {
                card: 0,
                ver: 2,
                meta_mode: 1,
            },
            HlcStep::Equal,
        ),
        // CardSuspendPatch equal HLC tie
        (
            Action::CardSuspendPatch {
                card: 0,
                suspended: true,
            },
            HlcStep::Advance(5),
        ),
        (
            Action::CardSuspendPatch {
                card: 0,
                suspended: false,
            },
            HlcStep::Equal,
        ),
        // Learning CardReview equal HLC tie
        (
            Action::CardReviewLearning {
                card: 0,
                reps: 1,
                leech_tag: false,
                leech_suspend: false,
            },
            HlcStep::Advance(5),
        ),
        (
            Action::CardReviewLearning {
                card: 0,
                reps: 2,
                leech_tag: false,
                leech_suspend: false,
            },
            HlcStep::Equal,
        ),
    ];

    let pending = build_outbox([1_700_000_000_000; 3], steps);
    let raw_snap = reduce_ops(pending.iter().map(|o| &o.payload));

    let batch = coalesce_outbox_batch(pending);
    assert_eq!(batch.ops.len(), batch.raw_count);
    let coalesced_snap = reduce_ops(batch.ops.iter().map(|w| &w.payload));
    assert_eq!(coalesced_snap, raw_snap);

    // Confirm first-write-wins on every equal-HLC tie.
    assert_eq!(coalesced_snap.decks[0].name, "Deck 0 v1");
    assert_eq!(coalesced_snap.cards[0].front, "Q0-edit-1");
    assert!(coalesced_snap.cards[0].suspended);
    assert_eq!(coalesced_snap.cards[0].scheduling.reps, 1);
}

#[test]
fn expand_acked_ids_passes_through_unknown_ids_and_deduplicates() {
    let batch = coalesce_outbox_batch(vec![]);
    let expanded = batch.expand_acked_ids(&["ext-1".into(), "ext-1".into(), "ext-2".into()]);
    assert_eq!(expanded, vec!["ext-1".to_owned(), "ext-2".to_owned()]);
}

#[test]
fn coalesce_deck_upsert_does_not_promote_icon_over_intervening_peer_op() {
    let peer_clear = SyncOp::DeckUpsert {
        id: "d0".into(),
        name: "Deck".into(),
        color: "#111111".into(),
        icon: Some(None),
        settings: DeckSettings::default(),
        created_at: 1_760_000_000_000,
        hlc: "1760000000002-0000-dev00002".into(),
    };
    let pending = vec![
        OutboxOp {
            id: 1,
            op_id: "outbox-1".into(),
            payload: SyncOp::DeckUpsert {
                id: "d0".into(),
                name: "Deck".into(),
                color: "#2ec4b6".into(),
                icon: Some(Some("🦀".into())),
                settings: DeckSettings::default(),
                created_at: 1_760_000_000_000,
                hlc: "1760000000000-0000-dev00001".into(),
            },
            created_at: 1_760_000_000_010,
        },
        OutboxOp {
            id: 2,
            op_id: "outbox-2".into(),
            payload: SyncOp::DeckUpsert {
                id: "d0".into(),
                name: "Deck".into(),
                color: "#f59e0b".into(),
                icon: None,
                settings: DeckSettings::default(),
                created_at: 1_760_000_000_000,
                hlc: "1760000000114-0000-a1b2c3d4".into(),
            },
            created_at: 1_760_000_000_020,
        },
    ];

    let batch = coalesce_outbox_batch(pending.clone());
    assert_eq!(batch.ops.len(), 2);

    let mut raw_reducer = SnapshotReducer::default();
    raw_reducer.apply_op(None, &peer_clear).unwrap();
    for op in &pending {
        raw_reducer.apply_op(None, &op.payload).unwrap();
    }
    let raw_snap = raw_reducer.finish();

    let mut coalesced_reducer = SnapshotReducer::default();
    coalesced_reducer.apply_op(None, &peer_clear).unwrap();
    for op in &batch.ops {
        coalesced_reducer.apply_op(None, &op.payload).unwrap();
    }
    let coalesced_snap = coalesced_reducer.finish();

    assert_eq!(coalesced_snap, raw_snap);
    assert_eq!(coalesced_snap.decks[0].icon, None);
}

#[test]
fn coalesce_deck_upsert_non_monotonic_single_batch_preserves_higher_hlc_slot() {
    let pending = vec![
        OutboxOp {
            id: 1,
            op_id: "op-1".into(),
            payload: SyncOp::DeckUpsert {
                id: "d0".into(),
                name: "Deck".into(),
                color: "#111111".into(),
                icon: Some(Some("🦀".into())),
                settings: DeckSettings::default(),
                created_at: 1_760_000_000_000,
                hlc: "1760000002000-0000-dev00001".into(),
            },
            created_at: 1_760_000_000_010,
        },
        OutboxOp {
            id: 2,
            op_id: "op-2".into(),
            payload: SyncOp::DeckUpsert {
                id: "d0".into(),
                name: "Deck".into(),
                color: "#222222".into(),
                icon: Some(Some("🔥".into())),
                settings: DeckSettings::default(),
                created_at: 1_760_000_000_000,
                hlc: "1760000001500-0000-dev00002".into(),
            },
            created_at: 1_760_000_000_020,
        },
        OutboxOp {
            id: 3,
            op_id: "op-3".into(),
            payload: SyncOp::DeckUpsert {
                id: "d0".into(),
                name: "Deck".into(),
                color: "#333333".into(),
                icon: None,
                settings: DeckSettings::default(),
                created_at: 1_760_000_000_000,
                hlc: "1760000002500-0000-dev00001".into(),
            },
            created_at: 1_760_000_000_030,
        },
    ];

    let batch = coalesce_outbox_batch(pending.clone());
    assert_eq!(
        reduce_ops(batch.ops.iter().map(|o| &o.payload)),
        reduce_ops(pending.iter().map(|o| &o.payload))
    );
}

#[test]
fn coalesce_card_content_patch_guards_tristate_fields_and_non_monotonic_hlc() {
    let base_ops = [
        SyncOp::DeckUpsert {
            id: "d0".into(),
            name: "Deck".into(),
            color: "#111111".into(),
            icon: Some(None),
            settings: DeckSettings::default(),
            created_at: 1_760_000_000_000,
            hlc: "1760000000000-0000-dev00001".into(),
        },
        SyncOp::CardCreate {
            id: "c0".into(),
            deck_id: "d0".into(),
            front: "{{c1::One}}".into(),
            back: "A".into(),
            tags: vec![],
            created_at: 1_760_000_000_001,
            initial_due: 1_760_000_000_001,
            provenance: CardProvenance::default(),
            sibling_group_id: Some("grp-1".into()),
            cloze_index: Some(1),
            hlc: "1760000000001-0000-dev00001".into(),
        },
    ];

    // Explicit clear followed by legacy omitted patch must NOT fold (otherwise the clear is lost).
    let pending = vec![
        OutboxOp {
            id: 1,
            op_id: "p-clear".into(),
            payload: SyncOp::CardContentPatch {
                id: "c0".into(),
                front: "Plain".into(),
                back: "A".into(),
                tags: vec![],
                sibling_group_id: Some(None),
                cloze_index: Some(None),
                hlc: "1760000001000-0000-dev00001".into(),
            },
            created_at: 1_760_000_001_000,
        },
        OutboxOp {
            id: 2,
            op_id: "p-omit".into(),
            payload: SyncOp::CardContentPatch {
                id: "c0".into(),
                front: "Plain v2".into(),
                back: "A".into(),
                tags: vec![],
                sibling_group_id: None,
                cloze_index: None,
                hlc: "1760000002000-0000-dev00001".into(),
            },
            created_at: 1_760_000_002_000,
        },
    ];

    let batch = coalesce_outbox_batch(pending.clone());
    assert_eq!(batch.ops.len(), 2);

    let raw_snap = reduce_ops(base_ops.iter().chain(pending.iter().map(|o| &o.payload)));
    let coal_snap = reduce_ops(base_ops.iter().chain(batch.ops.iter().map(|o| &o.payload)));
    assert_eq!(coal_snap, raw_snap);
    assert_eq!(coal_snap.cards[0].sibling_group_id, None);
    assert_eq!(coal_snap.cards[0].cloze_index, None);
}
