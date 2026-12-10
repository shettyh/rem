use ratatui::{
    backend::TestBackend,
    style::{Color, Modifier},
    Terminal,
};
use rem_cli::tui::{draw, StudyApp, StudyControl, StudyInput, StudyScope};
use rem_core::{CardPatch, Collection, DeckPatch, Grade, StudyRequest};
use tempfile::tempdir;

const NOW: i64 = 1_699_963_200_000;
const ASSET_HASH: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";

fn app_with_card(front: &str, back: &str) -> (tempfile::TempDir, Collection, StudyApp) {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("collection.sqlite3")).unwrap();
    let deck = collection.create_deck("Rust", NOW - 100).unwrap();
    collection
        .create_card(&deck.id, front, back, vec![], NOW - 50)
        .unwrap();
    let app = StudyApp::start(
        &collection,
        StudyRequest::deck(deck.id),
        StudyScope::Deck("Rust".into()),
        NOW,
    )
    .unwrap();
    (temp, collection, app)
}

fn rendered(app: &StudyApp, width: u16, height: u16) -> String {
    let backend = TestBackend::new(width, height);
    let mut terminal = Terminal::new(backend).unwrap();
    terminal.draw(|frame| draw(frame, app)).unwrap();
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
fn study_app_reveals_and_grades_through_terminal_inputs() {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("collection.sqlite3")).unwrap();
    let deck = collection.create_deck("Rust", NOW - 100).unwrap();
    let mut settings = deck.settings.clone();
    settings.learn_steps.clear();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(settings),
                ..DeckPatch::default()
            },
            NOW - 75,
        )
        .unwrap();
    collection
        .create_card(
            &deck.id,
            "What owns study behavior?",
            "StudySession",
            vec![],
            NOW - 50,
        )
        .unwrap();

    let mut app = StudyApp::start(
        &collection,
        StudyRequest::deck(deck.id),
        StudyScope::Deck("Rust".into()),
        NOW,
    )
    .unwrap();
    assert!(!app.view().revealed);

    assert_eq!(
        app.handle(&collection, StudyInput::Reveal, NOW + 1)
            .unwrap(),
        StudyControl::Continue
    );
    assert!(app.view().revealed);
    assert!(app.view().next_states.is_some());

    app.handle(&collection, StudyInput::Grade(Grade::Good), NOW + 2)
        .unwrap();
    assert_eq!(app.view().reviewed, 1);
    assert_eq!(app.view().remaining, 0);
    assert!(app.view().current.is_none());
    assert_eq!(
        app.handle(&collection, StudyInput::Quit, NOW + 3).unwrap(),
        StudyControl::Quit
    );
}

#[test]
fn revealed_frame_renders_markdown_and_explicit_asset_placeholder() {
    let front = "# Ownership\n\nWhy **one** owner?";
    let back = format!(
        "- Prevents *use after free*\n- [Book](https://example.com)\n\n`move`\n\n```rust\nlet x = 1;\n```\n\n![diagram](asset:{ASSET_HASH})"
    );
    let (_temp, collection, mut app) = app_with_card(front, &back);
    app.handle(&collection, StudyInput::Reveal, NOW + 1)
        .unwrap();

    let frame = rendered(&app, 96, 26);
    assert_eq!(
        frame,
        concat!(
            "rem study · Rust\n",
            "Card 1/1 · Reviewed 0 · Remaining 1\n",
            "\n",
            "────────────────────────────────────────────────────────────────────────────────────────────────\n",
            "QUESTION\n",
            "Ownership\n",
            "\n",
            "Why one owner?\n",
            "\n",
            "ANSWER\n",
            "• Prevents use after free\n",
            "• Book (https://example.com)\n",
            "\n",
            "move\n",
            "\n",
            "  let x = 1;\n",
            "\n",
            "[image/GIF: asset:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa]\n",
            "\n",
            "\n",
            "\n",
            "\n",
            "\n",
            "────────────────────────────────────────────────────────────────────────────────────────────────\n",
            "1 Again 1m · 2 Hard 6m · 3 Good 10m · 4 Easy 2mo\n",
            "s suspend · ↑/↓/j/k scroll · q end session",
        )
    );
}

