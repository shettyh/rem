use rem_core::{
    parse_backup_json, Collection, CollectionError, DeckPatch, DeckSettings, DraftDecision,
    FsrsState, Grade, InsertionOrder, LeechAction, NewDraftInput, ProposalMetadata, ProposalMode,
    StudyRequest, StudySession, MAX_MAXIMUM_INTERVAL_DAYS, MAX_VALID_TIMESTAMP_MS,
};
use tempfile::TempDir;

fn open_temp_collection() -> (TempDir, Collection) {
    let dir = TempDir::new().unwrap();
    let coll = Collection::open(dir.path().join("rem.sqlite")).unwrap();
    (dir, coll)
}

#[test]
fn backup_export_preview_and_import_round_trips_full_metadata_and_reviews() {
    let (_d1, source) = open_temp_collection();
    let deck = source.create_deck("CS::Systems", 1_000).unwrap();
    source
        .update_deck(
            &deck.id,
            DeckPatch {
                name: None,
                color: Some("#e8638c".into()),
                icon: Some(Some("💻".into())),
                settings: Some(DeckSettings {
                    new_per_day: 15,
                    max_reviews: 200,
                    learn_steps: "1m 5m".into(),
                    insertion_order: InsertionOrder::Random,
                    relearn_steps: "10m".into(),
                    minimum_interval: 2,
                    leech_threshold: 5,
                    leech_action: LeechAction::Suspend,
                    bury_related: false,
                    show_timer: true,
                    desired_retention: 0.92,
                    maximum_interval: 3650,
                    fsrs_weights: None,
                }),
            },
            1_010,
        )
        .unwrap();

    // Create a card via draft acceptance so provenance is persisted, plus a cloze card
    let proposed = source
        .propose_drafts(
            &deck.id,
            vec![NewDraftInput {
                front: "What does ACID stand for?".into(),
                back: "Atomicity, Consistency, Isolation, Durability".into(),
                tags: vec!["db".into(), "systems".into()],
                rationale: Some("Core database property".into()),
                sources: vec![rem_core::DraftSource {
                    locator: "ddia:ch7".into(),
                    label: Some("DDIA".into()),
                }],
            }],
            ProposalMetadata {
                proposed_by: Some("cli".into()),
            },
            1_020,
            ProposalMode::Create,
        )
        .unwrap();
    let draft = match &proposed.outcomes[0] {
        rem_core::DraftProposalOutcome::Created(draft) => draft.clone(),
        other => panic!("expected created draft, got {other:?}"),
    };
    let resolved = source
        .resolve_draft(
            &draft.id,
            draft.revision,
            DraftDecision::Accept {
                deck_id: deck.id.clone(),
                card: rem_core::NewCardInput {
                    front: draft.front,
                    back: draft.back,
                    tags: draft.tags,
                },
            },
            1_025,
        )
        .unwrap();
    let card = match resolved {
        rem_core::DraftResolution::Accepted(card) => card,
        other => panic!("expected accepted card, got {other:?}"),
    };

    let cloze_cards = source
        .create_card_or_cloze(
            &deck.id,
            "SQL {{c1::ACID}} guarantees {{c2::durability}}",
            "Extra",
            vec!["sql".into()],
            1_030,
        )
        .unwrap();
    assert_eq!(cloze_cards.len(), 2);

    // Grade Easy so the card immediately graduates through FSRS and records a persisted review log.
    let mut session =
        StudySession::start(&source, StudyRequest::deck(deck.id.clone()), 2_000).unwrap();
    session.reveal(2_000).unwrap();
    session.grade(&source, Grade::Easy, 2_000).unwrap();
    source
        .update_card(
            &card.id,
            rem_core::CardPatch {
                suspended: Some(true),
                ..Default::default()
            },
            2_500,
        )
        .unwrap();

    let exported = source.export_backup_json(3_000).unwrap();

    // Preview on a target that already has CS::Systems -> classified as replaced; Unrelated stays untouched.
    let (_d2, target) = open_temp_collection();
    target.create_deck("CS::Systems", 500).unwrap();
    let unrelated = target.create_deck("Unrelated", 500).unwrap();
    let unrelated_card = target
        .create_card(&unrelated.id, "Keep Q", "Keep A", vec!["keep".into()], 510)
        .unwrap();

    let preview = target.preview_backup_json(&exported, 4_000).unwrap();
    assert_eq!(preview.added, Vec::<String>::new());
    assert_eq!(
        preview.replaced,
        vec!["CS".to_owned(), "CS::Systems".to_owned()]
    );
    assert_eq!(preview.total_cards, 3);

    // Import replaces CS and CS::Systems and preserves reviews, provenance, settings, and suspension.
    let result = target.import_backup_json(&exported, 4_000).unwrap();
    assert!(result.added.is_empty());
    assert_eq!(
        result.replaced,
        vec!["CS".to_owned(), "CS::Systems".to_owned()]
    );

    let decks = target.list_decks().unwrap();
    let imported_deck = decks.iter().find(|d| d.name == "CS::Systems").unwrap();
    assert_eq!(imported_deck.color, "#e8638c");
    assert_eq!(imported_deck.icon.as_deref(), Some("💻"));
    assert_eq!(imported_deck.settings.new_per_day, 15);
    assert_eq!(imported_deck.settings.max_reviews, 200);
    assert_eq!(imported_deck.settings.learn_steps, "1m 5m");
    assert_eq!(
        imported_deck.settings.insertion_order,
        InsertionOrder::Random
    );
    assert_eq!(imported_deck.settings.relearn_steps, "10m");
    assert_eq!(imported_deck.settings.minimum_interval, 2);
    assert_eq!(imported_deck.settings.leech_threshold, 5);
    assert_eq!(imported_deck.settings.leech_action, LeechAction::Suspend);
    assert!(!imported_deck.settings.bury_related);
    assert!(imported_deck.settings.show_timer);
    assert!((imported_deck.settings.desired_retention - 0.92).abs() < 1e-9);
    assert_eq!(imported_deck.settings.maximum_interval, 3650);
    assert_eq!(imported_deck.settings.fsrs_weights, None);

    // Unrelated deck and its card remain intact after importing CS::Systems.
    let kept_unrelated = decks.iter().find(|d| d.name == "Unrelated").unwrap();
    assert_eq!(kept_unrelated.id, unrelated.id);
    let kept_unrelated_cards = target.list_cards(&kept_unrelated.id).unwrap();
    assert_eq!(kept_unrelated_cards.len(), 1);
    assert_eq!(kept_unrelated_cards[0].id, unrelated_card.id);
    assert_eq!(kept_unrelated_cards[0].front, "Keep Q");

    let imported_cards = target.list_cards(&imported_deck.id).unwrap();
    assert_eq!(imported_cards.len(), 3);
    let acid_card = imported_cards
        .iter()
        .find(|c| c.front.contains("ACID stand for"))
        .unwrap();
    assert!(acid_card.suspended);
    assert_eq!(acid_card.tags, vec!["db".to_owned(), "systems".to_owned()]);
    assert_eq!(
        acid_card.provenance.rationale.as_deref(),
        Some("Core database property")
    );
    assert_eq!(acid_card.provenance.sources.len(), 1);
    assert_eq!(acid_card.provenance.sources[0].locator, "ddia:ch7");
    assert_eq!(
        acid_card.provenance.sources[0].label.as_deref(),
        Some("DDIA")
    );
    assert_eq!(acid_card.provenance.proposed_by.as_deref(), Some("cli"));

    // Both cloze siblings round-trip and share the same sibling_group_id.
    let cloze_one = imported_cards
        .iter()
        .find(|c| c.cloze_index == Some(1))
        .unwrap();
    let cloze_two = imported_cards
        .iter()
        .find(|c| c.cloze_index == Some(2))
        .unwrap();
    assert!(cloze_one.sibling_group_id.is_some());
    assert_eq!(cloze_one.sibling_group_id, cloze_two.sibling_group_id);

    // Review logs and FSRS scheduling state round-trip onto the graded card.
    let imported_logs = target.list_review_logs(&imported_deck.id).unwrap();
    assert_eq!(imported_logs.len(), 1);
    assert_eq!(imported_logs[0].grade, Grade::Easy);
    assert_eq!(imported_logs[0].reviewed_at, 2_000);
    let reviewed_card = imported_cards
        .iter()
        .find(|c| c.id == imported_logs[0].card_id)
        .expect("review log must reference an imported card");
    assert!(reviewed_card.scheduling.reps > 0);
    assert!(reviewed_card.scheduling.stability > 0.0);
    assert_eq!(reviewed_card.scheduling.last_review, Some(2_000));

    // Preview on a fresh collection classifies CS and CS::Systems as added.
    let (_d3, fresh) = open_temp_collection();
    let fresh_preview = fresh.preview_backup_json(&exported, 4_000).unwrap();
    assert_eq!(
        fresh_preview.added,
        vec!["CS".to_owned(), "CS::Systems".to_owned()]
    );
    assert!(fresh_preview.replaced.is_empty());
}

