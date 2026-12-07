use unicode_segmentation::UnicodeSegmentation;

use crate::ReduceError;

/// Maximum UTF-8 byte length for a deck icon.
///
/// Sized at 64 bytes so multi-person RGI ZWJ emoji sequences with skin tone modifiers
/// (e.g. 35-byte `👩🏽‍❤️‍💋‍👨🏾` and 41-byte `👨🏽‍👩🏽‍👧🏽‍👦🏽`) pass while bounding storage/wire size.
pub const MAX_DECK_ICON_BYTES: usize = 64;

/// Sorted inclusive codepoint ranges of Unicode 17.0 scalars with both
/// `Emoji_Presentation=Yes` and `Extended_Pictographic=Yes`.
///
/// Regional Indicators (`U+1F1E6..=U+1F1FF`) and Emoji Modifier skin tones
/// (`U+1F3FB..=U+1F3FF`) are handled explicitly so lone indicators or lone skin tones
/// are never accepted as standalone pictographs.
const EMOJI_PRESENTATION_PICTOGRAPH_RANGES: &[(u32, u32)] = &[
    (0x231A, 0x231B),
    (0x23E9, 0x23EC),
    (0x23F0, 0x23F0),
    (0x23F3, 0x23F3),
    (0x25FD, 0x25FE),
    (0x2614, 0x2615),
    (0x2648, 0x2653),
    (0x267F, 0x267F),
    (0x2693, 0x2693),
    (0x26A1, 0x26A1),
    (0x26AA, 0x26AB),
    (0x26BD, 0x26BE),
    (0x26C4, 0x26C5),
    (0x26CE, 0x26CE),
    (0x26D4, 0x26D4),
    (0x26EA, 0x26EA),
    (0x26F2, 0x26F3),
    (0x26F5, 0x26F5),
    (0x26FA, 0x26FA),
    (0x26FD, 0x26FD),
    (0x2705, 0x2705),
    (0x270A, 0x270B),
    (0x2728, 0x2728),
    (0x274C, 0x274C),
    (0x274E, 0x274E),
    (0x2753, 0x2755),
    (0x2757, 0x2757),
    (0x2795, 0x2797),
    (0x27B0, 0x27B0),
    (0x27BF, 0x27BF),
    (0x2B1B, 0x2B1C),
    (0x2B50, 0x2B50),
    (0x2B55, 0x2B55),
    (0x1F004, 0x1F004),
    (0x1F0CF, 0x1F0CF),
    (0x1F18E, 0x1F18E),
    (0x1F191, 0x1F19A),
    (0x1F201, 0x1F201),
    (0x1F21A, 0x1F21A),
    (0x1F22F, 0x1F22F),
    (0x1F232, 0x1F236),
    (0x1F238, 0x1F23A),
    (0x1F250, 0x1F251),
    (0x1F300, 0x1F320),
    (0x1F32D, 0x1F335),
    (0x1F337, 0x1F37C),
    (0x1F37E, 0x1F393),
    (0x1F3A0, 0x1F3CA),
    (0x1F3CF, 0x1F3D3),
    (0x1F3E0, 0x1F3F0),
    (0x1F3F4, 0x1F3F4),
    (0x1F3F8, 0x1F3FA),
    (0x1F400, 0x1F43E),
    (0x1F440, 0x1F440),
    (0x1F442, 0x1F4FC),
    (0x1F4FF, 0x1F53D),
    (0x1F54B, 0x1F54E),
    (0x1F550, 0x1F567),
    (0x1F57A, 0x1F57A),
    (0x1F595, 0x1F596),
    (0x1F5A4, 0x1F5A4),
    (0x1F5FB, 0x1F64F),
    (0x1F680, 0x1F6C5),
    (0x1F6CC, 0x1F6CC),
    (0x1F6D0, 0x1F6D2),
    (0x1F6D5, 0x1F6D8),
    (0x1F6DC, 0x1F6DF),
    (0x1F6EB, 0x1F6EC),
    (0x1F6F4, 0x1F6FC),
    (0x1F7E0, 0x1F7EB),
    (0x1F7F0, 0x1F7F0),
    (0x1F90C, 0x1F93A),
    (0x1F93C, 0x1F945),
    (0x1F947, 0x1F9FF),
    (0x1FA70, 0x1FA7C),
    (0x1FA80, 0x1FA8A),
    (0x1FA8E, 0x1FAC6),
    (0x1FAC8, 0x1FAC8),
    (0x1FACD, 0x1FADC),
    (0x1FADF, 0x1FAEA),
    (0x1FAEF, 0x1FAF8),
];

