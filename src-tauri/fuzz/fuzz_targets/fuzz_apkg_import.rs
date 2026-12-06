#![no_main]

use std::sync::{Mutex, OnceLock};

use libfuzzer_sys::fuzz_target;
use rem_core::Collection;
use tempfile::TempDir;

struct FuzzDb {
    _dir: TempDir,
    coll: Collection,
}

fn apkg_collection() -> &'static Mutex<FuzzDb> {
    static DB: OnceLock<Mutex<FuzzDb>> = OnceLock::new();
    DB.get_or_init(|| {
        let dir = TempDir::new().expect("tempdir");
        let coll = Collection::open(dir.path().join("apkg-fuzz.sqlite")).expect("collection");
        Mutex::new(FuzzDb { _dir: dir, coll })
    })
}

fuzz_target!(|data: &[u8]| {
    if data.len() > 256 * 1024 {
        return;
    }

    let db = apkg_collection().lock().unwrap();
    let _ = db.coll.preview_apkg_bytes(data, 1_700_000_000_000);
    let _ = db.coll.import_apkg_bytes(data, 1_700_000_000_000);
});
