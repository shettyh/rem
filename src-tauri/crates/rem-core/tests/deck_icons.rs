use std::fs;
use std::path::Path;

use rem_core::{
    validate_deck_icon, Collection, CollectionError, DeckBackup, DeckPatch, DeckSettings,
    EnsureDeckOutcome, Grade, Hlc, RemoteSyncOp, ReviewCommit, SchedulerKind, SnapshotReducer,
    SyncOp, CURRENT_SCHEMA_VERSION, MAX_DECK_ICON_BYTES,
};
use rusqlite::{params, Connection};
use serde_json::{json, Value};
use tempfile::tempdir;

const NOW: i64 = 1_765_000_000_000;

fn open_temp_collection() -> (tempfile::TempDir, Collection) {
    let dir = tempdir().unwrap();
    let col = Collection::open(dir.path().join("collection.sqlite3")).unwrap();
    (dir, col)
}

#[test]
fn validate_deck_icon_handles_single_graphemes_zwj_flags_and_rejects_invalid_inputs() {
    assert_eq!(MAX_DECK_ICON_BYTES, 64);

    // Valid single grapheme clusters (including whitespace trimming, ZWJ sequences, skin tones,
    // flags, subdivision flags, keycaps, and VS16 text-emoji).
    for valid in [
        "🦀",
        "  🦀  ",
        "👩‍⚕️",
        "🇯🇵",
        "👨‍👩‍👧‍👦",
        "❤️",
        "©️",
        "®️",
        "™️",
        "✏️",
        "☀️",
        "🏴󠁧󠁢󠁥󠁮󠁧󠁿",
        "👩🏽‍❤️‍💋‍👨🏾", // 35 UTF-8 bytes
        "👨🏽‍👩🏽‍👧🏽‍👦🏽", // 41 UTF-8 bytes
        "☝🏽",
        "1️⃣",
        "#️⃣",
        "*️⃣",
    ] {
        assert_eq!(
            validate_deck_icon(valid).unwrap(),
            valid.trim(),
            "expected valid emoji {valid:?} to pass"
        );
    }

    // Empty / whitespace-only rejected.
    for blank in ["", " ", "\t\n"] {
        assert!(
            matches!(
                validate_deck_icon(blank),
                Err(CollectionError::InvalidInput(_))
            ),
            "expected blank input {blank:?} to be rejected"
        );
    }

    // Multi-grapheme inputs rejected.
    for multi in ["🦀🔥", "🇯🇵🇺🇸", "ab", "a b", "👩‍⚕️🦀"] {
        assert!(
            matches!(
                validate_deck_icon(multi),
                Err(CollectionError::InvalidInput(_))
            ),
            "expected multi-grapheme input {multi:?} to be rejected"
        );
    }

    // Plain ASCII, bare text-default emoji without VS16, PUA, and Zalgo rejected.
    let zalgo = format!("a{}", "\u{0301}".repeat(5));
    for non_emoji in [
        "a",
        "1",
        "<",
        "#",
        "*",
        "©",
        "®",
        "™",
        "✏",
        "☀",
        "❤",
        "\u{E000}",
        "\u{F8FF}",
        "🦀\u{0301}",
        "🦀\u{20E3}",
        "🦀\u{FF9E}",
        "🦀\u{0E33}",
        "🏴\u{E007F}",
        "🏴\u{E0067}\u{E007F}\u{E007F}",
        "🏴\u{200D}🦀\u{E007F}",
        zalgo.as_str(),
    ] {
        assert!(
            matches!(
                validate_deck_icon(non_emoji),
                Err(CollectionError::InvalidInput(_))
            ),
            "expected non-emoji input {non_emoji:?} to be rejected"
        );
    }

    // Control characters (C0, DEL, C1 including NEL even adjacent to emoji) and BiDi/Cf/BOM rejected.
    for bad in [
        "\u{0000}",
        "\u{0007}",
        "\u{001b}",
        "\u{007f}",
        "\u{0085}",
        "🦀\u{0085}",
        "\u{0085}🦀",
        "🦀\u{0000}",
        "🦀\u{009f}",
        "\u{200B}",
        "🦀\u{200B}",
        "\u{200C}",
        "\u{FEFF}",
        "\u{FEFF}🦀",
        "\u{00AD}",
        "\u{034F}",
        "\u{2060}",
        "\u{3164}",
        "\u{200E}",
        "\u{200F}",
        "🦀\u{202E}",
        "\u{2066}",
        "\u{061C}",
        "\u{FE0F}",
        "\u{200D}",
        "🦀\u{200D}",
        "🏽",
    ] {
        assert!(
            matches!(
                validate_deck_icon(bad),
                Err(CollectionError::InvalidInput(_))
            ),
            "expected control/invisible/BiDi input {bad:?} to be rejected"
        );
    }

    // Single ZWJ grapheme exceeding 64 UTF-8 bytes rejected (4 + 9 * 7 = 67 bytes).
    let oversized = format!("👩{}", "\u{200D}👩".repeat(9));
    assert!(oversized.len() > MAX_DECK_ICON_BYTES);
    assert!(matches!(
        validate_deck_icon(&oversized),
        Err(CollectionError::InvalidInput(_))
    ));
}

