use std::sync::{Arc, Barrier};
use std::thread;

use rem_core::{
    validate_deck_color, CardPatch, Collection, CollectionError, DeckPatch, DeckSettings,
    DuplicatePolicy, NewCardInput, SyncOp,
};
use tempfile::tempdir;

fn collection() -> (tempfile::TempDir, Collection) {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("collection.sqlite3")).unwrap();
    (temp, collection)
}

#[test]
fn create_deck_owns_defaults_and_is_visible_to_another_connection() {
    let (temp, collection) = collection();

    let deck = collection.create_deck("  Spanish  ", 100).unwrap();

    assert!(!deck.id.is_empty());
    assert_eq!(deck.name, "Spanish");
    assert_eq!(deck.created_at, 100);
    assert_eq!(deck.updated_at, 100);
    assert!(deck.color.starts_with('#'));
    assert_eq!(deck.settings.new_per_day, 20);
    assert_eq!(collection.sync_revision().unwrap(), 1);

    let second = Collection::open(temp.path().join("collection.sqlite3")).unwrap();
    assert_eq!(second.get_deck(&deck.id).unwrap(), Some(deck.clone()));
    assert_eq!(second.list_decks().unwrap(), vec![deck]);
}

#[test]
fn update_deck_patches_only_requested_fields_and_advances_revision() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Spanish", 100).unwrap();
    let settings = DeckSettings {
        new_per_day: 35,
        ..deck.settings.clone()
    };

    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                name: Some("Español".into()),
                color: Some("#2fa86b".into()),
                icon: None,
                settings: Some(settings.clone()),
            },
            200,
        )
        .unwrap();

    let updated = collection.get_deck(&deck.id).unwrap().unwrap();
    assert_eq!(updated.name, "Español");
    assert_eq!(updated.color, "#2fa86b");
    assert_eq!(updated.settings, settings);
    assert_eq!(updated.updated_at, 200);
    assert_eq!(collection.sync_revision().unwrap(), 2);
}

#[test]
fn create_card_owns_initial_state_and_normalizes_user_tags() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Deck", 100).unwrap();

    let card = collection
        .create_card(
            &deck.id,
            "  What is ownership?  ",
            "A compiler-enforced rule.",
            vec![" Rust ".into(), "rust".into(), "LEECH".into()],
            150,
        )
        .unwrap();

    assert_eq!(card.front, "  What is ownership?  ");
    assert_eq!(card.back, "A compiler-enforced rule.");
    assert_eq!(card.tags, vec!["Rust"]);
    assert_eq!(card.scheduling.reps, 0);
    assert_eq!(card.scheduling.due, 150);
    assert!(!card.suspended);
    assert_eq!(collection.get_card(&card.id).unwrap(), Some(card.clone()));
    assert_eq!(collection.list_cards(&deck.id).unwrap(), vec![card]);
    assert_eq!(collection.sync_revision().unwrap(), 2);
}

#[test]
fn create_cards_is_atomic_and_skips_exact_duplicates_inside_the_batch() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Deck", 100).unwrap();
    let repeated = NewCardInput {
        front: "Q1".into(),
        back: "A1".into(),
        tags: vec![" Rust ".into()],
    };

    let result = collection
        .create_cards(
            &deck.id,
            vec![
                repeated.clone(),
                repeated,
                NewCardInput {
                    front: "Q2".into(),
                    back: "A2".into(),
                    tags: vec![],
                },
            ],
            200,
            DuplicatePolicy::Skip,
        )
        .unwrap();

    assert_eq!(result.created.len(), 2);
    assert_eq!(result.duplicates.len(), 1);
    assert_eq!(result.duplicates[0].id, result.created[0].id);
    assert_eq!(collection.list_cards(&deck.id).unwrap().len(), 2);
    assert_eq!(collection.sync_revision().unwrap(), 2);
}

