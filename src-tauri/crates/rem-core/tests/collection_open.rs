use std::sync::{Arc, Barrier};
use std::thread;
use std::time::Duration;

use rem_core::{
    default_database_path, CardPatch, Collection, CollectionError, DeckPatch, DeckSettings,
    FsrsState, Grade, RemoteSyncOp, ReviewCommit, CURRENT_SCHEMA_VERSION, MAX_VALID_TIMESTAMP_MS,
};
use rusqlite::Connection;
use tempfile::tempdir;

#[test]
fn a_new_collection_initializes_and_reopens_at_revision_zero() {
    let temp = tempdir().unwrap();
    let path = temp.path().join("nested").join("collection.sqlite3");

    let collection = Collection::open(&path).unwrap();
    assert_eq!(collection.sync_revision().unwrap(), 0);
    drop(collection);

    let reopened = Collection::open(&path).unwrap();
    assert_eq!(reopened.sync_revision().unwrap(), 0);
}

#[test]
fn independent_handles_can_open_the_same_collection() {
    let temp = tempdir().unwrap();
    let path = temp.path().join("collection.sqlite3");

    let first = Collection::open(&path).unwrap();
    let second = Collection::open(&path).unwrap();

    assert_eq!(first.sync_revision().unwrap(), 0);
    assert_eq!(second.sync_revision().unwrap(), 0);
}

#[test]
fn concurrent_first_open_initializes_the_collection_once() {
    let temp = tempdir().unwrap();
    let path = temp.path().join("first-open.sqlite3");
    let barrier = Arc::new(Barrier::new(4));
    let handles: Vec<_> = (0..4)
        .map(|_| {
            let path = path.clone();
            let barrier = barrier.clone();
            thread::spawn(move || {
                barrier.wait();
                Collection::open(path).map(|collection| collection.sync_revision().unwrap())
            })
        })
        .collect();

    for handle in handles {
        assert_eq!(handle.join().unwrap().unwrap(), 0);
    }
}

#[test]
fn opening_a_v1_collection_migrates_it_without_losing_cards() {
    let temp = tempdir().unwrap();
    let path = temp.path().join("v1.sqlite3");
    let collection = Collection::open(&path).unwrap();
    let deck = collection.create_deck("Rust", 100).unwrap();
    let card = collection
        .create_card(&deck.id, "Question", "Answer", vec![], 110)
        .unwrap();
    drop(collection);

    let connection = Connection::open(&path).unwrap();
    connection
        .execute_batch(
            "DROP TABLE card_drafts;
             DROP TABLE sync_meta;
             DROP TABLE sync_outbox;
             DROP TABLE synced_assets;
             ALTER TABLE decks DROP COLUMN hlc;
             ALTER TABLE cards DROP COLUMN local_revision;
             ALTER TABLE cards DROP COLUMN content_hlc;
             ALTER TABLE cards DROP COLUMN suspended_hlc;
             ALTER TABLE cards DROP COLUMN scheduling_hlc;
             ALTER TABLE tombstones DROP COLUMN hlc;
             PRAGMA user_version = 1;",
        )
        .unwrap();
    drop(connection);

    let migrated = Collection::open(&path).unwrap();
    assert_eq!(migrated.get_card(&card.id).unwrap(), Some(card));
    assert!(migrated.list_drafts().unwrap().is_empty());
    assert_eq!(migrated.sync_revision().unwrap(), 2);
    let sync = migrated.sync_state().unwrap();
    assert_eq!(sync.mode, rem_core::SyncMode::Local);
    assert_eq!(sync.device_id.len(), 8);
    assert_eq!(sync.last_seq, 0);
}

