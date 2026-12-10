use ratatui::{backend::TestBackend, Terminal};
use rem_cli::draft_tui::{draw_draft, DraftApp, DraftControl, DraftInput};
use rem_cli::editor::{
    format_draft_for_editor, parse_draft_from_editor, resolve_editor_command, ParsedDraftEdit,
};
use rem_core::{Collection, DraftSource, NewDraftInput, ProposalMetadata, ProposalMode};
use tempfile::tempdir;

const NOW: i64 = 1_700_000_000_000;

fn rendered(app: &DraftApp, width: u16, height: u16) -> String {
    let backend = TestBackend::new(width, height);
    let mut terminal = Terminal::new(backend).unwrap();
    terminal.draw(|frame| draw_draft(frame, app)).unwrap();
    let buffer = terminal.backend().buffer();
    (0..height)
        .map(|y| {
            let mut line = String::new();
            for x in 0..width {
                line.push_str(buffer[(x, y)].symbol());
            }
            line.trim_end().to_owned()
        })
        .collect::<Vec<_>>()
        .join("\n")
        .trim_end()
        .to_owned()
}

#[test]
fn draft_tui_reveals_edits_deck_accepts_with_provenance_and_rejects() {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("collection.sqlite3")).unwrap();
    let rust_deck = collection.create_deck("Rust", NOW - 100).unwrap();
    let sqlite_deck = collection.create_deck("SQLite", NOW - 90).unwrap();

    collection
        .propose_drafts(
            &rust_deck.id,
            vec![
                NewDraftInput {
                    front: "Why does SQLite use WAL?".into(),
                    back: "Concurrent readers with one writer.".into(),
                    tags: vec!["sqlite".into()],
                    rationale: Some("Explained lock contention in rem-core.".into()),
                    sources: vec![DraftSource {
                        locator: "src/collection.rs:114".into(),
                        label: Some("WAL setup".into()),
                    }],
                },
                NewDraftInput {
                    front: "Drop me".into(),
                    back: "Not worth keeping".into(),
                    tags: vec![],
                    rationale: None,
                    sources: vec![],
                },
            ],
            ProposalMetadata {
                proposed_by: Some("agent".into()),
            },
            NOW - 50,
            ProposalMode::Create,
        )
        .unwrap();

    let mut app = DraftApp::start(&collection, None).unwrap();
    assert_eq!(app.pending(), 2);
    assert!(!app.revealed());

    // Pre-reveal shows Draft 1/2, deck, tags, and question without leaking answer.
    let before = rendered(&app, 90, 20);
    assert!(before.contains("Draft 1/2 · Rust"), "{before}");
    assert!(before.contains("#sqlite"), "{before}");
    assert!(before.contains("Why does SQLite use WAL?"), "{before}");
    assert!(!before.contains("Concurrent readers"), "{before}");

    // Accept before reveal is ignored.
    assert_eq!(
        app.handle(&collection, DraftInput::Accept, NOW).unwrap(),
        DraftControl::Continue
    );
    assert_eq!(app.pending(), 2);

    // Reveal shows answer and provenance.
    app.handle(&collection, DraftInput::Reveal, NOW + 1)
        .unwrap();
    let revealed = rendered(&app, 90, 24);
    assert!(revealed.contains("Concurrent readers"));
    assert!(revealed.contains("Explained lock contention in rem-core."));
    assert!(revealed.contains("WAL setup (src/collection.rs:114)"));
    assert!(revealed.contains("Proposed by: agent"));

    // Edit in $EDITOR flow returns EditInEditor, supports moving decks + updating text.
    assert_eq!(
        app.handle(&collection, DraftInput::Edit, NOW + 2).unwrap(),
        DraftControl::EditInEditor
    );
    let template = app.format_current_for_editor().unwrap();
    assert!(template.contains("deck: Rust"));
    let edited = template.replace("deck: Rust", "deck: SQLite").replace(
        "Concurrent readers with one writer.",
        "Allows concurrent readers without blocking writers.",
    );
    app.apply_editor_output(&edited);
    assert_eq!(app.current_deck_name(), "SQLite");

    app.handle(&collection, DraftInput::Accept, NOW + 3)
        .unwrap();

    assert_eq!(app.summary().accepted, 1);
    assert_eq!(app.pending(), 1);
    assert!(collection.list_cards(&rust_deck.id).unwrap().is_empty());
    let cards = collection.list_cards(&sqlite_deck.id).unwrap();
    assert_eq!(cards.len(), 1);
    assert_eq!(
        cards[0].back,
        "Allows concurrent readers without blocking writers."
    );
    assert_eq!(
        cards[0].provenance.rationale.as_deref(),
        Some("Explained lock contention in rem-core.")
    );
    assert_eq!(cards[0].provenance.sources.len(), 1);
    assert_eq!(
        cards[0].provenance.sources[0].locator,
        "src/collection.rs:114"
    );
    assert_eq!(cards[0].provenance.proposed_by.as_deref(), Some("agent"));

    // Reject the second draft.
    app.handle(&collection, DraftInput::Reject, NOW + 4)
        .unwrap();
    assert_eq!(app.summary().rejected, 1);
    assert_eq!(app.pending(), 0);
    assert!(rendered(&app, 80, 14).contains("Inbox clear"));
}