/// Sorted inclusive codepoint ranges of Unicode 17.0 `Extended_Pictographic=Yes` scalars.
const EXTENDED_PICTOGRAPHIC_RANGES: &[(u32, u32)] = &[
    (0x00A9, 0x00A9),
    (0x00AE, 0x00AE),
    (0x203C, 0x203C),
    (0x2049, 0x2049),
    (0x2122, 0x2122),
    (0x2139, 0x2139),
    (0x2194, 0x2199),
    (0x21A9, 0x21AA),
    (0x231A, 0x231B),
    (0x2328, 0x2328),
    (0x23CF, 0x23CF),
    (0x23E9, 0x23F3),
    (0x23F8, 0x23FA),
    (0x24C2, 0x24C2),
    (0x25AA, 0x25AB),
    (0x25B6, 0x25B6),
    (0x25C0, 0x25C0),
    (0x25FB, 0x25FE),
    (0x2600, 0x2604),
    (0x260E, 0x260E),
    (0x2611, 0x2611),
    (0x2614, 0x2615),
    (0x2618, 0x2618),
    (0x261D, 0x261D),
    (0x2620, 0x2620),
    (0x2622, 0x2623),
    (0x2626, 0x2626),
    (0x262A, 0x262A),
    (0x262E, 0x262F),
    (0x2638, 0x263A),
    (0x2640, 0x2640),
    (0x2642, 0x2642),
    (0x2648, 0x2653),
    (0x265F, 0x2660),
    (0x2663, 0x2663),
    (0x2665, 0x2666),
    (0x2668, 0x2668),
    (0x267B, 0x267B),
    (0x267E, 0x267F),
    (0x2692, 0x2697),
    (0x2699, 0x2699),
    (0x269B, 0x269C),
    (0x26A0, 0x26A1),
    (0x26A7, 0x26A7),
    (0x26AA, 0x26AB),
    (0x26B0, 0x26B1),
    (0x26BD, 0x26BE),
    (0x26C4, 0x26C5),
    (0x26C8, 0x26C8),
    (0x26CE, 0x26CF),
    (0x26D1, 0x26D1),
    (0x26D3, 0x26D4),
    (0x26E9, 0x26EA),
    (0x26F0, 0x26F5),
    (0x26F7, 0x26FA),
    (0x26FD, 0x26FD),
    (0x2702, 0x2702),
    (0x2705, 0x2705),
    (0x2708, 0x270D),
    (0x270F, 0x270F),
    (0x2712, 0x2712),
    (0x2714, 0x2714),
    (0x2716, 0x2716),
    (0x271D, 0x271D),
    (0x2721, 0x2721),
    (0x2728, 0x2728),
    (0x2733, 0x2734),
    (0x2744, 0x2744),
    (0x2747, 0x2747),
    (0x274C, 0x274C),
    (0x274E, 0x274E),
    (0x2753, 0x2755),
    (0x2757, 0x2757),
    (0x2763, 0x2764),
    (0x2795, 0x2797),
    (0x27A1, 0x27A1),
    (0x27B0, 0x27B0),
    (0x27BF, 0x27BF),
    (0x2934, 0x2935),
    (0x2B05, 0x2B07),
    (0x2B1B, 0x2B1C),
    (0x2B50, 0x2B50),
    (0x2B55, 0x2B55),
    (0x3030, 0x3030),
    (0x303D, 0x303D),
    (0x3297, 0x3297),
    (0x3299, 0x3299),
    (0x1F004, 0x1F004),
    (0x1F02C, 0x1F02F),
    (0x1F094, 0x1F09F),
    (0x1F0AF, 0x1F0B0),
    (0x1F0C0, 0x1F0C0),
    (0x1F0CF, 0x1F0D0),
    (0x1F0F6, 0x1F0FF),
    (0x1F170, 0x1F171),
    (0x1F17E, 0x1F17F),
    (0x1F18E, 0x1F18E),
    (0x1F191, 0x1F19A),
    (0x1F1AE, 0x1F1E5),
    (0x1F201, 0x1F20F),
    (0x1F21A, 0x1F21A),
    (0x1F22F, 0x1F22F),
    (0x1F232, 0x1F23A),
    (0x1F23C, 0x1F23F),
    (0x1F249, 0x1F25F),
    (0x1F266, 0x1F321),
    (0x1F324, 0x1F393),
    (0x1F396, 0x1F397),
    (0x1F399, 0x1F39B),
    (0x1F39E, 0x1F3F0),
    (0x1F3F3, 0x1F3F5),
    (0x1F3F7, 0x1F3FA),
    (0x1F400, 0x1F4FD),
    (0x1F4FF, 0x1F53D),
    (0x1F549, 0x1F54E),
    (0x1F550, 0x1F567),
    (0x1F56F, 0x1F570),
    (0x1F573, 0x1F57A),
    (0x1F587, 0x1F587),
    (0x1F58A, 0x1F58D),
    (0x1F590, 0x1F590),
    (0x1F595, 0x1F596),
    (0x1F5A4, 0x1F5A5),
    (0x1F5A8, 0x1F5A8),
    (0x1F5B1, 0x1F5B2),
    (0x1F5BC, 0x1F5BC),
    (0x1F5C2, 0x1F5C4),
    (0x1F5D1, 0x1F5D3),
    (0x1F5DC, 0x1F5DE),
    (0x1F5E1, 0x1F5E1),
    (0x1F5E3, 0x1F5E3),
    (0x1F5E8, 0x1F5E8),
    (0x1F5EF, 0x1F5EF),
    (0x1F5F3, 0x1F5F3),
    (0x1F5FA, 0x1F64F),
    (0x1F680, 0x1F6C5),
    (0x1F6CB, 0x1F6D2),
    (0x1F6D5, 0x1F6E5),
    (0x1F6E9, 0x1F6E9),
    (0x1F6EB, 0x1F6F0),
    (0x1F6F3, 0x1F6FF),
    (0x1F7DA, 0x1F7FF),
    (0x1F80C, 0x1F80F),
    (0x1F848, 0x1F84F),
    (0x1F85A, 0x1F85F),
    (0x1F888, 0x1F88F),
    (0x1F8AE, 0x1F8AF),
    (0x1F8BC, 0x1F8BF),
    (0x1F8C2, 0x1F8CF),
    (0x1F8D9, 0x1F8FF),
    (0x1F90C, 0x1F93A),
    (0x1F93C, 0x1F945),
    (0x1F947, 0x1F9FF),
    (0x1FA58, 0x1FA5F),
    (0x1FA6E, 0x1FAFF),
    (0x1FC00, 0x1FFFD),
];

