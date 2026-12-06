use rem_core::{
    parse_backup_json, Collection, DeckPatch, DeckSettings, DraftDecision, FsrsState, Grade,
    InsertionOrder, LeechAction, NewDraftInput, ProposalMetadata, ProposalMode, StudyRequest,
    StudySession, MAX_VALID_TIMESTAMP_MS,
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

    let mut session =
        StudySession::start(&source, StudyRequest::deck(deck.id.clone()), 2_000).unwrap();
    session.reveal(2_000).unwrap();
    session.grade(&source, Grade::Good, 2_000).unwrap();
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

    // Preview on a target that already has CS::Systems -> classified as replaced
    let (_d2, target) = open_temp_collection();
    target.create_deck("CS::Systems", 500).unwrap();
    target.create_deck("Unrelated", 500).unwrap();

    let preview = target.preview_backup_json(&exported, 4_000).unwrap();
    assert_eq!(preview.added, Vec::<String>::new());
    assert_eq!(
        preview.replaced,
        vec!["CS".to_owned(), "CS::Systems".to_owned()]
    );
    assert_eq!(preview.total_cards, 3);

    // Import replaces CS and CS::Systems and preserves reviews, provenance, settings, and suspension
    let result = target.import_backup_json(&exported, 4_000).unwrap();
    assert!(result.added.is_empty());
    assert_eq!(
        result.replaced,
        vec!["CS".to_owned(), "CS::Systems".to_owned()]
    );

    let decks = target.list_decks().unwrap();
    let imported_deck = decks.iter().find(|d| d.name == "CS::Systems").unwrap();
    assert_eq!(imported_deck.color, "#e8638c");
    assert_eq!(
        imported_deck.settings.insertion_order,
        InsertionOrder::Random
    );
    assert_eq!(imported_deck.settings.leech_action, LeechAction::Suspend);
    assert_eq!(imported_deck.settings.minimum_interval, 2);
    assert!(imported_deck.settings.show_timer);
    assert!(!imported_deck.settings.bury_related);

    let imported_cards = target.list_cards(&imported_deck.id).unwrap();
    assert_eq!(imported_cards.len(), 3);
    let acid_card = imported_cards
        .iter()
        .find(|c| c.front.contains("ACID stand for"))
        .unwrap();
    assert!(acid_card.suspended);
    assert_eq!(
        acid_card.provenance.rationale.as_deref(),
        Some("Core database property")
    );
    assert_eq!(acid_card.provenance.sources.len(), 1);
    let cloze_one = imported_cards
        .iter()
        .find(|c| c.cloze_index == Some(1))
        .unwrap();
    assert!(cloze_one.sibling_group_id.is_some());

    // Preview on a fresh collection classifies CS and CS::Systems as added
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
    let raw = serde_json::json!({
        "version": 1,
        "decks": [{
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
        }]
    })
    .to_string();

    let parsed = parse_backup_json(&raw, 9_999).unwrap();
    assert_eq!(parsed.len(), 1);
    let deck = &parsed[0];
    assert_eq!(deck.name, "Legacy::Deck");
    assert_eq!(deck.color, None);
    assert_eq!(deck.settings.new_per_day, 9_999);
    assert_eq!(deck.settings.max_reviews, 9_999);
    assert_eq!(deck.settings.minimum_interval, 1); // out-of-range 999 ignored
    assert_eq!(deck.settings.leech_threshold, 8); // out-of-range 0 ignored
    assert_eq!(deck.settings.desired_retention, 0.9); // out-of-range 1.5 ignored
    assert_eq!(deck.settings.fsrs_weights, None); // invalid weights array ignored

    let card = &deck.cards[0];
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
        assert!(
            parse_backup_json(&case, 1_000).is_err(),
            "expected malformed backup to be rejected: {case}"
        );
    }
}