#[test]
fn markdown_terminal_styles_are_preserved_in_the_rendered_frame() {
    let front = "# Ownership\n\nWhy **one** owner?";
    let back = "- Prevents *use after free*\n- [Book](https://example.com)\n\n`move`\n\n```rust\nlet x = 1;\n```";
    let (_temp, collection, mut app) = app_with_card(front, back);
    app.handle(&collection, StudyInput::Reveal, NOW + 1)
        .unwrap();

    let backend = TestBackend::new(96, 26);
    let mut terminal = Terminal::new(backend).unwrap();
    terminal.draw(|frame| draw(frame, &app)).unwrap();
    let buffer = terminal.backend().buffer();

    assert!(buffer[(0, 5)].modifier.contains(Modifier::BOLD));
    assert_eq!(buffer[(0, 5)].fg, Color::Cyan);
    assert!(buffer[(4, 7)].modifier.contains(Modifier::BOLD));
    assert!(buffer[(11, 10)].modifier.contains(Modifier::ITALIC));
    assert!(buffer[(2, 11)].modifier.contains(Modifier::UNDERLINED));
    assert_eq!(buffer[(0, 13)].fg, Color::Yellow);
    assert_eq!(buffer[(2, 15)].fg, Color::Yellow);
}

#[test]
fn question_and_completion_frames_match_fixed_size_snapshots() {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("collection.sqlite3")).unwrap();
    let deck = collection.create_deck("Rust", NOW - 100).unwrap();
    let mut settings = deck.settings.clone();
    settings.learn_steps.clear();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(settings),
                ..DeckPatch::default()
            },
            NOW - 75,
        )
        .unwrap();
    collection
        .create_card(&deck.id, "Question", "Answer", vec![], NOW - 50)
        .unwrap();
    let mut app = StudyApp::start(
        &collection,
        StudyRequest::deck(deck.id),
        StudyScope::Deck("Rust".into()),
        NOW,
    )
    .unwrap();

    assert_eq!(
        rendered(&app, 64, 14),
        concat!(
            "rem study · Rust\n",
            "Card 1/1 · Reviewed 0 · Remaining 1\n",
            "\n",
            "────────────────────────────────────────────────────────────────\n",
            "QUESTION\n",
            "Question\n",
            "\n",
            "\n",
            "\n",
            "\n",
            "\n",
            "────────────────────────────────────────────────────────────────\n",
            "Space/Enter reveal\n",
            "s suspend · ↑/↓/j/k scroll · q end session",
        )
    );

    app.handle(&collection, StudyInput::Reveal, NOW + 1)
        .unwrap();
    app.handle(&collection, StudyInput::Grade(Grade::Good), NOW + 2)
        .unwrap();
    assert_eq!(
        rendered(&app, 64, 14),
        concat!(
            "rem study · Rust\n",
            "Reviewed 1 · Remaining 0\n",
            "\n",
            "────────────────────────────────────────────────────────────────\n",
            "Review complete\n",
            "\n",
            "Reviewed: 1\n",
            "Remaining: 0\n",
            "\n",
            "\n",
            "\n",
            "────────────────────────────────────────────────────────────────\n",
            "u undo last grade · q exit",
        )
    );
}

#[test]
fn scrolling_and_resizing_keep_long_content_navigable() {
    let front = "Line 1\n\nLine 2\n\nLine 3\n\nLine 4";
    let (_temp, collection, mut app) = app_with_card(front, "Answer");

    let before = rendered(&app, 40, 10);
    assert!(!before.contains("Line 2"));
    app.handle(&collection, StudyInput::ScrollDown, NOW)
        .unwrap();
    let after = rendered(&app, 40, 10);
    assert!(after.contains("Line 2"));
    assert!(rendered(&app, 100, 30).contains("Line 4"));
    let _tiny_frame = rendered(&app, 20, 5);
}

#[test]
fn stale_grade_conflicts_are_explained_without_counting_a_review() {
    let (_temp, collection, mut app) = app_with_card("Question", "Answer");
    let card_id = app.view().current.as_ref().unwrap().id.clone();
    app.handle(&collection, StudyInput::Reveal, NOW + 1)
        .unwrap();
    collection
        .update_card(
            &card_id,
            CardPatch {
                front: Some("Changed elsewhere".into()),
                ..CardPatch::default()
            },
            NOW + 2,
        )
        .unwrap();

    app.handle(&collection, StudyInput::Grade(Grade::Good), NOW + 3)
        .unwrap();

    assert_eq!(app.view().reviewed, 0);
    assert_eq!(app.view().remaining, 0);
    assert!(app
        .conflict_message()
        .unwrap()
        .contains("stale review skipped"));
    assert!(rendered(&app, 80, 16).contains("Card changed"));
}

