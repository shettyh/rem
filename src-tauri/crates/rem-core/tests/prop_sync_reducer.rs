// Lives in `rem-core/tests/` (rather than `rem-sync-reduce/tests/`) so `proptest` stays out of
// `rem-sync-reduce`'s Cargo manifest and `sync-server/src/wasm/source-manifest.txt` stays clean.

use std::collections::{BTreeSet, HashMap, HashSet};

use proptest::prelude::*;
use rem_sync_reduce::{
    asset_refs, normalize_deck_name, CardProvenance, CompactedSnapshot, DeckSettings, DraftSource,
    FsrsState, Grade, Hlc, InsertionOrder, LeechAction, SnapshotCard, SnapshotDeck,
    SnapshotReducer, SnapshotReviewLog, SnapshotReviewLogTombstone, SnapshotTombstone, SyncOp,
    TombstoneKind, COMPACTED_SNAPSHOT_SCHEMA_VERSION, MAX_HLC_COUNTER, MAX_HLC_WALL_MS,
    MAX_MAXIMUM_INTERVAL_DAYS, MAX_VALID_TIMESTAMP_MS,
};

const BASE_WALL_MS: u64 = 1_700_000_000_000;

#[derive(Debug, Clone)]
struct CausalStream {
    base: Vec<(u64, SyncOp)>,
    tail: Vec<(u64, SyncOp)>,
}

impl CausalStream {
    fn all_ops(&self) -> Vec<(u64, SyncOp)> {
        self.base.iter().chain(self.tail.iter()).cloned().collect()
    }
}

fn arb_device_id() -> impl Strategy<Value = String> {
    prop::sample::select(vec![
        "dev00001".to_owned(),
        "dev00002".to_owned(),
        "a1b2c3d4".to_owned(),
        "zzzzzzzz".to_owned(),
    ])
}

fn arb_color() -> impl Strategy<Value = String> {
    prop::sample::select(vec![
        "#7e6cff".to_owned(),
        "#e8638c".to_owned(),
        "#2ec4b6".to_owned(),
        "#f59e0b".to_owned(),
    ])
}

fn arb_deck_name() -> impl Strategy<Value = String> {
    prop::sample::select(vec![
        "CS::Rust".to_owned(),
        " Math :: Linear ".to_owned(),
        "Systems".to_owned(),
        "Languages::Japanese".to_owned(),
    ])
}

fn arb_deck_settings() -> impl Strategy<Value = DeckSettings> {
    (
        prop::sample::select(vec![10u32, 20, 40]),
        prop::sample::select(vec![100u32, 500, 9_999]),
        prop::sample::select(vec!["1m 10m", "5m", "1m 5m 15m"]),
        prop::sample::select(vec![InsertionOrder::Sequential, InsertionOrder::Random]),
        prop::sample::select(vec!["10m", "5m 20m"]),
        prop::sample::select(vec![1u32, 2, 7]),
        prop::sample::select(vec![4u32, 8, 12]),
        prop::sample::select(vec![LeechAction::Tag, LeechAction::Suspend]),
        any::<bool>(),
        any::<bool>(),
        prop::sample::select(vec![0.85f64, 0.90, 0.95]),
        prop::sample::select(vec![365u32, 3_650, MAX_MAXIMUM_INTERVAL_DAYS]),
    )
        .prop_map(
            |(
                new_per_day,
                max_reviews,
                learn_steps,
                insertion_order,
                relearn_steps,
                minimum_interval,
                leech_threshold,
                leech_action,
                bury_related,
                show_timer,
                desired_retention,
                maximum_interval,
            )| DeckSettings {
                new_per_day,
                max_reviews,
                learn_steps: learn_steps.to_owned(),
                insertion_order,
                relearn_steps: relearn_steps.to_owned(),
                minimum_interval,
                leech_threshold,
                leech_action,
                bury_related,
                show_timer,
                desired_retention,
                maximum_interval,
                fsrs_weights: None,
            },
        )
}

fn arb_grade() -> impl Strategy<Value = Grade> {
    prop_oneof![
        Just(Grade::Again),
        Just(Grade::Hard),
        Just(Grade::Good),
        Just(Grade::Easy),
    ]
}

fn arb_asset_text() -> impl Strategy<Value = String> {
    let h1 = "a".repeat(64);
    let h2 = "b".repeat(64);
    prop_oneof![
        Just("Plain question".to_owned()),
        Just(format!("With image ![fig](asset:{h1})")),
        Just(format!("Two assets ![x](asset:{h1}) and ![y](asset:{h2})")),
        Just("No asset here asset:short".to_owned()),
    ]
}

fn arb_tags() -> impl Strategy<Value = Vec<String>> {
    prop::collection::vec(
        prop::sample::select(vec![
            "rust".to_owned(),
            " Systems ".to_owned(),
            "leech".to_owned(),
            "CRDT".to_owned(),
            "".to_owned(),
        ]),
        0..=4,
    )
}

fn arb_sibling_group_id() -> impl Strategy<Value = Option<String>> {
    prop_oneof![
        Just(None),
        Just(Some("".to_owned())),
        Just(Some("   ".to_owned())),
        Just(Some("  sg1  ".to_owned())),
        Just(Some("sg2".to_owned())),
    ]
}

fn arb_cloze_index() -> impl Strategy<Value = Option<u32>> {
    prop_oneof![Just(None), Just(Some(0)), Just(Some(1)), Just(Some(2))]
}

