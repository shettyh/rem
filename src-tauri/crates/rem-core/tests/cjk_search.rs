use std::time::Instant;

use proptest::prelude::*;
use rem_core::{
    CardPatch, Collection, DraftDecision, DraftProposalOutcome, DraftResolution, NewCardInput,
    NewDraftInput, ProposalMetadata, ProposalMode, CURRENT_SCHEMA_VERSION,
};
use rusqlite::Connection;
use tempfile::tempdir;

const NOW: i64 = 1_764_600_000_000;

fn hit_ids(collection: &Collection, query: &str, deck_id: Option<&str>) -> Vec<String> {
    collection
        .search_cards(query, deck_id, 50)
        .unwrap()
        .into_iter()
        .map(|h| h.card.id)
        .collect()
}

#[test]
fn japanese_substrings_in_spaceless_sentences_match_and_rank_without_false_positives() {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("ja.sqlite3")).unwrap();
    let deck = collection.create_deck("Japanese", NOW).unwrap();

    // Regression for unicode61 prefix-only bug: `short` starts with `勉強` while `long` contains
    // `勉強` in the middle of a space-less sentence. Both must match, with `short` ranked first.
    let short = collection
        .create_card(
            &deck.id,
            "勉強する",
            "to study",
            vec!["動詞".into()],
            NOW + 1,
        )
        .unwrap();
    let long = collection
        .create_card(
            &deck.id,
            "毎日日本語の勉強をしています。",
            "I study Japanese every day.",
            vec!["日本語".into(), "JLPT-N5".into()],
            NOW + 2,
        )
        .unwrap();
    let special = collection
        .create_card(
            &deck.id,
            "コーヒーを飲みながら日々のメモを書く（Ｎ５・ｶﾀｶﾅ）",
            "Writing daily notes while drinking coffee.",
            vec!["習慣".into()],
            NOW + 3,
        )
        .unwrap();

    // Multi-char substring in the middle AND start of sentences.
    let study_hits = hit_ids(&collection, "勉強", None);
    assert_eq!(study_hits, vec![short.id.clone(), long.id.clone()]);

    // Single-character CJK queries.
    assert!(hit_ids(&collection, "勉", None).contains(&long.id));
    assert!(hit_ids(&collection, "語", None).contains(&long.id));
    assert!(hit_ids(&collection, "飲", None).contains(&special.id));

    // Multi-char substring spanning kanji + hiragana.
    assert_eq!(
        hit_ids(&collection, "日本語の勉強", None),
        vec![long.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "しています", None),
        vec![long.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "毎日日本語", None),
        vec![long.id.clone()]
    );

    // Katakana with prolonged sound mark `ー`, iteration mark `々`, halfwidth katakana, fullwidth ASCII.
    assert_eq!(
        hit_ids(&collection, "コーヒー", None),
        vec![special.id.clone()]
    );
    assert_eq!(hit_ids(&collection, "日々", None), vec![special.id.clone()]);
    assert_eq!(hit_ids(&collection, "ｶﾀｶﾅ", None), vec![special.id.clone()]);
    assert_eq!(
        hit_ids(&collection, "Ｎ５", None),
        vec![long.id.clone(), special.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "N5", None),
        vec![long.id.clone(), special.id.clone()]
    );

    // CJK prose punctuation (`。`, `・`, `（`, `）`) works naturally.
    assert_eq!(
        hit_ids(&collection, "しています。", None),
        vec![long.id.clone()]
    );

    // Non-adjacent characters as a single contiguous query MUST NOT falsely match...
    assert!(hit_ids(&collection, "日強", None).is_empty());
    // ...while space-separated terms match cards containing both terms anywhere.
    assert_eq!(
        hit_ids(&collection, "日本 勉強", None),
        vec![long.id.clone()]
    );
    assert_eq!(hit_ids(&collection, "日 強", None), vec![long.id.clone()]);

    // CJK tag search works for full tag and substring of tag.
    assert_eq!(hit_ids(&collection, "動詞", None), vec![short.id.clone()]);
    assert_eq!(hit_ids(&collection, "習慣", None), vec![special.id.clone()]);
    assert_eq!(hit_ids(&collection, "本語", None), vec![long.id.clone()]);
}