#[test]
fn editor_roundtrip_parses_deck_tags_and_multiline_markdown() {
    let doc = format_draft_for_editor(
        "Rust",
        &["rust".into(), "cli".into()],
        "Line 1\nLine 2",
        "```rust\nfn main() {}\n```",
    );
    let parsed = parse_draft_from_editor(&doc).unwrap().unwrap();
    assert_eq!(
        parsed,
        ParsedDraftEdit {
            deck: Some("Rust".into()),
            front: "Line 1\nLine 2".into(),
            back: "```rust\nfn main() {}\n```".into(),
            tags: vec!["rust".into(), "cli".into()],
        }
    );

    let cancelled = doc.replace("Line 1\nLine 2", "   ");
    assert_eq!(parse_draft_from_editor(&cancelled).unwrap(), None);
}

#[test]
fn editor_parser_preserves_embedded_markers_and_indented_code_and_resolves_quoted_editor() {
    let doc = format_draft_for_editor(
        "Rust",
        &[],
        "    indented_code()\n    second_line()",
        "Answer mentions:\n--- FRONT ---\nstill in answer",
    );
    let parsed = parse_draft_from_editor(&doc).unwrap().unwrap();
    assert_eq!(parsed.front, "    indented_code()\n    second_line()");
    assert_eq!(
        parsed.back,
        "Answer mentions:\n--- FRONT ---\nstill in answer"
    );

    // Empty VISUAL falls back to EDITOR, then to vi.
    assert_eq!(
        resolve_editor_command(Some("   "), Some("nvim -u NONE")).unwrap(),
        vec!["nvim", "-u", "NONE"]
    );
    assert_eq!(resolve_editor_command(Some(""), None).unwrap(), vec!["vi"]);
    assert_eq!(
        resolve_editor_command(
            Some("\"/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code\" --wait"),
            None
        )
        .unwrap(),
        vec![
            "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code",
            "--wait"
        ]
    );
    assert_eq!(
        resolve_editor_command(Some("vim -c \"set ft=markdown\""), None).unwrap(),
        vec!["vim", "-c", "set ft=markdown"]
    );
    assert!(resolve_editor_command(Some("\"\""), None).is_err());

    let missing_back = "--- FRONT ---\nQuestion without back marker\n";
    assert!(parse_draft_from_editor(missing_back).is_err());
}

