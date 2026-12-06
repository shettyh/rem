use proptest::prelude::*;
use rem_sync_reduce::{
    CardProvenance, CompactedSnapshot, DeckSettings, DraftSource, FsrsCardState, FsrsState, Grade,
    Hlc, InsertionOrder, LeechAction, ReduceError, SnapshotCard, SnapshotDeck, SnapshotReducer,
    SnapshotReviewLog, SnapshotReviewLogTombstone, SnapshotTombstone, SyncOp, TombstoneKind,
    COMPACTED_SNAPSHOT_SCHEMA_VERSION, MAX_HLC_COUNTER, MAX_HLC_WALL_MS, MAX_MAXIMUM_INTERVAL_DAYS,
    MAX_VALID_TIMESTAMP_MS,
};

fn arb_device_id() -> impl Strategy<Value = String> {
    prop::sample::select(vec![
        "dev00001".to_owned(),
        "dev00002".to_owned(),
        "00000000".to_owned(),
        "zzzzzzzz".to_owned(),
        "a1b2c3d4".to_owned(),
    ])
}

fn arb_hlc() -> impl Strategy<Value = Hlc> {
    (
        0u64..=MAX_HLC_WALL_MS,
        0u16..=MAX_HLC_COUNTER,
        arb_device_id(),
    )
        .prop_map(|(wall_ms, counter, device_id)| Hlc::new(wall_ms, counter, device_id).unwrap())
}

fn arb_grade() -> impl Strategy<Value = Grade> {
    prop_oneof![
        Just(Grade::Again),
        Just(Grade::Hard),
        Just(Grade::Good),
        Just(Grade::Easy),
    ]
}

fn arb_deck_id() -> impl Strategy<Value = String> {
    prop::sample::select(vec!["d1".to_owned(), "d2".to_owned(), "d3".to_owned()])
}

fn arb_card_id() -> impl Strategy<Value = String> {
    prop::sample::select(vec![
        "c1".to_owned(),
        "c2".to_owned(),
        "c3".to_owned(),
        "c4".to_owned(),
    ])
}

