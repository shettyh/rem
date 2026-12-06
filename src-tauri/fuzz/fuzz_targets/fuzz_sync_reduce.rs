#![no_main]

use libfuzzer_sys::fuzz_target;
use rem_sync_reduce::{
    asset_refs, normalize_card_tags, normalize_deck_name, normalize_user_tags, Hlc, SnapshotReducer,
};

fuzz_target!(|data: &[u8]| {
    let Ok(text) = std::str::from_utf8(data) else {
        return;
    };

    // HLC parsing & round-trip invariant
    if let Ok(hlc) = Hlc::parse(text) {
        let formatted = hlc.to_string();
        assert_eq!(
            Hlc::parse(&formatted).expect("formatted HLC must re-parse"),
            hlc
        );
    }

    // Pure string/tag/deck/asset helpers must never panic
    let _ = normalize_deck_name(text);
    let _ = asset_refs(text);
    let parts: Vec<String> = text.split(',').take(16).map(str::to_owned).collect();
    let _ = normalize_card_tags(parts.clone());
    let _ = normalize_user_tags(&parts);

    // SnapshotReducer JSON ingestion (both snapshot hydration and op-chunk reduction)
    if let Ok(reducer) = SnapshotReducer::from_snapshot_json(Some(text)) {
        let snap = reducer.finish();
        let reencoded = serde_json::to_string(&snap).expect("snapshot must serialize");
        let reparsed = SnapshotReducer::from_snapshot_json(Some(&reencoded))
            .expect("re-serialized snapshot must re-hydrate")
            .finish();
        assert_eq!(reparsed, snap);
    }

    let mut reducer = SnapshotReducer::new();
    let _ = reducer.push_ops_chunk_json(text);
    let _ = reducer.referenced_assets();
    let _ = reducer.finish();
});