fn arb_provenance() -> impl Strategy<Value = CardProvenance> {
    (
        prop::sample::select(vec![
            None,
            Some("   ".to_owned()),
            Some("  why  ".to_owned()),
        ]),
        prop::sample::select(vec![
            vec![],
            vec![DraftSource {
                locator: "  ".to_owned(),
                label: Some("ignored".to_owned()),
            }],
            vec![DraftSource {
                locator: "  src/lib.rs:1  ".to_owned(),
                label: Some("  core  ".to_owned()),
            }],
        ]),
        prop::sample::select(vec![
            None,
            Some("  ".to_owned()),
            Some("  agent  ".to_owned()),
        ]),
    )
        .prop_map(|(rationale, sources, proposed_by)| CardProvenance {
            rationale,
            sources,
            proposed_by,
        })
}

fn arb_fsrs_state(now: i64) -> impl Strategy<Value = FsrsState> {
    (
        0u8..=3u8,
        1u32..=20u32,
        0u32..=5u32,
        1u32..=100u32,
        10u32..=100u32,
    )
        .prop_map(move |(state, reps, lapses, s_tenths, d_tenths)| FsrsState {
            stability: s_tenths as f32 / 10.0,
            stability_fast: Some(s_tenths as f32 / 20.0),
            difficulty: d_tenths as f32 / 10.0,
            reps,
            lapses,
            state,
            step: if state == 1 || state == 3 { 1 } else { 0 },
            last_review: Some(now),
            due: now + 86_400_000,
            ..FsrsState::initial(now)
        })
}

fn make_hlc(wall_ms: u64, counter: u16, dev: &str) -> String {
    Hlc::new(wall_ms, counter, dev)
        .expect("valid hlc")
        .to_string()
}

fn card_owner(card_id: &str) -> &'static str {
    match card_id {
        "c1" | "c2" => "d1",
        "c3" => "d2",
        "c4" => "d3",
        other => panic!("unexpected card id: {other}"),
    }
}

fn deck_created_at(deck_id: &str) -> i64 {
    match deck_id {
        "d1" => BASE_WALL_MS as i64,
        "d2" => BASE_WALL_MS as i64 + 1,
        "d3" => BASE_WALL_MS as i64 + 2,
        other => panic!("unexpected deck id: {other}"),
    }
}

#[derive(Debug, Clone)]
enum TailSpec {
    DeckUpsert {
        deck_id: &'static str,
        name: String,
        color: String,
        settings: DeckSettings,
        wall_offset: u64,
        dev: String,
    },
    CardContentPatch {
        card_id: &'static str,
        front: String,
        back: String,
        tags: Vec<String>,
        wall_offset: u64,
        dev: String,
    },
    CardSuspendPatch {
        card_id: &'static str,
        suspended: bool,
        wall_offset: u64,
        dev: String,
    },
    CardReview {
        card_id: &'static str,
        grade: Option<Grade>,
        scheduling: FsrsState,
        leech_suspended: bool,
        leech_tag_added: bool,
        has_log: bool,
        wall_offset: u64,
        dev: String,
    },
    CardReviewUndo {
        card_id: &'static str,
        scheduling: FsrsState,
        remove_leech_tag: bool,
        restore_suspended: Option<bool>,
        undo_existing_log: bool,
        wall_offset: u64,
        dev: String,
    },
    CardDeleteC3 {
        wall_offset: u64,
        dev: String,
    },
    DeckDeleteD3 {
        wall_offset: u64,
        dev: String,
    },
}

fn arb_tail_spec() -> impl Strategy<Value = TailSpec> {
    let any_deck = prop::sample::select(vec!["d1", "d2", "d3"]);
    let any_card = prop::sample::select(vec!["c1", "c2", "c3", "c4"]);
    let live_card = prop::sample::select(vec!["c1", "c2"]);

    prop_oneof![
        3 => (any_deck, arb_deck_name(), arb_color(), arb_deck_settings(), 0u64..=60, arb_device_id())
            .prop_map(|(deck_id, name, color, settings, wall_offset, dev)| TailSpec::DeckUpsert {
                deck_id,
                name,
                color,
                settings,
                wall_offset,
                dev,
            }),
        4 => (any_card.clone(), arb_asset_text(), arb_asset_text(), arb_tags(), 0u64..=60, arb_device_id())
            .prop_map(|(card_id, front, back, tags, wall_offset, dev)| TailSpec::CardContentPatch {
                card_id,
                front,
                back,
                tags,
                wall_offset,
                dev,
            }),
        3 => (any_card.clone(), any::<bool>(), 0u64..=60, arb_device_id())
            .prop_map(|(card_id, suspended, wall_offset, dev)| TailSpec::CardSuspendPatch {
                card_id,
                suspended,
                wall_offset,
                dev,
            }),
        5 => (
            any_card,
            prop::option::of(arb_grade()),
            0u64..=60,
            any::<bool>(),
            any::<bool>(),
            any::<bool>(),
            arb_device_id(),
        )
            .prop_flat_map(
                |(card_id, grade, wall_offset, leech_suspended, leech_tag_added, has_log, dev)| {
                    let ts = (BASE_WALL_MS + 100 + wall_offset * 10) as i64;
                    arb_fsrs_state(ts).prop_map(move |scheduling| TailSpec::CardReview {
                        card_id,
                        grade,
                        scheduling,
                        leech_suspended,
                        leech_tag_added,
                        has_log,
                        wall_offset,
                        dev: dev.clone(),
                    })
                },
            ),
        // Undos target live cards (c1/c2) so they commute cleanly with optional deletes on c3/d3.
        3 => (
            live_card,
            0u64..=60,
            any::<bool>(),
            prop::option::of(any::<bool>()),
            any::<bool>(),
            arb_device_id(),
        )
            .prop_flat_map(
                |(card_id, wall_offset, remove_leech_tag, restore_suspended, undo_existing_log, dev)| {
                    let ts = (BASE_WALL_MS + 100 + wall_offset * 10) as i64;
                    arb_fsrs_state(ts).prop_map(move |scheduling| TailSpec::CardReviewUndo {
                        card_id,
                        scheduling,
                        remove_leech_tag,
                        restore_suspended,
                        undo_existing_log,
                        wall_offset,
                        dev: dev.clone(),
                    })
                },
            ),
        1 => (0u64..=60, arb_device_id())
            .prop_map(|(wall_offset, dev)| TailSpec::CardDeleteC3 { wall_offset, dev }),
        1 => (0u64..=60, arb_device_id())
            .prop_map(|(wall_offset, dev)| TailSpec::DeckDeleteD3 { wall_offset, dev }),
    ]
}

