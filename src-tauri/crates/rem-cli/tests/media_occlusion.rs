use std::fs;
use std::io::Write;
use std::path::Path;
use std::process::{Command, Output, Stdio};

use ratatui::{backend::TestBackend, Terminal};
use rem_cli::draft_tui::{draw_draft, DraftApp};
use rem_core::{
    has_image_occlusion, parse_occlusion_blocks, sha256_hex, Collection, Deck, DraftDecision,
    DraftResolution, Grade, NewCardInput, StudyRequest, StudySession,
};
use serde_json::{json, Value};
use tempfile::TempDir;

const PNG_A: &[u8] = &[
    0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03,
];
const PNG_B: &[u8] = &[
    0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, 0xAA, 0xBB, 0xCC,
];
const MP3_SAMPLE: &[u8] = b"ID3\x03\x00\x00\x00\x00\x00\x00hello-audio";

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

fn run_with_stdin(command: &mut Command, input: &str) -> Output {
    let mut child = command
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("rem process should start");
    child
        .stdin
        .take()
        .unwrap()
        .write_all(input.as_bytes())
        .unwrap();
    child.wait_with_output().expect("rem process should finish")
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

fn write_fixture(temp: &TempDir, name: &str, bytes: &[u8]) -> std::path::PathBuf {
    let path = temp.path().join(name);
    fs::write(&path, bytes).unwrap();
    path
}

#[test]
fn media_add_list_export_and_sweep_lifecycle() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    let deck = seed_deck(&db, "Media", 1);
    let png_path = write_fixture(&temp, "tcp_header.png", PNG_A);
    let audio_path = write_fixture(&temp, "pronunciation.mp3", MP3_SAMPLE);
    let empty_path = write_fixture(&temp, "empty.png", &[]);
    let unknown_path = write_fixture(&temp, "notes.bin", b"not an image or audio");
    let expected_hash = sha256_hex(PNG_A);

    // Dry run validates & hashes without writing to SQLite or bumping sync_revision
    let rev_before = Collection::open(&db).unwrap().sync_revision().unwrap();
    let dry = run(rem(&db).args([
        "media",
        "add",
        png_path.to_str().unwrap(),
        "--dry-run",
        "--output",
        "json",
    ]));
    assert!(
        dry.status.success(),
        "{}",
        String::from_utf8_lossy(&dry.stderr)
    );
    let dry_json = stdout_json(&dry);
    assert_eq!(dry_json["version"], 1);
    assert_eq!(dry_json["command"], "media.add");
    assert_eq!(dry_json["data"]["dryRun"], true);
    assert_eq!(dry_json["data"]["status"], "wouldCreate");
    assert_eq!(dry_json["data"]["asset"]["hash"], expected_hash);
    assert_eq!(
        dry_json["data"]["asset"]["ref"],
        format!("asset:{expected_hash}")
    );
    assert_eq!(
        dry_json["data"]["asset"]["markdown"],
        format!("![tcp_header](asset:{expected_hash})")
    );
    assert!(dry_json["data"]["asset"].get("createdAt").is_none());
    let col = Collection::open(&db).unwrap();
    assert_eq!(col.asset_stats().unwrap(), (0, 0));
    assert_eq!(col.sync_revision().unwrap(), rev_before);

    // Real add persists asset and reports created
    let added = run(rem(&db).args([
        "media",
        "add",
        png_path.to_str().unwrap(),
        "--output",
        "json",
    ]));
    assert!(
        added.status.success(),
        "{}",
        String::from_utf8_lossy(&added.stderr)
    );
    let added_json = stdout_json(&added);
    assert_eq!(added_json["data"]["status"], "created");
    assert_eq!(added_json["data"]["asset"]["mime"], "image/png");
    assert_eq!(added_json["data"]["asset"]["sizeBytes"], PNG_A.len());
    assert!(added_json["data"]["asset"]["createdAt"].is_number());

    // Duplicate add is idempotent and reports existing
    let dup = run(rem(&db).args(["media", "add", png_path.to_str().unwrap()]));
    assert!(dup.status.success());
    assert_eq!(
        String::from_utf8(dup.stdout).unwrap(),
        format!(
            "existing\tasset:{expected_hash}\timage/png\t{}\n",
            PNG_A.len()
        )
    );

    // Audio add emits [Audio: ...] markdown
    let audio = run(rem(&db).args([
        "media",
        "add",
        audio_path.to_str().unwrap(),
        "--output",
        "json",
    ]));
    assert!(audio.status.success());
    let audio_json = stdout_json(&audio);
    let audio_hash = audio_json["data"]["asset"]["hash"]
        .as_str()
        .unwrap()
        .to_owned();
    assert_eq!(audio_json["data"]["asset"]["mime"], "audio/mpeg");
    assert_eq!(
        audio_json["data"]["asset"]["markdown"],
        format!("[Audio: pronunciation.mp3](asset:{audio_hash})")
    );

    // Empty and unknown files are rejected with exit 3
    let empty_err = run(rem(&db).args([
        "media",
        "add",
        empty_path.to_str().unwrap(),
        "--output",
        "json",
    ]));
    assert_eq!(empty_err.status.code(), Some(3));
    assert_eq!(stdout_json(&empty_err)["error"]["code"], "invalid_input");

    let unknown_err = run(rem(&db).args([
        "media",
        "add",
        unknown_path.to_str().unwrap(),
        "--output",
        "json",
    ]));
    assert_eq!(unknown_err.status.code(), Some(3));
    assert_eq!(
        stdout_json(&unknown_err)["error"]["code"],
        "unsupported_media_type"
    );

    // Reference only the PNG from a card so audio remains unused
    let card_add = run(rem(&db).args([
        "card",
        "add",
        "--deck",
        &deck.id,
        "--front",
        &format!("![TCP](asset:{expected_hash})"),
        "--back",
        "Header",
    ]));
    assert!(card_add.status.success());

    // media list & media list --unused
    let list = run(rem(&db).args(["media", "list", "--output", "json"]));
    assert!(list.status.success());
    let list_json = stdout_json(&list);
    assert_eq!(list_json["command"], "media.list");
    assert_eq!(list_json["data"]["totalCount"], 2);
    assert_eq!(
        list_json["data"]["totalBytes"],
        (PNG_A.len() + MP3_SAMPLE.len()) as u64
    );

    let unused = run(rem(&db).args(["media", "list", "--unused", "--output", "json"]));
    assert!(unused.status.success());
    let unused_json = stdout_json(&unused);
    assert_eq!(unused_json["data"]["totalCount"], 1);
    assert_eq!(unused_json["data"]["assets"][0]["hash"], audio_hash);
    assert_eq!(unused_json["data"]["assets"][0]["referenced"], false);

    // Export asset by asset:<hash>, refuse overwrite without --force, allow with --force
    let export_path = temp.path().join("exported.png");
    let exported = run(rem(&db).args([
        "media",
        "export",
        &format!("asset:{expected_hash}"),
        "--to",
        export_path.to_str().unwrap(),
        "--output",
        "json",
    ]));
    assert!(exported.status.success());
    assert_eq!(fs::read(&export_path).unwrap(), PNG_A);
    assert_eq!(stdout_json(&exported)["command"], "media.export");

    let no_force = run(rem(&db).args([
        "media",
        "export",
        &expected_hash,
        "--to",
        export_path.to_str().unwrap(),
        "--output",
        "json",
    ]));
    assert_eq!(no_force.status.code(), Some(3));
    assert_eq!(stdout_json(&no_force)["error"]["code"], "output_exists");

    let forced = run(rem(&db).args([
        "media",
        "export",
        &expected_hash,
        "--to",
        export_path.to_str().unwrap(),
        "--force",
    ]));
    assert!(forced.status.success());

    let missing_export = run(rem(&db).args([
        "media",
        "export",
        &"0".repeat(64),
        "--to",
        temp.path().join("missing.png").to_str().unwrap(),
        "--output",
        "json",
    ]));
    assert_eq!(missing_export.status.code(), Some(3));
    assert_eq!(
        stdout_json(&missing_export)["error"]["code"],
        "asset_not_found"
    );

    // Sweep dry-run previews orphan audio without deleting; real sweep removes only orphan
    let sweep_dry = run(rem(&db).args(["media", "sweep", "--dry-run", "--output", "json"]));
    assert!(sweep_dry.status.success());
    let sweep_dry_json = stdout_json(&sweep_dry);
    assert_eq!(sweep_dry_json["data"]["dryRun"], true);
    assert_eq!(sweep_dry_json["data"]["removedCount"], 1);
    assert_eq!(sweep_dry_json["data"]["hashes"], json!([audio_hash]));
    assert!(Collection::open(&db)
        .unwrap()
        .has_asset(&audio_hash)
        .unwrap());

    let sweep = run(rem(&db).args(["media", "sweep", "--output", "json"]));
    assert!(sweep.status.success());
    let sweep_json = stdout_json(&sweep);
    assert_eq!(sweep_json["data"]["dryRun"], false);
    assert_eq!(sweep_json["data"]["removedCount"], 1);
    let col = Collection::open(&db).unwrap();
    assert!(col.has_asset(&expected_hash).unwrap());
    assert!(!col.has_asset(&audio_hash).unwrap());
}

