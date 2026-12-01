use rem_core::{CardPatch, Collection, DailyField, DailyIncrement, Grade, ReviewCommit};
use tempfile::tempdir;

fn collection() -> (tempfile::TempDir, Collection) {
    let temp = tempdir().unwrap();
    let collection = Collection::open(temp.path().join("collection.sqlite3")).unwrap();
    (temp, collection)
}

#[test]
fn review_commit_updates_card_counter_and_optional_log_atomically() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("History", 100).unwrap();
    let card = collection
        .create_card(&deck.id, "Q", "A", vec![], 110)
        .unwrap();
    let scheduling = rem_core::FsrsState {
        stability: 3.0,
        difficulty: 5.0,
        reps: 1,
        state: 2,
        last_review: Some(200),
        due: 86_400_200,
        ..card.scheduling.clone()
    };

    let log = collection
        .commit_review(ReviewCommit {
            card_id: card.id.clone(),
            deck_id: deck.id.clone(),
            patch: CardPatch {
                scheduling: Some(scheduling.clone()),
                ..CardPatch::default()
            },
            reviewed_at: 200,
            fsrs_grade: Some(Grade::Good),
            daily: Some(DailyIncrement {
                day: "2026-08-08".into(),
                field: DailyField::NewIntroduced,
            }),
        })
        .unwrap()
        .unwrap();

    assert_eq!(
        collection.get_card(&card.id).unwrap().unwrap().scheduling,
        scheduling
    );
    assert_eq!(log.deck_id, deck.id);
    assert_eq!(log.card_id, card.id);
    assert_eq!(log.reviewed_at, 200);
    assert_eq!(log.grade, Grade::Good);
    assert_eq!(collection.list_review_logs(&deck.id).unwrap(), vec![log]);
    assert_eq!(
        collection.get_daily_stat(&deck.id, "2026-08-08").unwrap(),
        (1, 0)
    );
}

#[test]
fn fixed_steps_accumulate_daily_counters_without_optimizer_logs() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Steps", 100).unwrap();
    let card = collection
        .create_card(&deck.id, "Q", "A", vec![], 110)
        .unwrap();

    for field in [DailyField::NewIntroduced, DailyField::ReviewsDone] {
        collection
            .commit_review(ReviewCommit {
                card_id: card.id.clone(),
                deck_id: deck.id.clone(),
                patch: CardPatch::default(),
                reviewed_at: 120,
                fsrs_grade: None,
                daily: Some(DailyIncrement {
                    day: "2026-08-08".into(),
                    field,
                }),
            })
            .unwrap();
    }

    assert!(collection.list_review_logs(&deck.id).unwrap().is_empty());
    assert_eq!(
        collection.get_daily_stat(&deck.id, "2026-08-08").unwrap(),
        (1, 1)
    );
    assert_eq!(
        collection.get_daily_stat(&deck.id, "other").unwrap(),
        (0, 0)
    );
}

#[test]
fn invalid_review_ownership_rolls_back_every_effect() {
    let (_temp, collection) = collection();
    let owner = collection.create_deck("Owner", 100).unwrap();
    let other = collection.create_deck("Other", 101).unwrap();
    let card = collection
        .create_card(&owner.id, "Q", "A", vec![], 110)
        .unwrap();
    let revision = collection.sync_revision().unwrap();

    let result = collection.commit_review(ReviewCommit {
        card_id: card.id.clone(),
        deck_id: other.id.clone(),
        patch: CardPatch {
            front: Some("changed".into()),
            ..CardPatch::default()
        },
        reviewed_at: 200,
        fsrs_grade: Some(Grade::Again),
        daily: Some(DailyIncrement {
            day: "2026-08-08".into(),
            field: DailyField::ReviewsDone,
        }),
    });

    assert!(result.is_err());
    assert_eq!(collection.get_card(&card.id).unwrap(), Some(card));
    assert!(collection.list_review_logs(&other.id).unwrap().is_empty());
    assert_eq!(
        collection.get_daily_stat(&other.id, "2026-08-08").unwrap(),
        (0, 0)
    );
    assert_eq!(collection.sync_revision().unwrap(), revision);
}