#[test]
fn validate_deck_icon_accepts_all_152_emojis_from_desktop_catalog() {
    let catalog_path =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../src/ui/emojiCatalog.ts");
    let source = fs::read_to_string(&catalog_path)
        .unwrap_or_else(|e| panic!("failed to read {}: {e}", catalog_path.display()));
    let mut emojis = Vec::new();
    for line in source.lines() {
        if let Some(after) = line.split("emoji: '").nth(1) {
            if let Some(emoji) = after.split('\'').next() {
                emojis.push(emoji.to_owned());
            }
        }
    }
    assert_eq!(
        emojis.len(),
        152,
        "expected 152 emojis in emojiCatalog.ts, found {}",
        emojis.len()
    );
    for emoji in &emojis {
        let validated = validate_deck_icon(emoji)
            .unwrap_or_else(|e| panic!("catalog emoji {emoji:?} failed validation: {e}"));
        assert_eq!(&validated, emoji);
    }
}

#[test]
fn deck_icon_create_update_leave_unchanged_clear_and_project_to_search_and_stats() {
    let (_dir, col) = open_temp_collection();

    // Create with icon (and materialized ancestor gets icon = None).
    let created = col
        .create_deck_with_options("Medicine::Cardiology", None, Some(" 👩‍⚕️ "), NOW)
        .unwrap();
    assert_eq!(created.deck.icon.as_deref(), Some("👩‍⚕️"));
    assert!(created.deck.color.starts_with('#'));
    assert_eq!(created.deck.color.len(), 7);
    assert_eq!(created.created_ancestors.len(), 1);
    assert_eq!(created.created_ancestors[0].icon, None);

    // Reject invalid icon on create.
    assert!(matches!(
        col.create_deck_with_options("Bad", None, Some("🦀🔥"), NOW + 1),
        Err(CollectionError::InvalidInput(_))
    ));

    // ensure_deck with icon creates once and returns existing without mutating on repeat.
    let ensured = match col
        .ensure_deck("Japanese", None, Some("🇯🇵"), false, NOW + 2)
        .unwrap()
    {
        EnsureDeckOutcome::Created(res) => res.deck,
        other => panic!("expected Created, got {other:?}"),
    };
    assert_eq!(ensured.icon.as_deref(), Some("🇯🇵"));
    let second = col
        .ensure_deck("Japanese", None, Some("🦀"), false, NOW + 3)
        .unwrap();
    assert_eq!(second, EnsureDeckOutcome::Existing(ensured.clone()));

    // Verify search (both FTS and LIKE fallback) and stats/today summary project `icon` / `deck_icon`.
    let card = col
        .create_card(
            &created.deck.id,
            "Pin<P> -> cardiac preload?",
            "End-diastolic volume",
            vec!["physio".into()],
            NOW + 5,
        )
        .unwrap();
    col.commit_review(ReviewCommit {
        card_id: card.id.clone(),
        deck_id: created.deck.id.clone(),
        patch: Default::default(),
        reviewed_at: NOW + 6,
        fsrs_grade: Some(Grade::Good),
        daily: None,
    })
    .unwrap();

    let fts_hits = col.search_cards("preload", None, 10).unwrap();
    assert_eq!(fts_hits.len(), 1);
    assert_eq!(fts_hits[0].deck_icon.as_deref(), Some("👩‍⚕️"));

    let like_hits = col.search_cards("Pin<P>", None, 10).unwrap();
    assert_eq!(like_hits.len(), 1);
    assert_eq!(like_hits[0].deck_icon.as_deref(), Some("👩‍⚕️"));

    let today = col.compute_today_summary(NOW + 10).unwrap();
    let cardio_today = today
        .decks
        .iter()
        .find(|d| d.id == created.deck.id)
        .unwrap();
    assert_eq!(cardio_today.icon.as_deref(), Some("👩‍⚕️"));

    let stats = col.compute_stats(None, 30, NOW + 10).unwrap();
    let cardio_stats = stats
        .by_deck
        .iter()
        .find(|d| d.deck_id == created.deck.id)
        .unwrap();
    assert_eq!(cardio_stats.deck_icon.as_deref(), Some("👩‍⚕️"));

    // DeckPatch with icon: None (omitted) leaves icon unchanged.
    let omit_patch: DeckPatch =
        serde_json::from_value(json!({ "name": "Medicine::Heart" })).unwrap();
    assert_eq!(omit_patch.icon, None);
    col.update_deck(&created.deck.id, omit_patch, NOW + 20)
        .unwrap();
    let after_rename = col.get_deck(&created.deck.id).unwrap().unwrap();
    assert_eq!(after_rename.name, "Medicine::Heart");
    assert_eq!(after_rename.icon.as_deref(), Some("👩‍⚕️"));

    // DeckPatch with icon: Some(Some("🫀")) updates icon.
    let set_patch: DeckPatch = serde_json::from_value(json!({ "icon": " 🫀 " })).unwrap();
    assert_eq!(set_patch.icon, Some(Some(" 🫀 ".into())));
    col.update_deck(&created.deck.id, set_patch, NOW + 30)
        .unwrap();
    assert_eq!(
        col.get_deck(&created.deck.id)
            .unwrap()
            .unwrap()
            .icon
            .as_deref(),
        Some("🫀")
    );

    // Reject multi-grapheme icon in DeckPatch without modifying existing icon.
    assert!(matches!(
        col.update_deck(
            &created.deck.id,
            DeckPatch {
                icon: Some(Some("🫀🔥".into())),
                ..DeckPatch::default()
            },
            NOW + 35,
        ),
        Err(CollectionError::InvalidInput(_))
    ));
    assert_eq!(
        col.get_deck(&created.deck.id)
            .unwrap()
            .unwrap()
            .icon
            .as_deref(),
        Some("🫀")
    );

    // DeckPatch with explicit null (`Some(None)`) clears icon to NULL.
    let clear_patch: DeckPatch = serde_json::from_value(json!({ "icon": null })).unwrap();
    assert_eq!(clear_patch.icon, Some(None));
    assert_eq!(
        serde_json::to_value(&clear_patch).unwrap()["icon"],
        Value::Null
    );
    col.update_deck(&created.deck.id, clear_patch, NOW + 40)
        .unwrap();
    let cleared = col.get_deck(&created.deck.id).unwrap().unwrap();
    assert_eq!(cleared.icon, None);
    assert!(serde_json::to_value(&cleared)
        .unwrap()
        .get("icon")
        .is_none());
}