#[test]
fn invalid_batch_rolls_back_and_allow_policy_keeps_intentional_duplicates() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Deck", 100).unwrap();
    let valid = NewCardInput {
        front: "Q".into(),
        back: "A".into(),
        tags: vec![],
    };

    assert!(collection
        .create_cards(
            &deck.id,
            vec![
                valid.clone(),
                NewCardInput {
                    front: "   ".into(),
                    back: "invalid".into(),
                    tags: vec![],
                },
            ],
            200,
            DuplicatePolicy::Allow,
        )
        .is_err());
    assert!(collection.list_cards(&deck.id).unwrap().is_empty());
    assert_eq!(collection.sync_revision().unwrap(), 1);

    let result = collection
        .create_cards(
            &deck.id,
            vec![valid.clone(), valid],
            210,
            DuplicatePolicy::Allow,
        )
        .unwrap();
    assert_eq!(result.created.len(), 2);
    assert!(result.duplicates.is_empty());
}

#[test]
fn update_card_keeps_indexed_due_in_step_with_scheduling_and_due_queries() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Deck", 100).unwrap();
    let card = collection
        .create_card(&deck.id, "Q", "A", vec![], 110)
        .unwrap();
    let scheduling = rem_core::FsrsState {
        stability: 3.0,
        difficulty: 5.0,
        due: 500,
        reps: 1,
        state: 2,
        last_review: Some(200),
        ..card.scheduling.clone()
    };

    collection
        .update_card(
            &card.id,
            CardPatch {
                front: Some("Q2".into()),
                tags: Some(vec![" Topic ".into(), "topic".into()]),
                scheduling: Some(scheduling.clone()),
                ..CardPatch::default()
            },
            200,
        )
        .unwrap();

    let updated = collection.get_card(&card.id).unwrap().unwrap();
    assert_eq!(updated.front, "Q2");
    assert_eq!(updated.back, "A");
    assert_eq!(updated.tags, vec!["Topic"]);
    assert_eq!(updated.scheduling, scheduling);
    assert!(collection.due_cards(&deck.id, 499).unwrap().is_empty());
    assert_eq!(collection.due_cards(&deck.id, 500).unwrap(), vec![updated]);
    assert_eq!(collection.count_due(&deck.id, 500).unwrap(), 1);
}

#[test]
fn suspended_cards_remain_readable_but_leave_the_due_queue() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Deck", 100).unwrap();
    let card = collection
        .create_card(&deck.id, "Q", "A", vec![], 110)
        .unwrap();

    collection
        .update_card(
            &card.id,
            CardPatch {
                tags: Some(vec!["leech".into()]),
                suspended: Some(true),
                ..CardPatch::default()
            },
            120,
        )
        .unwrap();

    let stored = collection.get_card(&card.id).unwrap().unwrap();
    assert_eq!(stored.tags, vec!["leech"]);
    assert!(stored.suspended);
    assert!(collection.due_cards(&deck.id, 1_000).unwrap().is_empty());
    assert_eq!(collection.count_due(&deck.id, 1_000).unwrap(), 0);
}

#[test]
fn concurrent_batch_writers_wait_and_both_commit() {
    let (temp, collection) = collection();
    let path = temp.path().join("collection.sqlite3");
    let deck = collection.create_deck("Deck", 100).unwrap();
    let barrier = Arc::new(Barrier::new(2));
    let mut handles = Vec::new();

    for writer in 0..2 {
        let path = path.clone();
        let deck_id = deck.id.clone();
        let barrier = barrier.clone();
        handles.push(thread::spawn(move || {
            let collection = Collection::open(path).unwrap();
            let cards = (0..25)
                .map(|index| NewCardInput {
                    front: format!("writer-{writer}-card-{index}"),
                    back: "answer".into(),
                    tags: vec![],
                })
                .collect();
            barrier.wait();
            collection
                .create_cards(&deck_id, cards, 200 + writer, DuplicatePolicy::Skip)
                .unwrap();
        }));
    }
    for handle in handles {
        handle.join().unwrap();
    }

    assert_eq!(collection.list_cards(&deck.id).unwrap().len(), 50);
    assert_eq!(collection.sync_revision().unwrap(), 3);
}