fn arb_base_deck_params() -> impl Strategy<Value = (String, String, DeckSettings)> {
    (arb_deck_name(), arb_color(), arb_deck_settings())
}

fn arb_base_card_params() -> impl Strategy<
    Value = (
        String,
        String,
        Vec<String>,
        CardProvenance,
        Option<String>,
        Option<u32>,
    ),
> {
    (
        arb_asset_text(),
        arb_asset_text(),
        arb_tags(),
        arb_provenance(),
        arb_sibling_group_id(),
        arb_cloze_index(),
    )
}

fn arb_causal_stream() -> impl Strategy<Value = CausalStream> {
    (
        prop::array::uniform3(arb_base_deck_params()),
        prop::array::uniform4(arb_base_card_params()),
        prop::collection::vec(arb_tail_spec(), 4..=24),
    )
        .prop_map(|(deck_params, card_params, tail_specs)| {
            let mut base = Vec::with_capacity(7);
            let deck_ids = ["d1", "d2", "d3"];
            for (idx, ((name, color, settings), deck_id)) in
                deck_params.into_iter().zip(deck_ids).enumerate()
            {
                let wall_ms = BASE_WALL_MS + idx as u64;
                base.push((
                    (idx + 1) as u64,
                    SyncOp::DeckUpsert {
                        id: deck_id.to_owned(),
                        name,
                        color,
                        icon: None,
                        settings,
                        created_at: deck_created_at(deck_id),
                        hlc: make_hlc(wall_ms, 0, "dev00001"),
                    },
                ));
            }

            let card_specs = [("c1", "d1"), ("c2", "d1"), ("c3", "d2"), ("c4", "d3")];
            for (
                idx,
                (
                    (front, back, tags, provenance, sibling_group_id, cloze_index),
                    (card_id, deck_id),
                ),
            ) in card_params.into_iter().zip(card_specs).enumerate()
            {
                let wall_ms = BASE_WALL_MS + 10 + idx as u64;
                let ts = wall_ms as i64;
                base.push((
                    (4 + idx) as u64,
                    SyncOp::CardCreate {
                        id: card_id.to_owned(),
                        deck_id: deck_id.to_owned(),
                        front,
                        back,
                        tags,
                        created_at: ts,
                        initial_due: ts,
                        provenance,
                        sibling_group_id,
                        cloze_index,
                        hlc: make_hlc(wall_ms, 0, "dev00001"),
                    },
                ));
            }

            let mut tail = Vec::with_capacity(tail_specs.len() + 1);
            let mut seq = (base.len() + 1) as u64;

            // Guaranteed review on live card c1 so every stream asserts positive live review logs.
            let guaranteed_wall = BASE_WALL_MS + 100;
            let guaranteed_ts = guaranteed_wall as i64;
            tail.push((
                seq,
                SyncOp::CardReview {
                    card_id: "c1".to_owned(),
                    deck_id: "d1".to_owned(),
                    reviewed_at: guaranteed_ts,
                    grade: Some(Grade::Good),
                    scheduling: FsrsState {
                        stability: 4.5,
                        stability_fast: Some(3.6),
                        difficulty: 5.0,
                        reps: 1,
                        lapses: 0,
                        state: FsrsState::STATE_REVIEW,
                        step: 0,
                        last_review: Some(guaranteed_ts),
                        due: guaranteed_ts + 86_400_000,
                        ..FsrsState::initial(guaranteed_ts)
                    },
                    last_again_at: None,
                    leech_suspended: false,
                    leech_tag_added: false,
                    review_log_id: Some("log-guaranteed".to_owned()),
                    hlc: make_hlc(guaranteed_wall, 0, "dev00001"),
                },
            ));
            seq += 1;

            // Track undoable review logs per live card so each log ID is targeted by at most one undo.
            let mut undoable_logs: HashMap<&'static str, Vec<String>> = HashMap::new();

            for (idx, spec) in tail_specs.into_iter().enumerate() {
                let counter = (idx + 1) as u16;
                let op = match spec {
                    TailSpec::DeckUpsert {
                        deck_id,
                        name,
                        color,
                        settings,
                        wall_offset,
                        dev,
                    } => {
                        let wall_ms = BASE_WALL_MS + 100 + wall_offset * 10;
                        SyncOp::DeckUpsert {
                            id: deck_id.to_owned(),
                            name,
                            color,
                            icon: None,
                            settings,
                            created_at: deck_created_at(deck_id),
                            hlc: make_hlc(wall_ms, counter, &dev),
                        }
                    }
                    TailSpec::CardContentPatch {
                        card_id,
                        front,
                        back,
                        tags,
                        wall_offset,
                        dev,
                    } => {
                        let wall_ms = BASE_WALL_MS + 100 + wall_offset * 10;
                        SyncOp::CardContentPatch {
                            id: card_id.to_owned(),
                            front,
                            back,
                            tags,
                            sibling_group_id: None,
                            cloze_index: None,
                            hlc: make_hlc(wall_ms, counter, &dev),
                        }
                    }
                    TailSpec::CardSuspendPatch {
                        card_id,
                        suspended,
                        wall_offset,
                        dev,
                    } => {
                        let wall_ms = BASE_WALL_MS + 100 + wall_offset * 10;
                        SyncOp::CardSuspendPatch {
                            id: card_id.to_owned(),
                            suspended,
                            hlc: make_hlc(wall_ms, counter, &dev),
                        }
                    }
                    TailSpec::CardReview {
                        card_id,
                        grade,
                        scheduling,
                        leech_suspended,
                        leech_tag_added,
                        has_log,
                        wall_offset,
                        dev,
                    } => {
                        let wall_ms = BASE_WALL_MS + 100 + wall_offset * 10;
                        let ts = wall_ms as i64;
                        let review_log_id = has_log.then(|| format!("log-{idx}"));
                        if matches!(card_id, "c1" | "c2") {
                            if let (Some(log_id), Some(_)) = (&review_log_id, grade) {
                                undoable_logs
                                    .entry(card_id)
                                    .or_default()
                                    .push(log_id.clone());
                            }
                        }
                        SyncOp::CardReview {
                            card_id: card_id.to_owned(),
                            deck_id: card_owner(card_id).to_owned(),
                            reviewed_at: ts,
                            grade,
                            scheduling,
                            last_again_at: (grade == Some(Grade::Again)).then_some(ts),
                            leech_suspended,
                            leech_tag_added,
                            review_log_id,
                            hlc: make_hlc(wall_ms, counter, &dev),
                        }
                    }
                    TailSpec::CardReviewUndo {
                        card_id,
                        scheduling,
                        remove_leech_tag,
                        restore_suspended,
                        undo_existing_log,
                        wall_offset,
                        dev,
                    } => {
                        let wall_ms = BASE_WALL_MS + 100 + wall_offset * 10;
                        let ts = wall_ms as i64;
                        let removed_review_log_id = if undo_existing_log {
                            undoable_logs
                                .get_mut(card_id)
                                .and_then(Vec::pop)
                                .or_else(|| Some(format!("undo-only-{idx}")))
                        } else {
                            None
                        };
                        SyncOp::CardReviewUndo {
                            card_id: card_id.to_owned(),
                            deck_id: card_owner(card_id).to_owned(),
                            undone_at: ts,
                            scheduling,
                            last_again_at: None,
                            remove_leech_tag,
                            restore_suspended,
                            removed_review_log_id,
                            hlc: make_hlc(wall_ms, counter, &dev),
                        }
                    }
                    TailSpec::CardDeleteC3 { wall_offset, dev } => {
                        let wall_ms = BASE_WALL_MS + 100 + wall_offset * 10;
                        SyncOp::CardDelete {
                            id: "c3".to_owned(),
                            hlc: make_hlc(wall_ms, counter, &dev),
                        }
                    }
                    TailSpec::DeckDeleteD3 { wall_offset, dev } => {
                        let wall_ms = BASE_WALL_MS + 100 + wall_offset * 10;
                        SyncOp::DeckDelete {
                            id: "d3".to_owned(),
                            hlc: make_hlc(wall_ms, counter, &dev),
                        }
                    }
                };
                tail.push((seq, op));
                seq += 1;
            }

            CausalStream { base, tail }
        })
}