fn in_ranges(ch: char, ranges: &[(u32, u32)]) -> bool {
    let cp = ch as u32;
    ranges
        .binary_search_by(|&(start, end)| {
            if cp < start {
                std::cmp::Ordering::Greater
            } else if cp > end {
                std::cmp::Ordering::Less
            } else {
                std::cmp::Ordering::Equal
            }
        })
        .is_ok()
}

fn is_emoji_presentation_pictograph(ch: char) -> bool {
    in_ranges(ch, EMOJI_PRESENTATION_PICTOGRAPH_RANGES)
}

fn is_extended_pictographic(ch: char) -> bool {
    in_ranges(ch, EXTENDED_PICTOGRAPHIC_RANGES)
}

fn is_regional_indicator(ch: char) -> bool {
    matches!(ch, '\u{1F1E6}'..='\u{1F1FF}')
}

fn is_skin_tone_modifier(ch: char) -> bool {
    matches!(ch, '\u{1F3FB}'..='\u{1F3FF}')
}

fn is_disallowed_format_or_invisible(ch: char) -> bool {
    matches!(
        ch,
        '\u{00AD}'
            | '\u{034F}'
            | '\u{061C}'
            | '\u{200B}'
            | '\u{200C}'
            | '\u{200E}'
            | '\u{200F}'
            | '\u{202A}'..='\u{202E}'
            | '\u{2060}'..='\u{2064}'
            | '\u{2066}'..='\u{2069}'
            | '\u{3164}'
            | '\u{FEFF}'
    )
}