#[test]
fn parse_backup_json_handles_legacy_sm2_omitted_format_and_lenient_fields() {
    let valid_weights: Vec<f64> = fsrs::DEFAULT_PARAMETERS
        .iter()
        .map(|&w| (f64::from(w) * 10_000.0).round() / 10_000.0)
        .collect();

    let raw = serde_json::json!({
        "version": 1,
        "decks": [
            {
                "name": "  Legacy :: Deck  ",
                "createdAt": 1700000000000.4,
                "color": "   ",
                "settings": {
                    "newPerDay": 50000,
                    "maxReviews": 50000,
                    "learnSteps": " 1m 10m ",
                    "insertionOrder": "random",
                    "relearnSteps": " 10m ",
                    "minimumInterval": 999,
                    "leechThreshold": 0,
                    "leechAction": "suspend",
                    "buryRelated": false,
                    "showTimer": true,
                    "desiredRetention": 1.5,
                    "maximumInterval": 999999,
                    "fsrsWeights": [1.0, "bad"]
                },
                "cards": [{
                    "front": "Legacy Q",
                    "back": "Legacy A",
                    "createdAt": 1700000000000i64,
                    "updatedAt": 1700000000500.6,
                    "tags": ["legacy"],
                    "suspended": false,
                    "lastAgainAt": null,
                    "scheduling": {
                        "due": 1700000001000i64,
                        "repetitions": 3,
                        "intervalDays": 12,
                        "easeFactor": 2.5
                    },
                    "reviews": [
                        { "reviewedAt": 1700000000100i64, "grade": "again" },
                        { "reviewedAt": 1700000000200i64, "grade": "hard" },
                        { "reviewedAt": 1700000000300i64, "grade": "good" },
                        { "reviewedAt": 1700000000400i64, "grade": "easy" }
                    ],
                    "sources": [
                        "not-an-object",
                        { "locator": "   " },
                        { "locator": " ch1.md ", "label": "  " }
                    ],
                    "siblingGroupId": "  ",
                    "clozeIndex": 0
                }]
            },
            {
                "name": "ValidWeights",
                "createdAt": 1700000000000i64,
                "settings": {
                    "fsrsWeights": valid_weights
                },
                "cards": []
            },
            {
                "name": "WrongLengthWeights",
                "createdAt": 1700000000000i64,
                "settings": {
                    "fsrsWeights": [0.4, 0.6, 1.2]
                },
                "cards": []
            }
        ]
    })
    .to_string();

    let parsed = parse_backup_json(&raw, 9_999).unwrap();
    assert_eq!(parsed.len(), 3);

    let deck = &parsed[0];
    assert_eq!(deck.name, "Legacy::Deck");
    assert_eq!(deck.created_at, 1_700_000_000_000);
    assert_eq!(deck.color, None);
    assert_eq!(deck.settings.new_per_day, 9_999);
    assert_eq!(deck.settings.max_reviews, 9_999);
    assert_eq!(deck.settings.learn_steps, "1m 10m");
    assert_eq!(deck.settings.insertion_order, InsertionOrder::Random);
    assert_eq!(deck.settings.relearn_steps, "10m");
    assert_eq!(deck.settings.minimum_interval, 1); // out-of-range 999 ignored
    assert_eq!(deck.settings.leech_threshold, 8); // out-of-range 0 ignored
    assert_eq!(deck.settings.leech_action, LeechAction::Suspend);
    assert!(!deck.settings.bury_related);
    assert!(deck.settings.show_timer);
    assert_eq!(deck.settings.desired_retention, 0.9); // out-of-range 1.5 ignored
    assert_eq!(deck.settings.maximum_interval, MAX_MAXIMUM_INTERVAL_DAYS); // 999999 clamped
    assert_eq!(deck.settings.fsrs_weights, None); // non-numeric element ignored

    let card = &deck.cards[0];
    assert_eq!(card.updated_at, 1_700_000_000_501);
    assert_eq!(card.scheduling, FsrsState::initial(9_999));
    assert_eq!(card.reviews.len(), 4);
    assert_eq!(card.reviews[0].grade, Grade::Again);
    assert_eq!(card.reviews[1].grade, Grade::Hard);
    assert_eq!(card.reviews[2].grade, Grade::Good);
    assert_eq!(card.reviews[3].grade, Grade::Easy);
    assert_eq!(card.provenance.sources.len(), 1);
    assert_eq!(card.provenance.sources[0].locator, "ch1.md");
    assert_eq!(card.provenance.sources[0].label, None);
    assert_eq!(card.sibling_group_id, None);
    assert_eq!(card.cloze_index, None);

    // Valid FSRS weights are preserved; finite wrong-length weights are leniently ignored.
    assert_eq!(parsed[1].settings.fsrs_weights, Some(valid_weights));
    assert_eq!(parsed[2].settings.fsrs_weights, None);
}