fn assert_semantic_outcomes(
    ops: &[(u64, SyncOp)],
    snap: &CompactedSnapshot,
    refs: &BTreeSet<String>,
) -> Result<(), TestCaseError> {
    let expected_seq = ops.iter().map(|(seq, _)| *seq).max().unwrap_or(0);
    let expected_max_hlc = ops
        .iter()
        .map(|(_, op)| op.hlc())
        .max()
        .expect("non-empty stream");
    prop_assert_eq!(snap.snapshot_seq, expected_seq);
    prop_assert_eq!(snap.max_hlc.as_str(), expected_max_hlc);

    // Referential integrity: no tombstoned rows or orphans survive.
    let tomb_ids: HashSet<&str> = snap.tombstones.iter().map(|t| t.id.as_str()).collect();
    let log_tomb_ids: HashSet<&str> = snap
        .review_log_tombstones
        .iter()
        .map(|t| t.id.as_str())
        .collect();
    let deck_map: HashMap<&str, &SnapshotDeck> =
        snap.decks.iter().map(|d| (d.id.as_str(), d)).collect();
    let card_map: HashMap<&str, &SnapshotCard> =
        snap.cards.iter().map(|c| (c.id.as_str(), c)).collect();

    for deck in &snap.decks {
        prop_assert!(!tomb_ids.contains(deck.id.as_str()));
    }
    for card in &snap.cards {
        prop_assert!(!tomb_ids.contains(card.id.as_str()));
        prop_assert!(!tomb_ids.contains(card.deck_id.as_str()));
        prop_assert!(deck_map.contains_key(card.deck_id.as_str()));
        if let Some(sg) = &card.sibling_group_id {
            prop_assert!(!sg.trim().is_empty() && sg == sg.trim());
        }
        prop_assert_ne!(card.cloze_index, Some(0));
    }
    for log in &snap.review_logs {
        prop_assert!(!log_tomb_ids.contains(log.id()));
        prop_assert!(!tomb_ids.contains(log.deck_id()));
        prop_assert!(!tomb_ids.contains(log.card_id()));
        prop_assert!(deck_map.contains_key(log.deck_id()));
        prop_assert!(card_map.contains_key(log.card_id()));
    }

    // Positive semantic assertions: non-deleted decks d1/d2 and cards c1/c2 MUST exist and reflect LWW winners.
    for live_deck in ["d1", "d2"] {
        let actual = deck_map
            .get(live_deck)
            .copied()
            .expect("live deck must exist in snapshot");
        let winner = ops
            .iter()
            .filter_map(|(_, op)| match op {
                SyncOp::DeckUpsert {
                    id,
                    name,
                    color,
                    settings,
                    hlc,
                    ..
                } if id == live_deck => Some((hlc.as_str(), name, color, settings)),
                _ => None,
            })
            .max_by_key(|(hlc, _, _, _)| *hlc)
            .expect("live deck has at least one DeckUpsert");
        let expected_name =
            normalize_deck_name(winner.1).unwrap_or_else(|_| winner.1.trim().to_owned());
        prop_assert_eq!(actual.hlc.as_str(), winner.0);
        prop_assert_eq!(&actual.name, &expected_name);
        prop_assert_eq!(&actual.color, winner.2);
        prop_assert_eq!(&actual.settings, winner.3);
    }

    for live_card in ["c1", "c2"] {
        let actual = card_map
            .get(live_card)
            .copied()
            .expect("live card must exist in snapshot");

        // Verify CardCreate sanitization of sibling_group_id and cloze_index.
        let create = ops
            .iter()
            .find_map(|(_, op)| match op {
                SyncOp::CardCreate {
                    id,
                    sibling_group_id,
                    cloze_index,
                    ..
                } if id == live_card => Some((sibling_group_id, *cloze_index)),
                _ => None,
            })
            .expect("live card has CardCreate");
        let expected_sibling = create
            .0
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned);
        let expected_cloze = create.1.filter(|&idx| idx >= 1);
        prop_assert_eq!(&actual.sibling_group_id, &expected_sibling);
        prop_assert_eq!(actual.cloze_index, expected_cloze);

        // Verify highest-HLC content winner.
        let content_winner = ops
            .iter()
            .filter_map(|(_, op)| match op {
                SyncOp::CardCreate {
                    id,
                    front,
                    back,
                    hlc,
                    ..
                }
                | SyncOp::CardContentPatch {
                    id,
                    front,
                    back,
                    hlc,
                    ..
                } if id == live_card => Some((hlc.as_str(), front, back)),
                _ => None,
            })
            .max_by_key(|(hlc, _, _)| *hlc)
            .unwrap();
        prop_assert_eq!(actual.content_hlc.as_str(), content_winner.0);
        prop_assert_eq!(&actual.front, content_winner.1);
        prop_assert_eq!(&actual.back, content_winner.2);

        // Verify highest-HLC scheduling winner.
        let sched_winner = ops
            .iter()
            .filter_map(|(_, op)| match op {
                SyncOp::CardReview {
                    card_id,
                    scheduling,
                    hlc,
                    ..
                }
                | SyncOp::CardReviewUndo {
                    card_id,
                    scheduling,
                    hlc,
                    ..
                } if card_id == live_card => Some((hlc.as_str(), scheduling)),
                _ => None,
            })
            .max_by_key(|(hlc, _)| *hlc);
        if let Some((hlc, expected_sched)) = sched_winner {
            prop_assert_eq!(actual.scheduling_hlc.as_str(), hlc);
            prop_assert_eq!(&actual.scheduling, expected_sched);
        }

        // Verify highest-HLC suspend winner.
        let suspend_winner = ops
            .iter()
            .filter_map(|(_, op)| match op {
                SyncOp::CardSuspendPatch { id, suspended, hlc } if id == live_card => {
                    Some((hlc.as_str(), *suspended))
                }
                SyncOp::CardReview {
                    card_id,
                    leech_suspended: true,
                    hlc,
                    ..
                } if card_id == live_card => Some((hlc.as_str(), true)),
                SyncOp::CardReviewUndo {
                    card_id,
                    restore_suspended: Some(suspended),
                    hlc,
                    ..
                } if card_id == live_card => Some((hlc.as_str(), *suspended)),
                _ => None,
            })
            .max_by_key(|(hlc, _)| *hlc);
        match suspend_winner {
            Some((hlc, expected_suspended)) => {
                prop_assert_eq!(actual.suspended_hlc.as_str(), hlc);
                prop_assert_eq!(actual.suspended, expected_suspended);
            }
            None => prop_assert!(!actual.suspended),
        }
    }

    // Guaranteed review log on c1 must be present; undone logs must be tombstoned and absent.
    let live_log_ids: HashSet<&str> = snap.review_logs.iter().map(|l| l.id()).collect();
    prop_assert!(
        live_log_ids.contains("log-guaranteed"),
        "guaranteed live review log must survive"
    );

    let undone_log_ids: HashSet<&str> = ops
        .iter()
        .filter_map(|(_, op)| match op {
            SyncOp::CardReviewUndo {
                removed_review_log_id: Some(log_id),
                ..
            } => Some(log_id.as_str()),
            _ => None,
        })
        .collect();
    for log_id in &undone_log_ids {
        prop_assert!(!live_log_ids.contains(log_id));
        prop_assert!(log_tomb_ids.contains(log_id));
    }
    for (_, op) in ops {
        if let SyncOp::CardReview {
            card_id,
            grade: Some(_),
            review_log_id: Some(log_id),
            ..
        } = op
        {
            if matches!(card_id.as_str(), "c1" | "c2") && !undone_log_ids.contains(log_id.as_str())
            {
                prop_assert!(live_log_ids.contains(log_id.as_str()));
            }
        }
    }

    // Verify optional delete cascades for c3 and d3.
    let c3_deleted = ops
        .iter()
        .any(|(_, op)| matches!(op, SyncOp::CardDelete { id, .. } if id == "c3"));
    if c3_deleted {
        prop_assert!(!card_map.contains_key("c3"));
        prop_assert!(snap
            .tombstones
            .iter()
            .any(|t| t.id == "c3" && t.kind == TombstoneKind::Card));
        prop_assert!(snap.review_logs.iter().all(|l| l.card_id() != "c3"));
    } else {
        prop_assert!(card_map.contains_key("c3"));
    }

    let d3_deleted = ops
        .iter()
        .any(|(_, op)| matches!(op, SyncOp::DeckDelete { id, .. } if id == "d3"));
    if d3_deleted {
        prop_assert!(!deck_map.contains_key("d3"));
        prop_assert!(!card_map.contains_key("c4"));
        prop_assert!(snap
            .tombstones
            .iter()
            .any(|t| t.id == "d3" && t.kind == TombstoneKind::Deck));
        prop_assert!(snap
            .review_logs
            .iter()
            .all(|l| l.deck_id() != "d3" && l.card_id() != "c4"));
    } else {
        prop_assert!(deck_map.contains_key("d3"));
        prop_assert!(card_map.contains_key("c4"));
    }

    // Referenced assets match exact asset refs of surviving cards.
    let expected_refs: BTreeSet<String> = snap
        .cards
        .iter()
        .flat_map(|c| asset_refs(&c.front).into_iter().chain(asset_refs(&c.back)))
        .collect();
    prop_assert_eq!(refs, &expected_refs);

    Ok(())
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(128))]

    #[test]
    fn snapshot_reducer_chunk_splitting_including_empty_chunks_matches_single_pass(
        stream in arb_causal_stream(),
        split_points in prop::collection::vec(0usize..=40usize, 1..=5),
    ) {
        let ops = stream.all_ops();
        let mut single = SnapshotReducer::new();
        for (seq, op) in &ops {
            single.apply_op(Some(*seq), op).unwrap();
        }
        let expected_snap = single.to_snapshot();
        let expected_refs = single.referenced_assets();
        let expected_seq = single.snapshot_seq();
        let expected_hlc = single.max_hlc().to_owned();

        assert_semantic_outcomes(&ops, &expected_snap, &expected_refs)?;

        let mut cuts: Vec<usize> = split_points
            .into_iter()
            .map(|p| p % (ops.len() + 1))
            .collect();
        cuts.push(0);
        cuts.push(ops.len());
        cuts.sort_unstable();
        cuts.dedup();

        // Interleave empty chunks (`[]`) before, between, and after real chunks.
        let mut chunks: Vec<&[(u64, SyncOp)]> = vec![&[]];
        for window in cuts.windows(2) {
            chunks.push(&ops[window[0]..window[1]]);
            chunks.push(&[]);
        }

        let mut mid_json: Option<String> = None;
        for slice in chunks {
            let mut chunk_reducer = SnapshotReducer::from_snapshot_json(mid_json.as_deref()).unwrap();
            let before = chunk_reducer.to_snapshot();
            let chunk_json = serde_json::to_string(
                &slice
                    .iter()
                    .map(|(seq, payload)| serde_json::json!({ "seq": seq, "payload": payload }))
                    .collect::<Vec<_>>(),
            )
            .unwrap();
            let applied = chunk_reducer.push_ops_chunk_json(&chunk_json).unwrap();
            prop_assert_eq!(applied, slice.len());
            if slice.is_empty() {
                prop_assert_eq!(chunk_reducer.to_snapshot(), before);
            }
            mid_json = Some(serde_json::to_string(&chunk_reducer.finish()).unwrap());
        }

        let final_reducer = SnapshotReducer::from_snapshot_json(mid_json.as_deref()).unwrap();
        prop_assert_eq!(final_reducer.snapshot_seq(), expected_seq);
        prop_assert_eq!(final_reducer.max_hlc(), expected_hlc.as_str());
        prop_assert_eq!(final_reducer.referenced_assets(), expected_refs);
        prop_assert_eq!(final_reducer.finish(), expected_snap);
    }

    #[test]
    fn snapshot_reducer_commutes_across_tail_permutations_and_is_replay_idempotent(
        stream in arb_causal_stream(),
        swap_indices in prop::collection::vec(0usize..=64usize, 1..=32),
    ) {
        let mut reducer_a = SnapshotReducer::new();
        let mut reducer_b = SnapshotReducer::new();

        for (seq, op) in &stream.base {
            reducer_a.apply_op(Some(*seq), op).unwrap();
            reducer_b.apply_op(Some(*seq), op).unwrap();
        }

        let mut permuted_tail = stream.tail.clone();
        let len = permuted_tail.len();
        for (i, swap_seed) in swap_indices.into_iter().enumerate() {
            let a = i % len;
            let b = swap_seed % len;
            permuted_tail.swap(a, b);
        }

        for (seq, op) in &stream.tail {
            reducer_a.apply_op(Some(*seq), op).unwrap();
        }
        for (seq, op) in &permuted_tail {
            reducer_b.apply_op(Some(*seq), op).unwrap();
        }

        let snap_a = reducer_a.to_snapshot();
        let snap_b = reducer_b.to_snapshot();
        prop_assert_eq!(&snap_a, &snap_b);
        prop_assert_eq!(reducer_a.referenced_assets(), reducer_b.referenced_assets());

        let all_ops = stream.all_ops();
        assert_semantic_outcomes(&all_ops, &snap_a, &reducer_a.referenced_assets())?;

        // Immediate per-op idempotence: applying any op twice in a row is a no-op on the 2nd call.
        let mut immediate = SnapshotReducer::new();
        for (seq, op) in &all_ops {
            immediate.apply_op(Some(*seq), op).unwrap();
            let before = immediate.to_snapshot();
            let changed = immediate.apply_op(Some(*seq), op).unwrap();
            prop_assert!(!changed, "immediate duplicate of op {seq} must be a no-op");
            prop_assert_eq!(immediate.to_snapshot(), before);
        }
        prop_assert_eq!(immediate.to_snapshot(), snap_a.clone());

        // Full-stream replay idempotence: replaying the entire causally valid stream makes zero changes.
        for (seq, op) in &all_ops {
            let changed = reducer_a.apply_op(Some(*seq), op).unwrap();
            prop_assert!(!changed, "replaying op {seq} must be idempotent");
        }
        prop_assert_eq!(reducer_a.to_snapshot(), snap_a);
    }
}

