#![no_main]

use libfuzzer_sys::fuzz_target;
use rem_core::{
    compose_occlusion_document, detect_media_mime, extract_cloze_indices,
    extract_occlusion_indices, has_cloze_deletions, has_image_occlusion, parse_backup_json,
    parse_occlusion_blocks, parse_occlusion_json, render_cloze_answer, render_cloze_question,
    sanitize_header_before_occlusion, serialize_occlusion_block, strip_cloze_markup,
    strip_occlusion_markup, validate_occlusion_block,
};

fuzz_target!(|data: &[u8]| {
    // Raw binary magic-byte sniffing
    let _ = detect_media_mime("sample.bin", data);

    let Ok(text) = std::str::from_utf8(data) else {
        return;
    };

    let _ = detect_media_mime(text, data);

    // Cloze parser & renderer
    let indices = extract_cloze_indices(text);
    assert_eq!(!indices.is_empty(), has_cloze_deletions(text));
    for idx in indices.iter().take(4) {
        let _ = render_cloze_question(text, *idx);
        let _ = render_cloze_answer(text, *idx);
    }
    let _ = strip_cloze_markup(text);

    // Image occlusion markdown & JSON parsers
    let blocks = parse_occlusion_blocks(text);
    let _ = extract_occlusion_indices(text);
    let _ = has_image_occlusion(text);
    let _ = strip_occlusion_markup(text);
    let _ = sanitize_header_before_occlusion(text);
    for span in blocks.iter().take(2) {
        if validate_occlusion_block(&span.block).is_ok() {
            if let Ok(serialized) = serialize_occlusion_block(&span.block) {
                assert!(!serialized.is_empty());
            }
            let _ = compose_occlusion_document("Header", &span.block, "Footer");
        }
    }
    if let Some(block) = parse_occlusion_json(text) {
        let _ = validate_occlusion_block(&block);
    }

    // Backup JSON validator
    let _ = parse_backup_json(text, 1_700_000_000_000);
});
