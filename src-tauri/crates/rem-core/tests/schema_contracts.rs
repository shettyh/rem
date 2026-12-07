use std::collections::BTreeMap;
use std::path::Path;

use chrono::{Local, TimeZone};
use rem_core::{
    CardBackup, CardPatch, CardProvenance, Collection, DailyField, DailyIncrement, DeckBackup,
    DeckPatch, DeckSettings, FsrsState, Grade, ReviewCommit, SchedulerKind, StudyGradeOutcome,
    StudyRequest, StudySession, SyncOp, CURRENT_SCHEMA_VERSION,
};
use rusqlite::{params, Connection};
use tempfile::tempdir;
use uuid::Uuid;

const NOW: i64 = 1_760_000_000_000;
const MS_PER_DAY: i64 = 86_400_000;

fn local_day(ts_ms: i64) -> String {
    Local
        .timestamp_millis_opt(ts_ms)
        .single()
        .unwrap()
        .format("%Y-%m-%d")
        .to_string()
}

fn due_review_state(now: i64) -> FsrsState {
    FsrsState {
        stability: 5.0,
        stability_fast: Some(4.2),
        difficulty: 5.0,
        reps: 2,
        lapses: 0,
        state: 2,
        step: 0,
        last_review: Some(now - 2 * MS_PER_DAY),
        due: now - 60_000,
        ..FsrsState::initial(now - 60_000)
    }
}