#[test]
fn card_add_and_draft_add_support_inline_images_json_images_and_reject_missing_assets() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    let deck = seed_deck(&db, "Anatomy", 1);
    let img_a = write_fixture(&temp, "heart.png", PNG_A);
    let img_b = write_fixture(&temp, "valve.png", PNG_B);
    let audio = write_fixture(&temp, "clip.mp3", MP3_SAMPLE);
    let hash_a = sha256_hex(PNG_A);
    let hash_b = sha256_hex(PNG_B);

    // Dry-run image-only front leaves zero assets and zero cards
    let dry = run(rem(&db).args([
        "card",
        "add",
        "--deck",
        "Anatomy",
        "--front-image",
        img_a.to_str().unwrap(),
        "--back",
        "Left atrium",
        "--image-align",
        "left",
        "--dry-run",
        "--output",
        "json",
    ]));
    assert!(
        dry.status.success(),
        "{}",
        String::from_utf8_lossy(&dry.stderr)
    );
    let dry_json = stdout_json(&dry);
    assert_eq!(
        dry_json["data"]["cards"],
        json!([{ "status": "wouldCreate" }])
    );
    let col = Collection::open(&db).unwrap();
    assert_eq!(col.asset_stats().unwrap(), (0, 0));
    assert!(col.list_cards(&deck.id).unwrap().is_empty());

    // Real image-only front + back-image persists assets and markdown with #left alignment
    let created = run(rem(&db).args([
        "card",
        "add",
        "--deck",
        "Anatomy",
        "--front-image",
        img_a.to_str().unwrap(),
        "--back",
        "Mitral valve",
        "--back-image",
        img_b.to_str().unwrap(),
        "--image-align",
        "left",
        "--output",
        "json",
    ]));
    assert!(
        created.status.success(),
        "{}",
        String::from_utf8_lossy(&created.stderr)
    );
    let card_id = stdout_json(&created)["data"]["cards"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let card = Collection::open(&db)
        .unwrap()
        .get_card(&card_id)
        .unwrap()
        .unwrap();
    assert_eq!(card.front, format!("![heart](asset:{hash_a}#left)"));
    assert_eq!(
        card.back,
        format!("Mitral valve\n\n![valve](asset:{hash_b}#left)")
    );

    // Non-image passed to --front-image fails cleanly with exit 3
    let bad_img = run(rem(&db).args([
        "card",
        "add",
        "--deck",
        "Anatomy",
        "--front-image",
        audio.to_str().unwrap(),
        "--output",
        "json",
    ]));
    assert_eq!(bad_img.status.code(), Some(3));
    assert_eq!(
        stdout_json(&bad_img)["error"]["code"],
        "unsupported_media_type"
    );

    // Fabricated asset:<sha256> not in collection is rejected with exit 3
    let fake_hash = "f".repeat(64);
    let fabricated = run(rem(&db).args([
        "draft",
        "add",
        "--deck",
        "Anatomy",
        "--front",
        &format!("![fake](asset:{fake_hash})"),
        "--output",
        "json",
    ]));
    assert_eq!(fabricated.status.code(), Some(3));
    assert_eq!(stdout_json(&fabricated)["error"]["code"], "asset_not_found");

    // Failing JSON batch leaves zero orphan assets from earlier items in the batch
    let img_c = write_fixture(
        &temp,
        "orphan_candidate.png",
        &[0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, 9, 9],
    );
    let hash_c = sha256_hex(&fs::read(&img_c).unwrap());
    let bad_batch = json!([
        {
            "front": "Valid with image",
            "frontImages": [{ "path": img_c.to_str().unwrap(), "alt": "Diagram", "align": "right" }]
        },
        {
            "front": "   "
        }
    ])
    .to_string();
    let failed = run_with_stdin(
        rem(&db).args([
            "draft",
            "add",
            "--deck",
            "Anatomy",
            "--input-json",
            "-",
            "--output",
            "json",
        ]),
        &bad_batch,
    );
    assert_eq!(failed.status.code(), Some(3));
    assert!(!Collection::open(&db).unwrap().has_asset(&hash_c).unwrap());
    assert!(Collection::open(&db)
        .unwrap()
        .list_drafts()
        .unwrap()
        .is_empty());

    // Valid draft JSON with frontImages object spec succeeds
    let good_draft = json!({
        "frontImages": [{ "path": img_c.to_str().unwrap(), "alt": "Custom Alt", "align": "right" }],
        "back": "Answer",
        "tags": ["anatomy"]
    })
    .to_string();
    let draft_ok = run_with_stdin(
        rem(&db).args([
            "draft",
            "add",
            "--deck",
            "Anatomy",
            "--input-json",
            "-",
            "--output",
            "json",
        ]),
        &good_draft,
    );
    assert!(
        draft_ok.status.success(),
        "{}",
        String::from_utf8_lossy(&draft_ok.stderr)
    );
    let drafts = Collection::open(&db).unwrap().list_drafts().unwrap();
    assert_eq!(drafts.len(), 1);
    assert_eq!(
        drafts[0].front,
        format!("![Custom Alt](asset:{hash_c}#right)")
    );
}