#[test]
fn create_deck_with_options_sets_color_reports_ancestors_and_emits_single_sync_op() {
    let (_temp, collection) = collection();
    collection
        .enable_cloud_sync("https://sync.example.com", "acct-1", 50)
        .unwrap();

    assert_eq!(validate_deck_color(" #2FA86B ").unwrap(), "#2fa86b");
    assert!(matches!(
        validate_deck_color("#fff"),
        Err(CollectionError::InvalidInput(_))
    ));
    assert!(matches!(
        validate_deck_color("2fa86b"),
        Err(CollectionError::InvalidInput(_))
    ));
    assert!(matches!(
        validate_deck_color("#zzzzzz"),
        Err(CollectionError::InvalidInput(_))
    ));

    let created = collection
        .create_deck_with_options("Medicine :: Cardiology", Some("#2FA86B"), None, 100)
        .unwrap();

    assert_eq!(created.deck.name, "Medicine::Cardiology");
    assert_eq!(created.deck.color, "#2fa86b");
    assert_eq!(created.created_ancestors.len(), 1);
    assert_eq!(created.created_ancestors[0].name, "Medicine");
    assert_eq!(collection.sync_revision().unwrap(), 1);

    let outbox = collection.pending_outbox_ops(10).unwrap();
    let upserts: Vec<(String, String, String)> = outbox
        .into_iter()
        .filter_map(|op| match op.payload {
            SyncOp::DeckUpsert {
                id, name, color, ..
            } => Some((id, name, color)),
            _ => None,
        })
        .collect();
    assert_eq!(
        upserts,
        vec![
            (
                created.created_ancestors[0].id.clone(),
                "Medicine".to_owned(),
                created.created_ancestors[0].color.clone(),
            ),
            (
                created.deck.id.clone(),
                "Medicine::Cardiology".to_owned(),
                "#2fa86b".to_owned(),
            ),
        ]
    );
}

#[test]
fn ensure_deck_is_atomic_idempotent_and_update_deck_validates_color() {
    let (_temp, collection) = collection();
    let first = match collection
        .ensure_deck("Systems::Storage", Some("#3BA0E8"), None, false, 100)
        .unwrap()
    {
        rem_core::EnsureDeckOutcome::Created(res) => res,
        other => panic!("expected Created, got {other:?}"),
    };
    assert_eq!(first.deck.color, "#3ba0e8");
    assert_eq!(first.created_ancestors.len(), 1);

    let existing = collection
        .ensure_deck("Systems::Storage", Some("#e8638c"), None, false, 200)
        .unwrap();
    assert_eq!(
        existing,
        rem_core::EnsureDeckOutcome::Existing(first.deck.clone())
    );

    let dup = collection
        .ensure_deck("Systems::Storage", None, None, true, 300)
        .unwrap();
    assert!(matches!(dup, rem_core::EnsureDeckOutcome::Created(_)));

    let ambiguous = collection
        .ensure_deck("Systems::Storage", None, None, false, 400)
        .unwrap();
    assert!(matches!(ambiguous, rem_core::EnsureDeckOutcome::Ambiguous(list) if list.len() == 2));

    assert!(matches!(
        collection.update_deck(
            &first.deck.id,
            DeckPatch {
                color: Some("not-a-color".into()),
                ..DeckPatch::default()
            },
            500,
        ),
        Err(CollectionError::InvalidInput(_))
    ));
}