fn assert_db_integrity_and_daily_stats_uniqueness(db_path: &Path) {
    let conn = Connection::open(db_path).unwrap();
    let integrity: String = conn
        .query_row("PRAGMA integrity_check", [], |row| row.get(0))
        .unwrap();
    assert_eq!(integrity, "ok");

    let mut fk_stmt = conn.prepare("PRAGMA foreign_key_check").unwrap();
    let fk_violations: Vec<String> = fk_stmt
        .query_map([], |row| row.get::<_, String>(0))
        .unwrap()
        .collect::<Result<Vec<_>, _>>()
        .unwrap();
    assert!(fk_violations.is_empty(), "FK violations: {fk_violations:?}");

    let negative_stats: i64 = conn
        .query_row(
            "SELECT COUNT(*) FROM daily_stats WHERE new_introduced < 0 OR reviews_done < 0",
            [],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(negative_stats, 0, "daily_stats must never go negative");

    let duplicate_daily_pairs: i64 = conn
        .query_row(
            "SELECT COUNT(*) FROM (
                SELECT deck_id, day FROM daily_stats GROUP BY deck_id, day HAVING COUNT(*) > 1
            )",
            [],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(
        duplicate_daily_pairs, 0,
        "daily_stats must never contain duplicate (deck_id, day) pairs"
    );
}

/// Introspects the production SQLite schema and fails if any table gains an unaudited
/// secondary `UNIQUE` constraint alongside a surrogate primary key.
///
/// Whenever a future schema migration introduces a new secondary `UNIQUE` constraint,
/// add an adversarial non-canonical-PK test below and register the constraint here.
#[test]
fn production_schema_secondary_unique_constraints_are_explicitly_audited() {
    let temp = tempdir().unwrap();
    let db_path = temp.path().join("schema_introspect.sqlite3");
    let _col = Collection::open(&db_path).unwrap();

    let conn = Connection::open(&db_path).unwrap();
    let tables: Vec<String> = {
        let mut stmt = conn
            .prepare(
                "SELECT name FROM sqlite_master
                 WHERE type = 'table'
                   AND name NOT LIKE 'sqlite_%'
                   AND name NOT LIKE 'cards_fts%'
                 ORDER BY name",
            )
            .unwrap();
        stmt.query_map([], |row| row.get(0))
            .unwrap()
            .collect::<Result<Vec<_>, _>>()
            .unwrap()
    };

    let mut secondary_uniques: BTreeMap<String, Vec<Vec<String>>> = BTreeMap::new();
    for table in &tables {
        let mut idx_stmt = conn
            .prepare(&format!("PRAGMA index_list(\"{table}\")"))
            .unwrap();
        let indexes: Vec<(String, i64, String)> = idx_stmt
            .query_map([], |row| Ok((row.get(1)?, row.get(2)?, row.get(3)?)))
            .unwrap()
            .collect::<Result<Vec<_>, _>>()
            .unwrap();

        for (idx_name, is_unique, origin) in indexes {
            if is_unique == 1 && origin != "pk" {
                let mut info_stmt = conn
                    .prepare(&format!("PRAGMA index_info(\"{idx_name}\")"))
                    .unwrap();
                let cols: Vec<String> = info_stmt
                    .query_map([], |row| row.get::<_, String>(2))
                    .unwrap()
                    .collect::<Result<Vec<_>, _>>()
                    .unwrap();
                secondary_uniques
                    .entry(table.clone())
                    .or_default()
                    .push(cols);
            }
        }
    }

    let expected: BTreeMap<String, Vec<Vec<String>>> = BTreeMap::from([
        (
            "daily_stats".to_owned(),
            vec![vec!["deck_id".to_owned(), "day".to_owned()]],
        ),
        ("sync_outbox".to_owned(), vec![vec!["op_id".to_owned()]]),
    ]);
    assert_eq!(
        secondary_uniques, expected,
        "Found unaudited secondary UNIQUE constraint(s); add adversarial surrogate-PK mutator tests to schema_contracts.rs!"
    );
}

#[test]
fn daily_stats_uuid_pk_survives_all_mutators_without_unique_conflict() {
    let temp = tempdir().unwrap();
    let db_path = temp.path().join("daily_stats_contract.sqlite3");
    let col = Collection::open(&db_path).unwrap();

    let deck = col.create_deck("Systems::Storage", NOW - 1_000).unwrap();
    col.update_deck(
        &deck.id,
        DeckPatch {
            settings: Some(DeckSettings {
                learn_steps: String::new(),
                relearn_steps: String::new(),
                new_per_day: 5,
                max_reviews: 5,
                ..deck.settings.clone()
            }),
            ..DeckPatch::default()
        },
        NOW - 900,
    )
    .unwrap();

    let new_card = col
        .create_card(
            &deck.id,
            "WAL purpose?",
            "Concurrent readers",
            vec![],
            NOW - 800,
        )
        .unwrap();
    let review_card = col
        .create_card(
            &deck.id,
            "B-tree invariant?",
            "Balanced leaf depth",
            vec![],
            NOW - 700,
        )
        .unwrap();
    col.update_card(
        &review_card.id,
        CardPatch {
            scheduling: Some(due_review_state(NOW)),
            ..CardPatch::default()
        },
        NOW - 600,
    )
    .unwrap();

    let today = local_day(NOW);
    let yesterday = local_day(NOW - MS_PER_DAY);
    let uuid_today = Uuid::new_v4().to_string();
    let uuid_yesterday = Uuid::new_v4().to_string();
    assert_ne!(uuid_today, format!("{}:{today}", deck.id));

    {
        let conn = Connection::open(&db_path).unwrap();
        conn.execute(
            "INSERT INTO daily_stats(id, deck_id, day, new_introduced, reviews_done)
             VALUES (?1, ?2, ?3, 2, 1)",
            params![uuid_today, deck.id, today],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO daily_stats(id, deck_id, day, new_introduced, reviews_done)
             VALUES (?1, ?2, ?3, 3, 4)",
            params![uuid_yesterday, deck.id, yesterday],
        )
        .unwrap();
    }

    // 1. Direct commit_review on both DailyField variants must update the UUID-keyed row in place.
    col.commit_review(ReviewCommit {
        card_id: new_card.id.clone(),
        deck_id: deck.id.clone(),
        patch: CardPatch::default(),
        reviewed_at: NOW,
        fsrs_grade: Some(Grade::Good),
        daily: Some(DailyIncrement {
            day: today.clone(),
            field: DailyField::NewIntroduced,
        }),
    })
    .unwrap();
    assert_eq!(col.get_daily_stat(&deck.id, &today).unwrap(), (3, 1));

    col.commit_review(ReviewCommit {
        card_id: review_card.id.clone(),
        deck_id: deck.id.clone(),
        patch: CardPatch::default(),
        reviewed_at: NOW + 10,
        fsrs_grade: Some(Grade::Easy),
        daily: Some(DailyIncrement {
            day: today.clone(),
            field: DailyField::ReviewsDone,
        }),
    })
    .unwrap();
    assert_eq!(col.get_daily_stat(&deck.id, &today).unwrap(), (3, 2));

    // Verify original UUID primary key was preserved (not replaced or duplicated).
    {
        let conn = Connection::open(&db_path).unwrap();
        let (stored_id, row_count): (String, i64) = conn
            .query_row(
                "SELECT id, (SELECT COUNT(*) FROM daily_stats WHERE deck_id = ?1 AND day = ?2)
                 FROM daily_stats WHERE deck_id = ?1 AND day = ?2",
                params![deck.id, today],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .unwrap();
        assert_eq!(stored_id, uuid_today);
        assert_eq!(row_count, 1);
    }

    // 2. Deck rename + card edit must preserve the UUID-keyed daily_stats row and caps.
    col.update_deck(
        &deck.id,
        DeckPatch {
            name: Some("Systems::Databases".into()),
            ..DeckPatch::default()
        },
        NOW + 20,
    )
    .unwrap();
    col.update_card(
        &new_card.id,
        CardPatch {
            front: Some("SQLite WAL purpose?".into()),
            ..CardPatch::default()
        },
        NOW + 30,
    )
    .unwrap();
    assert_eq!(col.get_daily_stat(&deck.id, &today).unwrap(), (3, 2));

    // 3. Today summary respects the UUID-keyed daily cap (new_per_day = 5, already introduced = 3 -> <= 2 new left).
    let summary = col.compute_today_summary(NOW + 40).unwrap();
    let deck_summary = summary
        .decks
        .iter()
        .find(|entry| entry.id == deck.id)
        .unwrap();
    assert_eq!(deck_summary.new_due_count, 1);
    assert_eq!(deck_summary.due_count, 2);
    assert_eq!(summary.new_due, 1);
    assert_eq!(summary.review_due, 1);

    // 4. StudySession grade + undo must update and decrement the UUID-keyed row cleanly.
    let mut session =
        StudySession::start(&col, StudyRequest::deck(deck.id.clone()), NOW + 50).unwrap();
    let first_view = session.reveal(NOW + 60).unwrap();
    let first_was_new = first_view.current.as_ref().unwrap().id == new_card.id;
    let outcome = session.grade(&col, Grade::Good, NOW + 70).unwrap();
    assert!(matches!(outcome, StudyGradeOutcome::Graded { .. }));
    assert_eq!(
        col.get_daily_stat(&deck.id, &today).unwrap(),
        if first_was_new { (4, 2) } else { (3, 3) }
    );

    let _undone = session.undo_last_grade(&col, NOW + 80).unwrap();
    assert_eq!(col.get_daily_stat(&deck.id, &today).unwrap(), (3, 2));

    // 5. Importing a replacement deck with the same name cascades-deletes old UUID-keyed daily_stats
    //    and allows clean fresh reviews on the imported deck.
    let import_res = col
        .import_decks(
            vec![DeckBackup {
                name: "Systems::Databases".into(),
                created_at: NOW + 90,
                scheduler_kind: SchedulerKind::Fsrs,
                color: None,
                icon: None,
                settings: DeckSettings {
                    learn_steps: String::new(),
                    relearn_steps: String::new(),
                    ..DeckSettings::default()
                },
                cards: vec![CardBackup {
                    front: "MVCC?".into(),
                    back: "Multi-version concurrency control".into(),
                    created_at: NOW + 90,
                    updated_at: NOW + 90,
                    tags: vec![],
                    suspended: false,
                    last_again_at: None,
                    scheduling: FsrsState::initial(NOW + 90),
                    reviews: vec![],
                    provenance: CardProvenance::default(),
                    sibling_group_id: None,
                    cloze_index: None,
                }],
            }],
            NOW + 100,
        )
        .unwrap();
    assert_eq!(import_res.replaced, vec!["Systems::Databases"]);

    // Old deck's UUID-keyed daily_stats rows were cascaded cleanly.
    assert_eq!(col.get_daily_stat(&deck.id, &today).unwrap(), (0, 0));
    assert_eq!(col.get_daily_stat(&deck.id, &yesterday).unwrap(), (0, 0));

    let replaced_deck = col
        .list_decks()
        .unwrap()
        .into_iter()
        .find(|d| d.name == "Systems::Databases")
        .unwrap();
    let mut new_session = StudySession::start(
        &col,
        StudyRequest::deck(replaced_deck.id.clone()),
        NOW + 110,
    )
    .unwrap();
    new_session.reveal(NOW + 120).unwrap();
    new_session.grade(&col, Grade::Easy, NOW + 130).unwrap();
    assert_eq!(
        col.get_daily_stat(&replaced_deck.id, &today).unwrap(),
        (1, 0)
    );

    // 6. Deleting the deck cascades daily_stats cleanly.
    col.delete_deck(&replaced_deck.id, NOW + 140).unwrap();
    assert_eq!(
        col.get_daily_stat(&replaced_deck.id, &today).unwrap(),
        (0, 0)
    );
    assert_db_integrity_and_daily_stats_uniqueness(&db_path);
}

#[test]
fn daily_stats_undo_clamps_zero_on_uuid_pk_and_deleted_row() {
    let temp = tempdir().unwrap();
    let db_path = temp.path().join("daily_stats_clamp.sqlite3");
    let col = Collection::open(&db_path).unwrap();

    let deck = col.create_deck("ClampDeck", NOW - 100).unwrap();
    col.update_deck(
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
    let _c1 = col
        .create_card(&deck.id, "Q1", "A1", vec![], NOW - 80)
        .unwrap();
    let c2 = col
        .create_card(&deck.id, "Q2", "A2", vec![], NOW - 70)
        .unwrap();
    col.update_card(
        &c2.id,
        CardPatch {
            scheduling: Some(due_review_state(NOW)),
            ..CardPatch::default()
        },
        NOW - 60,
    )
    .unwrap();

    let today = local_day(NOW);
    let uuid_pk = Uuid::new_v4().to_string();
    {
        let conn = Connection::open(&db_path).unwrap();
        conn.execute(
            "INSERT INTO daily_stats(id, deck_id, day, new_introduced, reviews_done)
             VALUES (?1, ?2, ?3, 0, 0)",
            params![uuid_pk, deck.id, today],
        )
        .unwrap();
    }

    let mut session = StudySession::start(&col, StudyRequest::deck(deck.id.clone()), NOW).unwrap();
    session.reveal(NOW + 1).unwrap();
    session.grade(&col, Grade::Good, NOW + 2).unwrap();

    // Externally zero the UUID-keyed row before undo to verify MAX(0, ... - 1) never violates CHECK (>= 0).
    {
        let conn = Connection::open(&db_path).unwrap();
        conn.execute(
            "UPDATE daily_stats SET new_introduced = 0, reviews_done = 0 WHERE id = ?1",
            [&uuid_pk],
        )
        .unwrap();
    }
    session.undo_last_grade(&col, NOW + 3).unwrap();
    assert_eq!(col.get_daily_stat(&deck.id, &today).unwrap(), (0, 0));

    // Grade again, externally delete the daily_stats row, then undo: must still succeed cleanly.
    session.reveal(NOW + 4).unwrap();
    session.grade(&col, Grade::Easy, NOW + 5).unwrap();
    {
        let conn = Connection::open(&db_path).unwrap();
        conn.execute("DELETE FROM daily_stats WHERE deck_id = ?1", [&deck.id])
            .unwrap();
    }
    session.undo_last_grade(&col, NOW + 6).unwrap();
    assert_eq!(col.get_daily_stat(&deck.id, &today).unwrap(), (0, 0));
    assert_db_integrity_and_daily_stats_uniqueness(&db_path);
}

#[test]
fn sync_outbox_surrogate_pk_and_unique_op_id_contracts() {
    let temp = tempdir().unwrap();
    let db_path = temp.path().join("sync_outbox_contract.sqlite3");
    let col = Collection::open(&db_path).unwrap();

    let deck = col.create_deck("SyncContract", NOW - 500).unwrap();
    col.update_deck(
        &deck.id,
        DeckPatch {
            settings: Some(DeckSettings {
                learn_steps: String::new(),
                relearn_steps: String::new(),
                ..deck.settings.clone()
            }),
            ..DeckPatch::default()
        },
        NOW - 450,
    )
    .unwrap();
    let card = col
        .create_card(&deck.id, "Front", "Back", vec!["sync".into()], NOW - 400)
        .unwrap();

    // Inspect local device_id and pre-populate sync_outbox with high arbitrary surrogate PKs,
    // including deterministic bootstrap op_ids that enable_cloud_sync will attempt to enqueue.
    let device_id = col.sync_state().unwrap().device_id;
    let boot_deck_op_id = format!("boot:{device_id}:deck:{}", deck.id);
    let boot_card_op_id = format!("boot:{device_id}:card:{}", card.id);
    let custom_uuid_op_id = Uuid::new_v4().to_string();

    let dummy_deck_op = serde_json::to_string(&SyncOp::DeckDelete {
        id: "placeholder-deck".into(),
        hlc: "0000000000001-0000-aaaaaaaa".into(),
    })
    .unwrap();

    {
        let conn = Connection::open(&db_path).unwrap();
        conn.execute(
            "INSERT INTO sync_outbox(id, op_id, payload_json, created_at) VALUES (?1, ?2, ?3, ?4)",
            params![50_000_i64, custom_uuid_op_id, dummy_deck_op, NOW - 300],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO sync_outbox(id, op_id, payload_json, created_at) VALUES (?1, ?2, ?3, ?4)",
            params![50_001_i64, boot_deck_op_id, dummy_deck_op, NOW - 299],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO sync_outbox(id, op_id, payload_json, created_at) VALUES (?1, ?2, ?3, ?4)",
            params![50_002_i64, boot_card_op_id, dummy_deck_op, NOW - 298],
        )
        .unwrap();
    }

    // Enabling cloud sync must NOT fail with UNIQUE constraint failed: sync_outbox.op_id.
    let enqueued = col
        .enable_cloud_sync("https://sync.example.com", "acct-contract", NOW - 200)
        .unwrap();
    assert_eq!(
        enqueued, 0,
        "pre-existing bootstrap op_ids must be ignored cleanly rather than duplicated"
    );

    let pending = col.pending_outbox_ops(50).unwrap();
    assert_eq!(pending.len(), 3);
    assert_eq!(pending[0].id, 50_000);
    assert_eq!(pending[1].id, 50_001);
    assert_eq!(pending[2].id, 50_002);

    // Local mutations while cloud sync is active enqueue new ops with surrogate IDs > 50_002.
    col.update_deck(
        &deck.id,
        DeckPatch {
            name: Some("SyncContract::Renamed".into()),
            ..DeckPatch::default()
        },
        NOW - 100,
    )
    .unwrap();
    col.update_card(
        &card.id,
        CardPatch {
            back: Some("Updated Back".into()),
            ..CardPatch::default()
        },
        NOW - 90,
    )
    .unwrap();

    // Grade + undo (retracted outbox op) must delete by op_id cleanly, never colliding on surrogate PK.
    let mut session = StudySession::start(&col, StudyRequest::deck(deck.id.clone()), NOW).unwrap();
    session.reveal(NOW + 1).unwrap();
    session.grade(&col, Grade::Good, NOW + 2).unwrap();
    let count_after_grade = col.pending_outbox_count().unwrap();
    assert!(count_after_grade > 3);

    session.undo_last_grade(&col, NOW + 3).unwrap();
    assert_eq!(col.pending_outbox_count().unwrap(), count_after_grade - 1);

    // Grade again, claim ops in-flight, and undo -> emits CardReviewUndo instead of retracting.
    session.reveal(NOW + 4).unwrap();
    session.grade(&col, Grade::Easy, NOW + 5).unwrap();
    let claimed = col.claim_pending_outbox_ops(50).unwrap();
    let claimed_ids: Vec<String> = claimed.iter().map(|op| op.op_id.clone()).collect();
    assert!(claimed.iter().any(|op| op.op_id == custom_uuid_op_id));
    assert!(claimed.iter().any(|op| op.op_id == boot_deck_op_id));
    assert!(claimed.iter().any(|op| op.op_id == boot_card_op_id));

    session.undo_last_grade(&col, NOW + 6).unwrap();
    col.end_outbox_push(&claimed_ids);

    // Acking all claimed ops (including the pre-inserted arbitrary-PK rows) removes them by op_id.
    let apply_res = col.apply_remote_ops(&[], &claimed_ids, 1).unwrap();
    assert_eq!(apply_res.acked_ops, claimed_ids.len());

    let remaining = col.pending_outbox_ops(50).unwrap();
    assert_eq!(remaining.len(), 1);
    assert!(matches!(
        remaining[0].payload,
        SyncOp::CardReviewUndo { .. }
    ));

    // Resetting cloud sync clears sync_outbox completely.
    col.reset_cloud_sync().unwrap();
    assert_eq!(col.pending_outbox_count().unwrap(), 0);
    assert_db_integrity_and_daily_stats_uniqueness(&db_path);
}

#[test]
fn realistic_seeded_nested_deck_db_study_across_all_grades_undo_and_regrade() {
    let temp = tempdir().unwrap();
    let db_path = temp.path().join("seeded_nested.sqlite3");
    let col = Collection::open(&db_path).unwrap();

    // Seed a realistic nested deck tree mirroring a demo/production collection.
    let parent = col.create_deck("Medicine", NOW - 10_000).unwrap();
    let cardio = col
        .create_deck("Medicine::Cardiology", NOW - 9_900)
        .unwrap();
    let rhythm = col
        .create_deck("Medicine::Cardiology::Arrhythmias", NOW - 9_800)
        .unwrap();
    let unrelated = col.create_deck("Languages::Japanese", NOW - 9_700).unwrap();

    // Use deterministic single-step graduation for fast multi-grade verification, keeping Again
    // in relearning/learning so all four buttons (Again/Hard/Good/Easy) are exercised.
    for deck in [&parent, &cardio, &rhythm, &unrelated] {
        col.update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    learn_steps: String::new(),
                    relearn_steps: String::new(),
                    bury_related: false,
                    ..deck.settings.clone()
                }),
                ..DeckPatch::default()
            },
            NOW - 9_500,
        )
        .unwrap();
    }

    // Populate a mix of new cards, due review cards, cloze cards, and a suspended card.
    let parent_new = col
        .create_card(
            &parent.id,
            "Normal resting respiratory rate?",
            "12-20 breaths/min",
            vec!["vitals".into()],
            NOW - 9_000,
        )
        .unwrap();
    let cardio_new = col
        .create_card(
            &cardio.id,
            "Frank-Starling mechanism?",
            "Increased preload increases stroke volume",
            vec!["physio".into()],
            NOW - 8_900,
        )
        .unwrap();
    let cardio_review = col
        .create_card(
            &cardio.id,
            "S1 heart sound corresponds to?",
            "Mitral and tricuspid valve closure",
            vec!["exam".into()],
            NOW - 8_800,
        )
        .unwrap();
    let rhythm_review_1 = col
        .create_card(
            &rhythm.id,
            "ECG hallmark of atrial fibrillation?",
            "Irregularly irregular rhythm without P waves",
            vec!["ecg".into()],
            NOW - 8_700,
        )
        .unwrap();
    let rhythm_review_2 = col
        .create_card(
            &rhythm.id,
            "First-line treatment for torsades de pointes?",
            "IV magnesium sulfate",
            vec!["ecg".into(), "emergency".into()],
            NOW - 8_600,
        )
        .unwrap();
    let suspended_card = col
        .create_card(
            &rhythm.id,
            "Suspended historical card",
            "Should not appear",
            vec![],
            NOW - 8_500,
        )
        .unwrap();
    let _unrelated_card = col
        .create_card(
            &unrelated.id,
            "猫",
            "cat",
            vec!["vocab".into()],
            NOW - 8_400,
        )
        .unwrap();

    for review_card_id in [&cardio_review.id, &rhythm_review_1.id, &rhythm_review_2.id] {
        col.update_card(
            review_card_id,
            CardPatch {
                scheduling: Some(due_review_state(NOW)),
                ..CardPatch::default()
            },
            NOW - 8_000,
        )
        .unwrap();
    }
    col.update_card(
        &suspended_card.id,
        CardPatch {
            suspended: Some(true),
            ..CardPatch::default()
        },
        NOW - 7_900,
    )
    .unwrap();

    // Seed pre-existing UUID-keyed daily_stats rows for today across parent and subdecks.
    let today = local_day(NOW);
    let yesterday = local_day(NOW - MS_PER_DAY);
    let mut seeded_uuids: BTreeMap<String, String> = BTreeMap::new();
    {
        let conn = Connection::open(&db_path).unwrap();
        for (deck_id, init_new, init_rev) in [
            (&parent.id, 1_u32, 0_u32),
            (&cardio.id, 2_u32, 3_u32),
            (&rhythm.id, 0_u32, 4_u32),
        ] {
            let uuid = Uuid::new_v4().to_string();
            conn.execute(
                "INSERT INTO daily_stats(id, deck_id, day, new_introduced, reviews_done)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![uuid, deck_id, today, init_new, init_rev],
            )
            .unwrap();
            seeded_uuids.insert(deck_id.clone(), uuid);
        }
        // Also insert a historical UUID-keyed row for yesterday.
        conn.execute(
            "INSERT INTO daily_stats(id, deck_id, day, new_introduced, reviews_done)
             VALUES (?1, ?2, ?3, 5, 12)",
            params![Uuid::new_v4().to_string(), cardio.id, yesterday],
        )
        .unwrap();
    }

    // Enable cloud sync too so outbox + review_logs + daily_stats are all exercised together.
    col.enable_cloud_sync("https://sync.example.com", "acct-seeded", NOW - 100)
        .unwrap();

    // Start studying from the parent deck ("Medicine"): includes 5 due cards across the 3 decks.
    let mut session =
        StudySession::start(&col, StudyRequest::deck(parent.id.clone()), NOW).unwrap();
    assert_eq!(session.view().remaining, 5);

    let initial_counts: BTreeMap<String, (u32, u32)> = BTreeMap::from([
        (parent.id.clone(), (1, 0)),
        (cardio.id.clone(), (2, 3)),
        (rhythm.id.clone(), (0, 4)),
    ]);
    let mut expected_counts = initial_counts.clone();

    let grades = [
        Grade::Again,
        Grade::Hard,
        Grade::Good,
        Grade::Easy,
        Grade::Good,
    ];
    let mut graded_sequence: Vec<(String, String, bool)> = Vec::new();
    let mut t = NOW + 10;

    for grade in grades {
        let revealed = session.reveal(t).unwrap();
        let current = revealed.current.as_ref().unwrap().clone();
        let is_new = current.id == parent_new.id || current.id == cardio_new.id;
        let outcome = session.grade(&col, grade, t + 1).unwrap();
        assert!(matches!(outcome, StudyGradeOutcome::Graded { .. }));

        let entry = expected_counts.get_mut(&current.deck_id).unwrap();
        if is_new {
            entry.0 += 1;
        } else {
            entry.1 += 1;
        }
        graded_sequence.push((current.id, current.deck_id, is_new));
        t += 10;
    }

    // Confirm all 5 cards were graded and every deck's daily_stats matches expected counts.
    assert!(session.view().current.is_none());
    assert_eq!(session.view().reviewed, 5);
    for (deck_id, expected) in &expected_counts {
        assert_eq!(col.get_daily_stat(deck_id, &today).unwrap(), *expected);
    }

    // Undo the last graded card and verify stats decrement on its exact UUID-keyed row.
    let (undone_card_id, undone_deck_id, undone_was_new) = graded_sequence.pop().unwrap();
    let undone_view = session.undo_last_grade(&col, t + 1).unwrap();
    assert_eq!(undone_view.reviewed, 4);
    assert_eq!(undone_view.current.as_ref().unwrap().id, undone_card_id);
    {
        let entry = expected_counts.get_mut(&undone_deck_id).unwrap();
        if undone_was_new {
            entry.0 -= 1;
        } else {
            entry.1 -= 1;
        }
    }
    assert_eq!(
        col.get_daily_stat(&undone_deck_id, &today).unwrap(),
        expected_counts[&undone_deck_id]
    );

    // Re-grade the undone card with a different grade (Easy) and verify stats re-increment cleanly.
    session.reveal(t + 10).unwrap();
    let regraded = session.grade(&col, Grade::Easy, t + 11).unwrap();
    let StudyGradeOutcome::Graded { view } = regraded else {
        panic!("re-grade after undo must succeed without conflict");
    };
    assert!(view.current.is_none());
    assert_eq!(view.reviewed, 5);
    {
        let entry = expected_counts.get_mut(&undone_deck_id).unwrap();
        if undone_was_new {
            entry.0 += 1;
        } else {
            entry.1 += 1;
        }
    }
    for (deck_id, expected) in &expected_counts {
        assert_eq!(col.get_daily_stat(deck_id, &today).unwrap(), *expected);
    }

    // Verify all pre-seeded UUID primary keys are still intact with exactly 1 row per (deck_id, day).
    {
        let conn = Connection::open(&db_path).unwrap();
        for (deck_id, expected_uuid) in &seeded_uuids {
            let stored_id: String = conn
                .query_row(
                    "SELECT id FROM daily_stats WHERE deck_id = ?1 AND day = ?2",
                    params![deck_id, today],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(&stored_id, expected_uuid);
        }
    }

    // Verify rolled-up stats and review logs are consistent (5 total reviews across Medicine tree).
    let stats = col.compute_stats(Some(&parent.id), 7, t + 100).unwrap();
    assert_eq!(stats.total_reviews, 5);
    assert_eq!(col.list_review_logs(&unrelated.id).unwrap().len(), 0);
    assert_db_integrity_and_daily_stats_uniqueness(&db_path);
}