#[test]
fn japanese_furigana_matches_kanji_readings_okurigana_cloze_and_literal_markup() {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("furigana.sqlite3")).unwrap();
    let deck = collection.create_deck("JLPT::N5", NOW).unwrap();

    let answer_card = collection
        .create_card(
            &deck.id,
            "{答|こた}えに **{丸|まる}** をつける",
            "{正解|せいかい}を{選|えら}ぶ",
            vec!["語彙".into()],
            NOW + 1,
        )
        .unwrap();
    let eat_card = collection
        .create_card(
            &deck.id,
            "{食|た}べる",
            "to eat",
            vec!["動詞".into()],
            NOW + 2,
        )
        .unwrap();
    let split_kanji = collection
        .create_card(
            &deck.id,
            "{日本|にほん}{語|ご}の{勉強|べんきょう}",
            "Japanese study",
            vec![],
            NOW + 3,
        )
        .unwrap();
    let cross_column = collection
        .create_card(&deck.id, "{犬|いぬ}", "{猫|ねこ}", vec![], NOW + 4)
        .unwrap();
    let code_and_math = collection
        .create_card(
            &deck.id,
            "Keep `{答|こた}` in code and set `{x | x > 0}` with {星|ほし}",
            "Math set notation {x | x > 0}",
            vec![],
            NOW + 5,
        )
        .unwrap();
    let cloze_cards = collection
        .create_card_or_cloze(
            &deck.id,
            "{{c1::{東京|とうきょう}}}は{{c2::{首都|しゅと}}}です",
            "Tokyo is the capital",
            vec!["地理".into()],
            NOW + 6,
        )
        .unwrap();
    assert_eq!(cloze_cards.len(), 2);

    // Kanji / stripped-base queries across adjacent furigana and okurigana.
    assert_eq!(
        hit_ids(&collection, "答え", None),
        vec![answer_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "答えに丸をつける", None),
        vec![answer_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "食べる", None),
        vec![eat_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "日本語", None),
        vec![split_kanji.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "日本語の勉強", None),
        vec![split_kanji.id.clone()]
    );

    // Kana reading queries (front and back, contiguous across multiple `{base|reading}` blocks).
    assert_eq!(
        hit_ids(&collection, "こたえ", None),
        vec![answer_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "こたえにまるをつける", None),
        vec![answer_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "せいかい", None),
        vec![answer_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "えらぶ", None),
        vec![answer_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "たべる", None),
        vec![eat_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "にほんご", None),
        vec![split_kanji.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "にほんごのべんきょう", None),
        vec![split_kanji.id.clone()]
    );

    // Mixed kanji + reading query across surfaces.
    assert_eq!(
        hit_ids(&collection, "日本 べんきょう", None),
        vec![split_kanji.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "答え せいかい", None),
        vec![answer_card.id.clone()]
    );

    // Literal furigana markup falls back to LIKE cleanly.
    let literal_hits = hit_ids(&collection, "{答|こた}", None);
    assert!(literal_hits.contains(&answer_card.id));
    assert!(literal_hits.contains(&code_and_math.id));

    // Reading columns must NOT bleed phrases across front (`いぬ`) and back (`ねこ`).
    assert_eq!(
        hit_ids(&collection, "いぬ", None),
        vec![cross_column.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "ねこ", None),
        vec![cross_column.id.clone()]
    );
    assert!(hit_ids(&collection, "ぬね", None).is_empty());

    // Code spans keep `{答|こた}` literal while furigana outside code (`{星|ほし}`) works.
    assert_eq!(
        hit_ids(&collection, "ほし", None),
        vec![code_and_math.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "{x | x > 0}", None),
        vec![code_and_math.id.clone()]
    );

    // Cloze cards with nested furigana match both kanji and readings.
    assert_eq!(hit_ids(&collection, "東京", None).len(), 2);
    assert_eq!(hit_ids(&collection, "とうきょう", None).len(), 2);
    assert_eq!(hit_ids(&collection, "しゅと", None).len(), 2);

    // Rationale with furigana (via accepted draft) is also searchable by kanji & reading.
    let proposed = collection
        .propose_drafts(
            &deck.id,
            vec![NewDraftInput {
                front: "Rationale test card".into(),
                back: "Answer".into(),
                tags: vec![],
                rationale: Some("{復習|ふくしゅう}のために追加した".into()),
                sources: vec![],
            }],
            ProposalMetadata::default(),
            NOW + 10,
            ProposalMode::Create,
        )
        .unwrap();
    let draft = match &proposed.outcomes[0] {
        DraftProposalOutcome::Created(d) => d.clone(),
        other => panic!("unexpected draft outcome: {other:?}"),
    };
    let accepted = match collection
        .resolve_draft(
            &draft.id,
            draft.revision,
            DraftDecision::Accept {
                deck_id: deck.id.clone(),
                card: NewCardInput {
                    front: draft.front,
                    back: draft.back,
                    tags: draft.tags,
                },
            },
            NOW + 11,
        )
        .unwrap()
    {
        DraftResolution::Accepted(card) => card,
        other => panic!("unexpected resolution: {other:?}"),
    };
    assert_eq!(
        hit_ids(&collection, "復習", None),
        vec![accepted.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "ふくしゅう", None),
        vec![accepted.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "追加した", None),
        vec![accepted.id.clone()]
    );
}