#[test]
fn hlc_boundary_rejections_and_negative_clock_clamp() {
    assert!(Hlc::new(MAX_HLC_WALL_MS + 1, 0, "dev00001").is_err());
    assert!(Hlc::new(100, MAX_HLC_COUNTER + 1, "dev00001").is_err());
    assert!(Hlc::new(100, 0, "short").is_err());
    assert!(Hlc::tick(None, (MAX_HLC_WALL_MS + 1) as i64, "dev00001").is_err());

    let max_hlc = Hlc::new(MAX_HLC_WALL_MS, MAX_HLC_COUNTER, "dev00001").unwrap();
    assert!(Hlc::tick(Some(&max_hlc), MAX_HLC_WALL_MS as i64, "dev00001").is_err());

    let clamped = Hlc::tick(None, -5_000, "dev00001").unwrap();
    assert_eq!(clamped.wall_ms, 0);
    assert_eq!(clamped.counter, 0);
}

#[test]
fn from_snapshot_sanitizes_orphans_tombstoned_rows_and_rejects_invalid_header() {
    let bad_version = CompactedSnapshot {
        schema_version: COMPACTED_SNAPSHOT_SCHEMA_VERSION + 1,
        ..CompactedSnapshot::default()
    };
    assert!(SnapshotReducer::from_snapshot(bad_version).is_err());

    let bad_hlc = CompactedSnapshot {
        max_hlc: "not-an-hlc".into(),
        ..CompactedSnapshot::default()
    };
    assert!(SnapshotReducer::from_snapshot(bad_hlc).is_err());

    // Blank/None snapshot JSON produces empty reducer.
    assert_eq!(
        SnapshotReducer::from_snapshot_json(Some("   "))
            .unwrap()
            .finish(),
        CompactedSnapshot::default()
    );

    let h1 = Hlc::new(1000, 0, "dev00001").unwrap().to_string();
    let h2 = Hlc::new(2000, 0, "dev00001").unwrap().to_string();
    let make_card = |id: &str, deck_id: &str| SnapshotCard {
        id: id.into(),
        deck_id: deck_id.into(),
        front: "Q".into(),
        back: "A".into(),
        tags: vec![],
        suspended: false,
        last_again_at: None,
        scheduling: FsrsState::initial(1000),
        created_at: 1000,
        updated_at: 1000,
        content_hlc: h1.clone(),
        suspended_hlc: String::new(),
        scheduling_hlc: String::new(),
        leech_hlc: String::new(),
        provenance: CardProvenance::default(),
        sibling_group_id: None,
        cloze_index: None,
    };

    let dirty = CompactedSnapshot {
        schema_version: COMPACTED_SNAPSHOT_SCHEMA_VERSION,
        snapshot_seq: 10,
        max_hlc: h2.clone(),
        decks: vec![
            SnapshotDeck {
                id: "live-deck".into(),
                name: "Live".into(),
                color: "#7e6cff".into(),
                icon: None,
                icon_omitted: false,
                settings: DeckSettings::default(),
                created_at: 1000,
                updated_at: 1000,
                hlc: h1.clone(),
            },
            SnapshotDeck {
                id: "dead-deck".into(),
                name: "Dead".into(),
                color: "#7e6cff".into(),
                icon: None,
                icon_omitted: false,
                settings: DeckSettings::default(),
                created_at: 1000,
                updated_at: 1000,
                hlc: h1.clone(),
            },
        ],
        cards: vec![
            make_card("live-card", "live-deck"),
            make_card("orphan-card", "missing-deck"),
            make_card("tombstoned-card", "live-deck"),
            make_card("dead-deck-card", "dead-deck"),
        ],
        review_logs: vec![
            SnapshotReviewLog(
                "live-log".into(),
                "live-deck".into(),
                "live-card".into(),
                1500,
                Grade::Good,
            ),
            SnapshotReviewLog(
                "tomb-log".into(),
                "live-deck".into(),
                "live-card".into(),
                1501,
                Grade::Easy,
            ),
            SnapshotReviewLog(
                "orphan-log".into(),
                "live-deck".into(),
                "orphan-card".into(),
                1502,
                Grade::Hard,
            ),
            SnapshotReviewLog(
                "tomb-card-log".into(),
                "live-deck".into(),
                "tombstoned-card".into(),
                1503,
                Grade::Again,
            ),
            SnapshotReviewLog(
                "dead-deck-log".into(),
                "dead-deck".into(),
                "dead-deck-card".into(),
                1504,
                Grade::Good,
            ),
        ],
        tombstones: vec![
            // Older tombstone followed by newer -> upgrades to newer (1500, h2).
            SnapshotTombstone {
                id: "dead-deck".into(),
                kind: TombstoneKind::Deck,
                deleted_at: 1200,
                hlc: h1.clone(),
            },
            SnapshotTombstone {
                id: "dead-deck".into(),
                kind: TombstoneKind::Deck,
                deleted_at: 1500,
                hlc: h2.clone(),
            },
            // Newer tombstone followed by older -> preserves newer (1700, h2).
            SnapshotTombstone {
                id: "tombstoned-card".into(),
                kind: TombstoneKind::Card,
                deleted_at: 1700,
                hlc: h2.clone(),
            },
            SnapshotTombstone {
                id: "tombstoned-card".into(),
                kind: TombstoneKind::Card,
                deleted_at: 1300,
                hlc: h1,
            },
        ],
        review_log_tombstones: vec![SnapshotReviewLogTombstone {
            id: "tomb-log".into(),
            deleted_at: 1600,
        }],
    };

    let clean = SnapshotReducer::from_snapshot(dirty).unwrap().finish();
    assert_eq!(clean.decks.len(), 1);
    assert_eq!(clean.decks[0].id, "live-deck");
    assert_eq!(clean.cards.len(), 1);
    assert_eq!(clean.cards[0].id, "live-card");
    assert_eq!(
        clean.review_logs,
        vec![SnapshotReviewLog(
            "live-log".into(),
            "live-deck".into(),
            "live-card".into(),
            1500,
            Grade::Good,
        )]
    );
    assert_eq!(clean.tombstones.len(), 2);

    let dead_tomb = clean
        .tombstones
        .iter()
        .find(|t| t.id == "dead-deck")
        .unwrap();
    assert_eq!(dead_tomb.deleted_at, 1500);
    assert_eq!(dead_tomb.hlc, h2);

    let card_tomb = clean
        .tombstones
        .iter()
        .find(|t| t.id == "tombstoned-card")
        .unwrap();
    assert_eq!(card_tomb.deleted_at, 1700);
    assert_eq!(card_tomb.hlc, h2);
}