#[test]
fn draft_tui_handles_ambiguous_decks_preserves_edits_on_skip_and_keeps_draft_on_deleted_deck() {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("edge.sqlite3")).unwrap();
    let deck_a = collection.create_deck("Dup", NOW - 100).unwrap();
    let deck_b = collection.create_deck("Dup", NOW - 90).unwrap();

    collection
        .propose_drafts(
            &deck_a.id,
            vec![
                NewDraftInput {
                    front: "Draft 1".into(),
                    back: "Ans 1".into(),
                    tags: vec![],
                    rationale: None,
                    sources: vec![],
                },
                NewDraftInput {
                    front: "Draft 2".into(),
                    back: "Ans 2".into(),
                    tags: vec![],
                    rationale: None,
                    sources: vec![],
                },
            ],
            ProposalMetadata::default(),
            NOW - 50,
            ProposalMode::Create,
        )
        .unwrap();

    let mut app = DraftApp::start(&collection, None).unwrap();
    // Ambiguous deck emits deck ID so saving editor edits succeeds without ambiguity error.
    let template = app.format_current_for_editor().unwrap();
    assert!(
        template.contains(&format!("deck: {}", deck_a.id)),
        "{template}"
    );
    let edited = template.replace("Ans 1", "Edited Ans 1");
    app.apply_editor_output(&edited);
    assert_eq!(app.current_edit().unwrap().back, "Edited Ans 1");

    // Skipping preserves in-memory edits when cycling back to Draft 1.
    app.handle(&collection, DraftInput::Skip, NOW).unwrap();
    assert_eq!(app.current_edit().unwrap().front, "Draft 2");
    app.handle(&collection, DraftInput::Skip, NOW + 1).unwrap();
    assert_eq!(app.current_edit().unwrap().front, "Draft 1");
    assert_eq!(app.current_edit().unwrap().back, "Edited Ans 1");

    // Moving draft to deck_b then deleting deck_b before accept keeps draft open instead of dropping it.
    let moved = app.format_current_for_editor().unwrap().replace(
        &format!("deck: {}", deck_a.id),
        &format!("deck: {}", deck_b.id),
    );
    app.apply_editor_output(&moved);
    collection.delete_deck(&deck_b.id, NOW + 2).unwrap();
    app.handle(&collection, DraftInput::Accept, NOW + 3)
        .unwrap();
    assert_eq!(app.pending(), 2);
    assert!(app
        .status_message()
        .unwrap()
        .contains("Target deck no longer exists"));
}

#[test]
fn editor_roundtrip_preserves_back_markers_in_front_comma_tags_and_multiline_headers() {
    // Front containing `--- BACK ---` bumps marker dashes instead of corrupting or cancelling.
    let front_mid = "Question\n--- BACK ---\nPart 2";
    let doc_mid = format_draft_for_editor("Rust", &[], front_mid, "Original answer");
    assert!(doc_mid.contains("---- FRONT ----"), "{doc_mid}");
    assert!(doc_mid.contains("---- BACK ----"), "{doc_mid}");
    let parsed_mid = parse_draft_from_editor(&doc_mid).unwrap().unwrap();
    assert_eq!(parsed_mid.front, front_mid);
    assert_eq!(parsed_mid.back, "Original answer");

    let front_leading = "--- BACK ---\n---- BACK ----\nStill front";
    let doc_leading = format_draft_for_editor("Rust", &[], front_leading, "Back");
    assert!(doc_leading.contains("----- FRONT -----"), "{doc_leading}");
    let parsed_leading = parse_draft_from_editor(&doc_leading).unwrap().unwrap();
    assert_eq!(parsed_leading.front, front_leading);
    assert_eq!(parsed_leading.back, "Back");

    // Tags with commas, backslashes, and newlines round-trip without splitting or header injection.
    let tags = rem_core::normalize_user_tags([
        "C, C++",
        "path\\tag",
        "line1\n--- FRONT ---\nline2",
        "rust",
    ]);
    let deck = "Deck\nLine2";
    let doc_special = format_draft_for_editor(deck, &tags, "Front", "Back");
    let parsed_special = parse_draft_from_editor(&doc_special).unwrap().unwrap();
    assert_eq!(parsed_special.deck.as_deref(), Some(deck));
    assert_eq!(parsed_special.tags, tags);
    assert_eq!(parsed_special.front, "Front");
    assert_eq!(parsed_special.back, "Back");
}