#[test]
fn chinese_korean_and_mixed_cjk_latin_queries_work_across_all_fields() {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("cjk_mixed.sqlite3")).unwrap();
    let zh_deck = collection.create_deck("Chinese", NOW).unwrap();
    let ko_deck = collection.create_deck("Korean", NOW + 1).unwrap();
    let tech_deck = collection.create_deck("Systems", NOW + 2).unwrap();

    let zh_simp = collection
        .create_card(
            &zh_deck.id,
            "人工智能和机器学习的发展",
            "Development of AI and machine learning",
            vec!["中文词汇".into()],
            NOW + 3,
        )
        .unwrap();
    let zh_trad = collection
        .create_card(
            &zh_deck.id,
            "繁體中文學習筆記",
            "Traditional Chinese study notes",
            vec!["筆記".into()],
            NOW + 4,
        )
        .unwrap();
    let ko_spaced = collection
        .create_card(
            &ko_deck.id,
            "한국어 공부를 시작했습니다",
            "Started studying Korean",
            vec!["한국어".into()],
            NOW + 5,
        )
        .unwrap();
    let ko_mixed = collection
        .create_card(
            &tech_deck.id,
            "FSRS알고리즘으로 기억력을 최적화한다",
            "Optimizes memory with FSRS",
            vec!["알고리즘".into()],
            NOW + 6,
        )
        .unwrap();
    let ja_mixed = collection
        .create_card(
            &tech_deck.id,
            "Rustで非同期処理を書く",
            "Writing async code in Rust with Pin<P>",
            vec!["非同期".into()],
            NOW + 7,
        )
        .unwrap();
    let zh_mixed = collection
        .create_card(
            &tech_deck.id,
            "学习Rust编程语言",
            "Learning the Rust programming language",
            vec!["编程".into()],
            NOW + 8,
        )
        .unwrap();

    // Chinese (Simplified & Traditional).
    assert_eq!(hit_ids(&collection, "机器", None), vec![zh_simp.id.clone()]);
    assert_eq!(
        hit_ids(&collection, "机器学习", None),
        vec![zh_simp.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "人工智能 发展", None),
        vec![zh_simp.id.clone()]
    );
    assert_eq!(hit_ids(&collection, "智", None), vec![zh_simp.id.clone()]);
    assert!(hit_ids(&collection, "人习", None).is_empty());
    assert_eq!(
        hit_ids(&collection, "中文词汇", None),
        vec![zh_simp.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "中文學習", None),
        vec![zh_trad.id.clone()]
    );

    // Korean (Hangul stem inside particle-attached token & multi-term).
    assert_eq!(
        hit_ids(&collection, "공부", None),
        vec![ko_spaced.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "시작", None),
        vec![ko_spaced.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "한국어 시작", None),
        vec![ko_spaced.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "최적화", None),
        vec![ko_mixed.id.clone()]
    );

    // Mixed CJK + Latin: pure Latin sandwiched between CJK matches!
    let rust_hits = hit_ids(&collection, "Rust", None);
    assert!(rust_hits.contains(&ja_mixed.id));
    assert!(rust_hits.contains(&zh_mixed.id));

    // Mixed CJK + Latin: space-separated (either order) & contiguous no-space queries.
    assert_eq!(
        hit_ids(&collection, "Rust 非同期", None),
        vec![ja_mixed.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "非同期 Rust", None),
        vec![ja_mixed.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "Rustで非同期", None),
        vec![ja_mixed.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "Rust 编程", None),
        vec![zh_mixed.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "学习Rust", None),
        vec![zh_mixed.id.clone()]
    );
    // Incremental prefix typing after CJK (`学习Ru` -> matches `学习Rust编程语言`).
    assert_eq!(
        hit_ids(&collection, "学习Ru", None),
        vec![zh_mixed.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "Rust编程", None),
        vec![zh_mixed.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "FSRS알고리즘", None),
        vec![ko_mixed.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "FSRS 알고리즘", None),
        vec![ko_mixed.id.clone()]
    );

    // Deck filter + code-punctuation fallback still work alongside CJK.
    assert_eq!(hit_ids(&collection, "中文", Some(&zh_deck.id)).len(), 2);
    assert!(hit_ids(&collection, "中文", Some(&ko_deck.id)).is_empty());
    assert_eq!(
        hit_ids(&collection, "Pin<P>", None),
        vec![ja_mixed.id.clone()]
    );

    // Updating a CJK card re-indexes FTS cleanly.
    collection
        .update_card(
            &zh_mixed.id,
            CardPatch {
                front: Some("学习Go并发编程".into()),
                ..CardPatch::default()
            },
            NOW + 9,
        )
        .unwrap();
    assert!(hit_ids(&collection, "学习Rust", None).is_empty());
    assert_eq!(
        hit_ids(&collection, "并发编程", None),
        vec![zh_mixed.id.clone()]
    );
}