#[test]
fn assets_are_content_addressed_deduplicated_and_swept_by_card_references() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Images", 100).unwrap();

    let used = collection.put_asset(&[1, 2, 3], "image/png", 110).unwrap();
    let duplicate = collection.put_asset(&[1, 2, 3], "image/gif", 120).unwrap();
    let orphan = collection.put_asset(&[4], "image/png", 130).unwrap();

    assert_eq!(
        used.hash,
        "039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81"
    );
    assert_eq!(duplicate, used);
    collection
        .create_card(
            &deck.id,
            &format!("![diagram](asset:{})", used.hash),
            "A",
            vec![],
            140,
        )
        .unwrap();

    assert_eq!(collection.sweep_orphan_assets().unwrap(), 1);
    assert_eq!(collection.get_asset(&used.hash).unwrap(), Some(used));
    assert_eq!(collection.get_asset(&orphan.hash).unwrap(), None);
}

#[test]
fn asset_summaries_detect_mime_and_respect_cards_drafts_and_outbox_references() {
    let (_temp, collection) = collection();
    let deck = collection.create_deck("Media", 100).unwrap();

    let png = [0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3];
    let svg = b"<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>";
    assert_eq!(rem_core::detect_media_mime("a.bin", &png), "image/png");
    assert_eq!(rem_core::detect_media_mime("a.bin", svg), "image/svg+xml");

    // Multi-byte UTF-8 character straddling the 512-byte magic-byte prefix boundary still detects SVG
    let mut wide_svg = String::from("<svg xmlns=\"http://www.w3.org/2000/svg\"><!-- ");
    wide_svg.push_str(&"a".repeat(511 - wide_svg.len()));
    wide_svg.push('日'); // 3-byte UTF-8 char straddling byte 512
    wide_svg.push_str(" --></svg>");
    assert_eq!(
        rem_core::detect_media_mime("a.bin", wide_svg.as_bytes()),
        "image/svg+xml"
    );

    let a1 = collection.put_asset(&png, "image/png", 110).unwrap();
    let a2 = collection.put_asset(svg, "image/svg+xml", 120).unwrap();
    let a3 = collection.put_asset(&[9, 9], "image/png", 130).unwrap();

    assert!(collection.has_asset(&a1.hash).unwrap());
    assert!(!collection.has_asset(&"0".repeat(64)).unwrap());

    collection
        .create_card(
            &deck.id,
            &format!("![](asset:{})", a1.hash),
            "",
            vec![],
            140,
        )
        .unwrap();
    collection
        .propose_drafts(
            &deck.id,
            vec![rem_core::NewDraftInput {
                front: format!("![](asset:{})", a2.hash),
                back: String::new(),
                tags: vec![],
                rationale: None,
                sources: vec![],
            }],
            rem_core::ProposalMetadata::default(),
            150,
            rem_core::ProposalMode::Create,
        )
        .unwrap();

    let all = collection.list_assets().unwrap();
    assert_eq!(all.len(), 3);
    assert!(all.iter().find(|a| a.hash == a1.hash).unwrap().referenced);
    assert!(all.iter().find(|a| a.hash == a2.hash).unwrap().referenced);
    assert!(!all.iter().find(|a| a.hash == a3.hash).unwrap().referenced);

    let orphans = collection.orphan_asset_summaries().unwrap();
    assert_eq!(orphans.len(), 1);
    assert_eq!(orphans[0].hash, a3.hash);
    assert_eq!(orphans[0].size_bytes, 2);
}