#[test]
fn parse_backup_json_rejects_malformed_envelopes_duplicate_decks_and_bad_scheduling() {
    let invalid_cases = vec![
        "not json".to_owned(),
        "[]".to_owned(),
        r#"{"format":"other","version":1,"decks":[]}"#.to_owned(),
        r#"{"format":"rem-backup","version":2,"decks":[]}"#.to_owned(),
        r#"{"format":"rem-backup","version":1}"#.to_owned(),
        // Duplicate normalized deck names
        serde_json::json!({
            "format": "rem-backup",
            "version": 1,
            "decks": [
                { "name": "CS::Rust", "createdAt": 1000, "cards": [] },
                { "name": " CS :: Rust ", "createdAt": 2000, "cards": [] }
            ]
        })
        .to_string(),
        // Blank card front
        serde_json::json!({
            "format": "rem-backup",
            "version": 1,
            "decks": [{
                "name": "BlankFront",
                "createdAt": 1000,
                "cards": [{
                    "front": "   ",
                    "back": "A",
                    "createdAt": 1000,
                    "updatedAt": 1000,
                    "scheduling": {
                        "kind": "fsrs",
                        "stability": 0.0,
                        "difficulty": 0.0,
                        "reps": 0,
                        "lapses": 0,
                        "state": 0,
                        "due": 1000
                    }
                }]
            }]
        })
        .to_string(),
        // Invalid FSRS state > 3
        serde_json::json!({
            "format": "rem-backup",
            "version": 1,
            "decks": [{
                "name": "BadState",
                "createdAt": 1000,
                "cards": [{
                    "front": "Q",
                    "back": "A",
                    "createdAt": 1000,
                    "updatedAt": 1000,
                    "scheduling": {
                        "kind": "fsrs",
                        "stability": 1.0,
                        "difficulty": 5.0,
                        "reps": 1,
                        "lapses": 0,
                        "state": 9,
                        "due": 1000
                    }
                }]
            }]
        })
        .to_string(),
        // Negative stability
        serde_json::json!({
            "format": "rem-backup",
            "version": 1,
            "decks": [{
                "name": "NegStab",
                "createdAt": 1000,
                "cards": [{
                    "front": "Q",
                    "back": "A",
                    "createdAt": 1000,
                    "updatedAt": 1000,
                    "scheduling": {
                        "kind": "fsrs",
                        "stability": -2.0,
                        "difficulty": 5.0,
                        "reps": 0,
                        "lapses": 0,
                        "state": 0,
                        "due": 1000
                    }
                }]
            }]
        })
        .to_string(),
        // f32 stability overflow (finite f64::MAX casts to f32::INFINITY)
        serde_json::json!({
            "format": "rem-backup",
            "version": 1,
            "decks": [{
                "name": "OverflowStab",
                "createdAt": 1000,
                "cards": [{
                    "front": "Q",
                    "back": "A",
                    "createdAt": 1000,
                    "updatedAt": 1000,
                    "scheduling": {
                        "kind": "fsrs",
                        "stability": f64::MAX,
                        "difficulty": 5.0,
                        "reps": 1,
                        "lapses": 0,
                        "state": 2,
                        "due": 1000
                    }
                }]
            }]
        })
        .to_string(),
        // Out-of-range timestamp
        serde_json::json!({
            "format": "rem-backup",
            "version": 1,
            "decks": [{
                "name": "BadTime",
                "createdAt": MAX_VALID_TIMESTAMP_MS + 100,
                "cards": []
            }]
        })
        .to_string(),
        // Unknown grade in reviews
        serde_json::json!({
            "format": "rem-backup",
            "version": 1,
            "decks": [{
                "name": "BadReview",
                "createdAt": 1000,
                "cards": [{
                    "front": "Q",
                    "back": "A",
                    "createdAt": 1000,
                    "updatedAt": 1000,
                    "scheduling": {
                        "kind": "fsrs",
                        "stability": 0.0,
                        "difficulty": 0.0,
                        "reps": 0,
                        "lapses": 0,
                        "state": 0,
                        "due": 1000
                    },
                    "reviews": [{ "reviewedAt": 1000, "grade": "brilliant" }]
                }]
            }]
        })
        .to_string(),
        // Unknown scheduling shape (neither fsrs nor legacy SM-2)
        serde_json::json!({
            "format": "rem-backup",
            "version": 1,
            "decks": [{
                "name": "UnknownSched",
                "createdAt": 1000,
                "cards": [{
                    "front": "Q",
                    "back": "A",
                    "createdAt": 1000,
                    "updatedAt": 1000,
                    "scheduling": { "due": 1000 }
                }]
            }]
        })
        .to_string(),
    ];

    for case in invalid_cases {
        let err = parse_backup_json(&case, 1_000);
        assert!(
            matches!(err, Err(CollectionError::InvalidInput(_))),
            "expected InvalidInput for malformed backup: {case}, got {err:?}"
        );
    }
}