#[test]
fn legacy_v5_migration_with_uuid_keyed_daily_stats_enforces_unique_and_grades_cleanly() {
    let temp = tempdir().unwrap();
    let db_path = temp.path().join("legacy_v5_uuid_stats.sqlite3");
    let deck_id = Uuid::new_v4().to_string();
    let card_id = Uuid::new_v4().to_string();
    let today = local_day(NOW);
    let legacy_stat_uuid = Uuid::new_v4().to_string();

    {
        let conn = Connection::open(&db_path).unwrap();
        conn.execute_batch(
            "
            CREATE TABLE metadata (key TEXT PRIMARY KEY, value INTEGER NOT NULL);
            CREATE TABLE decks (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL, color TEXT NOT NULL,
                scheduler_kind TEXT NOT NULL CHECK (scheduler_kind = 'fsrs'),
                settings_json TEXT NOT NULL, hlc TEXT NOT NULL DEFAULT ''
            );
            CREATE TABLE cards (
                id TEXT PRIMARY KEY, deck_id TEXT NOT NULL REFERENCES decks(id) ON DELETE CASCADE,
                front TEXT NOT NULL, back TEXT NOT NULL,
                created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, tags_json TEXT NOT NULL,
                suspended INTEGER NOT NULL CHECK (suspended IN (0, 1)), last_again_at INTEGER,
                scheduling_json TEXT NOT NULL, due INTEGER NOT NULL,
                local_revision INTEGER NOT NULL DEFAULT 0 CHECK (local_revision >= 0),
                content_hlc TEXT NOT NULL DEFAULT '', suspended_hlc TEXT NOT NULL DEFAULT '',
                scheduling_hlc TEXT NOT NULL DEFAULT '', leech_hlc TEXT NOT NULL DEFAULT '',
                rationale TEXT, sources_json TEXT NOT NULL DEFAULT '[]', proposed_by TEXT
            );
            CREATE TABLE review_logs (
                id TEXT PRIMARY KEY, deck_id TEXT NOT NULL REFERENCES decks(id) ON DELETE CASCADE,
                card_id TEXT NOT NULL REFERENCES cards(id) ON DELETE CASCADE,
                reviewed_at INTEGER NOT NULL, grade TEXT NOT NULL
            );
            CREATE TABLE assets (hash TEXT PRIMARY KEY, mime TEXT NOT NULL, bytes BLOB NOT NULL, created_at INTEGER NOT NULL);
            CREATE TABLE tombstones (id TEXT PRIMARY KEY, kind TEXT NOT NULL, deleted_at INTEGER NOT NULL, hlc TEXT NOT NULL DEFAULT '');
            CREATE TABLE daily_stats (
                id TEXT PRIMARY KEY,
                deck_id TEXT NOT NULL REFERENCES decks(id) ON DELETE CASCADE,
                day TEXT NOT NULL,
                new_introduced INTEGER NOT NULL DEFAULT 0 CHECK (new_introduced >= 0),
                reviews_done INTEGER NOT NULL DEFAULT 0 CHECK (reviews_done >= 0),
                UNIQUE (deck_id, day)
            );
            CREATE TABLE card_drafts (id TEXT PRIMARY KEY, deck_id TEXT NOT NULL, front TEXT NOT NULL, back TEXT NOT NULL, tags_json TEXT NOT NULL, rationale TEXT, sources_json TEXT NOT NULL, proposed_by TEXT, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE sync_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE sync_outbox (id INTEGER PRIMARY KEY AUTOINCREMENT, op_id TEXT UNIQUE NOT NULL, payload_json TEXT NOT NULL, created_at INTEGER NOT NULL);
            CREATE TABLE synced_assets (hash TEXT PRIMARY KEY, uploaded_at INTEGER NOT NULL);
            INSERT INTO metadata(key, value) VALUES ('sync_revision', 0);
            PRAGMA user_version = 5;
            ",
        )
        .unwrap();

        let settings_json = serde_json::to_string(&DeckSettings {
            learn_steps: String::new(),
            relearn_steps: String::new(),
            ..DeckSettings::default()
        })
        .unwrap();
        let sched_json = serde_json::to_string(&FsrsState::initial(NOW - 100)).unwrap();

        conn.execute(
            "INSERT INTO decks(id, name, created_at, updated_at, color, scheduler_kind, settings_json)
             VALUES (?1, 'Legacy::Subdeck', ?2, ?2, '#2d7ff9', 'fsrs', ?3)",
            params![deck_id, NOW - 200, settings_json],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO cards(id, deck_id, front, back, created_at, updated_at, tags_json, suspended, scheduling_json, due)
             VALUES (?1, ?2, 'Legacy Q', 'Legacy A', ?3, ?3, '[]', 0, ?4, ?3)",
            params![card_id, deck_id, NOW - 100, sched_json],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO daily_stats(id, deck_id, day, new_introduced, reviews_done)
             VALUES (?1, ?2, ?3, 1, 2)",
            params![legacy_stat_uuid, deck_id, today],
        )
        .unwrap();

        // Confirm the legacy fixture genuinely enforces UNIQUE(deck_id, day).
        let duplicate_err = conn.execute(
            "INSERT INTO daily_stats(id, deck_id, day, new_introduced, reviews_done)
             VALUES (?1, ?2, ?3, 0, 1)",
            params![Uuid::new_v4().to_string(), deck_id, today],
        );
        assert!(
            duplicate_err.is_err(),
            "legacy daily_stats fixture must enforce UNIQUE (deck_id, day)"
        );
    }

    const { assert!(CURRENT_SCHEMA_VERSION >= 9) };
    let col = Collection::open(&db_path).unwrap();

    // v7->v8 materializes ancestor deck "Legacy" alongside "Legacy::Subdeck".
    assert_eq!(col.list_decks().unwrap().len(), 2);

    // Studying and undoing on the migrated DB must update the pre-existing UUID-keyed row cleanly.
    let mut session = StudySession::start(&col, StudyRequest::deck(deck_id.clone()), NOW).unwrap();
    session.reveal(NOW + 1).unwrap();
    let outcome = session.grade(&col, Grade::Good, NOW + 2).unwrap();
    assert!(matches!(outcome, StudyGradeOutcome::Graded { .. }));
    assert_eq!(col.get_daily_stat(&deck_id, &today).unwrap(), (2, 2));

    session.undo_last_grade(&col, NOW + 3).unwrap();
    assert_eq!(col.get_daily_stat(&deck_id, &today).unwrap(), (1, 2));
    assert_db_integrity_and_daily_stats_uniqueness(&db_path);
}

#[test]
fn default_learning_steps_and_remote_sync_preserve_uuid_daily_stats_invariants() {
    let temp = tempdir().unwrap();
    let db_path = temp.path().join("learning_steps_sync.sqlite3");
    let col = Collection::open(&db_path).unwrap();

    // Keep default learn_steps ("1m 10m") and relearn_steps ("10m") so Again/Good re-queue cards.
    let deck = col.create_deck("DefaultSteps", NOW - 1_000).unwrap();
    let new_card = col
        .create_card(&deck.id, "New Q", "New A", vec![], NOW - 900)
        .unwrap();
    let review_card = col
        .create_card(&deck.id, "Review Q", "Review A", vec![], NOW - 800)
        .unwrap();
    col.update_card(
        &review_card.id,
        CardPatch {
            scheduling: Some(due_review_state(NOW)),
            ..CardPatch::default()
        },
        NOW - 700,
    )
    .unwrap();

    let today = local_day(NOW);
    let uuid_pk = Uuid::new_v4().to_string();
    {
        let conn = Connection::open(&db_path).unwrap();
        conn.execute(
            "INSERT INTO daily_stats(id, deck_id, day, new_introduced, reviews_done)
             VALUES (?1, ?2, ?3, 1, 1)",
            params![uuid_pk, deck.id, today],
        )
        .unwrap();
    }

    let mut session = StudySession::start(&col, StudyRequest::deck(deck.id.clone()), NOW).unwrap();
    let mut t = NOW + 10;

    // Grade first card Again (re-queues in learning/relearning), then undo, then grade all remaining cards.
    let first_revealed = session.reveal(t).unwrap();
    let first_id = first_revealed.current.as_ref().unwrap().id.clone();
    let first_is_new = first_id == new_card.id;
    session.grade(&col, Grade::Again, t + 1).unwrap();
    assert_eq!(
        col.get_daily_stat(&deck.id, &today).unwrap(),
        if first_is_new { (2, 1) } else { (1, 2) }
    );

    // Undo restores the UUID-keyed row to (1, 1).
    session.undo_last_grade(&col, t + 2).unwrap();
    assert_eq!(col.get_daily_stat(&deck.id, &today).unwrap(), (1, 1));

    // Re-grade through multi-step learning (Again -> Easy) and relearning (Hard/Good) until done.
    let mut steps = 0;
    while session.view().current.is_some() && steps < 10 {
        t += 15 * 60 * 1_000;
        session.reveal(t).unwrap();
        let grade = if steps == 0 {
            Grade::Again
        } else if steps == 1 {
            Grade::Hard
        } else {
            Grade::Easy
        };
        session.grade(&col, grade, t + 1).unwrap();
        steps += 1;
    }
    assert!(session.view().current.is_none());
    // Each card contributes at most +1 to its daily counter despite re-queuing through learning steps.
    assert_eq!(col.get_daily_stat(&deck.id, &today).unwrap(), (2, 2));

    // Applying a remote DeckDelete cascades the UUID-keyed daily_stats row cleanly.
    col.enable_cloud_sync("https://sync.example.com", "acct-remote", t + 10)
        .unwrap();
    let remote_hlc = rem_core::Hlc::tick(None, t + 10_000, "remote01")
        .unwrap()
        .to_string();
    let remote_delete = rem_core::RemoteSyncOp {
        seq: 1,
        op_id: Uuid::new_v4().to_string(),
        device_id: "remote01".into(),
        payload: SyncOp::DeckDelete {
            id: deck.id.clone(),
            hlc: remote_hlc,
        },
    };
    let applied = col.apply_remote_ops(&[remote_delete], &[], 1).unwrap();
    assert_eq!(applied.applied_ops, 1);
    assert_eq!(col.get_daily_stat(&deck.id, &today).unwrap(), (0, 0));
    assert_db_integrity_and_daily_stats_uniqueness(&db_path);
}