#[test]
fn detect_media_mime_handles_extensionless_bmp_and_svg_edge_cases() {
    // Extensionless filenames and dotfiles must not match by basename
    assert_eq!(
        rem_core::detect_media_mime("png", b"definitely not a png"),
        "application/octet-stream"
    );
    assert_eq!(
        rem_core::detect_media_mime(".png", b"definitely not a png"),
        "application/octet-stream"
    );
    assert_eq!(
        rem_core::detect_media_mime("mp3", b"not audio"),
        "application/octet-stream"
    );

    // 2-byte "BM" plain text must NOT be misclassified as BMP, while a real BMP header is
    assert_eq!(
        rem_core::detect_media_mime("notes.txt", b"BM25 scoring formula"),
        "application/octet-stream"
    );
    let mut valid_bmp = vec![0u8; 54];
    valid_bmp[0..2].copy_from_slice(b"BM");
    valid_bmp[2..6].copy_from_slice(&54u32.to_le_bytes());
    valid_bmp[10..14].copy_from_slice(&54u32.to_le_bytes());
    valid_bmp[14..18].copy_from_slice(&40u32.to_le_bytes());
    assert_eq!(
        rem_core::detect_media_mime("a.bin", &valid_bmp),
        "image/bmp"
    );

    // SVG detection: leading comments & DOCTYPE work; non-SVG tags and commented <svg> do not
    assert_eq!(
        rem_core::detect_media_mime(
            "a.bin",
            b"<!-- Inkscape --><svg xmlns=\"http://www.w3.org/2000/svg\"/>"
        ),
        "image/svg+xml"
    );
    assert_eq!(
        rem_core::detect_media_mime("a.bin", b"<!DOCTYPE   svg PUBLIC \"x\"><svg/>"),
        "image/svg+xml"
    );
    assert_eq!(
        rem_core::detect_media_mime("a.bin", b"<svgfoo>hello</svgfoo>"),
        "application/octet-stream"
    );
    assert_eq!(
        rem_core::detect_media_mime(
            "a.xml",
            b"<?xml version=\"1.0\"?><plist><!-- <svg --></plist>"
        ),
        "application/octet-stream"
    );
}

#[test]
fn sweep_orphan_assets_detailed_protects_sync_outbox_and_draft_assets() {
    let (_temp, collection) = collection();
    collection
        .enable_cloud_sync("https://sync.example.com", "acct-1", 50)
        .unwrap();
    let deck = collection.create_deck("Media", 100).unwrap();

    let outbox_asset = collection
        .put_asset(b"outbox-img", "image/png", 110)
        .unwrap();
    let draft_asset = collection
        .put_asset(b"draft-img", "image/png", 120)
        .unwrap();
    let orphan_asset = collection
        .put_asset(b"orphan-img", "image/png", 130)
        .unwrap();

    // Create card referencing outbox_asset, then delete card while CardCreate is still in sync_outbox
    let card = collection
        .create_card(
            &deck.id,
            &format!("![](asset:{})", outbox_asset.hash),
            "",
            vec![],
            140,
        )
        .unwrap();
    collection.delete_card(&card.id, 150).unwrap();

    collection
        .propose_drafts(
            &deck.id,
            vec![rem_core::NewDraftInput {
                front: format!("![](asset:{})", draft_asset.hash),
                back: String::new(),
                tags: vec![],
                rationale: None,
                sources: vec![],
            }],
            rem_core::ProposalMetadata::default(),
            160,
            rem_core::ProposalMode::Create,
        )
        .unwrap();

    let removed = collection.sweep_orphan_assets_detailed().unwrap();
    assert_eq!(removed.len(), 1);
    assert_eq!(removed[0].hash, orphan_asset.hash);
    assert_eq!(removed[0].size_bytes, b"orphan-img".len() as u64);
    assert!(collection.has_asset(&outbox_asset.hash).unwrap());
    assert!(collection.has_asset(&draft_asset.hash).unwrap());
    assert!(!collection.has_asset(&orphan_asset.hash).unwrap());

    // Oversized assets are rejected directly in rem-core
    let oversized = vec![0u8; rem_core::MAX_ASSET_BYTES + 1];
    assert!(matches!(
        collection.put_asset(&oversized, "image/png", 200),
        Err(rem_core::CollectionError::InvalidInput(_))
    ));
}