#[test]
fn create_cards_expanding_occlusion_preview_siblings_and_leech_duplicate_matching() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Occlusion", 100).unwrap();
    let img_bytes = b"\x89PNG\r\n\x1a\nfake-png";
    let hash = rem_core::sha256_hex(img_bytes);
    let front = format!(
        "Diagram\n\n```rem-occlusion\n{{\"v\":1,\"image\":\"asset:{hash}\",\"mode\":\"hide-all\",\"masks\":[{{\"id\":1,\"type\":\"rect\",\"x\":0.1,\"y\":0.1,\"w\":0.2,\"h\":0.2}},{{\"id\":2,\"type\":\"rect\",\"x\":0.5,\"y\":0.1,\"w\":0.2,\"h\":0.2}}]}}\n```"
    );

    let preview = collection
        .preview_cards_expanding_occlusion(
            &deck.id,
            vec![NewCardInput {
                front: front.clone(),
                back: "Notes".into(),
                tags: vec!["anatomy".into()],
            }],
            200,
            DuplicatePolicy::Skip,
        )
        .unwrap();
    assert_eq!(preview.len(), 2);
    assert!(!collection.has_asset(&hash).unwrap());

    let created = collection
        .create_cards_expanding_occlusion_with_assets(
            &deck.id,
            vec![NewCardInput {
                front: front.clone(),
                back: "Notes".into(),
                tags: vec!["anatomy".into()],
            }],
            &[rem_core::NewAssetInput {
                bytes: img_bytes.to_vec(),
                mime: "image/png".into(),
            }],
            200,
            DuplicatePolicy::Skip,
        )
        .unwrap();
    assert_eq!(created.len(), 2);
    assert!(collection.has_asset(&hash).unwrap());

    let (card1, card2) = match (&created[0], &created[1]) {
        (rem_core::CardBatchOutcome::Created(c1), rem_core::CardBatchOutcome::Created(c2)) => {
            (c1.clone(), c2.clone())
        }
        other => panic!("expected two created siblings, got {other:?}"),
    };
    let siblings = collection
        .list_card_siblings(card1.sibling_group_id.as_deref().unwrap())
        .unwrap();
    assert_eq!(siblings.len(), 2);

    // Mark sibling #1 with the system `leech` tag: duplicate detection must still return BOTH siblings
    collection
        .update_card(
            &card1.id,
            CardPatch {
                tags: Some(vec!["leech".into(), "anatomy".into()]),
                ..CardPatch::default()
            },
            250,
        )
        .unwrap();
    let dup = collection
        .create_cards_expanding_occlusion(
            &deck.id,
            vec![NewCardInput {
                front: front.clone(),
                back: "Notes".into(),
                tags: vec!["anatomy".into()],
            }],
            300,
            DuplicatePolicy::Skip,
        )
        .unwrap();
    assert_eq!(dup.len(), 2);
    assert!(matches!(&dup[0], rem_core::CardBatchOutcome::Duplicate(c) if c.id == card1.id));
    assert!(matches!(&dup[1], rem_core::CardBatchOutcome::Duplicate(c) if c.id == card2.id));

    // preview_update_cloze_note previews keeping #1, dropping unreviewed #2, and adding #3
    let updated_front = format!(
        "Diagram\n\n```rem-occlusion\n{{\"v\":1,\"image\":\"asset:{hash}\",\"mode\":\"hide-one\",\"masks\":[{{\"id\":1,\"type\":\"rect\",\"x\":0.1,\"y\":0.1,\"w\":0.2,\"h\":0.2}},{{\"id\":3,\"type\":\"rect\",\"x\":0.6,\"y\":0.1,\"w\":0.2,\"h\":0.2}}]}}\n```"
    );
    let preview_update = collection
        .preview_update_cloze_note(
            &card1.id,
            &updated_front,
            "Updated",
            vec!["anatomy".into()],
            350,
        )
        .unwrap();
    assert_eq!(preview_update.len(), 2);
    assert_eq!(preview_update[0].id, card1.id);
    assert_eq!(preview_update[0].cloze_index, Some(1));
    assert_eq!(preview_update[1].cloze_index, Some(3));
    // Preview did not write anything
    assert_eq!(collection.list_cards(&deck.id).unwrap().len(), 2);
}