#[test]
fn card_occlude_and_json_occlusion_expand_siblings_deduplicate_and_enqueue_cloud_sync() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    let col = Collection::open(&db).unwrap();
    let deck = col.create_deck("Systems::Networking", 1).unwrap();
    col.enable_cloud_sync("https://sync.example.com", "acct-1", 2)
        .unwrap();
    let outbox_before = col.pending_outbox_count().unwrap();
    drop(col);

    let img_path = write_fixture(&temp, "tcp.png", PNG_A);
    let expected_hash = sha256_hex(PNG_A);

    // Dry run writes zero assets and zero cards, previews 2 sibling cards (grouped mask 1 + mask 2)
    let dry = run(rem(&db).args([
        "card",
        "occlude",
        "--deck",
        "Systems::Networking",
        "--image",
        img_path.to_str().unwrap(),
        "--mode",
        "hide-one",
        "--header",
        "## TCP Header",
        "--footer",
        "RFC 9293",
        "--mask",
        "1:rect:0.05,0.10,0.40,0.15:Source Port: 16 bits",
        "--mask",
        "1:ellipse:0.55,0.10,0.40,0.15:Dest Port",
        "--mask",
        "2:0.05,0.35,0.90,0.15:Sequence Number",
        "--back",
        "Transport layer header",
        "--tag",
        "tcp",
        "--dry-run",
        "--output",
        "json",
    ]));
    assert!(
        dry.status.success(),
        "{}",
        String::from_utf8_lossy(&dry.stderr)
    );
    let dry_json = stdout_json(&dry);
    assert_eq!(dry_json["command"], "card.occlude");
    assert_eq!(dry_json["data"]["dryRun"], true);
    assert!(dry_json["data"].get("siblingGroupId").is_none());
    assert_eq!(dry_json["data"]["block"]["mode"], "hide-one");
    assert_eq!(dry_json["data"]["block"]["alt"], "TCP Header");
    assert_eq!(
        dry_json["data"]["block"]["masks"].as_array().unwrap().len(),
        3
    );
    assert_eq!(
        dry_json["data"]["block"]["masks"][0]["label"],
        "Source Port: 16 bits"
    );
    assert_eq!(
        dry_json["data"]["cards"],
        json!([
            { "clozeIndex": 1, "status": "wouldCreate" },
            { "clozeIndex": 2, "status": "wouldCreate" }
        ])
    );
    let col = Collection::open(&db).unwrap();
    assert_eq!(col.asset_stats().unwrap(), (0, 0));
    assert!(col.list_cards(&deck.id).unwrap().is_empty());
    drop(col);

    // Real creation persists asset, creates 2 sibling cards, and enqueues 2 CardCreate sync ops
    let created = run(rem(&db).args([
        "card",
        "occlude",
        "--deck",
        "Systems::Networking",
        "--image",
        img_path.to_str().unwrap(),
        "--mode",
        "hide-one",
        "--header",
        "## TCP Header",
        "--footer",
        "RFC 9293",
        "--mask",
        "1:rect:0.05,0.10,0.40,0.15:Source Port: 16 bits",
        "--mask",
        "1:ellipse:0.55,0.10,0.40,0.15:Dest Port",
        "--mask",
        "2:0.05,0.35,0.90,0.15:Sequence Number",
        "--back",
        "Transport layer header",
        "--tag",
        "tcp",
        "--output",
        "json",
    ]));
    assert!(
        created.status.success(),
        "{}",
        String::from_utf8_lossy(&created.stderr)
    );
    let created_json = stdout_json(&created);
    let group_id = created_json["data"]["siblingGroupId"]
        .as_str()
        .unwrap()
        .to_owned();
    let card1_id = created_json["data"]["cards"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let card2_id = created_json["data"]["cards"][1]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    assert_eq!(created_json["data"]["cards"][0]["clozeIndex"], 1);
    assert_eq!(created_json["data"]["cards"][1]["clozeIndex"], 2);
    assert_eq!(created_json["data"]["cards"][0]["status"], "created");
    assert_eq!(created_json["data"]["cards"][1]["status"], "created");

    let col = Collection::open(&db).unwrap();
    assert!(col.has_asset(&expected_hash).unwrap());
    assert_eq!(col.pending_outbox_count().unwrap(), outbox_before + 2);
    let cards = col.list_cards(&deck.id).unwrap();
    assert_eq!(cards.len(), 2);
    assert_eq!(
        cards[0].sibling_group_id.as_deref(),
        Some(group_id.as_str())
    );
    assert_eq!(
        cards[1].sibling_group_id.as_deref(),
        Some(group_id.as_str())
    );
    drop(col);

    // Retry with exact same content is a safe duplicate no-op returning existing IDs
    let retry = run(rem(&db).args([
        "card",
        "occlude",
        "--deck",
        "Systems::Networking",
        "--image",
        &format!("asset:{expected_hash}"),
        "--mode",
        "hide-one",
        "--header",
        "## TCP Header",
        "--footer",
        "RFC 9293",
        "--mask",
        "1:rect:0.05,0.10,0.40,0.15:Source Port: 16 bits",
        "--mask",
        "1:ellipse:0.55,0.10,0.40,0.15:Dest Port",
        "--mask",
        "2:0.05,0.35,0.90,0.15:Sequence Number",
        "--back",
        "Transport layer header",
        "--tag",
        "tcp",
        "--output",
        "json",
    ]));
    assert!(
        retry.status.success(),
        "{}",
        String::from_utf8_lossy(&retry.stderr)
    );
    let retry_json = stdout_json(&retry);
    assert_eq!(
        retry_json["data"]["cards"],
        json!([
            { "id": card1_id, "clozeIndex": 1, "status": "duplicate" },
            { "id": card2_id, "clozeIndex": 2, "status": "duplicate" }
        ])
    );

    // Mixed JSON batch on `rem card add` expands occlusion item into siblings alongside regular card
    let img_b = write_fixture(&temp, "udp.png", PNG_B);
    let batch = json!([
        {
            "front": "What is UDP?",
            "back": "Connectionless datagram protocol.",
            "tags": ["udp"]
        },
        {
            "front": "UDP Header",
            "back": "8-byte fixed header",
            "tags": ["udp"],
            "occlusion": {
                "image": img_b.to_str().unwrap(),
                "mode": "hide-all",
                "masks": [
                    { "id": 1, "type": "rect", "x": 0.0, "y": 0.0, "w": 0.5, "h": 0.5, "label": "Src Port" },
                    { "id": 2, "type": "rect", "x": 0.5, "y": 0.0, "w": 0.5, "h": 0.5, "label": "Dst Port" }
                ]
            }
        }
    ])
    .to_string();
    let batch_out = run_with_stdin(
        rem(&db).args([
            "card",
            "add",
            "--deck",
            &deck.id,
            "--input-json",
            "-",
            "--output",
            "json",
        ]),
        &batch,
    );
    assert!(
        batch_out.status.success(),
        "{}",
        String::from_utf8_lossy(&batch_out.stderr)
    );
    let batch_json = stdout_json(&batch_out);
    let outcomes = batch_json["data"]["cards"].as_array().unwrap();
    assert_eq!(outcomes.len(), 3);
    assert!(outcomes[0].get("clozeIndex").is_none());
    assert!(outcomes[0].get("siblingGroupId").is_none());
    assert_eq!(outcomes[1]["clozeIndex"], 1);
    assert_eq!(outcomes[2]["clozeIndex"], 2);
    assert_eq!(outcomes[1]["siblingGroupId"], outcomes[2]["siblingGroupId"]);
}