fn is_valid_emoji_grapheme(grapheme: &str) -> bool {
    // (a) 2-scalar regional-indicator flag pair (e.g. `🇯🇵`).
    {
        let mut iter = grapheme.chars();
        if let (Some(a), Some(b), None) = (iter.next(), iter.next(), iter.next()) {
            if is_regional_indicator(a) && is_regional_indicator(b) {
                return true;
            }
        }
    }

    // (b) Keycap sequence: `[#*0-9]` + optional `U+FE0F` + `U+20E3`.
    {
        let mut iter = grapheme.chars();
        match (iter.next(), iter.next(), iter.next(), iter.next()) {
            (Some(base), Some('\u{20E3}'), None, None)
            | (Some(base), Some('\u{FE0F}'), Some('\u{20E3}'), None)
                if matches!(base, '#' | '*' | '0'..='9') =>
            {
                return true;
            }
            _ => {}
        }
    }

    // (c) Subdivision flag tag sequence: WAVING BLACK FLAG (`U+1F3F4`) + one or more tag
    // scalars (`U+E0020..=U+E007E`) + CANCEL TAG (`U+E007F`), e.g. `🏴󠁧󠁢󠁥󠁮󠁧󠁿`.
    if let Some(rest) = grapheme.strip_prefix('\u{1F3F4}') {
        if let Some(tag_body) = rest.strip_suffix('\u{E007F}') {
            if !tag_body.is_empty()
                && tag_body
                    .chars()
                    .all(|ch| matches!(ch, '\u{E0020}'..='\u{E007E}'))
            {
                return true;
            }
        }
    }

    // (d) Pictograph / ZWJ / skin-tone / VS16 sequence.
    // Whitelisting scalars strictly rejects plain ASCII, combining marks/Zalgo,
    // Private Use Area scalars, VS15, BiDi/invisible controls, stray keycap/tag scalars,
    // halfwidth voiced marks (`U+FF9E`), spacing marks (`U+0E33`), and lone modifiers.
    let mut has_extended_pictographic = false;
    let mut has_emoji_presentation_pictograph = false;
    let mut has_vs16 = false;
    let mut has_skin_tone = false;
    let mut prev_was_zwj = false;
    let mut first = true;

    for ch in grapheme.chars() {
        let is_zwj = ch == '\u{200D}';
        if is_zwj && (first || prev_was_zwj) {
            return false;
        }
        if is_emoji_presentation_pictograph(ch) {
            has_emoji_presentation_pictograph = true;
            has_extended_pictographic = true;
        } else if is_extended_pictographic(ch) {
            has_extended_pictographic = true;
        } else if ch == '\u{FE0F}' {
            has_vs16 = true;
        } else if is_skin_tone_modifier(ch) {
            has_skin_tone = true;
        } else if is_zwj {
            // Allowed between emoji components.
        } else {
            return false;
        }
        first = false;
        prev_was_zwj = is_zwj;
    }

    if prev_was_zwj {
        return false;
    }

    has_extended_pictographic && (has_emoji_presentation_pictograph || has_vs16 || has_skin_tone)
}