#[test]
fn schema_v9_to_v10_migration_adds_nullable_icon_idempotently() {
    const { assert!(CURRENT_SCHEMA_VERSION >= 10) };

    let dir = tempdir().unwrap();
    let path = dir.path().join("v9.sqlite3");

    // Seed a real v10 DB, then downgrade `decks` to v9 (dropping `icon` column) and set user_version = 9.
    let col = Collection::open(&path).unwrap();
    let deck = col.create_deck("Legacy Deck", NOW).unwrap();
    col.create_card(&deck.id, "Q", "A", vec![], NOW + 1)
        .unwrap();
    drop(col);

    {
        let conn = Connection::open(&path).unwrap();
        conn.execute_batch(
            "ALTER TABLE decks DROP COLUMN icon;
             PRAGMA user_version = 9;",
        )
        .unwrap();
    }

    // Reopening upgrades cleanly from v9 -> v10.
    let migrated = Collection::open(&path).unwrap();
    let loaded = migrated.get_deck(&deck.id).unwrap().unwrap();
    assert_eq!(loaded.name, "Legacy Deck");
    assert_eq!(loaded.icon, None);

    migrated
        .update_deck(
            &deck.id,
            DeckPatch {
                icon: Some(Some("📚".into())),
                ..DeckPatch::default()
            },
            NOW + 10,
        )
        .unwrap();
    assert_eq!(
        migrated
            .get_deck(&deck.id)
            .unwrap()
            .unwrap()
            .icon
            .as_deref(),
        Some("📚")
    );
    drop(migrated);

    // Idempotency check: if `user_version` is reset to 9 when `decks.icon` already exists,
    // migration must succeed without error and preserve existing icon values.
    {
        let conn = Connection::open(&path).unwrap();
        conn.execute_batch("PRAGMA user_version = 9;").unwrap();
    }
    let reopened = Collection::open(&path).unwrap();
    assert_eq!(
        reopened
            .get_deck(&deck.id)
            .unwrap()
            .unwrap()
            .icon
            .as_deref(),
        Some("📚")
    );
    let conn = Connection::open(&path).unwrap();
    let version: u32 = conn
        .pragma_query_value(None, "user_version", |row| row.get(0))
        .unwrap();
    assert_eq!(version, CURRENT_SCHEMA_VERSION);
}