#[test]
fn draft_occlude_and_json_occlusion_expand_on_accept_and_render_clean_tui_preview() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    let deck = seed_deck(&db, "Biology", 1);
    let img = write_fixture(&temp, "cell.png", PNG_A);

    let masks_json = json!([
        { "id": 1, "type": "ellipse", "x": 0.2, "y": 0.2, "w": 0.3, "h": 0.3, "label": "Nucleus" },
        { "id": 2, "type": "rect", "x": 0.6, "y": 0.6, "w": 0.2, "h": 0.2, "label": "Mitochondria" }
    ])
    .to_string();

    // Create occlusion draft via `rem draft occlude --masks-json -`
    let created = run_with_stdin(
        rem(&db).args([
            "draft",
            "occlude",
            "--deck",
            "Biology",
            "--image",
            img.to_str().unwrap(),
            "--masks-json",
            "-",
            "--header",
            "Animal Cell",
            "--alt",
            "Eukaryotic Cell",
            "--back",
            "Organelles",
            "--tag",
            "biology",
            "--rationale",
            "Core diagram",
            "--source",
            "textbook:ch3",
            "--producer",
            "agent",
            "--output",
            "json",
        ]),
        &masks_json,
    );
    assert!(
        created.status.success(),
        "{}",
        String::from_utf8_lossy(&created.stderr)
    );
    let created_json = stdout_json(&created);
    assert_eq!(created_json["command"], "draft.occlude");
    assert_eq!(created_json["data"]["draft"]["status"], "created");
    assert_eq!(created_json["data"]["block"]["alt"], "Eukaryotic Cell");

    // `rem draft list` text preview never leaks raw JSON fence
    let list_text = run(rem(&db).args(["draft", "list"]));
    assert!(list_text.status.success());
    let text_out = String::from_utf8(list_text.stdout).unwrap();
    assert!(text_out.contains("Animal Cell"));
    assert!(!text_out.contains("```rem-occlusion"));

    // Draft TUI renders occlusion placeholder instead of raw JSON
    let col = Collection::open(&db).unwrap();
    let app = DraftApp::start(&col, None).unwrap();
    let mut terminal = Terminal::new(TestBackend::new(80, 24)).unwrap();
    terminal.draw(|frame| draw_draft(frame, &app)).unwrap();
    let buffer = terminal.backend().buffer();
    let mut rendered = String::new();
    for y in 0..24 {
        for x in 0..80 {
            rendered.push_str(buffer[(x, y)].symbol());
        }
        rendered.push('\n');
    }
    assert!(rendered.contains("IMAGE OCCLUSION DRAFT"), "{rendered}");
    assert!(
        rendered.contains("[Image occlusion: Eukaryotic Cell]"),
        "{rendered}"
    );
    assert!(!rendered.contains("\"masks\""), "{rendered}");

    // Accepting the draft expands it into 2 sibling occlusion cards
    let draft = col.list_drafts().unwrap().into_iter().next().unwrap();
    let resolution = col
        .resolve_draft(
            &draft.id,
            draft.revision,
            DraftDecision::Accept {
                deck_id: deck.id.clone(),
                card: NewCardInput {
                    front: draft.front.clone(),
                    back: draft.back.clone(),
                    tags: draft.tags.clone(),
                },
            },
            100,
        )
        .unwrap();
    assert!(matches!(resolution, DraftResolution::Accepted(_)));
    let cards = col.list_cards(&deck.id).unwrap();
    assert_eq!(cards.len(), 2);
    assert!(has_image_occlusion(&cards[0].front));
    assert_eq!(cards[0].sibling_group_id, cards[1].sibling_group_id);
}