#[test]
fn latin_bm25_ranking_diacritics_and_cyrillic_remain_intact() {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("latin_rank.sqlite3")).unwrap();
    let deck = collection.create_deck("General", NOW).unwrap();

    // Long card created NEWER (higher updated_at) mentions `ownership` once.
    let verbose = collection
        .create_card(
            &deck.id,
            "A long background essay about memory management systems across many programming languages mentioning ownership briefly at the end",
            "Detailed historical comparison of garbage collection, reference counting, and manual allocation strategies.",
            vec!["systems".into()],
            NOW + 100,
        )
        .unwrap();
    // Focused card created OLDER mentions `ownership` prominently — BM25 must rank it first.
    let focused = collection
        .create_card(
            &deck.id,
            "Rust ownership rules",
            "Ownership ensures memory safety via a single owner.",
            vec!["ownership".into()],
            NOW + 1,
        )
        .unwrap();
    let accented = collection
        .create_card(
            &deck.id,
            "Café résumé naïve",
            "Привет мир программирование",
            vec![],
            NOW + 2,
        )
        .unwrap();

    let hits = hit_ids(&collection, "ownership", None);
    assert_eq!(hits, vec![focused.id.clone(), verbose.id.clone()]);

    // Prefix search, diacritic folding, and Cyrillic case-folding.
    assert_eq!(
        hit_ids(&collection, "cafe", None),
        vec![accented.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "привет", None),
        vec![accented.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "программ", None),
        vec![accented.id.clone()]
    );
}

