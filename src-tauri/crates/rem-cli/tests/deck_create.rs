use std::path::Path;
use std::process::{Command, Output, Stdio};

use rem_core::{Collection, Deck, SyncOp};
use serde_json::{json, Value};
use tempfile::TempDir;

fn rem(database: &Path) -> Command {
    let mut command = Command::new(env!("CARGO_BIN_EXE_rem"));
    command.env("REM_DATABASE_PATH", database);
    command
}

fn run(command: &mut Command) -> Output {
    command
        .stdin(Stdio::null())
        .output()
        .expect("rem process should run")
}

fn stdout_json(output: &Output) -> Value {
    serde_json::from_slice(&output.stdout).expect("stdout should be one JSON object")
}

fn database(temp: &TempDir) -> std::path::PathBuf {
    temp.path().join("collection.sqlite3")
}

fn seed_deck(database: &Path, name: &str, now: i64) -> Deck {
    Collection::open(database)
        .unwrap()
        .create_deck(name, now)
        .unwrap()
}

#[test]
fn deck_create_flat_deck_in_text_and_json_modes() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);

    let text = run(rem(&db).args(["deck", "create", "  Rust  "]));
    assert!(
        text.status.success(),
        "{}",
        String::from_utf8_lossy(&text.stderr)
    );
    assert!(text.stderr.is_empty());
    let line = String::from_utf8(text.stdout).unwrap();
    let parts: Vec<&str> = line.trim_end_matches('\n').split('\t').collect();
    assert_eq!(parts.len(), 3);
    assert_eq!(parts[0], "created");
    assert!(!parts[1].is_empty());
    assert_eq!(parts[2], "Rust");

    let json_out = run(rem(&db).args(["deck", "create", "Spanish", "--output", "json"]));
    assert!(
        json_out.status.success(),
        "{}",
        String::from_utf8_lossy(&json_out.stderr)
    );
    assert!(json_out.stderr.is_empty());
    let payload = stdout_json(&json_out);
    assert_eq!(payload["version"], 1);
    assert_eq!(payload["command"], "deck.create");
    assert_eq!(payload["data"]["status"], "created");
    assert_eq!(payload["data"]["dryRun"], false);
    assert_eq!(payload["data"]["deck"]["name"], "Spanish");
    assert!(payload["data"]["deck"]["id"]
        .as_str()
        .is_some_and(|id| !id.is_empty()));
    assert!(payload["data"]["deck"]["color"]
        .as_str()
        .is_some_and(|c| c.starts_with('#') && c.len() == 7));
    assert_eq!(payload["data"]["createdAncestors"], json!([]));

    let decks = Collection::open(&db).unwrap().list_decks().unwrap();
    assert_eq!(decks.len(), 2);
    assert_eq!(decks[0].name, "Rust");
    assert_eq!(decks[1].name, "Spanish");
}

#[test]
fn deck_create_nested_path_materializes_missing_ancestors_and_reuses_existing_ones() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);

    let first = run(rem(&db).args([
        "deck",
        "create",
        " Medicine :: Cardiology :: Arrhythmias ",
        "--output",
        "json",
    ]));
    assert!(
        first.status.success(),
        "{}",
        String::from_utf8_lossy(&first.stderr)
    );
    let first_json = stdout_json(&first);
    assert_eq!(first_json["data"]["status"], "created");
    assert_eq!(
        first_json["data"]["deck"]["name"],
        "Medicine::Cardiology::Arrhythmias"
    );
    let ancestors = first_json["data"]["createdAncestors"].as_array().unwrap();
    assert_eq!(ancestors.len(), 2);
    assert_eq!(ancestors[0]["name"], "Medicine");
    assert!(ancestors[0]["id"].as_str().is_some());
    assert_eq!(ancestors[1]["name"], "Medicine::Cardiology");
    assert!(ancestors[1]["id"].as_str().is_some());

    // Creating a sibling subdeck reuses existing ancestors and reports no new ancestors.
    let sibling = run(rem(&db).args([
        "deck",
        "create",
        "Medicine::Cardiology::Heart Failure",
        "--output",
        "json",
    ]));
    assert!(sibling.status.success());
    let sibling_json = stdout_json(&sibling);
    assert_eq!(sibling_json["data"]["status"], "created");
    assert_eq!(sibling_json["data"]["createdAncestors"], json!([]));

    let decks = Collection::open(&db).unwrap().list_decks().unwrap();
    assert_eq!(decks.len(), 4);
}