#[test]
fn backup_empty_fsrs_weights_is_leniently_dropped_and_imports_cleanly() {
    let now = 1_760_000_000_000;
    let json = serde_json::json!({
        "format": "rem-backup",
        "version": 1,
        "decks": [{
            "name": "Edge::Deck",
            "createdAt": now - 5_000,
            "settings": {
                "fsrsWeights": []
            },
            "cards": [{
                "front": "Question",
                "back": "Answer",
                "tags": [],
                "createdAt": now - 4_000,
                "updatedAt": now - 3_000,
                "scheduling": {
                    "kind": "fsrs",
                    "due": now,
                    "stability": 2.5,
                    "difficulty": 5.0,
                    "reps": 1,
                    "lapses": 0,
                    "state": 2,
                    "step": 0,
                    "lastReview": now - 1_000
                }
            }]
        }]
    })
    .to_string();

    let (_dir, col) = open_temp_collection();
    let parsed = parse_backup_json(&json, now).expect("parse_backup_json succeeds");
    assert_eq!(parsed.len(), 1);
    assert_eq!(
        parsed[0].settings.fsrs_weights, None,
        "empty fsrsWeights must be leniently dropped to None"
    );

    let preview = col
        .preview_backup_json(&json, now)
        .expect("preview_backup_json succeeds");
    assert_eq!(preview.total_cards, 1);

    let imported = col
        .import_backup_json(&json, now)
        .expect("import_backup_json must succeed when preview_backup_json succeeds");
    assert_eq!(imported.added, vec!["Edge::Deck".to_owned()]);
}