#[test]
fn schema_v8_migrates_to_v9_and_backfills_cjk_and_furigana_search() {
    let temp = tempdir().unwrap();
    let db_path = temp.path().join("legacy_v8.sqlite3");

    // Create a collection, then downgrade its FTS table + user_version to the legacy v8 shape.
    let collection = Collection::open(&db_path).unwrap();
    let deck = collection.create_deck("Languages", NOW).unwrap();
    let ja_card = collection
        .create_card(
            &deck.id,
            "{答|こた}えに{丸|まる}をつける",
            "日本語の勉強",
            vec!["単語".into()],
            NOW + 1,
        )
        .unwrap();
    let zh_card = collection
        .create_card(&deck.id, "人工智能和机器学习", "AI and ML", vec![], NOW + 2)
        .unwrap();
    let rev_before = collection.sync_revision().unwrap();
    drop(collection);

    {
        let raw = Connection::open(&db_path).unwrap();
        raw.execute_batch(
            "
            DROP TRIGGER IF EXISTS cards_fts_ai;
            DROP TRIGGER IF EXISTS cards_fts_ad;
            DROP TRIGGER IF EXISTS cards_fts_au;
            DROP TABLE IF EXISTS cards_fts_map;
            DROP TABLE IF EXISTS cards_fts;

            CREATE VIRTUAL TABLE cards_fts USING fts5(
                card_id UNINDEXED,
                front,
                back,
                tags,
                rationale,
                tokenize='unicode61'
            );
            CREATE TABLE cards_fts_map (
                card_id TEXT PRIMARY KEY,
                fts_rowid INTEGER NOT NULL
            );
            INSERT INTO cards_fts(card_id, front, back, tags, rationale)
            SELECT id, front, back, tags_json, COALESCE(rationale, '') FROM cards;
            INSERT INTO cards_fts_map(card_id, fts_rowid)
            SELECT card_id, rowid FROM cards_fts;
            PRAGMA user_version = 8;
            ",
        )
        .unwrap();
    }

    // Reopening migrates v8 -> v9, rebuilds cards_fts without touching sync_revision, and
    // immediately supports CJK substring + furigana reading search.
    let migrated = Collection::open(&db_path).unwrap();
    assert_eq!(migrated.sync_revision().unwrap(), rev_before);

    let raw = Connection::open(&db_path).unwrap();
    let version: u32 = raw
        .pragma_query_value(None, "user_version", |row| row.get(0))
        .unwrap();
    assert_eq!(version, CURRENT_SCHEMA_VERSION);
    assert!(version >= 9);

    assert_eq!(
        hit_ids(&migrated, "答えに丸", None),
        vec![ja_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&migrated, "こたえにまる", None),
        vec![ja_card.id.clone()]
    );
    assert_eq!(hit_ids(&migrated, "勉強", None), vec![ja_card.id.clone()]);
    assert_eq!(
        hit_ids(&migrated, "机器学习", None),
        vec![zh_card.id.clone()]
    );
}

#[test]
fn adversarial_unclosed_braces_and_backticks_stay_linear_time() {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("adversarial.sqlite3")).unwrap();
    let deck = collection.create_deck("Stress", NOW).unwrap();

    let payloads = [
        "{".repeat(10_000) + "|a",
        "`".repeat(10_000) + "{漢|かん}",
        "{|".repeat(5_000),
        "` `` ``` ```` ".repeat(800) + "{日本|にほん}",
    ];
    let start = Instant::now();
    for (idx, payload) in payloads.iter().enumerate() {
        collection
            .create_card(&deck.id, payload, "ok", vec![], NOW + idx as i64)
            .unwrap();
    }
    assert!(
        start.elapsed().as_secs_f64() < 2.0,
        "furigana indexing took too long: {:?}",
        start.elapsed()
    );
    assert!(!hit_ids(&collection, "にほん", None).is_empty());
}