#[test]
fn backup_export_and_import_round_trip_preserves_deck_icon_and_handles_legacy_backups() {
    let (_dir1, src) = open_temp_collection();
    let with_icon = src
        .create_deck_with_options("Japanese", Some("#2fa86b"), Some("🇯🇵"), NOW)
        .unwrap()
        .deck;
    let without_icon = src.create_deck("Plain", NOW + 1).unwrap();
    src.create_card(&with_icon.id, "猫", "cat", vec!["n5".into()], NOW + 2)
        .unwrap();
    src.create_card(&without_icon.id, "Q", "A", vec![], NOW + 3)
        .unwrap();

    let exported_json = src.export_backup_json(NOW + 10).unwrap();
    let parsed: Value = serde_json::from_str(&exported_json).unwrap();
    let decks_json = parsed["decks"].as_array().unwrap();
    let jp_json = decks_json.iter().find(|d| d["name"] == "Japanese").unwrap();
    let plain_json = decks_json.iter().find(|d| d["name"] == "Plain").unwrap();
    assert_eq!(jp_json["icon"], "🇯🇵");
    assert!(plain_json.get("icon").is_none());

    // Import into a fresh collection preserves icon & color.
    let (_dir2, dst) = open_temp_collection();
    let res = dst.import_backup_json(&exported_json, NOW + 20).unwrap();
    assert_eq!(res.added.len(), 2);
    let dst_decks = dst.list_decks().unwrap();
    let dst_jp = dst_decks.iter().find(|d| d.name == "Japanese").unwrap();
    let dst_plain = dst_decks.iter().find(|d| d.name == "Plain").unwrap();
    assert_eq!(dst_jp.icon.as_deref(), Some("🇯🇵"));
    assert_eq!(dst_jp.color, "#2fa86b");
    assert_eq!(dst_plain.icon, None);

    // Legacy backup JSON omitting `icon` imports cleanly with `icon: None`.
    let legacy_json = json!({
        "format": "rem-backup",
        "version": 1,
        "exportedAt": NOW,
        "decks": [{
            "name": "Legacy",
            "createdAt": NOW,
            "schedulerKind": "fsrs",
            "color": "#7e6cff",
            "settings": DeckSettings::default(),
            "cards": []
        }]
    })
    .to_string();
    dst.import_backup_json(&legacy_json, NOW + 30).unwrap();
    let legacy = dst
        .list_decks()
        .unwrap()
        .into_iter()
        .find(|d| d.name == "Legacy")
        .unwrap();
    assert_eq!(legacy.icon, None);

    // Direct `import_decks` rejects invalid multi-grapheme icon.
    assert!(matches!(
        dst.import_decks(
            vec![DeckBackup {
                name: "InvalidIcon".into(),
                created_at: NOW,
                scheduler_kind: SchedulerKind::Fsrs,
                color: None,
                icon: Some("bad".into()),
                settings: DeckSettings::default(),
                cards: vec![],
            }],
            NOW + 40,
        ),
        Err(CollectionError::InvalidInput(_))
    ));
}