#[test]
fn card_show_search_and_update_handle_occlusion_siblings_and_reject_invalid_conversions() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    let deck = seed_deck(&db, "CPUs", 1);
    let img_a = write_fixture(&temp, "pipeline.png", PNG_A);
    let img_b = write_fixture(&temp, "pipeline_v2.png", PNG_B);
    let hash_b = sha256_hex(PNG_B);

    // Create a 2-mask occlusion note
    let occ = run(rem(&db).args([
        "card",
        "occlude",
        "--deck",
        "CPUs",
        "--image",
        img_a.to_str().unwrap(),
        "--mask",
        "1:rect:0.1,0.1,0.2,0.2:Fetch",
        "--mask",
        "2:rect:0.4,0.1,0.2,0.2:Decode",
        "--header",
        "RISC Pipeline",
        "--back",
        "5 stages",
        "--tag",
        "arch",
        "--output",
        "json",
    ]));
    assert!(occ.status.success());
    let occ_json = stdout_json(&occ);
    let card1_id = occ_json["data"]["cards"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();

    // `rem card show` returns parsed occlusion block, asset metadata, and siblings
    let show = run(rem(&db).args(["card", "show", &card1_id, "--output", "json"]));
    assert!(
        show.status.success(),
        "{}",
        String::from_utf8_lossy(&show.stderr)
    );
    let show_json = stdout_json(&show);
    assert_eq!(show_json["command"], "card.show");
    assert_eq!(show_json["data"]["deck"]["name"], "CPUs");
    assert_eq!(show_json["data"]["assets"].as_array().unwrap().len(), 1);
    assert_eq!(
        show_json["data"]["occlusionBlocks"][0]["masks"]
            .as_array()
            .unwrap()
            .len(),
        2
    );
    assert_eq!(show_json["data"]["siblings"].as_array().unwrap().len(), 2);

    // Missing card returns exit 3 (`card_not_found`)
    let missing_show = run(rem(&db).args(["card", "show", "missing-id", "--output", "json"]));
    assert_eq!(missing_show.status.code(), Some(3));
    assert_eq!(
        stdout_json(&missing_show)["error"]["code"],
        "card_not_found"
    );

    // `rem card search` finds occlusion card by header/label and strips fence in text mode
    let search = run(rem(&db).args(["card", "search", "RISC"]));
    assert!(search.status.success());
    let search_text = String::from_utf8(search.stdout).unwrap();
    assert!(search_text.contains("RISC Pipeline"));
    assert!(!search_text.contains("```rem-occlusion"));

    // Grade card #1 so it has review history, then update note to drop #1 & #2 and add #3 + swap image:
    // #1 (reviewed) is auto-suspended, #2 (unreviewed) is deleted, #3 is created!
    {
        let col = Collection::open(&db).unwrap();
        let review_now = col.get_card(&card1_id).unwrap().unwrap().created_at + 1_000;
        let mut session = StudySession::start(
            &col,
            StudyRequest {
                deck_id: Some(deck.id.clone()),
                custom: None,
            },
            review_now,
        )
        .unwrap();
        session.reveal(review_now + 10).unwrap();
        session.grade(&col, Grade::Easy, review_now + 20).unwrap();
    }

    let updated = run(rem(&db).args([
        "card",
        "update",
        &card1_id,
        "--image",
        img_b.to_str().unwrap(),
        "--mode",
        "hide-one",
        "--header",
        "RISC-V Pipeline",
        "--mask",
        "3:ellipse:0.7,0.1,0.2,0.2:Execute",
        "--back",
        "Updated stages",
        "--output",
        "json",
    ]));
    assert!(
        updated.status.success(),
        "{}",
        String::from_utf8_lossy(&updated.stderr)
    );
    let updated_json = stdout_json(&updated);
    assert_eq!(updated_json["command"], "card.update");
    assert_eq!(
        updated_json["data"]["occlusionBlocks"][0]["image"],
        format!("asset:{hash_b}")
    );
    assert_eq!(
        updated_json["data"]["occlusionBlocks"][0]["alt"],
        "RISC-V Pipeline"
    );

    let col = Collection::open(&db).unwrap();
    let cards_after = col.list_cards(&deck.id).unwrap();
    assert_eq!(cards_after.len(), 2);
    let c1 = cards_after
        .iter()
        .find(|c| c.cloze_index == Some(1))
        .unwrap();
    let c3 = cards_after
        .iter()
        .find(|c| c.cloze_index == Some(3))
        .unwrap();
    assert!(c1.suspended);
    assert!(!c3.suspended);
    assert_eq!(
        parse_occlusion_blocks(&c3.front)[0].block.mode,
        rem_core::OcclusionMode::HideOne
    );

    // Non-occlusion card rejects occlusion update flags with exit 3
    let plain = col
        .create_card(
            &deck.id,
            "Plain front",
            "Plain back",
            vec!["plain".into()],
            2_000,
        )
        .unwrap();
    drop(col);

    let rejected = run(rem(&db).args([
        "card", "update", &plain.id, "--mode", "hide-one", "--output", "json",
    ]));
    assert_eq!(rejected.status.code(), Some(3));
    assert_eq!(stdout_json(&rejected)["error"]["code"], "invalid_input");

    // Plain card update with --front-image and --clear-tags works cleanly
    let plain_updated = run(rem(&db).args([
        "card",
        "update",
        &plain.id,
        "--front-image",
        img_a.to_str().unwrap(),
        "--clear-tags",
        "--output",
        "json",
    ]));
    assert!(
        plain_updated.status.success(),
        "{}",
        String::from_utf8_lossy(&plain_updated.stderr)
    );
    let refreshed = Collection::open(&db)
        .unwrap()
        .get_card(&plain.id)
        .unwrap()
        .unwrap();
    assert!(refreshed.front.contains("Plain front"));
    assert!(refreshed
        .front
        .contains(&format!("asset:{}", sha256_hex(PNG_A))));
    assert!(refreshed.tags.is_empty());
}

#[test]
fn json_usage_errors_report_exact_command_names_for_media_and_occlusion_subcommands() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);

    for (args, expected_cmd) in [
        (vec!["media", "add", "--output", "json"], "media.add"),
        (vec!["media", "export", "--output", "json"], "media.export"),
        (vec!["card", "occlude", "--output", "json"], "card.occlude"),
        (vec!["card", "show", "--output", "json"], "card.show"),
        (vec!["card", "update", "--output", "json"], "card.update"),
        (
            vec!["draft", "occlude", "--output", "json"],
            "draft.occlude",
        ),
    ] {
        let out = run(rem(&db).args(&args));
        assert_eq!(out.status.code(), Some(2), "args={args:?}");
        let body = stdout_json(&out);
        assert_eq!(body["version"], 1);
        assert_eq!(body["command"], expected_cmd);
        assert_eq!(body["error"]["code"], "usage_error");
    }
}