#[test]
fn prose_punctuation_cloze_boundaries_unmatched_backticks_and_nfd_kana_match_via_fts() {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("regressions.sqlite3")).unwrap();
    let deck = collection.create_deck("Regressions", NOW).unwrap();

    // M1: Furigana + Chinese prose punctuation queries stay on FTS5.
    let furi_card = collection
        .create_card(
            &deck.id,
            "{答|こた}え — {日本|にほん}{語|ご} N5",
            "Answer for Japanese N5",
            vec![],
            NOW + 1,
        )
        .unwrap();
    let zh_book = collection
        .create_card(
            &deck.id,
            "《红楼梦》是中国古典名著",
            "Dream of the Red Chamber",
            vec![],
            NOW + 2,
        )
        .unwrap();

    assert_eq!(
        hit_ids(&collection, "答え?", None),
        vec![furi_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "日本語 (N5)", None),
        vec![furi_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "“答え”", None),
        vec![furi_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "《红楼梦》", None),
        vec![zh_book.id.clone()]
    );

    // M2: Unmatched backtick before a fenced code block or blank-line break does not swallow furigana.
    let backtick_card = collection
        .create_card(
            &deck.id,
            "Note with stray ` and {桜|さくら}\n```\nlet x = `{隠|かく}す`;\n```\n\nNext paragraph ` and {月|つき}",
            "Cherry blossom and moon",
            vec![],
            NOW + 3,
        )
        .unwrap();
    assert_eq!(
        hit_ids(&collection, "さくら", None),
        vec![backtick_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "つき", None),
        vec![backtick_card.id.clone()]
    );
    // Furigana inside the fenced code block remains literal (not expanded across `{隠|かく}す`).
    assert!(hit_ids(&collection, "隠す", None).is_empty());

    // M4: Cloze boundaries unwrap before CJK/furigana FTS indexing.
    let cloze_cards = collection
        .create_card_or_cloze(
            &deck.id,
            "{{c1::{東京|とうきょう}::日本の都市}}は{{c2::{首都|しゅと}}}です",
            "Tokyo is the capital",
            vec![],
            NOW + 4,
        )
        .unwrap();
    assert_eq!(cloze_cards.len(), 2);
    assert_eq!(hit_ids(&collection, "東京は首都です", None).len(), 2);
    assert_eq!(
        hit_ids(&collection, "とうきょうはしゅとです", None).len(),
        2
    );
    assert_eq!(hit_ids(&collection, "日本の都市", None).len(), 2);

    // Low: NFD and NFC Japanese voiced/semi-voiced kana match interchangeably.
    let nfd_card = collection
        .create_card(
            &deck.id,
            "か\u{3099}っこうて\u{3099}は\u{309A}んを食へ\u{3099}る",
            "Eat bread at school",
            vec![],
            NOW + 5,
        )
        .unwrap();
    let nfc_card = collection
        .create_card(
            &deck.id,
            "バイオリンとピアノ",
            "Violin and piano",
            vec![],
            NOW + 6,
        )
        .unwrap();
    assert_eq!(
        hit_ids(&collection, "がっこうでぱん", None),
        vec![nfd_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "か\u{3099}っこう", None),
        vec![nfd_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "ハ\u{3099}イオリン", None),
        vec![nfc_card.id.clone()]
    );
    assert_eq!(
        hit_ids(&collection, "ヒ\u{309A}アノ", None),
        vec![nfc_card.id.clone()]
    );
}

fn cjk_char_strategy() -> impl Strategy<Value = char> {
    prop_oneof![
        Just('日'),
        Just('本'),
        Just('語'),
        Just('勉'),
        Just('強'),
        Just('学'),
        Just('習'),
        Just('の'),
        Just('を'),
        Just('し'),
        Just('て'),
        Just('コ'),
        Just('ー'),
        Just('ヒ'),
        Just('机'),
        Just('器'),
        Just('人'),
        Just('工'),
        Just('한'),
        Just('국'),
        Just('어'),
        Just('공'),
        Just('부'),
    ]
}