#[test]
fn deck_settings_fsrs_state_and_provenance_validation_edges() {
    // Valid lower and upper DeckSettings boundaries are accepted.
    let lower = DeckSettings {
        desired_retention: 0.70,
        minimum_interval: 1,
        maximum_interval: 1,
        leech_threshold: 1,
        fsrs_weights: Some(vec![0.4; 17]),
        ..DeckSettings::default()
    };
    assert!(lower.validate_bounds().is_ok());

    let upper = DeckSettings {
        desired_retention: 0.99,
        minimum_interval: 365,
        maximum_interval: MAX_MAXIMUM_INTERVAL_DAYS,
        leech_threshold: 99,
        fsrs_weights: None,
        ..DeckSettings::default()
    };
    assert!(upper.validate_bounds().is_ok());

    let mut settings = DeckSettings {
        desired_retention: 0.991,
        ..DeckSettings::default()
    };
    assert!(settings.validate_bounds().is_err());
    settings.desired_retention = 0.9;

    settings.minimum_interval = 0;
    assert!(settings.validate_bounds().is_err());
    settings.minimum_interval = 366;
    assert!(settings.validate_bounds().is_err());
    settings.minimum_interval = 1;

    settings.leech_threshold = 0;
    assert!(settings.validate_bounds().is_err());
    settings.leech_threshold = 100;
    assert!(settings.validate_bounds().is_err());
    settings.leech_threshold = 8;

    settings.fsrs_weights = Some(vec![0.4, 0.6]); // unsupported parameter count
    assert!(settings.validate_bounds().is_err());
    settings.fsrs_weights = Some(vec![f64::MAX; 17]); // finite in f64, overflows f32 to inf
    assert!(settings.validate_bounds().is_err());

    // Valid FsrsState boundary timestamps & positive stability_fast.
    let mut fsrs = FsrsState {
        stability: 1.0,
        stability_fast: Some(0.5),
        difficulty: 0.0,
        reps: 1,
        state: FsrsState::STATE_REVIEW,
        last_review: Some(-MAX_VALID_TIMESTAMP_MS),
        due: MAX_VALID_TIMESTAMP_MS,
        ..FsrsState::initial(1_000)
    };
    assert!(fsrs.validate().is_ok());

    fsrs.stability = -1.0;
    assert!(fsrs.validate().is_err());
    fsrs.stability = 1.0;

    fsrs.difficulty = -0.1;
    assert!(fsrs.validate().is_err());
    fsrs.difficulty = f32::INFINITY;
    assert!(fsrs.validate().is_err());
    fsrs.difficulty = 5.0;

    fsrs.stability_fast = Some(-0.1);
    assert!(fsrs.validate().is_err());
    fsrs.stability_fast = Some(f32::NAN);
    assert!(fsrs.validate().is_err());
    fsrs.stability_fast = Some(0.0); // reps > 0 requires positive stability_fast
    assert!(fsrs.validate().is_err());
    fsrs.stability_fast = Some(0.5);

    fsrs.due = MAX_VALID_TIMESTAMP_MS + 1;
    assert!(fsrs.validate().is_err());
    fsrs.due = -MAX_VALID_TIMESTAMP_MS - 1;
    assert!(fsrs.validate().is_err());
    fsrs.due = 1_000;

    fsrs.last_review = Some(MAX_VALID_TIMESTAMP_MS + 1);
    assert!(fsrs.validate().is_err());
    fsrs.last_review = Some(-MAX_VALID_TIMESTAMP_MS - 1);
    assert!(fsrs.validate().is_err());
    fsrs.last_review = Some(MAX_VALID_TIMESTAMP_MS);
    assert!(fsrs.validate().is_ok());

    // CardProvenance::normalize trims strings, drops blank fields/sources, and detects emptiness.
    let prov = CardProvenance {
        rationale: Some("   ".into()),
        sources: vec![
            DraftSource {
                locator: "  ".into(),
                label: Some("ignored".into()),
            },
            DraftSource {
                locator: " docs/a.md ".into(),
                label: Some("  ".into()),
            },
        ],
        proposed_by: Some("  cli  ".into()),
    }
    .normalize();
    assert!(!prov.is_empty());
    assert_eq!(prov.rationale, None);
    assert_eq!(prov.proposed_by.as_deref(), Some("cli"));
    assert_eq!(prov.sources.len(), 1);
    assert_eq!(prov.sources[0].locator, "docs/a.md");
    assert_eq!(prov.sources[0].label, None);

    let blank_prov = CardProvenance {
        rationale: Some("  ".into()),
        sources: vec![DraftSource {
            locator: "\t ".into(),
            label: Some("x".into()),
        }],
        proposed_by: Some("".into()),
    }
    .normalize();
    assert!(blank_prov.is_empty());
}