#[test]
fn editor_command_splitting_preserves_trailing_escaped_space_and_unicode_whitespace() {
    use rem_cli::editor::split_editor_command;

    assert_eq!(split_editor_command("vim\\ ").unwrap(), vec!["vim "]);
    assert_eq!(
        resolve_editor_command(Some("vim\\ "), None).unwrap(),
        vec!["vim "]
    );
    assert_eq!(
        split_editor_command("my\\ editor\\  --wait").unwrap(),
        vec!["my editor ", "--wait"]
    );
    assert_eq!(
        split_editor_command("/path/with\u{202F}space --wait").unwrap(),
        vec!["/path/with\u{202F}space", "--wait"]
    );
    assert_eq!(
        split_editor_command("/path/with\u{00A0}nbsp --wait").unwrap(),
        vec!["/path/with\u{00A0}nbsp", "--wait"]
    );
    assert!(split_editor_command("vim\\").is_err());
}

#[test]
fn draft_tui_scroll_up_after_resize_and_deck_name_colliding_with_another_deck_id() {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("edge2.sqlite3")).unwrap();
    let deck_a = collection.create_deck("Alpha", NOW - 100).unwrap();
    // Deck B's name literally equals Deck A's ID.
    let deck_b = collection.create_deck(&deck_a.id, NOW - 90).unwrap();

    let long_front = (1..=30)
        .map(|i| format!("Line {i:02}"))
        .collect::<Vec<_>>()
        .join("\n\n");
    collection
        .propose_drafts(
            &deck_b.id,
            vec![NewDraftInput {
                front: long_front,
                back: "Answer\n\n".repeat(10),
                tags: vec![],
                rationale: None,
                sources: vec![],
            }],
            ProposalMetadata::default(),
            NOW - 50,
            ProposalMode::Create,
        )
        .unwrap();

    let mut app = DraftApp::start(&collection, None).unwrap();

    // No-op editor round-trip must NOT move the draft from deck_b to deck_a.
    let template = app.format_current_for_editor().unwrap();
    assert!(
        template.contains(&format!("deck: {}", deck_b.id)),
        "{template}"
    );
    app.apply_editor_output(&template);
    assert_eq!(app.current_edit().unwrap().deck_id, deck_b.id);

    // ScrollUp after resizing taller must respond on the first keypress.
    let _ = rendered(&app, 40, 8);
    for _ in 0..100 {
        app.handle(&collection, DraftInput::ScrollDown, NOW)
            .unwrap();
    }
    let at_bottom_large = rendered(&app, 40, 13);
    app.handle(&collection, DraftInput::ScrollUp, NOW + 1)
        .unwrap();
    let after_one_up = rendered(&app, 40, 13);
    assert_ne!(
        at_bottom_large, after_one_up,
        "first ScrollUp after resizing taller must scroll immediately"
    );

    // Reveal resets max_scroll so programmatic ScrollDown before redraw is not dropped.
    let short_front_collection =
        Collection::open(temp.path().join("reveal_scroll.sqlite3")).unwrap();
    let d = short_front_collection.create_deck("D", NOW - 100).unwrap();
    let tall_back = (1..=25)
        .map(|i| format!("Ans {i:02}"))
        .collect::<Vec<_>>()
        .join("\n\n");
    short_front_collection
        .propose_drafts(
            &d.id,
            vec![NewDraftInput {
                front: "Short Q".into(),
                back: tall_back,
                tags: vec![],
                rationale: None,
                sources: vec![],
            }],
            ProposalMetadata::default(),
            NOW - 50,
            ProposalMode::Create,
        )
        .unwrap();
    let mut app2 = DraftApp::start(&short_front_collection, None).unwrap();
    // Draw unrevealed short question -> sets max_scroll = 0.
    let _ = rendered(&app2, 40, 14);
    // Reveal then immediately ScrollDown before redrawing.
    app2.handle(&short_front_collection, DraftInput::Reveal, NOW)
        .unwrap();
    app2.handle(&short_front_collection, DraftInput::ScrollDown, NOW + 1)
        .unwrap();
    app2.handle(&short_front_collection, DraftInput::ScrollDown, NOW + 2)
        .unwrap();
    let scrolled = rendered(&app2, 40, 14);
    assert!(
        !scrolled.contains("QUESTION (TRY BEFORE REVEAL)"),
        "ScrollDown after Reveal should have scrolled past top:\n{scrolled}"
    );
}