#[test]
fn opening_a_v2_collection_migrates_to_v3_and_initializes_sync_state() {
    let temp = tempdir().unwrap();
    let path = temp.path().join("v2.sqlite3");
    let collection = Collection::open(&path).unwrap();
    let deck = collection.create_deck("Rust", 100).unwrap();
    let card = collection
        .create_card(&deck.id, "Q", "A", vec![], 110)
        .unwrap();
    drop(collection);

    let connection = Connection::open(&path).unwrap();
    connection
        .execute_batch(
            "DROP TABLE sync_meta;
             DROP TABLE sync_outbox;
             DROP TABLE synced_assets;
             ALTER TABLE decks DROP COLUMN hlc;
             ALTER TABLE cards DROP COLUMN content_hlc;
             ALTER TABLE cards DROP COLUMN suspended_hlc;
             ALTER TABLE cards DROP COLUMN scheduling_hlc;
             ALTER TABLE tombstones DROP COLUMN hlc;
             PRAGMA user_version = 2;",
        )
        .unwrap();
    drop(connection);

    let migrated = Collection::open(&path).unwrap();
    assert_eq!(migrated.get_card(&card.id).unwrap(), Some(card));
    let sync = migrated.sync_state().unwrap();
    assert_eq!(sync.mode, rem_core::SyncMode::Local);
    assert_eq!(sync.device_id.len(), 8);
    assert_eq!(sync.last_seq, 0);
    assert_eq!(migrated.pending_outbox_count().unwrap(), 0);
}

#[test]
fn opening_a_v3_collection_replays_review_logs_into_fsrs7_memory_state() {
    const DAY_MS: i64 = 86_400_000;
    let temp = tempdir().unwrap();
    let path = temp.path().join("v3-replay.sqlite3");
    let collection = Collection::open(&path).unwrap();
    let deck = collection.create_deck("Rust", 1_000).unwrap();
    let card = collection
        .create_card(&deck.id, "Q", "A", vec![], 1_010)
        .unwrap();

    let t1 = 1_700_000_000_000_i64;
    let t2 = t1 + DAY_MS + DAY_MS / 2;
    let v6_due = t2 + 5 * DAY_MS;
    let legacy_scheduling = FsrsState {
        stability: 4.2,
        stability_fast: None,
        difficulty: 5.1,
        reps: 2,
        lapses: 0,
        state: 2,
        step: 0,
        last_review: Some(t2),
        due: v6_due,
        ..FsrsState::initial(v6_due)
    };
    collection
        .commit_review(ReviewCommit {
            card_id: card.id.clone(),
            deck_id: deck.id.clone(),
            patch: CardPatch::default(),
            reviewed_at: t1,
            fsrs_grade: Some(Grade::Good),
            daily: None,
        })
        .unwrap();
    collection
        .commit_review(ReviewCommit {
            card_id: card.id.clone(),
            deck_id: deck.id.clone(),
            patch: CardPatch {
                scheduling: Some(legacy_scheduling.clone()),
                ..CardPatch::default()
            },
            reviewed_at: t2,
            fsrs_grade: Some(Grade::Easy),
            daily: None,
        })
        .unwrap();
    let revision_before = collection.sync_revision().unwrap();
    drop(collection);

    let connection = Connection::open(&path).unwrap();
    connection
        .pragma_update(None, "user_version", 3_u32)
        .unwrap();
    drop(connection);

    let migrated = Collection::open(&path).unwrap();
    let updated = migrated.get_card(&card.id).unwrap().unwrap();
    assert_eq!(migrated.sync_revision().unwrap(), revision_before);
    assert_eq!(migrated.pending_outbox_count().unwrap(), 0);
    assert_eq!(updated.scheduling.reps, 2);
    assert_eq!(updated.scheduling.lapses, 0);
    assert_eq!(updated.scheduling.state, 2);
    assert_eq!(updated.scheduling.step, 0);
    assert_eq!(updated.scheduling.last_review, Some(t2));
    assert_eq!(updated.scheduling.due, v6_due);
    assert!(updated.scheduling.stability_fast.is_some_and(|sf| sf > 0.0));
    assert_ne!(updated.scheduling.stability, legacy_scheduling.stability);
    assert_ne!(updated.scheduling.difficulty, legacy_scheduling.difficulty);
}