#[test]
fn export_backup_disambiguates_duplicate_deck_names_and_preserves_hierarchy() {
    let now = 1_760_000_000_000;
    let (_src_dir, src) = open_temp_collection();

    // Create duplicate root decks, a colliding "CS (2)" deck, a child under "CS", and a duplicate child.
    let cs_1 = src.create_deck("CS", now).unwrap();
    let cs_2 = src.create_deck("CS", now + 1).unwrap();
    let cs_3 = src.create_deck("CS", now + 2).unwrap();
    let cs_named_2 = src.create_deck("CS (2)", now + 3).unwrap();
    let cs_rust_1 = src.create_deck("CS::Rust", now + 4).unwrap();
    let cs_rust_2 = src.create_deck("CS::Rust", now + 5).unwrap();

    src.create_card(&cs_1.id, "Q cs1", "A1", vec![], now + 10)
        .unwrap();
    src.create_card(&cs_2.id, "Q cs2", "A2", vec![], now + 11)
        .unwrap();
    src.create_card(&cs_3.id, "Q cs3", "A3", vec![], now + 12)
        .unwrap();
    src.create_card(&cs_named_2.id, "Q cs_named_2", "A4", vec![], now + 13)
        .unwrap();
    src.create_card(&cs_rust_1.id, "Q rust1", "A5", vec![], now + 14)
        .unwrap();
    src.create_card(&cs_rust_2.id, "Q rust2", "A6", vec![], now + 15)
        .unwrap();

    let exported = src.export_backup_json(now + 20).unwrap();
    let parsed = parse_backup_json(&exported, now + 30)
        .expect("exported backup with duplicate deck names must be parseable");

    let exported_names: Vec<&str> = parsed.iter().map(|d| d.name.as_str()).collect();
    assert_eq!(
        exported_names,
        vec![
            "CS",
            "CS (3)",
            "CS (4)",
            "CS (2)",
            "CS::Rust",
            "CS::Rust (2)",
        ]
    );

    let (_dst_dir, dst) = open_temp_collection();
    let preview = dst
        .preview_backup_json(&exported, now + 30)
        .expect("preview_backup_json succeeds");
    assert_eq!(preview.total_cards, 6);
    assert_eq!(preview.added.len(), 6);

    dst.import_backup_json(&exported, now + 30)
        .expect("exported backup must be restorable via import_backup_json");

    let imported_decks = dst.list_decks().unwrap();
    assert_eq!(imported_decks.len(), 6);

    // Every deck kept its exact card and "CS::Rust" remained a child of the first "CS".
    for (expected_name, expected_front) in [
        ("CS", "Q cs1"),
        ("CS (3)", "Q cs2"),
        ("CS (4)", "Q cs3"),
        ("CS (2)", "Q cs_named_2"),
        ("CS::Rust", "Q rust1"),
        ("CS::Rust (2)", "Q rust2"),
    ] {
        let deck = imported_decks
            .iter()
            .find(|d| d.name == expected_name)
            .unwrap_or_else(|| panic!("missing imported deck {expected_name}"));
        let cards = dst.list_cards(&deck.id).unwrap();
        assert_eq!(cards.len(), 1);
        assert_eq!(cards[0].front, expected_front);
    }
}