/// Validate and normalize an optional single-emoji deck icon.
///
/// Trims surrounding whitespace and enforces:
/// 1. Non-empty after trimming.
/// 2. At most [`MAX_DECK_ICON_BYTES`] (64) UTF-8 bytes.
/// 3. No control characters (including C1 NEL `U+0085`) or disallowed BiDi/invisible format characters.
/// 4. Exactly 1 extended Unicode grapheme cluster.
/// 5. A valid emoji grapheme (regional-indicator flag pair, keycap sequence, or emoji-presented
///    pictograph / ZWJ / subdivision flag sequence).
pub fn validate_deck_icon(raw: &str) -> Result<String, ReduceError> {
    // Reject C1 NEL (`U+0085`) before `str::trim()` because Rust treats `U+0085` as whitespace
    // whereas ECMAScript/Swift treat it as a non-whitespace C1 control character.
    if raw.contains('\u{0085}') {
        return Err(ReduceError::InvalidInput(
            "deck icon must not contain control characters".into(),
        ));
    }
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(ReduceError::InvalidInput(
            "deck icon must not be blank".into(),
        ));
    }
    if trimmed.len() > MAX_DECK_ICON_BYTES {
        return Err(ReduceError::InvalidInput(format!(
            "deck icon must be at most {MAX_DECK_ICON_BYTES} bytes"
        )));
    }
    if trimmed.chars().any(char::is_control) {
        return Err(ReduceError::InvalidInput(
            "deck icon must not contain control characters".into(),
        ));
    }
    if trimmed.chars().any(is_disallowed_format_or_invisible) {
        return Err(ReduceError::InvalidInput(
            "deck icon must not contain invisible or bidirectional control characters".into(),
        ));
    }
    if trimmed.graphemes(true).count() != 1 {
        return Err(ReduceError::InvalidInput(
            "deck icon must be a single grapheme cluster".into(),
        ));
    }
    if !is_valid_emoji_grapheme(trimmed) {
        return Err(ReduceError::InvalidInput(
            "deck icon must be an emoji".into(),
        ));
    }
    Ok(trimmed.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn range_tables_are_strictly_sorted_and_non_overlapping() {
        for table in [
            EMOJI_PRESENTATION_PICTOGRAPH_RANGES,
            EXTENDED_PICTOGRAPHIC_RANGES,
        ] {
            for &(start, end) in table {
                assert!(start <= end);
            }
            for pair in table.windows(2) {
                assert!(pair[0].1 < pair[1].0);
            }
        }
    }

    #[test]
    fn accepts_valid_emojis_including_zwj_skin_tones_flags_keycaps_and_vs16() {
        let valid = [
            "🦀",
            "  🦀  ",
            "\t🦀\n",
            "👩‍⚕️",
            "🇯🇵",
            "👨‍👩‍👧‍👦",
            "❤️",
            "©️",
            "®️",
            "™️",
            "✏️",
            "☀️",
            "🏴󠁧󠁢󠁥󠁮󠁧󠁿",
            "🏴󠁧󠁢󠁳󠁣󠁴󠁿",
            "🏴󠁧󠁢󠁷󠁬󠁳󠁿",
            "👩🏽‍❤️‍💋‍👨🏾", // 35 bytes
            "👨🏽‍👩🏽‍👧🏽‍👦🏽", // 41 bytes
            "☝🏽",
            "1️⃣",
            "1⃣",
            "#️⃣",
            "*️⃣",
            "0️⃣",
            "9️⃣",
        ];
        for raw in valid {
            let result = validate_deck_icon(raw);
            assert_eq!(
                result.as_deref().ok(),
                Some(raw.trim()),
                "expected {raw:?} ({} bytes) to be accepted, got {result:?}",
                raw.trim().len()
            );
        }
        assert_eq!("👩🏽‍❤️‍💋‍👨🏾".len(), 35);
        assert_eq!("👨🏽‍👩🏽‍👧🏽‍👦🏽".len(), 41);
    }

    #[test]
    fn rejects_non_emoji_controls_bidi_invisible_zalgo_pua_and_oversized() {
        let oversized_zwj = format!("👩{}", "\u{200D}👩".repeat(9)); // 4 + 9*7 = 67 bytes
        assert!(oversized_zwj.len() > MAX_DECK_ICON_BYTES);
        let zalgo = format!("a{}", "\u{0301}".repeat(5));
        let emoji_zalgo = "🦀\u{0301}";

        let invalid = [
            "",
            "   ",
            "\t\n",
            "a",
            "1",
            "<",
            "#",
            "*",
            "©",
            "®",
            "™",
            "✏",
            "☀",
            "❤",
            "🦀🔥",
            "🇯🇵🇺🇸",
            "🇯",
            "\u{0000}",
            "\u{0007}",
            "\u{001B}",
            "\u{007F}",
            "\u{0085}",
            "🦀\u{0085}",
            "\u{0085}🦀",
            "🦀\u{0000}",
            "🦀\u{009F}",
            "\u{200B}",
            "🦀\u{200B}",
            "\u{200C}",
            "🦀\u{200C}",
            "\u{FEFF}",
            "\u{FEFF}🦀",
            "🦀\u{FEFF}",
            "\u{00AD}",
            "\u{034F}",
            "\u{2060}",
            "\u{2064}",
            "\u{3164}",
            "\u{200E}",
            "\u{200F}",
            "🦀\u{202E}",
            "\u{202A}",
            "\u{2066}",
            "\u{2069}",
            "\u{061C}",
            "\u{FE0F}",
            "\u{200D}",
            "🦀\u{200D}",
            "\u{200D}🦀",
            "🦀\u{200D}\u{200D}🔥",
            "🏽",
            "🦀\u{FE0E}",
            "\u{20E3}",
            "a\u{20E3}",
            "\u{E000}",
            "\u{F8FF}",
            "\u{E0067}\u{E007F}",
            "🦀\u{E0061}",
            "🏴\u{E007F}",
            "🏴\u{E0067}\u{E007F}\u{E007F}",
            "🏴\u{200D}🦀\u{E007F}",
            "🦀\u{20E3}",
            "🦀\u{FF9E}",
            "🦀\u{0E33}",
            zalgo.as_str(),
            emoji_zalgo,
            oversized_zwj.as_str(),
        ];

        for raw in invalid {
            assert!(
                validate_deck_icon(raw).is_err(),
                "expected {raw:?} to be rejected"
            );
        }
    }
}