#[test]
fn sync_and_bootstrap_snapshot_round_trip_deck_icon_create_update_and_clear() {
    let (_dir_a, dev_a) = open_temp_collection();
    let (_dir_b, dev_b) = open_temp_collection();
    let (_dir_c, dev_c) = open_temp_collection();

    dev_a
        .enable_cloud_sync("https://sync.example.com", "acct-1", NOW)
        .unwrap();
    dev_b
        .enable_cloud_sync("https://sync.example.com", "acct-1", NOW)
        .unwrap();
    dev_c
        .enable_cloud_sync("https://sync.example.com", "acct-1", NOW)
        .unwrap();

    let dev_a_id = dev_a.sync_state().unwrap().device_id;

    // 1. Create deck with icon on dev_a.
    let deck = dev_a
        .create_deck_with_options("Rust", Some("#2fa86b"), Some("🦀"), NOW + 10)
        .unwrap()
        .deck;

    // 2. Update icon on dev_a.
    dev_a
        .update_deck(
            &deck.id,
            DeckPatch {
                icon: Some(Some("👩‍⚕️".into())),
                ..DeckPatch::default()
            },
            NOW + 20,
        )
        .unwrap();

    let ops_stage1: Vec<RemoteSyncOp> = dev_a
        .pending_outbox_ops(50)
        .unwrap()
        .into_iter()
        .enumerate()
        .map(|(i, op)| RemoteSyncOp {
            seq: (i + 1) as u64,
            op_id: op.op_id,
            device_id: dev_a_id.clone(),
            payload: op.payload,
        })
        .collect();
    let ack1: Vec<String> = ops_stage1.iter().map(|op| op.op_id.clone()).collect();
    dev_a
        .apply_remote_ops(&[], &ack1, ops_stage1.len() as u64)
        .unwrap();

    // Apply via incremental remote ops on dev_b AND via SnapshotReducer + bootstrap on dev_c.
    dev_b
        .apply_remote_ops(&ops_stage1, &[], ops_stage1.len() as u64)
        .unwrap();
    let mut reducer = SnapshotReducer::new();
    for op in &ops_stage1 {
        reducer.apply_op(Some(op.seq), &op.payload).unwrap();
    }
    let snap1 = reducer.to_snapshot();
    assert_eq!(snap1.decks.len(), 1);
    assert_eq!(snap1.decks[0].icon.as_deref(), Some("👩‍⚕️"));
    dev_c.apply_bootstrap_snapshot(&snap1).unwrap();

    assert_eq!(
        dev_b.get_deck(&deck.id).unwrap().unwrap().icon.as_deref(),
        Some("👩‍⚕️")
    );
    assert_eq!(
        dev_c.get_deck(&deck.id).unwrap().unwrap().icon.as_deref(),
        Some("👩‍⚕️")
    );

    // 3. Clear icon on dev_a and verify both incremental sync and snapshot bootstrap clear it.
    dev_a
        .update_deck(
            &deck.id,
            DeckPatch {
                icon: Some(None),
                ..DeckPatch::default()
            },
            NOW + 30,
        )
        .unwrap();
    let seq_base = ops_stage1.len() as u64;
    let ops_stage2: Vec<RemoteSyncOp> = dev_a
        .pending_outbox_ops(50)
        .unwrap()
        .into_iter()
        .enumerate()
        .map(|(i, op)| RemoteSyncOp {
            seq: seq_base + (i + 1) as u64,
            op_id: op.op_id,
            device_id: dev_a_id.clone(),
            payload: op.payload,
        })
        .collect();
    assert_eq!(ops_stage2.len(), 1);
    assert!(matches!(
        &ops_stage2[0].payload,
        SyncOp::DeckUpsert {
            icon: Some(None),
            ..
        }
    ));
    // Verify explicit `"icon": null` on the wire so v10 clears are distinguishable from v9 omissions.
    let clear_wire = serde_json::to_value(&ops_stage2[0].payload).unwrap();
    assert_eq!(clear_wire.get("icon"), Some(&Value::Null));

    dev_b
        .apply_remote_ops(&ops_stage2, &[], seq_base + ops_stage2.len() as u64)
        .unwrap();
    for op in &ops_stage2 {
        reducer.apply_op(Some(op.seq), &op.payload).unwrap();
    }
    let snap2 = reducer.finish();
    assert_eq!(snap2.decks[0].icon, None);
    dev_c.apply_bootstrap_snapshot(&snap2).unwrap();

    assert_eq!(dev_b.get_deck(&deck.id).unwrap().unwrap().icon, None);
    assert_eq!(dev_c.get_deck(&deck.id).unwrap().unwrap().icon, None);

    // Verify SQLite column is truly NULL.
    let conn = Connection::open(dev_b.path()).unwrap();
    let raw_icon: Option<String> = conn
        .query_row(
            "SELECT icon FROM decks WHERE id = ?1",
            params![deck.id],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(raw_icon, None);
}

#[test]
fn legacy_v9_deck_upsert_omitting_icon_preserves_existing_v10_icon_while_explicit_null_clears_it() {
    let (_dir_a, dev_a) = open_temp_collection();
    let (_dir_b, dev_b) = open_temp_collection();

    dev_a
        .enable_cloud_sync("https://sync.example.com", "acct-1", NOW)
        .unwrap();
    dev_b
        .enable_cloud_sync("https://sync.example.com", "acct-1", NOW)
        .unwrap();

    let deck = dev_a
        .create_deck_with_options("Rust", Some("#2fa86b"), Some("🦀"), NOW + 10)
        .unwrap()
        .deck;
    let dev_a_id = dev_a.sync_state().unwrap().device_id;
    let initial_ops: Vec<RemoteSyncOp> = dev_a
        .pending_outbox_ops(10)
        .unwrap()
        .into_iter()
        .enumerate()
        .map(|(i, op)| RemoteSyncOp {
            seq: (i + 1) as u64,
            op_id: op.op_id,
            device_id: dev_a_id.clone(),
            payload: op.payload,
        })
        .collect();
    dev_b
        .apply_remote_ops(&initial_ops, &[], initial_ops.len() as u64)
        .unwrap();
    assert_eq!(
        dev_b.get_deck(&deck.id).unwrap().unwrap().icon.as_deref(),
        Some("🦀")
    );

    // Simulate a legacy v9 client renaming the deck and omitting `"icon"` on the wire.
    let legacy_hlc = Hlc::new((NOW + 100) as u64, 0, "legacy09")
        .unwrap()
        .to_string();
    let legacy_op: SyncOp = serde_json::from_value(json!({
        "type": "deckUpsert",
        "id": deck.id,
        "name": "Rust Systems",
        "color": "#7e6cff",
        "settings": DeckSettings::default(),
        "createdAt": deck.created_at,
        "hlc": legacy_hlc,
    }))
    .unwrap();
    assert!(matches!(legacy_op, SyncOp::DeckUpsert { icon: None, .. }));

    let legacy_remote = RemoteSyncOp {
        seq: 10,
        op_id: "op-legacy-rename".into(),
        device_id: "legacy09".into(),
        payload: legacy_op,
    };
    dev_b.apply_remote_ops(&[legacy_remote], &[], 10).unwrap();

    // Name & color updated, existing v10 icon PRESERVED!
    let after_legacy = dev_b.get_deck(&deck.id).unwrap().unwrap();
    assert_eq!(after_legacy.name, "Rust Systems");
    assert_eq!(after_legacy.color, "#7e6cff");
    assert_eq!(after_legacy.icon.as_deref(), Some("🦀"));

    // Now a v10 client sends explicit `"icon": null` -> clears the icon to None.
    let clear_hlc = Hlc::new((NOW + 200) as u64, 0, "modern10")
        .unwrap()
        .to_string();
    let clear_op: SyncOp = serde_json::from_value(json!({
        "type": "deckUpsert",
        "id": deck.id,
        "name": "Rust Systems",
        "color": "#7e6cff",
        "icon": null,
        "settings": DeckSettings::default(),
        "createdAt": deck.created_at,
        "hlc": clear_hlc,
    }))
    .unwrap();
    assert!(matches!(
        clear_op,
        SyncOp::DeckUpsert {
            icon: Some(None),
            ..
        }
    ));

    let clear_remote = RemoteSyncOp {
        seq: 11,
        op_id: "op-v10-clear".into(),
        device_id: "modern10".into(),
        payload: clear_op,
    };
    dev_b.apply_remote_ops(&[clear_remote], &[], 11).unwrap();
    assert_eq!(dev_b.get_deck(&deck.id).unwrap().unwrap().icon, None);
}

#[test]
fn apply_bootstrap_snapshot_preserves_local_icon_when_snapshot_omitted_icon_and_clears_on_explicit_null(
) {
    let init_op = RemoteSyncOp {
        seq: 1,
        op_id: "op-init".into(),
        device_id: "dev00001".into(),
        payload: SyncOp::DeckUpsert {
            id: "d0".into(),
            name: "Deck".into(),
            color: "#111111".into(),
            icon: None,
            settings: DeckSettings::default(),
            created_at: NOW - 1_000,
            hlc: Hlc::new((NOW - 1_000) as u64, 0, "dev00001")
                .unwrap()
                .to_string(),
        },
    };
    let remote_omit_icon_op = RemoteSyncOp {
        seq: 2,
        op_id: "op-remote-omit".into(),
        device_id: "dev00002".into(),
        payload: SyncOp::DeckUpsert {
            id: "d0".into(),
            name: "Deck Renamed".into(),
            color: "#222222".into(),
            icon: None,
            settings: DeckSettings::default(),
            created_at: NOW - 1_000,
            hlc: Hlc::new(NOW as u64, 0, "dev00002").unwrap().to_string(),
        },
    };

    let (_dir_direct, col_direct) = open_temp_collection();
    let (_dir_boot, col_boot) = open_temp_collection();

    for col in [&col_direct, &col_boot] {
        col.apply_remote_ops(std::slice::from_ref(&init_op), &[], 1)
            .unwrap();
        col.update_deck(
            "d0",
            DeckPatch {
                icon: Some(Some("🦀".into())),
                ..DeckPatch::default()
            },
            NOW - 200,
        )
        .unwrap();
    }

    col_direct
        .apply_remote_ops(std::slice::from_ref(&remote_omit_icon_op), &[], 2)
        .unwrap();

    let mut reducer = SnapshotReducer::default();
    reducer.apply_op(Some(1), &init_op.payload).unwrap();
    reducer
        .apply_op(Some(2), &remote_omit_icon_op.payload)
        .unwrap();
    let snapshot = reducer.to_snapshot();
    assert!(snapshot.decks[0].icon_omitted);
    col_boot.apply_bootstrap_snapshot(&snapshot).unwrap();

    assert_eq!(
        col_direct.get_deck("d0").unwrap().unwrap().icon.as_deref(),
        Some("🦀")
    );
    assert_eq!(
        col_boot.get_deck("d0").unwrap().unwrap().icon,
        col_direct.get_deck("d0").unwrap().unwrap().icon,
        "apply_bootstrap_snapshot must preserve local deck icon when snapshot deck omitted icon"
    );

    // Explicit clear (`icon: Some(None)`) sets `icon_omitted = false` and DOES clear local icon.
    let explicit_clear_op = SyncOp::DeckUpsert {
        id: "d0".into(),
        name: "Deck Cleared".into(),
        color: "#333333".into(),
        icon: Some(None),
        settings: DeckSettings::default(),
        created_at: NOW - 1_000,
        hlc: Hlc::new((NOW + 100) as u64, 0, "dev00002")
            .unwrap()
            .to_string(),
    };
    reducer.apply_op(Some(3), &explicit_clear_op).unwrap();
    let cleared_snapshot = reducer.finish();
    assert!(!cleared_snapshot.decks[0].icon_omitted);
    col_boot
        .apply_bootstrap_snapshot(&cleared_snapshot)
        .unwrap();
    assert_eq!(col_boot.get_deck("d0").unwrap().unwrap().icon, None);
}