#[test]
fn deck_create_with_parent_resolves_id_or_name_and_errors_on_missing_or_ambiguous_parent() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    let medicine = seed_deck(&db, "Medicine", 1);

    // By parent ID, including multi-level child path under parent.
    let by_id = run(rem(&db).args([
        "deck",
        "create",
        "Cardiology::ECG",
        "--parent",
        &medicine.id,
        "--output",
        "json",
    ]));
    assert!(
        by_id.status.success(),
        "{}",
        String::from_utf8_lossy(&by_id.stderr)
    );
    let by_id_json = stdout_json(&by_id);
    assert_eq!(by_id_json["data"]["status"], "created");
    assert_eq!(
        by_id_json["data"]["deck"]["name"],
        "Medicine::Cardiology::ECG"
    );
    let ancestors = by_id_json["data"]["createdAncestors"].as_array().unwrap();
    assert_eq!(ancestors.len(), 1);
    assert_eq!(ancestors[0]["name"], "Medicine::Cardiology");

    // By exact unique parent name.
    let by_name = run(rem(&db).args([
        "deck",
        "create",
        "Neurology",
        "--parent",
        "Medicine",
        "--output",
        "json",
    ]));
    assert!(by_name.status.success());
    assert_eq!(
        stdout_json(&by_name)["data"]["deck"]["name"],
        "Medicine::Neurology"
    );

    // Missing parent -> exit 4, deck_not_found.
    let missing = run(rem(&db).args([
        "deck",
        "create",
        "Child",
        "--parent",
        "NoSuchParent",
        "--output",
        "json",
    ]));
    assert_eq!(missing.status.code(), Some(4));
    assert_eq!(
        stdout_json(&missing),
        json!({
            "version": 1,
            "command": "deck.create",
            "error": {
                "code": "deck_not_found",
                "message": "deck not found: NoSuchParent",
                "candidates": []
            }
        })
    );

    // Ambiguous parent -> exit 4, deck_ambiguous with candidates.
    let dup1 = seed_deck(&db, "DupParent", 10);
    let dup2 = seed_deck(&db, "DupParent", 11);
    let ambiguous = run(rem(&db).args([
        "deck",
        "create",
        "Child",
        "--parent",
        "DupParent",
        "--output",
        "json",
    ]));
    assert_eq!(ambiguous.status.code(), Some(4));
    assert_eq!(
        stdout_json(&ambiguous),
        json!({
            "version": 1,
            "command": "deck.create",
            "error": {
                "code": "deck_ambiguous",
                "message": "deck name is ambiguous: DupParent",
                "candidates": [
                    { "id": dup1.id, "name": "DupParent" },
                    { "id": dup2.id, "name": "DupParent" }
                ]
            }
        })
    );
}

#[test]
fn deck_create_is_idempotent_by_default_and_does_not_mutate_existing_color() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);

    let first = run(rem(&db).args([
        "deck", "create", "Rust", "--color", "#2FA86B", "--output", "json",
    ]));
    assert!(first.status.success());
    let first_json = stdout_json(&first);
    let deck_id = first_json["data"]["deck"]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    assert_eq!(first_json["data"]["status"], "created");
    assert_eq!(first_json["data"]["deck"]["color"], "#2fa86b");

    // Retry with a different color: idempotent no-op, preserves existing color and sync_revision.
    let rev_before = Collection::open(&db).unwrap().sync_revision().unwrap();
    let retry = run(rem(&db).args([
        "deck", "create", "Rust", "--color", "#e8638c", "--output", "json",
    ]));
    assert!(retry.status.success());
    assert_eq!(
        stdout_json(&retry),
        json!({
            "version": 1,
            "command": "deck.create",
            "data": {
                "status": "existing",
                "dryRun": false,
                "deck": {
                    "id": deck_id,
                    "name": "Rust",
                    "color": "#2fa86b"
                },
                "createdAncestors": []
            }
        })
    );
    let collection = Collection::open(&db).unwrap();
    assert_eq!(collection.sync_revision().unwrap(), rev_before);
    assert_eq!(
        collection.get_deck(&deck_id).unwrap().unwrap().color,
        "#2fa86b"
    );

    // Text mode existing output.
    let retry_text = run(rem(&db).args(["deck", "create", "Rust"]));
    assert!(retry_text.status.success());
    assert_eq!(
        String::from_utf8(retry_text.stdout).unwrap(),
        format!("existing\t{deck_id}\tRust\n")
    );
}

#[test]
fn deck_create_handles_ambiguous_existing_and_allow_duplicate() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    let first = seed_deck(&db, "Rust", 1);

    // --allow-duplicate intentionally creates a second copy.
    let second = run(rem(&db).args([
        "deck",
        "create",
        "Rust",
        "--allow-duplicate",
        "--color",
        "#3ba0e8",
        "--output",
        "json",
    ]));
    assert!(second.status.success());
    let second_json = stdout_json(&second);
    assert_eq!(second_json["data"]["status"], "created");
    let second_id = second_json["data"]["deck"]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    assert_ne!(second_id, first.id);
    assert_eq!(second_json["data"]["deck"]["color"], "#3ba0e8");

    // Now creating "Rust" without --allow-duplicate is ambiguous -> exit 4 with candidates.
    let ambiguous = run(rem(&db).args(["deck", "create", "Rust", "--output", "json"]));
    assert_eq!(ambiguous.status.code(), Some(4));
    assert_eq!(
        stdout_json(&ambiguous),
        json!({
            "version": 1,
            "command": "deck.create",
            "error": {
                "code": "deck_ambiguous",
                "message": "deck name is ambiguous: Rust",
                "candidates": [
                    { "id": first.id, "name": "Rust" },
                    { "id": second_id, "name": "Rust" }
                ]
            }
        })
    );
}