#[test]
fn retry_after_allow_duplicate_returns_single_match_or_single_sibling_group() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    seed_deck(&db, "Dupes", 1);
    let img = write_fixture(&temp, "diagram.png", PNG_A);

    // 1. Plain `card add`: create twice with --allow-duplicate, then retry without --allow-duplicate
    let first = run(rem(&db).args([
        "card", "add", "--deck", "Dupes", "--front", "Same", "--back", "Ans", "--output", "json",
    ]));
    assert!(first.status.success());
    let first_id = stdout_json(&first)["data"]["cards"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();

    let second = run(rem(&db).args([
        "card",
        "add",
        "--deck",
        "Dupes",
        "--front",
        "Same",
        "--back",
        "Ans",
        "--allow-duplicate",
        "--output",
        "json",
    ]));
    assert!(second.status.success());

    let retry = run(rem(&db).args([
        "card", "add", "--deck", "Dupes", "--front", "Same", "--back", "Ans", "--output", "json",
    ]));
    assert!(retry.status.success());
    assert_eq!(
        stdout_json(&retry)["data"]["cards"],
        json!([{ "id": first_id, "status": "duplicate" }])
    );

    // 2. `card occlude`: create 2-mask occlusion twice with --allow-duplicate, then retry
    let occ_first = run(rem(&db).args([
        "card",
        "occlude",
        "--deck",
        "Dupes",
        "--image",
        img.to_str().unwrap(),
        "--mask",
        "1:rect:0.1,0.1,0.2,0.2:One",
        "--mask",
        "2:rect:0.5,0.1,0.2,0.2:Two",
        "--output",
        "json",
    ]));
    assert!(occ_first.status.success());
    let occ_first_json = stdout_json(&occ_first);
    let group1 = occ_first_json["data"]["siblingGroupId"]
        .as_str()
        .unwrap()
        .to_owned();
    let occ_c1 = occ_first_json["data"]["cards"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let occ_c2 = occ_first_json["data"]["cards"][1]["id"]
        .as_str()
        .unwrap()
        .to_owned();

    let occ_second = run(rem(&db).args([
        "card",
        "occlude",
        "--deck",
        "Dupes",
        "--image",
        img.to_str().unwrap(),
        "--mask",
        "1:rect:0.1,0.1,0.2,0.2:One",
        "--mask",
        "2:rect:0.5,0.1,0.2,0.2:Two",
        "--allow-duplicate",
        "--output",
        "json",
    ]));
    assert!(occ_second.status.success());

    let occ_retry = run(rem(&db).args([
        "card",
        "occlude",
        "--deck",
        "Dupes",
        "--image",
        img.to_str().unwrap(),
        "--mask",
        "1:rect:0.1,0.1,0.2,0.2:One",
        "--mask",
        "2:rect:0.5,0.1,0.2,0.2:Two",
        "--output",
        "json",
    ]));
    assert!(occ_retry.status.success());
    let occ_retry_json = stdout_json(&occ_retry);
    assert_eq!(occ_retry_json["data"]["siblingGroupId"], group1);
    assert_eq!(
        occ_retry_json["data"]["cards"],
        json!([
            { "id": occ_c1, "clozeIndex": 1, "status": "duplicate" },
            { "id": occ_c2, "clozeIndex": 2, "status": "duplicate" }
        ])
    );
}

#[test]
fn adversarial_edge_cases_for_media_export_draft_atomicity_and_occlusion_updates() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    let deck = seed_deck(&db, "Hardening", 1);
    let img_a = write_fixture(&temp, "edge.png", PNG_A);
    let hash_a = sha256_hex(PNG_A);

    // 1. Extensionless "png" and "BM25" text files are rejected by `media add`
    let extless = write_fixture(&temp, "png", b"definitely not png bytes");
    let bm_text = write_fixture(&temp, "notes.txt", b"BM25 ranking formula");
    let extless_err = run(rem(&db).args([
        "media",
        "add",
        extless.to_str().unwrap(),
        "--output",
        "json",
    ]));
    assert_eq!(extless_err.status.code(), Some(3));
    assert_eq!(
        stdout_json(&extless_err)["error"]["code"],
        "unsupported_media_type"
    );
    let bm_err = run(rem(&db).args([
        "media",
        "add",
        bm_text.to_str().unwrap(),
        "--output",
        "json",
    ]));
    assert_eq!(bm_err.status.code(), Some(3));
    assert_eq!(
        stdout_json(&bm_err)["error"]["code"],
        "unsupported_media_type"
    );

    // 2. Non-image/audio --mime override (e.g. text/html) and directories are rejected
    let html_err = run(rem(&db).args([
        "media",
        "add",
        bm_text.to_str().unwrap(),
        "--mime",
        "text/html",
        "--output",
        "json",
    ]));
    assert_eq!(html_err.status.code(), Some(3));
    assert_eq!(
        stdout_json(&html_err)["error"]["code"],
        "unsupported_media_type"
    );
    let dir_err = run(rem(&db).args([
        "media",
        "add",
        temp.path().to_str().unwrap(),
        "--output",
        "json",
    ]));
    assert_eq!(dir_err.status.code(), Some(3));
    assert_eq!(stdout_json(&dir_err)["error"]["code"], "invalid_input");

    // 3. `draft occlude` with blank --source leaves ZERO orphan assets and does not bump revision
    let rev_before = Collection::open(&db).unwrap().sync_revision().unwrap();
    let bad_source = run(rem(&db).args([
        "draft",
        "occlude",
        "--deck",
        "Hardening",
        "--image",
        img_a.to_str().unwrap(),
        "--mask",
        "1:0.1,0.1,0.2,0.2",
        "--source",
        "   ",
        "--output",
        "json",
    ]));
    assert_eq!(bad_source.status.code(), Some(3));
    let col = Collection::open(&db).unwrap();
    assert_eq!(col.asset_stats().unwrap(), (0, 0));
    assert_eq!(col.sync_revision().unwrap(), rev_before);
    drop(col);

    // 4. Edge-touching mask (x+w=1.0 rounding) + mixed explicit/omitted mask IDs succeed and remain editable
    let edge = run(rem(&db).args([
        "card",
        "occlude",
        "--deck",
        "Hardening",
        "--image",
        img_a.to_str().unwrap(),
        "--mask",
        "2:0.50005,0.1,0.49995,0.2:RightEdge",
        "--mask",
        "0.1,0.5,0.2,0.2:AutoAssignedId1",
        "--output",
        "json",
    ]));
    assert!(
        edge.status.success(),
        "{}",
        String::from_utf8_lossy(&edge.stderr)
    );
    let edge_json = stdout_json(&edge);
    let cards = edge_json["data"]["cards"].as_array().unwrap();
    assert_eq!(cards.len(), 2);
    assert_eq!(cards[0]["clozeIndex"], 1);
    assert_eq!(cards[1]["clozeIndex"], 2);
    let card1_id = cards[0]["id"].as_str().unwrap().to_owned();

    // 5. Updating mode on edge-touching card succeeds (validate_occlusion_block is idempotent)
    // and --dry-run previews BOTH siblings
    let dry_upd = run(rem(&db).args([
        "card",
        "update",
        &card1_id,
        "--mode",
        "hide-one",
        "--dry-run",
        "--output",
        "json",
    ]));
    assert!(
        dry_upd.status.success(),
        "{}",
        String::from_utf8_lossy(&dry_upd.stderr)
    );
    assert_eq!(
        stdout_json(&dry_upd)["data"]["affectedCards"]
            .as_array()
            .unwrap()
            .len(),
        2
    );

    let real_upd = run(rem(&db).args([
        "card", "update", &card1_id, "--mode", "hide-one", "--output", "json",
    ]));
    assert!(
        real_upd.status.success(),
        "{}",
        String::from_utf8_lossy(&real_upd.stderr)
    );

    // 6. `card update <occ-id> --front` is rejected so siblings are never wiped
    let clobber_err = run(rem(&db).args([
        "card",
        "update",
        &card1_id,
        "--front",
        "Accidental plain title",
        "--output",
        "json",
    ]));
    assert_eq!(clobber_err.status.code(), Some(3));
    assert_eq!(stdout_json(&clobber_err)["error"]["code"], "invalid_input");
    assert_eq!(
        Collection::open(&db)
            .unwrap()
            .list_cards(&deck.id)
            .unwrap()
            .len(),
        2
    );

    // 7. `card update <id> --tag leech` is rejected instead of silently wiping tags
    let leech_tag_err = run(rem(&db).args([
        "card", "update", &card1_id, "--tag", "leech", "--output", "json",
    ]));
    assert_eq!(leech_tag_err.status.code(), Some(3));
    assert_eq!(
        stdout_json(&leech_tag_err)["error"]["code"],
        "invalid_input"
    );

    // 8. `media export` refuses directories and dangling symlinks without --force
    let export_dir_err = run(rem(&db).args([
        "media",
        "export",
        &format!("asset:{hash_a}"),
        "--to",
        temp.path().to_str().unwrap(),
        "--output",
        "json",
    ]));
    assert_eq!(export_dir_err.status.code(), Some(3));
    assert_eq!(
        stdout_json(&export_dir_err)["error"]["code"],
        "invalid_input"
    );

    #[cfg(unix)]
    {
        let dangling_target = temp.path().join("never_created.png");
        let dangling_link = temp.path().join("dangling_link.png");
        std::os::unix::fs::symlink(&dangling_target, &dangling_link).unwrap();
        let symlink_err = run(rem(&db).args([
            "media",
            "export",
            &hash_a,
            "--to",
            dangling_link.to_str().unwrap(),
            "--output",
            "json",
        ]));
        assert_eq!(symlink_err.status.code(), Some(3));
        assert_eq!(stdout_json(&symlink_err)["error"]["code"], "output_exists");
        assert!(!dangling_target.exists());
    }

    // 9. Trailing backslash in JSON image alt is sanitized so Markdown syntax stays valid
    let bs_card = json!({
        "frontImages": [{ "path": img_a.to_str().unwrap(), "alt": "foo\\" }],
        "back": "ok"
    })
    .to_string();
    let bs_out = run_with_stdin(
        rem(&db).args([
            "card",
            "add",
            "--deck",
            &deck.id,
            "--input-json",
            "-",
            "--output",
            "json",
        ]),
        &bs_card,
    );
    assert!(bs_out.status.success());
    let bs_id = stdout_json(&bs_out)["data"]["cards"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let stored = Collection::open(&db)
        .unwrap()
        .get_card(&bs_id)
        .unwrap()
        .unwrap();
    assert_eq!(stored.front, format!("![foo](asset:{hash_a})"));

    // 10. `rem study --output json` never emits JSON error envelopes to stdout
    let study_err = run(rem(&db).args(["study", "--output", "json"]));
    assert_eq!(study_err.status.code(), Some(2));
    assert!(study_err.stdout.is_empty());
}

#[test]
fn occlusion_header_unclosed_fence_injection_is_rejected_everywhere() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    let deck = seed_deck(&db, "FenceGuard", 1);
    let img = write_fixture(&temp, "diag.png", PNG_A);
    let hash = sha256_hex(PNG_A);

    let unclosed_header = format!(
        "```rem-occlusion\n{{\"v\":1,\"image\":\"asset:{hash}\",\"mode\":\"hide-all\",\"masks\":[{{\"id\":9,\"type\":\"rect\",\"x\":0.1,\"y\":0.1,\"w\":0.2,\"h\":0.2,\"label\":\"INJECTED\"}}]}}"
    );

    // 1. `card occlude` rejects unclosed rem-occlusion fence in --header
    let card_err = run(rem(&db).args([
        "card",
        "occlude",
        "--deck",
        "FenceGuard",
        "--image",
        img.to_str().unwrap(),
        "--header",
        &unclosed_header,
        "--mask",
        "1:rect:0.2,0.2,0.3,0.3:REAL",
        "--output",
        "json",
    ]));
    assert_eq!(card_err.status.code(), Some(3));
    assert_eq!(stdout_json(&card_err)["error"]["code"], "invalid_input");
    assert!(Collection::open(&db)
        .unwrap()
        .list_cards(&deck.id)
        .unwrap()
        .is_empty());

    // 2. `draft occlude` rejects unclosed rem-occlusion fence in --header
    let draft_err = run(rem(&db).args([
        "draft",
        "occlude",
        "--deck",
        "FenceGuard",
        "--image",
        img.to_str().unwrap(),
        "--header",
        &unclosed_header,
        "--mask",
        "1:rect:0.2,0.2,0.3,0.3:REAL",
        "--output",
        "json",
    ]));
    assert_eq!(draft_err.status.code(), Some(3));
    assert_eq!(stdout_json(&draft_err)["error"]["code"], "invalid_input");
    assert!(Collection::open(&db)
        .unwrap()
        .list_drafts()
        .unwrap()
        .is_empty());

    // 3. `card add --input-json` occlusion item rejects unclosed rem-occlusion fence in front
    let json_payload = json!({
        "front": unclosed_header,
        "occlusion": {
            "image": img.to_str().unwrap(),
            "masks": [{ "id": 1, "type": "rect", "x": 0.2, "y": 0.2, "w": 0.3, "h": 0.3 }]
        }
    })
    .to_string();
    let json_err = run_with_stdin(
        rem(&db).args([
            "card",
            "add",
            "--deck",
            &deck.id,
            "--input-json",
            "-",
            "--output",
            "json",
        ]),
        &json_payload,
    );
    assert_eq!(json_err.status.code(), Some(3));
    assert_eq!(stdout_json(&json_err)["error"]["code"], "invalid_input");

    // 4. `card update --header` rejects unclosed rem-occlusion fence on an existing occlusion card
    let created = run(rem(&db).args([
        "card",
        "occlude",
        "--deck",
        "FenceGuard",
        "--image",
        img.to_str().unwrap(),
        "--mask",
        "1:rect:0.2,0.2,0.3,0.3:REAL",
        "--output",
        "json",
    ]));
    assert!(created.status.success());
    let cid = stdout_json(&created)["data"]["cards"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let upd_err = run(rem(&db).args([
        "card",
        "update",
        &cid,
        "--header",
        &unclosed_header,
        "--output",
        "json",
    ]));
    assert_eq!(upd_err.status.code(), Some(3));
    assert_eq!(stdout_json(&upd_err)["error"]["code"], "invalid_input");
}

#[test]
fn markdown_labels_strip_html_autolinks_and_backticks() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    let deck = seed_deck(&db, "Labels", 1);
    let img = write_fixture(&temp, "pic.png", PNG_A);
    let audio = write_fixture(&temp, "<user@evil.example>`clip.mp3", MP3_SAMPLE);

    let med = run(rem(&db).args([
        "media",
        "add",
        audio.to_str().unwrap(),
        "--output",
        "json",
    ]));
    assert!(med.status.success());
    let audio_md = stdout_json(&med)["data"]["asset"]["markdown"]
        .as_str()
        .unwrap()
        .to_owned();
    assert!(!audio_md.contains('<') && !audio_md.contains('>') && !audio_md.contains('`'));

    let card_payload = json!({
        "frontImages": [{
            "path": img.to_str().unwrap(),
            "alt": "<img src=x onerror=alert(1)> <https://evil.example> `code`"
        }]
    })
    .to_string();
    let added = run_with_stdin(
        rem(&db).args([
            "card",
            "add",
            "--deck",
            &deck.id,
            "--input-json",
            "-",
            "--output",
            "json",
        ]),
        &card_payload,
    );
    assert!(added.status.success());
    let cid = stdout_json(&added)["data"]["cards"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let card = Collection::open(&db)
        .unwrap()
        .get_card(&cid)
        .unwrap()
        .unwrap();
    assert!(!card.front.contains('<') && !card.front.contains('>') && !card.front.contains('`'));
}

#[test]
fn multi_block_occlusion_cards_and_audio_occlusion_validation_and_long_export_force() {
    let temp = TempDir::new().unwrap();
    let db = database(&temp);
    let deck = seed_deck(&db, "EdgeCases", 1);
    let img = write_fixture(&temp, "a.png", PNG_A);
    let audio = write_fixture(&temp, "clip.mp3", MP3_SAMPLE);
    let hash_img = sha256_hex(PNG_A);
    let hash_audio = sha256_hex(MP3_SAMPLE);

    assert!(run(rem(&db).args(["media", "add", img.to_str().unwrap()]))
        .status
        .success());
    assert!(run(rem(&db).args(["media", "add", audio.to_str().unwrap()]))
        .status
        .success());

    // 1. Raw `rem-occlusion` referencing an audio asset is rejected by both `card add` and `draft add`
    let audio_occ = format!(
        "```rem-occlusion\n{{\"v\":1,\"image\":\"asset:{hash_audio}\",\"masks\":[{{\"id\":1,\"x\":0.1,\"y\":0.1,\"w\":0.2,\"h\":0.2}}]}}\n```"
    );
    let card_audio_err = run(rem(&db).args([
        "card", "add", "--deck", &deck.id, "--front", &audio_occ, "--output", "json",
    ]));
    assert_eq!(card_audio_err.status.code(), Some(3));
    assert_eq!(
        stdout_json(&card_audio_err)["error"]["code"],
        "unsupported_media_type"
    );

    let draft_audio_err = run(rem(&db).args([
        "draft", "add", "--deck", &deck.id, "--front", &audio_occ, "--output", "json",
    ]));
    assert_eq!(draft_audio_err.status.code(), Some(3));
    assert_eq!(
        stdout_json(&draft_audio_err)["error"]["code"],
        "unsupported_media_type"
    );

    // 2. Multi-block occlusion card created by `card add` directs structured flags to `--front`
    // and can be updated via `--front` (still validating blocks & image MIME).
    let two_blocks = format!(
        "```rem-occlusion\n{{\"v\":1,\"image\":\"asset:{hash_img}\",\"masks\":[{{\"id\":1,\"x\":0.1,\"y\":0.1,\"w\":0.2,\"h\":0.2}}]}}\n```\n\n```rem-occlusion\n{{\"v\":1,\"image\":\"asset:{hash_img}\",\"masks\":[{{\"id\":2,\"x\":0.5,\"y\":0.5,\"w\":0.2,\"h\":0.2}}]}}\n```"
    );
    let added = run(rem(&db).args([
        "card",
        "add",
        "--deck",
        &deck.id,
        "--front",
        &two_blocks,
        "--output",
        "json",
    ]));
    assert!(added.status.success());
    let cid = stdout_json(&added)["data"]["cards"][0]["id"]
        .as_str()
        .unwrap()
        .to_owned();

    let structured_err = run(rem(&db).args([
        "card", "update", &cid, "--mode", "hide-one", "--output", "json",
    ]));
    assert_eq!(structured_err.status.code(), Some(3));
    let structured_body = stdout_json(&structured_err);
    assert_eq!(structured_body["error"]["code"], "invalid_input");
    assert!(structured_body["error"]["message"]
        .as_str()
        .unwrap()
        .contains("--front"));

    // Updating a multi-block occlusion card via `--front` with plain text (0 blocks) is rejected.
    let wipe_err = run(rem(&db).args([
        "card",
        "update",
        &cid,
        "--front",
        "Plain text only",
        "--output",
        "json",
    ]));
    assert_eq!(wipe_err.status.code(), Some(3));
    assert_eq!(stdout_json(&wipe_err)["error"]["code"], "invalid_input");

    // Updating a multi-block occlusion card via `--front` with audio occlusion is rejected.
    let bad_mime_upd = run(rem(&db).args([
        "card", "update", &cid, "--front", &audio_occ, "--output", "json",
    ]));
    assert_eq!(bad_mime_upd.status.code(), Some(3));
    assert_eq!(
        stdout_json(&bad_mime_upd)["error"]["code"],
        "unsupported_media_type"
    );

    // Updating a multi-block occlusion card via `--front` with valid blocks succeeds.
    let updated_blocks = format!(
        "```rem-occlusion\n{{\"v\":1,\"image\":\"asset:{hash_img}\",\"mode\":\"hide-one\",\"masks\":[{{\"id\":1,\"x\":0.1,\"y\":0.1,\"w\":0.2,\"h\":0.2}}]}}\n```\n\n```rem-occlusion\n{{\"v\":1,\"image\":\"asset:{hash_img}\",\"mode\":\"hide-one\",\"masks\":[{{\"id\":2,\"x\":0.5,\"y\":0.5,\"w\":0.2,\"h\":0.2}}]}}\n```"
    );
    let ok_upd = run(rem(&db).args([
        "card",
        "update",
        &cid,
        "--front",
        &updated_blocks,
        "--output",
        "json",
    ]));
    assert!(
        ok_upd.status.success(),
        "{}",
        String::from_utf8_lossy(&ok_upd.stderr)
    );
    assert_eq!(
        stdout_json(&ok_upd)["data"]["occlusionBlocks"]
            .as_array()
            .unwrap()
            .len(),
        2
    );

    // 3. `media export --force` succeeds on valid filenames near NAME_MAX (245 bytes)
    let long_dest = temp.path().join("a".repeat(245));
    let first_exp = run(rem(&db).args([
        "media",
        "export",
        &hash_img,
        "--to",
        long_dest.to_str().unwrap(),
        "--output",
        "json",
    ]));
    assert!(first_exp.status.success());
    let force_exp = run(rem(&db).args([
        "media",
        "export",
        &hash_img,
        "--to",
        long_dest.to_str().unwrap(),
        "--force",
        "--output",
        "json",
    ]));
    assert!(
        force_exp.status.success(),
        "{}",
        String::from_utf8_lossy(&force_exp.stderr)
    );
    assert_eq!(fs::read(&long_dest).unwrap(), PNG_A);
}