#[test]
fn study_app_undo_and_suspend_restore_and_skip_cards() {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("collection.sqlite3")).unwrap();
    let deck = collection.create_deck("Rust", NOW - 100).unwrap();
    let mut settings = deck.settings.clone();
    settings.learn_steps.clear();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(settings),
                ..DeckPatch::default()
            },
            NOW - 75,
        )
        .unwrap();
    let first = collection
        .create_card(&deck.id, "First", "Answer 1", vec![], NOW - 50)
        .unwrap();
    let second = collection
        .create_card(&deck.id, "Second", "Answer 2", vec![], NOW - 40)
        .unwrap();

    let mut app = StudyApp::start(
        &collection,
        StudyRequest::deck(deck.id.clone()),
        StudyScope::Deck("Rust".into()),
        NOW,
    )
    .unwrap();
    assert!(!app.view().can_undo);
    app.handle(&collection, StudyInput::Reveal, NOW + 1)
        .unwrap();
    app.handle(&collection, StudyInput::Grade(Grade::Good), NOW + 2)
        .unwrap();
    assert!(app.view().can_undo);
    assert_eq!(app.view().reviewed, 1);
    assert_eq!(app.view().current.as_ref().unwrap().id, second.id);

    app.handle(&collection, StudyInput::Undo, NOW + 3).unwrap();
    assert!(!app.view().can_undo);
    assert_eq!(app.view().reviewed, 0);
    assert_eq!(app.view().current.as_ref().unwrap().id, first.id);
    assert_eq!(app.status_message(), Some("Last grade undone."));
    assert!(collection.list_review_logs(&deck.id).unwrap().is_empty());

    app.handle(&collection, StudyInput::Suspend, NOW + 4)
        .unwrap();
    assert_eq!(app.status_message(), Some("Card suspended."));
    assert_eq!(app.view().current.as_ref().unwrap().id, second.id);
    assert!(collection.get_card(&first.id).unwrap().unwrap().suspended);
}

#[test]
fn image_occlusion_card_renders_graceful_fallback_without_raw_json() {
    let front = format!(
        "CPU Pipeline\n\n```rem-occlusion\n{{\"v\":1,\"image\":\"asset:{ASSET_HASH}\",\"mode\":\"hide-all\",\"alt\":\"CPU Pipeline\",\"masks\":[{{\"id\":1,\"type\":\"rect\",\"x\":0.1,\"y\":0.2,\"w\":0.3,\"h\":0.1}}]}}\n```"
    );
    let (_temp, collection, mut app) = app_with_card(&front, "Pipeline stages reference");

    let before = rendered(&app, 96, 20);
    assert!(before.contains("IMAGE OCCLUSION"), "{before}");
    assert!(
        before.contains("open in the rem desktop or iPhone app to study visually"),
        "{before}"
    );
    assert!(
        before.contains("[Image occlusion: CPU Pipeline]"),
        "{before}"
    );
    assert!(!before.contains("\"masks\""), "{before}");
    assert!(!before.contains("Pipeline stages reference"), "{before}");

    app.handle(&collection, StudyInput::Reveal, NOW + 1)
        .unwrap();
    let after = rendered(&app, 96, 20);
    assert!(after.contains("Pipeline stages reference"), "{after}");
    assert!(!after.contains("\"masks\""), "{after}");
}

#[test]
fn failed_undo_while_revealed_preserves_interval_previews() {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("undo_conflict.sqlite3")).unwrap();
    let deck = collection.create_deck("Rust", NOW - 100).unwrap();
    let mut settings = deck.settings.clone();
    settings.learn_steps.clear();
    collection
        .update_deck(
            &deck.id,
            DeckPatch {
                settings: Some(settings),
                ..DeckPatch::default()
            },
            NOW - 90,
        )
        .unwrap();
    let first = collection
        .create_card(&deck.id, "Q1", "A1", vec![], NOW - 50)
        .unwrap();
    let _second = collection
        .create_card(&deck.id, "Q2", "A2", vec![], NOW - 40)
        .unwrap();

    let mut app = StudyApp::start(
        &collection,
        StudyRequest::deck(deck.id),
        StudyScope::Deck("Rust".into()),
        NOW,
    )
    .unwrap();
    app.handle(&collection, StudyInput::Reveal, NOW + 1)
        .unwrap();
    app.handle(&collection, StudyInput::Grade(Grade::Good), NOW + 2)
        .unwrap();
    // External edit makes undo of `first` fail with Conflict.
    collection
        .update_card(
            &first.id,
            CardPatch {
                front: Some("Modified elsewhere".into()),
                ..CardPatch::default()
            },
            NOW + 3,
        )
        .unwrap();
    // Reveal `second`, then attempt Undo.
    app.handle(&collection, StudyInput::Reveal, NOW + 4)
        .unwrap();
    let before = rendered(&app, 90, 14);
    assert!(!before.contains("54y"), "{before}");

    app.handle(&collection, StudyInput::Undo, NOW + 5).unwrap();
    assert_eq!(
        app.status_message(),
        Some("Cannot undo: previous card was changed or deleted elsewhere.")
    );
    let after = rendered(&app, 90, 14);
    assert!(after.contains("1 Again "), "{after}");
    assert!(
        !after.contains("54y") && !after.contains("53y") && !after.contains("55y"),
        "failed undo must not reset interval_base to Unix epoch:\n{after}"
    );
}