#[test]
fn opening_a_v3_collection_falls_back_when_reviewed_card_has_no_logs() {
    let temp = tempdir().unwrap();
    let path = temp.path().join("v3-fallback.sqlite3");
    let collection = Collection::open(&path).unwrap();
    let fsrs7_deck = collection.create_deck("Default FSRS-7", 1_000).unwrap();
    let fsrs6_deck = collection.create_deck("Legacy FSRS-6", 1_001).unwrap();
    let legacy_weights = vec![
        0.212, 1.2931, 2.3065, 8.2956, 6.4133, 0.8334, 3.0194, 0.001, 1.8722, 0.1666, 0.796,
        1.4835, 0.0614, 0.2629, 1.6483, 0.6014, 1.8729, 0.5425, 0.0912, 0.0658, 0.1542,
    ];
    collection
        .update_deck(
            &fsrs6_deck.id,
            DeckPatch {
                settings: Some(DeckSettings {
                    fsrs_weights: Some(legacy_weights),
                    ..DeckSettings::default()
                }),
                ..DeckPatch::default()
            },
            1_002,
        )
        .unwrap();

    let card7 = collection
        .create_card(&fsrs7_deck.id, "Q7", "A7", vec![], 1_010)
        .unwrap();
    let card6 = collection
        .create_card(&fsrs6_deck.id, "Q6", "A6", vec![], 1_011)
        .unwrap();
    let legacy = FsrsState {
        stability: 10.0,
        stability_fast: None,
        difficulty: 5.0,
        reps: 2,
        state: 2,
        last_review: Some(1_020),
        due: 90_000_000,
        ..FsrsState::initial(90_000_000)
    };
    for card_id in [&card7.id, &card6.id] {
        collection
            .update_card(
                card_id,
                CardPatch {
                    scheduling: Some(legacy.clone()),
                    ..CardPatch::default()
                },
                1_020,
            )
            .unwrap();
    }
    drop(collection);

    let connection = Connection::open(&path).unwrap();
    connection
        .pragma_update(None, "user_version", 3_u32)
        .unwrap();
    drop(connection);

    let migrated = Collection::open(&path).unwrap();
    let migrated7 = migrated.get_card(&card7.id).unwrap().unwrap();
    let migrated6 = migrated.get_card(&card6.id).unwrap().unwrap();
    assert_eq!(migrated7.scheduling.stability, 10.0);
    assert_eq!(migrated7.scheduling.stability_fast, Some(8.0));
    assert_eq!(migrated6.scheduling.stability, 10.0);
    assert_eq!(migrated6.scheduling.stability_fast, Some(10.0));
}

#[test]
fn opening_a_newer_schema_is_rejected_without_modifying_it() {
    let temp = tempdir().unwrap();
    let path = temp.path().join("future.sqlite3");
    let connection = Connection::open(&path).unwrap();
    connection
        .pragma_update(None, "user_version", CURRENT_SCHEMA_VERSION + 1)
        .unwrap();
    drop(connection);

    let error = Collection::open(&path).unwrap_err();
    assert!(matches!(
        error,
        CollectionError::NewerSchema { found, supported }
            if found == CURRENT_SCHEMA_VERSION + 1 && supported == CURRENT_SCHEMA_VERSION
    ));

    let connection = Connection::open(&path).unwrap();
    let version: u32 = connection
        .pragma_query_value(None, "user_version", |row| row.get(0))
        .unwrap();
    assert_eq!(version, CURRENT_SCHEMA_VERSION + 1);
}

#[test]
fn the_default_database_path_has_a_stable_filename() {
    let path = default_database_path().unwrap();
    assert_eq!(path.file_name().unwrap(), "collection.sqlite3");
}