fn arb_log_id() -> impl Strategy<Value = String> {
    prop::sample::select(vec![
        "log1".to_owned(),
        "log2".to_owned(),
        "log3".to_owned(),
        "log4".to_owned(),
    ])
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

fn arb_fsrs_state(now: i64) -> impl Strategy<Value = FsrsState> {
    (
        0u8..=3u8,
        0u32..=20u32,
        0u32..=5u32,
        1u32..=100u32,
        1u32..=100u32,
    )
        .prop_map(move |(state, reps, lapses, s_tenths, d_tenths)| FsrsState {
            stability: if reps == 0 {
                0.0
            } else {
                s_tenths as f32 / 10.0
            },
            stability_fast: (reps > 0).then_some(s_tenths as f32 / 20.0),
            difficulty: d_tenths as f32 / 10.0,
            reps,
            lapses,
            state,
            step: if state == 1 || state == 3 { 1 } else { 0 },
            last_review: (reps > 0).then_some(now),
            due: now + 86_400_000,
            ..FsrsState::initial(now)
        })
}

fn arb_hlc_str(wall_ms: u64, counter: u16) -> impl Strategy<Value = String> {
    arb_device_id().prop_map(move |dev| {
        Hlc::new(wall_ms, counter, dev)
            .expect("valid hlc")
            .to_string()
    })
}

fn arb_sync_op(wall_ms: u64, counter: u16) -> impl Strategy<Value = SyncOp> {
    let ts = wall_ms as i64;

    prop_oneof![
        3 => (arb_deck_id(), prop::sample::select(vec!["CS::Rust", " Math :: Linear ", "Temp"]), arb_hlc_str(wall_ms, counter))
            .prop_map(move |(id, name, hlc)| SyncOp::DeckUpsert {
                id,
                name: name.to_owned(),
                color: "#7e6cff".into(),
                settings: DeckSettings::default(),
                created_at: ts.saturating_sub(10),
                hlc,
            }),
        1 => (arb_deck_id(), arb_hlc_str(wall_ms, counter))
            .prop_map(|(id, hlc)| SyncOp::DeckDelete { id, hlc }),
        4 => (
            arb_card_id(),
            arb_deck_id(),
            arb_asset_text(),
            arb_asset_text(),
            arb_tags(),
            arb_hlc_str(wall_ms, counter),
        )
            .prop_map(move |(id, deck_id, front, back, tags, hlc)| SyncOp::CardCreate {
                id,
                deck_id,
                front,
                back,
                tags,
                created_at: ts.saturating_sub(5),
                initial_due: ts,
                provenance: CardProvenance {
                    rationale: Some("  why  ".into()),
                    sources: vec![DraftSource {
                        locator: "  src/lib.rs:1  ".into(),
                        label: Some("  core  ".into()),
                    }],
                    proposed_by: Some("  agent  ".into()),
                },
                sibling_group_id: Some("  sg1  ".into()),
                cloze_index: Some(1),
                hlc,
            }),
        3 => (
            arb_card_id(),
            arb_asset_text(),
            arb_asset_text(),
            arb_tags(),
            arb_hlc_str(wall_ms, counter),
        )
            .prop_map(|(id, front, back, tags, hlc)| SyncOp::CardContentPatch {
                id,
                front,
                back,
                tags,
                hlc,
            }),
        2 => (arb_card_id(), any::<bool>(), arb_hlc_str(wall_ms, counter))
            .prop_map(|(id, suspended, hlc)| SyncOp::CardSuspendPatch { id, suspended, hlc }),
        4 => (
            arb_card_id(),
            arb_deck_id(),
            prop::option::of(arb_grade()),
            arb_fsrs_state(ts),
            any::<bool>(),
            any::<bool>(),
            prop::option::of(arb_log_id()),
            arb_hlc_str(wall_ms, counter),
        )
            .prop_map(
                move |(
                    card_id,
                    deck_id,
                    grade,
                    scheduling,
                    leech_suspended,
                    leech_tag_added,
                    review_log_id,
                    hlc,
                )| {
                    SyncOp::CardReview {
                        card_id,
                        deck_id,
                        reviewed_at: ts,
                        grade,
                        scheduling,
                        last_again_at: (grade == Some(Grade::Again)).then_some(ts),
                        leech_suspended,
                        leech_tag_added,
                        review_log_id,
                        hlc,
                    }
                },
            ),
        2 => (
            arb_card_id(),
            arb_deck_id(),
            arb_fsrs_state(ts),
            any::<bool>(),
            prop::option::of(any::<bool>()),
            prop::option::of(arb_log_id()),
            arb_hlc_str(wall_ms, counter),
        )
            .prop_map(
                move |(
                    card_id,
                    deck_id,
                    scheduling,
                    remove_leech_tag,
                    restore_suspended,
                    removed_review_log_id,
                    hlc,
                )| {
                    SyncOp::CardReviewUndo {
                        card_id,
                        deck_id,
                        undone_at: ts,
                        scheduling,
                        last_again_at: None,
                        remove_leech_tag,
                        restore_suspended,
                        removed_review_log_id,
                        hlc,
                    }
                },
            ),
        1 => (arb_card_id(), arb_hlc_str(wall_ms, counter))
            .prop_map(|(id, hlc)| SyncOp::CardDelete { id, hlc }),
    ]
}

fn arb_op_stream() -> impl Strategy<Value = Vec<(u64, SyncOp)>> {
    prop::collection::vec(0u64..=30u64, 1..=35).prop_flat_map(|offsets| {
        let strats: Vec<_> = offsets
            .into_iter()
            .enumerate()
            .map(|(idx, offset)| {
                let seq = (idx + 1) as u64;
                let wall_ms = 1_700_000_000_000u64 + offset * 100;
                let counter = (idx % 5) as u16;
                arb_sync_op(wall_ms, counter).prop_map(move |op| (seq, op))
            })
            .collect();
        strats
    })
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(128))]

    #[test]
    fn hlc_canonical_string_order_matches_struct_order_and_roundtrips(a in arb_hlc(), b in arb_hlc()) {
        let sa = a.to_string();
        let sb = b.to_string();
        prop_assert_eq!(Hlc::parse(&sa).unwrap(), a.clone());
        prop_assert_eq!(Hlc::parse(&sb).unwrap(), b.clone());
        prop_assert_eq!(a.cmp(&b), sa.cmp(&sb));
        prop_assert_eq!(a.wall_ms_i64(), a.wall_ms as i64);
    }

    #[test]
    fn hlc_tick_is_strictly_monotonic_across_arbitrary_clock_jumps(
        start_wall in 0u64..=(MAX_HLC_WALL_MS - 1_000),
        start_counter in 0u16..=MAX_HLC_COUNTER,
        jumps in prop::collection::vec((-10_000i64..=10_000i64, arb_device_id()), 1..=25),
    ) {
        let mut prev = Hlc::new(start_wall, start_counter, "dev00001").unwrap();
        for (delta, dev) in jumps {
            let now_ms = (prev.wall_ms as i64).saturating_add(delta);
            let next = Hlc::tick(Some(&prev), now_ms, &dev).unwrap();
            prop_assert!(next > prev, "tick must strictly advance: prev={prev}, next={next}");
            prop_assert!(next.to_string() > prev.to_string());
            prev = next;
        }
    }

    #[test]
    fn snapshot_reducer_chunk_splitting_matches_single_pass(
        ops in arb_op_stream(),
        split_points in prop::collection::vec(0usize..=40usize, 1..=5),
    ) {
        let mut single = SnapshotReducer::new();
        for (seq, op) in &ops {
            single.apply_op(Some(*seq), op).unwrap();
        }
        let expected_snap = single.to_snapshot();
        let expected_refs = single.referenced_assets();
        let expected_seq = single.snapshot_seq();
        let expected_hlc = single.max_hlc().to_owned();

        // Build sorted unique split boundaries in [0, ops.len()]
        let mut cuts: Vec<usize> = split_points
            .into_iter()
            .map(|p| p % (ops.len() + 1))
            .collect();
        cuts.push(0);
        cuts.push(ops.len());
        cuts.sort_unstable();
        cuts.dedup();

        let mut mid_json: Option<String> = None;
        for window in cuts.windows(2) {
            let (start, end) = (window[0], window[1]);
            let mut chunk_reducer = SnapshotReducer::from_snapshot_json(mid_json.as_deref()).unwrap();
            let chunk_json = serde_json::to_string(
                &ops[start..end]
                    .iter()
                    .map(|(seq, payload)| serde_json::json!({ "seq": seq, "payload": payload }))
                    .collect::<Vec<_>>(),
            )
            .unwrap();
            let applied = chunk_reducer.push_ops_chunk_json(&chunk_json).unwrap();
            prop_assert_eq!(applied, end - start);
            mid_json = Some(serde_json::to_string(&chunk_reducer.finish()).unwrap());
        }

        let final_reducer = SnapshotReducer::from_snapshot_json(mid_json.as_deref()).unwrap();
        prop_assert_eq!(final_reducer.snapshot_seq(), expected_seq);
        prop_assert_eq!(final_reducer.max_hlc(), expected_hlc.as_str());
        prop_assert_eq!(final_reducer.referenced_assets(), expected_refs);
        prop_assert_eq!(final_reducer.finish(), expected_snap);
    }

    #[test]
    fn snapshot_reducer_preserves_referential_integrity_and_replay_idempotence(ops in arb_op_stream()) {
        let mut reducer = SnapshotReducer::new();
        for (seq, op) in &ops {
            reducer.apply_op(Some(*seq), op).unwrap();
        }
        let snap = reducer.to_snapshot();

        // Referential integrity: no tombstoned deck/card survives, no orphan card/review_log survives
        let tomb_ids: std::collections::HashSet<&str> =
            snap.tombstones.iter().map(|t| t.id.as_str()).collect();
        let log_tomb_ids: std::collections::HashSet<&str> =
            snap.review_log_tombstones.iter().map(|t| t.id.as_str()).collect();
        let deck_ids: std::collections::HashSet<&str> =
            snap.decks.iter().map(|d| d.id.as_str()).collect();
        let card_ids: std::collections::HashSet<&str> =
            snap.cards.iter().map(|c| c.id.as_str()).collect();

        for deck in &snap.decks {
            prop_assert!(!tomb_ids.contains(deck.id.as_str()));
        }
        for card in &snap.cards {
            prop_assert!(!tomb_ids.contains(card.id.as_str()));
            prop_assert!(!tomb_ids.contains(card.deck_id.as_str()));
            prop_assert!(deck_ids.contains(card.deck_id.as_str()));
        }
        for log in &snap.review_logs {
            prop_assert!(!log_tomb_ids.contains(log.id()));
            prop_assert!(!tomb_ids.contains(log.deck_id()));
            prop_assert!(!tomb_ids.contains(log.card_id()));
            prop_assert!(deck_ids.contains(log.deck_id()));
            prop_assert!(card_ids.contains(log.card_id()));
        }

        // Immediate per-op idempotence: applying any op twice in a row never mutates state on the 2nd call.
        let mut single_replay = SnapshotReducer::new();
        for (seq, op) in &ops {
            single_replay.apply_op(Some(*seq), op).unwrap();
            let before = single_replay.to_snapshot();
            let changed = single_replay.apply_op(Some(*seq), op).unwrap();
            prop_assert!(!changed, "immediate duplicate application of op {seq} must be a no-op");
            prop_assert_eq!(single_replay.to_snapshot(), before);
        }
        prop_assert_eq!(single_replay.to_snapshot(), snap);

        // Full-stream replay idempotence once all causal tiers (Deck -> Card -> Patch/Review) are present:
        // pass 1 creates decks, pass 2 creates cards, pass 3 applies patches/reviews -> pass 4 must be a strict fixed point.
        for _ in 0..2 {
            for (seq, op) in &ops {
                reducer.apply_op(Some(*seq), op).unwrap();
            }
        }
        let stabilized = reducer.to_snapshot();
        for (seq, op) in &ops {
            let changed = reducer.apply_op(Some(*seq), op).unwrap();
            prop_assert!(!changed, "replaying stabilized op stream must be idempotent");
        }
        prop_assert_eq!(reducer.to_snapshot(), stabilized);
    }
}