#[test]
fn cjk_fullwidth_space_and_tab_scrolling_reaches_bottom_content() {
    // Odd width + long CJK paragraph
    let front_cjk = format!("{}\n\nEND_CJK", "日本語テストあいうえ".repeat(10));
    let (_t1, col1, mut app1) = app_with_card(&front_cjk, "A");
    let _ = rendered(&app1, 15, 12);
    for _ in 0..200 {
        app1.handle(&col1, StudyInput::ScrollDown, NOW).unwrap();
    }
    let bottom1 = rendered(&app1, 15, 12);
    assert!(bottom1.contains("END_CJK"), "{bottom1}");

    // Even width + full-width CJK space U+3000
    let front_ws = format!("{}\n\nEND_U3000", "日\u{3000}".repeat(60));
    let (_t2, col2, mut app2) = app_with_card(&front_ws, "A");
    let _ = rendered(&app2, 20, 12);
    for _ in 0..200 {
        app2.handle(&col2, StudyInput::ScrollDown, NOW).unwrap();
    }
    let bottom2 = rendered(&app2, 20, 12);
    assert!(bottom2.contains("END_U3000"), "{bottom2}");

    // Tabs in code / text at width 6 ("a a\tbbbbbb" wraps to 3 rows, not 2)
    let front_tab = format!("{}\n\nENDTAB", "a a\tbbbbbb\n\n".repeat(6));
    let (_t3, col3, mut app3) = app_with_card(&front_tab, "A");
    let _ = rendered(&app3, 6, 10);
    for _ in 0..200 {
        app3.handle(&col3, StudyInput::ScrollDown, NOW).unwrap();
    }
    let bottom3 = rendered(&app3, 6, 10);
    assert!(bottom3.contains("ENDTAB"), "{bottom3}");
}

#[test]
fn scroll_up_responds_immediately_after_resizing_taller() {
    let front = (1..=30)
        .map(|i| format!("Line {i:02}"))
        .collect::<Vec<_>>()
        .join("\n\n");
    let (_temp, collection, mut app) = app_with_card(&front, "Back");
    let _ = rendered(&app, 40, 8);
    for _ in 0..80 {
        app.handle(&collection, StudyInput::ScrollDown, NOW)
            .unwrap();
    }
    let at_bottom_large = rendered(&app, 40, 13);
    app.handle(&collection, StudyInput::ScrollUp, NOW + 1)
        .unwrap();
    let after_one_up = rendered(&app, 40, 13);
    assert_ne!(
        at_bottom_large, after_one_up,
        "first ScrollUp after resizing taller must scroll immediately"
    );
}

#[test]
fn markdown_preserves_angle_bracket_generics_and_suppresses_nested_image_alt_links() {
    let (_t1, _c1, app1) = app_with_card("What is Pin<P> and Vec<String>?", "Prevents moving");
    let frame1 = rendered(&app1, 80, 14);
    assert!(
        frame1.contains("What is Pin<P> and Vec<String>?"),
        "{frame1}"
    );

    let (_t2, _c2, app2) = app_with_card(
        "![see [ref](https://inner.example)](asset:1234) ![clip [x](asset:5678)](asset:9999)",
        "Back",
    );
    let frame2 = rendered(&app2, 100, 14);
    assert!(frame2.contains("[image/GIF: asset:1234]"), "{frame2}");
    assert!(frame2.contains("[image/GIF: asset:9999]"), "{frame2}");
    assert!(!frame2.contains("https://inner.example"), "{frame2}");
    assert!(!frame2.contains("[]"), "{frame2}");
}