#[test]
fn deck_create_dry_run_validates_and_previews_ancestors_without_writing() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    let existing = seed_deck(&db, "Medicine", 1);
    let rev_before = Collection::open(&db).unwrap().sync_revision().unwrap();

    // Preview nested deck where root exists and intermediate ancestor does not.
    let preview = run(rem(&db).args([
        "deck",
        "create",
        "Medicine::Cardiology::Valves",
        "--color",
        "#e8922e",
        "--dry-run",
        "--output",
        "json",
    ]));
    assert!(preview.status.success());
    assert_eq!(
        stdout_json(&preview),
        json!({
            "version": 1,
            "command": "deck.create",
            "data": {
                "status": "wouldCreate",
                "dryRun": true,
                "deck": {
                    "name": "Medicine::Cardiology::Valves",
                    "color": "#e8922e"
                },
                "createdAncestors": [
                    { "name": "Medicine::Cardiology" }
                ]
            }
        })
    );

    // Dry-run text mode omits missing id.
    let preview_text = run(rem(&db).args(["deck", "create", "Physics", "--dry-run"]));
    assert!(preview_text.status.success());
    assert_eq!(
        String::from_utf8(preview_text.stdout).unwrap(),
        "wouldCreate\tPhysics\n"
    );

    // Dry-run on an existing deck returns status existing with its id.
    let existing_preview = run(rem(&db).args([
        "deck",
        "create",
        "Medicine",
        "--dry-run",
        "--output",
        "json",
    ]));
    assert!(existing_preview.status.success());
    assert_eq!(
        stdout_json(&existing_preview),
        json!({
            "version": 1,
            "command": "deck.create",
            "data": {
                "status": "existing",
                "dryRun": true,
                "deck": {
                    "id": existing.id,
                    "name": "Medicine",
                    "color": existing.color
                },
                "createdAncestors": []
            }
        })
    );

    // Nothing was written to SQLite.
    let collection = Collection::open(&db).unwrap();
    assert_eq!(collection.list_decks().unwrap().len(), 1);
    assert_eq!(collection.sync_revision().unwrap(), rev_before);
}

#[test]
fn deck_create_rejects_invalid_names_colors_and_missing_args_with_stable_exit_codes() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);

    for bad_name in ["", "   ", "::Child", "Parent::", "A::::B"] {
        let out = run(rem(&db).args(["deck", "create", bad_name, "--output", "json"]));
        assert_eq!(
            out.status.code(),
            Some(3),
            "expected exit 3 for {bad_name:?}"
        );
        let err = stdout_json(&out);
        assert_eq!(err["command"], "deck.create");
        assert_eq!(err["error"]["code"], "invalid_input");
    }

    for bad_color in ["red", "#fff", "7e6cff", "#12345g"] {
        let out = run(rem(&db).args([
            "deck", "create", "Rust", "--color", bad_color, "--output", "json",
        ]));
        assert_eq!(
            out.status.code(),
            Some(3),
            "expected exit 3 for color {bad_color:?}"
        );
        let err = stdout_json(&out);
        assert_eq!(err["command"], "deck.create");
        assert_eq!(err["error"]["code"], "invalid_input");
    }

    // Invalid --color still fails with exit 3 even when the target deck already exists.
    seed_deck(&db, "ExistingDeck", 1);
    let existing_bad_color = run(rem(&db).args([
        "deck",
        "create",
        "ExistingDeck",
        "--color",
        "not-a-color",
        "--output",
        "json",
    ]));
    assert_eq!(existing_bad_color.status.code(), Some(3));
    assert_eq!(
        stdout_json(&existing_bad_color)["error"]["code"],
        "invalid_input"
    );

    // Missing required <NAME> -> clap usage error (exit 2) with command "deck.create".
    let usage = run(rem(&db).args(["deck", "create", "--output", "json"]));
    assert_eq!(usage.status.code(), Some(2));
    assert_eq!(
        stdout_json(&usage),
        json!({
            "version": 1,
            "command": "deck.create",
            "error": {
                "code": "usage_error",
                "message": "invalid command arguments",
                "candidates": []
            }
        })
    );
}