#[test]
fn hlc_boundary_and_error_display_edges() {
    let wall_err = Hlc::new(MAX_HLC_WALL_MS + 1, 0, "dev00001").unwrap_err();
    assert!(wall_err.to_string().contains("timestamp out of range"));

    let counter_err = Hlc::new(100, MAX_HLC_COUNTER + 1, "dev00001").unwrap_err();
    assert!(counter_err.to_string().contains("counter out of range"));

    let tick_range_err = Hlc::tick(None, (MAX_HLC_WALL_MS + 1) as i64, "dev00001").unwrap_err();
    assert!(tick_range_err
        .to_string()
        .contains("clock timestamp out of range"));

    let max_hlc = Hlc::new(MAX_HLC_WALL_MS, MAX_HLC_COUNTER, "dev00001").unwrap();
    let exhausted = Hlc::tick(Some(&max_hlc), MAX_HLC_WALL_MS as i64, "dev00001").unwrap_err();
    assert!(exhausted.to_string().contains("exhausted"));

    let json_err: ReduceError = serde_json::from_str::<CompactedSnapshot>("{bad")
        .unwrap_err()
        .into();
    assert!(json_err.to_string().contains("invalid JSON"));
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

    // Blank/None snapshot JSON produces empty reducer
    assert_eq!(
        SnapshotReducer::from_snapshot_json(Some("   "))
            .unwrap()
            .finish(),
        CompactedSnapshot::default()
    );

    let h1 = Hlc::new(1000, 0, "dev00001").unwrap().to_string();
    let h2 = Hlc::new(2000, 0, "dev00001").unwrap().to_string();
    let dirty = CompactedSnapshot {
        schema_version: COMPACTED_SNAPSHOT_SCHEMA_VERSION,
        snapshot_seq: 10,
        max_hlc: h2.clone(),
        decks: vec![
            SnapshotDeck {
                id: "live-deck".into(),
                name: "Live".into(),
                color: "#7e6cff".into(),
                settings: DeckSettings::default(),
                created_at: 1000,
                updated_at: 1000,
                hlc: h1.clone(),
            },
            SnapshotDeck {
                id: "dead-deck".into(),
                name: "Dead".into(),
                color: "#7e6cff".into(),
                settings: DeckSettings::default(),
                created_at: 1000,
                updated_at: 1000,
                hlc: h1.clone(),
            },
        ],
        cards: vec![
            SnapshotCard {
                id: "live-card".into(),
                deck_id: "live-deck".into(),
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
            },
            SnapshotCard {
                id: "orphan-card".into(),
                deck_id: "missing-deck".into(),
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
            },
            SnapshotCard {
                id: "tombstoned-card".into(),
                deck_id: "live-deck".into(),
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
            },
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
        ],
        tombstones: vec![
            SnapshotTombstone {
                id: "dead-deck".into(),
                kind: TombstoneKind::Deck,
                deleted_at: 1200,
                hlc: h1.clone(),
            },
            // Duplicate tombstone with newer HLC/deleted_at exercises merge path
            SnapshotTombstone {
                id: "dead-deck".into(),
                kind: TombstoneKind::Deck,
                deleted_at: 1500,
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
    assert_eq!(clean.review_logs.len(), 1);
    assert_eq!(clean.review_logs[0].id(), "live-log");
    assert_eq!(clean.review_logs[0].reviewed_at(), 1500);
    assert_eq!(clean.review_logs[0].grade(), Grade::Good);
    assert_eq!(clean.tombstones.len(), 2);
    let dead_tomb = clean
        .tombstones
        .iter()
        .find(|t| t.id == "dead-deck")
        .unwrap();
    assert_eq!(dead_tomb.deleted_at, 1500);
    assert_eq!(dead_tomb.hlc, h2);
}

#[test]
fn deck_settings_fsrs_state_and_provenance_validation_edges() {
    let mut settings = DeckSettings::default();
    assert!(settings.validate_bounds().is_ok());

    settings.desired_retention = f64::NAN;
    assert!(settings.validate_bounds().is_err());
    settings.desired_retention = 0.69;
    assert!(settings.validate_bounds().is_err());
    settings.desired_retention = 0.9;

    settings.minimum_interval = 0;
    assert!(settings.validate_bounds().is_err());
    settings.minimum_interval = 366;
    assert!(settings.validate_bounds().is_err());
    settings.minimum_interval = 1;

    settings.maximum_interval = 0;
    assert!(settings.validate_bounds().is_err());
    settings.maximum_interval = MAX_MAXIMUM_INTERVAL_DAYS + 1;
    assert!(settings.validate_bounds().is_err());
    settings.maximum_interval = 365;

    settings.leech_threshold = 0;
    assert!(settings.validate_bounds().is_err());
    settings.leech_threshold = 100;
    assert!(settings.validate_bounds().is_err());
    settings.leech_threshold = 8;

    settings.fsrs_weights = Some(vec![f64::MAX]); // overflows f32 to inf
    assert!(settings.validate_bounds().is_err());
    settings.fsrs_weights = Some(vec![0.4, 0.6]);
    settings.insertion_order = InsertionOrder::Random;
    settings.leech_action = LeechAction::Suspend;
    assert!(settings.validate_bounds().is_ok());

    let mut fsrs = FsrsState::initial(1_000);
    assert_eq!(fsrs.card_state(), Some(FsrsCardState::New));
    assert!(fsrs.is_new());
    assert!(!fsrs.is_review());
    assert!(fsrs.validate().is_ok());

    fsrs.state = 4;
    assert_eq!(fsrs.card_state(), None);
    assert!(fsrs.validate().is_err());
    fsrs.state = FsrsState::STATE_REVIEW;
    assert!(fsrs.is_review());

    fsrs.stability = -1.0;
    assert!(fsrs.validate().is_err());
    fsrs.stability = 1.0;

    fsrs.difficulty = f32::INFINITY;
    assert!(fsrs.validate().is_err());
    fsrs.difficulty = 5.0;

    fsrs.stability_fast = Some(-0.1);
    assert!(fsrs.validate().is_err());
    fsrs.reps = 1;
    fsrs.stability_fast = Some(0.0);
    assert!(fsrs.validate().is_err());
    fsrs.stability_fast = Some(0.5);

    fsrs.stability = 0.0;
    assert!(fsrs.validate().is_err());
    fsrs.stability = 2.0;

    fsrs.due = MAX_VALID_TIMESTAMP_MS + 1;
    assert!(fsrs.validate().is_err());
    fsrs.due = 1_000;

    fsrs.last_review = Some(-MAX_VALID_TIMESTAMP_MS - 1);
    assert!(fsrs.validate().is_err());
    fsrs.last_review = Some(1_000);
    assert!(fsrs.validate().is_ok());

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
}