#[test]
fn concurrent_open_v9_to_v11_rejects_newer_schema() {
    let temp = tempdir().unwrap();
    let db_path = temp.path().join("toctou_v9_v11.sqlite3");

    {
        let col = Collection::open(&db_path).unwrap();
        drop(col);
        let conn = Connection::open(&db_path).unwrap();
        conn.execute_batch(
            "ALTER TABLE decks DROP COLUMN icon;
             PRAGMA user_version = 9;",
        )
        .unwrap();
    }

    let writer = Connection::open(&db_path).unwrap();
    writer.execute_batch("BEGIN IMMEDIATE;").unwrap();

    let open_path = db_path.clone();
    let handle = thread::spawn(move || Collection::open(&open_path));

    thread::sleep(Duration::from_millis(150));

    writer
        .execute_batch(&format!(
            "PRAGMA user_version = {}; COMMIT;",
            CURRENT_SCHEMA_VERSION + 1
        ))
        .unwrap();
    drop(writer);

    let result = handle.join().unwrap();
    assert!(matches!(
        result,
        Err(CollectionError::NewerSchema { found, supported })
            if found == CURRENT_SCHEMA_VERSION + 1 && supported == CURRENT_SCHEMA_VERSION
    ));
}

#[test]
fn concurrent_open_v0_to_v11_rejects_newer_schema() {
    let temp = tempdir().unwrap();
    let db_path = temp.path().join("toctou_v0_v11.sqlite3");

    let writer = Connection::open(&db_path).unwrap();
    writer.execute_batch("BEGIN IMMEDIATE;").unwrap();

    let open_path = db_path.clone();
    let handle = thread::spawn(move || Collection::open(&open_path));

    thread::sleep(Duration::from_millis(150));

    writer
        .execute_batch(&format!(
            "CREATE TABLE metadata (key TEXT PRIMARY KEY, value INTEGER NOT NULL);
             INSERT INTO metadata(key, value) VALUES ('sync_revision', 0);
             PRAGMA user_version = {};
             COMMIT;",
            CURRENT_SCHEMA_VERSION + 1
        ))
        .unwrap();
    drop(writer);

    let result = handle.join().unwrap();
    assert!(matches!(
        result,
        Err(CollectionError::NewerSchema { found, supported })
            if found == CURRENT_SCHEMA_VERSION + 1 && supported == CURRENT_SCHEMA_VERSION
    ));
}

#[test]
fn concurrent_open_v0_to_v9_migrates_to_current_schema() {
    let temp = tempdir().unwrap();
    let db_path = temp.path().join("toctou_v0_v9.sqlite3");

    let writer = Connection::open(&db_path).unwrap();
    writer.execute_batch("BEGIN IMMEDIATE;").unwrap();

    let open_path = db_path.clone();
    let handle = thread::spawn(move || Collection::open(&open_path));

    thread::sleep(Duration::from_millis(150));

    writer
        .execute_batch(
            "CREATE TABLE metadata (key TEXT PRIMARY KEY, value INTEGER NOT NULL);
             INSERT INTO metadata(key, value) VALUES ('sync_revision', 0);
             CREATE TABLE decks (
                 id TEXT PRIMARY KEY,
                 name TEXT NOT NULL,
                 created_at INTEGER NOT NULL,
                 updated_at INTEGER NOT NULL,
                 color TEXT NOT NULL,
                 scheduler_kind TEXT NOT NULL CHECK (scheduler_kind = 'fsrs'),
                 settings_json TEXT NOT NULL,
                 hlc TEXT NOT NULL DEFAULT ''
             );
             CREATE TABLE cards (
                 id TEXT PRIMARY KEY,
                 deck_id TEXT NOT NULL REFERENCES decks(id) ON DELETE CASCADE,
                 front TEXT NOT NULL,
                 back TEXT NOT NULL,
                 created_at INTEGER NOT NULL,
                 updated_at INTEGER NOT NULL,
                 tags_json TEXT NOT NULL,
                 suspended INTEGER NOT NULL CHECK (suspended IN (0, 1)),
                 last_again_at INTEGER,
                 scheduling_json TEXT NOT NULL,
                 due INTEGER NOT NULL,
                 local_revision INTEGER NOT NULL DEFAULT 0 CHECK (local_revision >= 0),
                 content_hlc TEXT NOT NULL DEFAULT '',
                 suspended_hlc TEXT NOT NULL DEFAULT '',
                 scheduling_hlc TEXT NOT NULL DEFAULT '',
                 leech_hlc TEXT NOT NULL DEFAULT '',
                 rationale TEXT,
                 sources_json TEXT NOT NULL DEFAULT '[]',
                 proposed_by TEXT,
                 sibling_group_id TEXT,
                 cloze_index INTEGER CHECK (cloze_index IS NULL OR cloze_index >= 1)
             );
             CREATE TABLE sync_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
             CREATE TABLE sync_outbox (
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 op_id TEXT UNIQUE NOT NULL,
                 payload_json TEXT NOT NULL,
                 created_at INTEGER NOT NULL
             );
             CREATE TABLE synced_assets (hash TEXT PRIMARY KEY, uploaded_at INTEGER NOT NULL);
             CREATE TABLE pending_asset_downloads (hash TEXT PRIMARY KEY);
             CREATE TABLE review_log_tombstones (id TEXT PRIMARY KEY, deleted_at INTEGER NOT NULL);
             PRAGMA user_version = 9;
             COMMIT;",
        )
        .unwrap();
    drop(writer);

    let col = handle.join().unwrap().unwrap();
    assert!(col.list_decks().unwrap().is_empty());

    let conn = Connection::open(&db_path).unwrap();
    let version: u32 = conn
        .pragma_query_value(None, "user_version", |row| row.get(0))
        .unwrap();
    assert_eq!(version, CURRENT_SCHEMA_VERSION);
}