#[test]
fn deck_create_enqueues_single_cloud_sync_op_with_custom_color() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    {
        let collection = Collection::open(&db).unwrap();
        collection
            .enable_cloud_sync("https://sync.example.com", "acct-1", 100)
            .unwrap();
    }

    let out = run(rem(&db).args([
        "deck",
        "create",
        "Systems::Databases",
        "--color",
        "#e8638c",
        "--output",
        "json",
    ]));
    assert!(out.status.success());
    let payload = stdout_json(&out);
    let leaf_id = payload["data"]["deck"]["id"].as_str().unwrap().to_owned();
    let parent_id = payload["data"]["createdAncestors"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();

    let collection = Collection::open(&db).unwrap();
    let ops = collection.pending_outbox_ops(10).unwrap();
    let deck_upserts: Vec<(String, String, String)> = ops
        .into_iter()
        .filter_map(|op| match op.payload {
            SyncOp::DeckUpsert {
                id, name, color, ..
            } => Some((id, name, color)),
            _ => None,
        })
        .collect();
    assert_eq!(deck_upserts.len(), 2);
    assert_eq!(deck_upserts[0].0, parent_id);
    assert_eq!(deck_upserts[0].1, "Systems");
    assert_eq!(
        deck_upserts[1],
        (leaf_id, "Systems::Databases".into(), "#e8638c".into())
    );
}

#[test]
fn deck_create_rejects_colon_boundary_nesting_and_reports_command_when_flags_precede_subcommand() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    seed_deck(&db, "Foo:", 1);

    // Nesting under a parent ending in `:` would produce `Foo:::Bar` and a phantom `Foo` ancestor.
    let bad_nest = run(rem(&db).args([
        "deck", "create", "Bar", "--parent", "Foo:", "--output", "json",
    ]));
    assert_eq!(bad_nest.status.code(), Some(3));
    assert_eq!(stdout_json(&bad_nest)["error"]["code"], "invalid_input");
    assert_eq!(
        Collection::open(&db).unwrap().list_decks().unwrap().len(),
        1
    );

    // Flags preceding the subcommand still report the exact dotted command name in JSON errors.
    let flag_first = run(rem(&db).args(["--output", "json", "deck", "create"]));
    assert_eq!(flag_first.status.code(), Some(2));
    assert_eq!(stdout_json(&flag_first)["command"], "deck.create");
}

#[test]
fn deck_create_dry_run_matches_commit_under_legacy_unnormalized_parent() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    let legacy = seed_deck(&db, "Placeholder", 1);

    // 1. Legacy parent with empty '::' segments: both dry-run and commit reject with exit 3.
    {
        let conn = rusqlite::Connection::open(&db).unwrap();
        conn.execute(
            "UPDATE decks SET name = ?1 WHERE id = ?2",
            rusqlite::params!["A::::B", legacy.id],
        )
        .unwrap();
    }
    let dry_bad = run(rem(&db).args([
        "deck",
        "create",
        "Child",
        "--parent",
        &legacy.id,
        "--dry-run",
        "--output",
        "json",
    ]));
    let real_bad = run(rem(&db).args([
        "deck", "create", "Child", "--parent", &legacy.id, "--output", "json",
    ]));
    assert_eq!(dry_bad.status.code(), Some(3));
    assert_eq!(real_bad.status.code(), Some(3));
    assert_eq!(stdout_json(&dry_bad)["error"]["code"], "invalid_input");
    assert_eq!(stdout_json(&real_bad)["error"]["code"], "invalid_input");

    // 2. Legacy parent with surrounding whitespace: dry-run normalizes full_name and matches existing child.
    {
        let conn = rusqlite::Connection::open(&db).unwrap();
        conn.execute(
            "UPDATE decks SET name = ?1 WHERE id = ?2",
            rusqlite::params!["  Legacy  ", legacy.id],
        )
        .unwrap();
    }
    let existing_child = seed_deck(&db, "Legacy::Child", 2);
    let dry_norm = run(rem(&db).args([
        "deck",
        "create",
        "Child",
        "--parent",
        &legacy.id,
        "--dry-run",
        "--output",
        "json",
    ]));
    let real_norm = run(rem(&db).args([
        "deck", "create", "Child", "--parent", &legacy.id, "--output", "json",
    ]));
    assert!(dry_norm.status.success());
    assert!(real_norm.status.success());
    let dry_json = stdout_json(&dry_norm);
    let real_json = stdout_json(&real_norm);
    assert_eq!(dry_json["data"]["status"], "existing");
    assert_eq!(real_json["data"]["status"], "existing");
    assert_eq!(dry_json["data"]["deck"]["id"], existing_child.id);
    assert_eq!(dry_json["data"]["deck"]["name"], "Legacy::Child");
    assert_eq!(real_json["data"]["deck"]["name"], "Legacy::Child");
}
