#![no_main]

use std::sync::{Mutex, OnceLock};

use libfuzzer_sys::fuzz_target;
use rem_core::Collection;
use tempfile::TempDir;

struct FuzzDb {
    _dir: TempDir,
    coll: Collection,
}

fn seeded_collection() -> &'static Mutex<FuzzDb> {
    static DB: OnceLock<Mutex<FuzzDb>> = OnceLock::new();
    DB.get_or_init(|| {
        let dir = TempDir::new().expect("tempdir");
        let coll = Collection::open(dir.path().join("fuzz.sqlite")).expect("collection");
        let deck = coll.create_deck("CS::Rust", 1_000).expect("deck");
        let _ = coll.create_card(
            &deck.id,
            "What is {{c1::ownership}} in Rust? `Arc<Mutex<T>>`",
            "Memory safety without GC. 日本語テスト 汉字",
            vec!["rust".into(), "systems".into(), "cjk".into()],
            1_001,
        );
        let _ = coll.create_card(
            &deck.id,
            "snake_case_identifier and \"quoted\" + (parens) * OR NOT",
            "FTS5 special operators test",
            vec!["search".into()],
            1_002,
        );
        Mutex::new(FuzzDb { _dir: dir, coll })
    })
}

fuzz_target!(|data: &[u8]| {
    let Ok(query) = std::str::from_utf8(data) else {
        return;
    };
    let db = seeded_collection().lock().unwrap();
    // Arbitrary UTF-8 search queries must never panic or cause an unhandled SQLite FTS5 syntax error
    let result = db.coll.search_cards(query, None, 20);
    assert!(
        result.is_ok(),
        "search_cards failed on query {query:?}: {result:?}"
    );
});