#[test]
fn v7_to_v8_clamps_out_of_range_ancestor_created_at_for_cloud_sync() {
    let temp = tempdir().unwrap();
    let db_path = temp.path().join("v7_oob_ts.sqlite3");

    let high_oob = MAX_VALID_TIMESTAMP_MS + 10_000;
    let low_oob = -10_000_i64;
    let normal_now = 1_700_000_000_000_i64;

    {
        let col = Collection::open(&db_path).unwrap();
        let high_child = col.create_deck("HighParent::Child", high_oob).unwrap();
        let low_child = col.create_deck("LowParent::Child", low_oob).unwrap();
        for id in [&high_child.id, &low_child.id] {
            col.update_deck(
                id,
                DeckPatch {
                    color: Some("#112233".into()),
                    ..DeckPatch::default()
                },
                normal_now,
            )
            .unwrap();
        }
        drop(col);

        {
            let conn = Connection::open(&db_path).unwrap();
            conn.execute(
                "DELETE FROM decks WHERE name IN ('HighParent', 'LowParent')",
                [],
            )
            .unwrap();
        }

        let col = Collection::open(&db_path).unwrap();
        col.enable_cloud_sync("https://sync.example.com", "acct-1", normal_now)
            .unwrap();
        drop(col);

        let conn = Connection::open(&db_path).unwrap();
        conn.execute_batch(
            "DELETE FROM sync_outbox;
             ALTER TABLE decks DROP COLUMN icon;
             PRAGMA user_version = 7;",
        )
        .unwrap();
    }

    let migrated = Collection::open(&db_path).unwrap();
    let outbox = migrated.pending_outbox_ops(50).unwrap();
    assert_eq!(outbox.len(), 2);

    let decks = migrated.list_decks().unwrap();
    let high_parent = decks.iter().find(|d| d.name == "HighParent").unwrap();
    let low_parent = decks.iter().find(|d| d.name == "LowParent").unwrap();
    assert_eq!(high_parent.created_at, MAX_VALID_TIMESTAMP_MS);
    assert_eq!(low_parent.created_at, 0);

    let peer_path = temp.path().join("peer.sqlite3");
    let peer = Collection::open(&peer_path).unwrap();
    let remotes: Vec<RemoteSyncOp> = outbox
        .iter()
        .enumerate()
        .map(|(idx, op)| {
            op.payload
                .validate()
                .expect("materialized ancestor SyncOp must validate");
            RemoteSyncOp {
                seq: (idx + 1) as u64,
                op_id: op.op_id.clone(),
                device_id: "remote01".into(),
                payload: op.payload.clone(),
            }
        })
        .collect();
    peer.apply_remote_ops(&remotes, &[], remotes.len() as u64)
        .unwrap();
}