fn furigana_pair_strategy() -> impl Strategy<Value = (&'static str, &'static str)> {
    prop_oneof![
        Just(("日本", "にほん")),
        Just(("語", "ご")),
        Just(("勉強", "べんきょう")),
        Just(("答", "こた")),
        Just(("丸", "まる")),
        Just(("食", "た")),
        Just(("東京", "とうきょう")),
        Just(("猫", "ねこ")),
    ]
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(32))]

    #[test]
    fn prop_any_cjk_substring_finds_its_card_and_absent_phrase_does_not(
        chars in prop::collection::vec(cjk_char_strategy(), 3..=12),
        start_idx in 0usize..12,
        sub_len in 1usize..=5,
        latin_prefix in prop::option::of("[A-Za-z]{2,6}"),
        latin_suffix in prop::option::of("[A-Za-z]{2,6}"),
    ) {
        let len = chars.len();
        let start = start_idx % len;
        let end = (start + sub_len).min(len);
        let cjk_sentence: String = chars.iter().collect();
        let needle: String = chars[start..end].iter().collect();

        let front = format!(
            "{}{}{}",
            latin_prefix.as_deref().unwrap_or(""),
            cjk_sentence,
            latin_suffix.as_deref().unwrap_or("")
        );

        let temp = tempdir().unwrap();
        let collection = Collection::open(temp.path().join("prop_cjk.sqlite3")).unwrap();
        let deck = collection.create_deck("Prop", NOW).unwrap();
        let target = collection
            .create_card(&deck.id, &front, "back", vec![], NOW + 1)
            .unwrap();
        // Distractor card using completely disjoint CJK characters.
        let _distractor = collection
            .create_card(&deck.id, "桜山川海空星花鳥風月", "distractor", vec![], NOW + 2)
            .unwrap();

        let hits = hit_ids(&collection, &needle, None);
        prop_assert!(
            hits.contains(&target.id),
            "needle {needle:?} missed front {front:?}; hits={hits:?}"
        );

        // Mixed CJK + Latin query when a Latin side is present.
        if let Some(ref lp) = latin_prefix {
            let mixed_query = format!("{lp} {needle}");
            let mixed_hits = hit_ids(&collection, &mixed_query, None);
            prop_assert!(
                mixed_hits.contains(&target.id),
                "mixed query {mixed_query:?} missed front {front:?}"
            );
        }

        // Absent CJK phrase drawn from disjoint characters must not match `target`.
        let absent_hits = hit_ids(&collection, "桜花", None);
        prop_assert!(!absent_hits.contains(&target.id));
    }

    #[test]
    fn prop_furigana_cards_match_any_base_or_reading_substring(
        pairs in prop::collection::vec(furigana_pair_strategy(), 1..=4),
        joiner in prop_oneof![Just(""), Just("の"), Just("えに"), Just("べる")],
        base_start in 0usize..16,
        base_len in 1usize..=4,
        read_start in 0usize..24,
        read_len in 1usize..=4,
    ) {
        let mut raw = String::new();
        let mut plain_base = String::new();
        let mut plain_reading = String::new();

        for (idx, (base, reading)) in pairs.iter().enumerate() {
            if idx > 0 {
                raw.push_str(joiner);
                plain_base.push_str(joiner);
                plain_reading.push_str(joiner);
            }
            raw.push('{');
            raw.push_str(base);
            raw.push('|');
            raw.push_str(reading);
            raw.push('}');
            plain_base.push_str(base);
            plain_reading.push_str(reading);
        }

        let base_chars: Vec<char> = plain_base.chars().collect();
        let b_start = base_start % base_chars.len();
        let b_end = (b_start + base_len).min(base_chars.len());
        let base_needle: String = base_chars[b_start..b_end].iter().collect();

        let read_chars: Vec<char> = plain_reading.chars().collect();
        let r_start = read_start % read_chars.len();
        let r_end = (r_start + read_len).min(read_chars.len());
        let read_needle: String = read_chars[r_start..r_end].iter().collect();

        let temp = tempdir().unwrap();
        let collection = Collection::open(temp.path().join("prop_furi.sqlite3")).unwrap();
        let deck = collection.create_deck("Furi", NOW).unwrap();
        let card = collection
            .create_card(&deck.id, &raw, "meaning", vec![], NOW + 1)
            .unwrap();

        prop_assert!(
            hit_ids(&collection, &base_needle, None).contains(&card.id),
            "base needle {base_needle:?} missed raw {raw:?} (base={plain_base:?})"
        );
        prop_assert!(
            hit_ids(&collection, &read_needle, None).contains(&card.id),
            "reading needle {read_needle:?} missed raw {raw:?} (reading={plain_reading:?})"
        );
    }

    #[test]
    fn prop_arbitrary_unicode_queries_never_error_or_panic(
        query in ".*",
    ) {
        let temp = tempdir().unwrap();
        let collection = Collection::open(temp.path().join("prop_fuzz.sqlite3")).unwrap();
        let deck = collection.create_deck("Fuzz", NOW).unwrap();
        collection
            .create_card(
                &deck.id,
                "Rust {日本|にほん}{語|ご} 人工智能 한국어 Pin<P>",
                "AND OR NOT NEAR \"quoted\" 100%",
                vec!["tag".into()],
                NOW + 1,
            )
            .unwrap();

        let res = collection.search_cards(&query, None, 20);
        prop_assert!(res.is_ok(), "query {query:?} returned error: {res:?}");
    }
}
