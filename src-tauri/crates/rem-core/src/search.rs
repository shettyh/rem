use std::collections::HashMap;

use rusqlite::functions::FunctionFlags;
use rusqlite::{params, Connection, Row};
use serde::{Deserialize, Serialize};

use crate::store::{card_from_row, CARD_COLUMNS_ALIASED};
use crate::{Card, Collection, CollectionError};

const DEFAULT_SEARCH_LIMIT: usize = 50;
const MAX_SEARCH_LIMIT: usize = 200;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CardSearchHit {
    pub card: Card,
    pub deck_name: String,
    pub deck_color: String,
}

/// Register deterministic SQLite scalar functions used by `cards_fts` triggers and rebuilds
/// so CJK text is cleanly character-segmented and Japanese `{base|reading}` furigana is
/// searchable by both kanji/base text and kana readings without altering Latin BM25 behavior.
pub(crate) fn register_search_functions(connection: &Connection) -> Result<(), rusqlite::Error> {
    let flags = FunctionFlags::SQLITE_UTF8
        | FunctionFlags::SQLITE_DETERMINISTIC
        | FunctionFlags::SQLITE_INNOCUOUS;

    connection.create_scalar_function("rem_fts_text", 1, flags, |ctx| {
        let input = ctx.get::<Option<String>>(0)?.unwrap_or_default();
        Ok(fts_index_text(&input))
    })?;

    connection.create_scalar_function("rem_fts_readings", 1, flags, |ctx| {
        let input = ctx.get::<Option<String>>(0)?.unwrap_or_default();
        Ok(fts_index_readings(&input))
    })?;

    connection.create_scalar_function("rem_fts_tags", 1, flags, |ctx| {
        let input = ctx.get::<Option<String>>(0)?.unwrap_or_default();
        Ok(fts_index_tags(&input))
    })?;

    Ok(())
}

impl Collection {
    /// Search cards across all decks (or a single deck when `deck_id` is provided) using the
    /// FTS5 index with a case-insensitive substring fallback for punctuation/code operators.
    pub fn search_cards(
        &self,
        query: &str,
        deck_id: Option<&str>,
        limit: usize,
    ) -> Result<Vec<CardSearchHit>, CollectionError> {
        let trimmed = query.trim();
        if trimmed.is_empty() {
            return Ok(Vec::new());
        }
        let limit = if limit == 0 {
            DEFAULT_SEARCH_LIMIT
        } else {
            limit.min(MAX_SEARCH_LIMIT)
        } as i64;

        let connection = self
            .connection
            .lock()
            .map_err(|_| CollectionError::Poisoned)?;

        // Queries containing code punctuation/operators (e.g., `Pin<P>`, `->`, `::`, `{答|こた}`)
        // bypass FTS5 because FTS tokenizers strip those characters and a `LIMIT`-bounded FTS
        // query could silently truncate valid exact matches before in-memory filtering.
        if !has_code_punctuation(trimmed) {
            if let Some(fts_query) = build_fts_query(trimmed) {
                match run_fts_search(&connection, &fts_query, deck_id, limit) {
                    Ok(hits) if !hits.is_empty() => return Ok(hits),
                    Ok(_) => {}
                    // Fall back cleanly if an unusual Unicode token is rejected by FTS5's
                    // unicode61 parser (e.g. a non-token Unicode 7+ symbol with prefix `*`).
                    Err(CollectionError::Sqlite(_)) => {}
                    Err(other) => return Err(other),
                }
            }
        }

        run_like_search(&connection, trimmed, deck_id, limit)
    }
}

fn run_fts_search(
    connection: &Connection,
    fts_query: &str,
    deck_id: Option<&str>,
    limit: i64,
) -> Result<Vec<CardSearchHit>, CollectionError> {
    // Column weights match `cards_fts`:
    // card_id (UNINDEXED), front, back, tags, rationale,
    // front_reading, back_reading, rationale_reading.
    // Non-furigana cards leave reading columns empty so Latin BM25 ranking is preserved,
    // while direct surface matches gently outrank reading-only matches on Japanese cards.
    let sql = format!(
        "SELECT {CARD_COLUMNS_ALIASED}, d.name AS deck_name, d.color AS deck_color
         FROM cards_fts
         JOIN cards c ON c.id = cards_fts.card_id
         JOIN decks d ON d.id = c.deck_id
         WHERE cards_fts MATCH ?1 AND (?2 IS NULL OR c.deck_id = ?2)
         ORDER BY bm25(cards_fts, 0.0, 1.0, 1.0, 1.0, 1.0, 0.8, 0.8, 0.8), c.updated_at DESC
         LIMIT ?3"
    );
    let mut statement = connection.prepare(&sql)?;
    let rows = statement
        .query_map(params![fts_query, deck_id, limit], hit_from_row)?
        .collect::<Result<Vec<_>, _>>()?;
    Ok(rows)
}

fn run_like_search(
    connection: &Connection,
    query: &str,
    deck_id: Option<&str>,
    limit: i64,
) -> Result<Vec<CardSearchHit>, CollectionError> {
    let escaped = escape_like(query);
    let pattern = format!("%{escaped}%");
    let sql = format!(
        "SELECT {CARD_COLUMNS_ALIASED}, d.name AS deck_name, d.color AS deck_color
         FROM cards c
         JOIN decks d ON d.id = c.deck_id
         WHERE (?2 IS NULL OR c.deck_id = ?2)
           AND (
               LOWER(c.front) LIKE LOWER(?1) ESCAPE '\\'
               OR LOWER(c.back) LIKE LOWER(?1) ESCAPE '\\'
               OR EXISTS (
                   SELECT 1 FROM json_each(c.tags_json)
                   WHERE LOWER(value) LIKE LOWER(?1) ESCAPE '\\'
               )
               OR LOWER(COALESCE(c.rationale, '')) LIKE LOWER(?1) ESCAPE '\\'
           )
         ORDER BY c.updated_at DESC
         LIMIT ?3"
    );
    let mut statement = connection.prepare(&sql)?;
    let rows = statement
        .query_map(params![pattern, deck_id, limit], hit_from_row)?
        .collect::<Result<Vec<_>, _>>()?;
    Ok(rows)
}

fn hit_from_row(row: &Row<'_>) -> rusqlite::Result<CardSearchHit> {
    Ok(CardSearchHit {
        card: card_from_row(row)?,
        deck_name: row.get("deck_name")?,
        deck_color: row.get("deck_color")?,
    })
}

/// Normalize text for FTS5 indexing: strip valid CJK `{base|reading}` furigana to its base text
/// and insert token boundaries around CJK characters while leaving Latin words untouched.
pub(crate) fn fts_index_text(text: &str) -> String {
    let (base, _) = split_furigana_surfaces(text);
    segment_cjk_for_fts(&base)
}

/// Produce the reading-expanded surface for FTS5 indexing when `text` contains at least one
/// valid CJK `{base|reading}` furigana span; otherwise returns an empty string.
pub(crate) fn fts_index_readings(text: &str) -> String {
    let (_, readings) = split_furigana_surfaces(text);
    match readings {
        Some(reading_surface) => segment_cjk_for_fts(&reading_surface),
        None => String::new(),
    }
}

/// Normalize a JSON tag array (or fallback raw text) for FTS5 indexing, decoding JSON escapes
/// and segmenting CJK tag values.
pub(crate) fn fts_index_tags(tags_json: &str) -> String {
    match serde_json::from_str::<Vec<String>>(tags_json) {
        Ok(tags) => tags
            .iter()
            .map(|tag| fts_index_text(tag))
            .filter(|tag| !tag.is_empty())
            .collect::<Vec<_>>()
            .join(" "),
        Err(_) => fts_index_text(tags_json),
    }
}

/// Single-pass O(N) furigana splitter for `{base|reading}` spans outside Markdown code spans
/// and fenced code blocks.
///
/// Only treats `{base|reading}` as furigana when both halves are non-empty, contain no nested
/// braces/pipes/newlines, and at least one half contains a CJK character (so math/code notation
/// like `{x | x > 0}` or `{a|b}` is left untouched).
fn split_furigana_surfaces(text: &str) -> (String, Option<String>) {
    if !text.contains('{') || !text.contains('|') {
        return (text.to_owned(), None);
    }

    // Precompute the last byte position of each backtick run length so inline code span
    // matching stays strictly O(N) even on adversarial unmatched-backtick strings.
    let last_backtick_run = if text.contains('`') {
        compute_last_backtick_runs(text)
    } else {
        HashMap::new()
    };

    let bytes = text.as_bytes();
    let len = bytes.len();
    let mut base_out = String::with_capacity(len);
    let mut reading_out = String::with_capacity(len);
    let mut found_furigana = false;

    let mut i = 0;
    let mut at_line_start = true;
    let mut active_fence: Option<(u8, usize)> = None;

    while i < len {
        // Check for fenced code block open/close at line start (up to 3 leading spaces).
        if at_line_start {
            let mut indent = 0;
            while indent < 3 && i + indent < len && bytes[i + indent] == b' ' {
                indent += 1;
            }
            let fence_start = i + indent;
            if fence_start < len && matches!(bytes[fence_start], b'`' | b'~') {
                let fence_char = bytes[fence_start];
                let mut run_len = 0;
                while fence_start + run_len < len && bytes[fence_start + run_len] == fence_char {
                    run_len += 1;
                }
                if run_len >= 3 {
                    let line_end = find_line_end(bytes, fence_start + run_len);
                    let rest_of_line = &text[fence_start + run_len..line_end];
                    let handled = match active_fence {
                        None => {
                            // Backtick info strings cannot contain backticks per CommonMark.
                            if fence_char == b'~' || !rest_of_line.contains('`') {
                                active_fence = Some((fence_char, run_len));
                                true
                            } else {
                                false
                            }
                        }
                        Some((open_char, open_len)) => {
                            if fence_char == open_char
                                && run_len >= open_len
                                && rest_of_line.trim().is_empty()
                            {
                                active_fence = None;
                                true
                            } else {
                                false
                            }
                        }
                    };
                    if handled {
                        let next_i = if line_end < len && bytes[line_end] == b'\n' {
                            line_end + 1
                        } else {
                            line_end
                        };
                        let slice = &text[i..next_i];
                        base_out.push_str(slice);
                        reading_out.push_str(slice);
                        i = next_i;
                        at_line_start = true;
                        continue;
                    }
                }
            }
        }

        if active_fence.is_some() {
            let line_end = find_line_end(bytes, i);
            let next_i = if line_end < len && bytes[line_end] == b'\n' {
                line_end + 1
            } else {
                line_end
            };
            let slice = &text[i..next_i];
            base_out.push_str(slice);
            reading_out.push_str(slice);
            i = next_i;
            at_line_start = true;
            continue;
        }

        // Handle inline code spans (`...`, ``...``, etc.) literally.
        if bytes[i] == b'`' {
            let mut ticks = 0;
            while i + ticks < len && bytes[i + ticks] == b'`' {
                ticks += 1;
            }
            let has_closer = last_backtick_run
                .get(&ticks)
                .is_some_and(|&last_pos| last_pos > i);
            if has_closer {
                if let Some(close_end) = find_closing_backticks(bytes, i + ticks, ticks) {
                    let slice = &text[i..close_end];
                    base_out.push_str(slice);
                    reading_out.push_str(slice);
                    at_line_start = slice.ends_with('\n');
                    i = close_end;
                    continue;
                }
            }
            let slice = &text[i..i + ticks];
            base_out.push_str(slice);
            reading_out.push_str(slice);
            i += ticks;
            at_line_start = false;
            continue;
        }

        // Potential `{base|reading}` furigana span.
        if bytes[i] == b'{' {
            let mut j = i + 1;
            let mut pipe_pos: Option<usize> = None;
            let mut matched_end: Option<usize> = None;
            while j < len {
                match bytes[j] {
                    b'|' => {
                        if pipe_pos.is_some() {
                            break;
                        }
                        pipe_pos = Some(j);
                        j += 1;
                    }
                    b'}' => {
                        matched_end = Some(j);
                        break;
                    }
                    b'{' | b'\n' | b'\r' | b'`' => {
                        break;
                    }
                    _ => {
                        j += 1;
                    }
                }
            }

            if let (Some(pipe), Some(end)) = (pipe_pos, matched_end) {
                let base = &text[i + 1..pipe];
                let reading = &text[pipe + 1..end];
                if !base.is_empty()
                    && !reading.is_empty()
                    && (contains_cjk(base) || contains_cjk(reading))
                {
                    base_out.push_str(base);
                    reading_out.push_str(reading);
                    found_furigana = true;
                    i = end + 1;
                    at_line_start = false;
                    continue;
                }
                // Structurally `{a|b}` without CJK (e.g. `{x | x > 0}`): emit literally.
                let slice = &text[i..=end];
                base_out.push_str(slice);
                reading_out.push_str(slice);
                i = end + 1;
                at_line_start = false;
                continue;
            }

            // Unclosed or invalid `{`: emit `[i..j]` literally and let the outer loop handle `j`.
            let advance = j.max(i + 1);
            let slice = &text[i..advance];
            base_out.push_str(slice);
            reading_out.push_str(slice);
            at_line_start = slice.ends_with('\n');
            i = advance;
            continue;
        }

        // Fast-copy plain bytes up to the next special character.
        let start = i;
        while i < len && !matches!(bytes[i], b'{' | b'`' | b'\n') {
            i += 1;
        }
        if i > start {
            let slice = &text[start..i];
            base_out.push_str(slice);
            reading_out.push_str(slice);
            at_line_start = false;
        } else if i < len && bytes[i] == b'\n' {
            base_out.push('\n');
            reading_out.push('\n');
            i += 1;
            at_line_start = true;
        }
    }

    if found_furigana {
        (base_out, Some(reading_out))
    } else {
        (text.to_owned(), None)
    }
}

fn find_line_end(bytes: &[u8], mut pos: usize) -> usize {
    while pos < bytes.len() && bytes[pos] != b'\n' {
        pos += 1;
    }
    pos
}

fn compute_last_backtick_runs(text: &str) -> HashMap<usize, usize> {
    let bytes = text.as_bytes();
    let mut last_run = HashMap::new();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'`' {
            let start = i;
            while i < bytes.len() && bytes[i] == b'`' {
                i += 1;
            }
            last_run.insert(i - start, start);
        } else {
            i += 1;
        }
    }
    last_run
}

fn find_closing_backticks(bytes: &[u8], mut pos: usize, ticks: usize) -> Option<usize> {
    while pos < bytes.len() {
        if bytes[pos] == b'`' {
            let start = pos;
            while pos < bytes.len() && bytes[pos] == b'`' {
                pos += 1;
            }
            if pos - start == ticks {
                return Some(pos);
            }
        } else {
            pos += 1;
        }
    }
    None
}

/// Insert whitespace token boundaries around CJK characters so SQLite FTS5 `unicode61` indexes
/// every CJK character as an individual positioned token while leaving Latin/other words intact.
fn segment_cjk_for_fts(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut prev_was_cjk = false;

    for ch in text.chars() {
        if is_cjk_combining_mark(ch) {
            out.push(ch);
            continue;
        }

        if is_cjk_segment_char(ch) {
            if !out.is_empty() && !out.ends_with(char::is_whitespace) {
                out.push(' ');
            }
            out.push(ch);
            prev_was_cjk = true;
        } else {
            let folded = fold_fullwidth_ascii(ch);
            if prev_was_cjk && folded.is_alphanumeric() {
                out.push(' ');
            }
            out.push(folded);
            prev_was_cjk = false;
        }
    }

    out
}

/// Build an FTS5 `MATCH` query from raw user input.
///
/// - Pure Latin/non-CJK words become prefix queries (`"ownership"*`), preserving BM25 ranking
///   and incremental prefix search.
/// - Single CJK characters become exact token queries (`"猫"`).
/// - Multi-character CJK runs become exact FTS5 phrase queries (`"勉 強"`), preventing
///   false positives across non-adjacent characters while matching any substring position.
/// - Contiguous mixed CJK+Latin chunks become ordered phrases (`"Rust で 非 同 期"` or
///   `"学 習 Ru"*` when ending with a non-CJK prefix), while space-separated mixed terms are
///   ANDed (`"Rust"* "非 同 期"`).
fn build_fts_query(raw: &str) -> Option<String> {
    let mut expressions = Vec::new();
    let mut tokens: Vec<(String, bool)> = Vec::new(); // (text, is_cjk)
    let mut latin_buf = String::new();

    let flush_chunk = |tokens: &mut Vec<(String, bool)>,
                       latin_buf: &mut String,
                       expressions: &mut Vec<String>| {
        if !latin_buf.is_empty() {
            tokens.push((std::mem::take(latin_buf), false));
        }
        if tokens.is_empty() {
            return;
        }
        let ends_with_non_cjk = tokens.last().is_some_and(|(_, is_cjk)| !*is_cjk);
        let phrase = tokens
            .iter()
            .map(|(tok, _)| tok.replace('"', "\"\""))
            .collect::<Vec<_>>()
            .join(" ");
        if ends_with_non_cjk {
            expressions.push(format!("\"{phrase}\"*"));
        } else {
            expressions.push(format!("\"{phrase}\""));
        }
        tokens.clear();
    };

    for ch in raw.chars() {
        if is_cjk_combining_mark(ch) {
            if let Some((last, true)) = tokens.last_mut() {
                last.push(ch);
            } else if !latin_buf.is_empty() {
                latin_buf.push(ch);
            }
            continue;
        }

        if is_cjk_segment_char(ch) {
            if !latin_buf.is_empty() {
                tokens.push((std::mem::take(&mut latin_buf), false));
            }
            tokens.push((ch.to_string(), true));
            continue;
        }

        let folded = fold_fullwidth_ascii(ch);
        if is_combining_diacritic(folded) {
            if !latin_buf.is_empty() {
                latin_buf.push(folded);
            }
            continue;
        }

        if folded.is_alphanumeric() {
            latin_buf.push(folded);
        } else {
            flush_chunk(&mut tokens, &mut latin_buf, &mut expressions);
        }
    }

    flush_chunk(&mut tokens, &mut latin_buf, &mut expressions);

    if expressions.is_empty() {
        None
    } else {
        Some(expressions.join(" "))
    }
}

fn contains_cjk(text: &str) -> bool {
    text.chars().any(is_cjk_segment_char)
}

fn is_cjk_segment_char(ch: char) -> bool {
    ch.is_alphanumeric()
        && matches!(
            ch,
            // Ideographic iteration / closing / zero marks (`々`, `〆`, `〇`)
            '\u{3005}'..='\u{3007}'
            // Hiragana (excluding combining voiced marks 3099..=309A)
            | '\u{3041}'..='\u{3096}'
            | '\u{309D}'..='\u{309F}'
            // Katakana (excluding punctuation 30A0, 30FB; keeping prolonged sound mark `ー` 30FC)
            | '\u{30A1}'..='\u{30FA}'
            | '\u{30FC}'..='\u{30FF}'
            // Bopomofo, Hangul Compatibility Jamo, Katakana Phonetic Extensions
            | '\u{3100}'..='\u{312F}'
            | '\u{3131}'..='\u{318E}'
            | '\u{31A0}'..='\u{31BF}'
            | '\u{31F0}'..='\u{31FF}'
            // CJK Unified Ideographs Extension A & main block
            | '\u{3400}'..='\u{4DBF}'
            | '\u{4E00}'..='\u{9FFF}'
            // Hangul Jamo & Syllables
            | '\u{1100}'..='\u{11FF}'
            | '\u{A960}'..='\u{A97F}'
            | '\u{AC00}'..='\u{D7A3}'
            | '\u{D7B0}'..='\u{D7FF}'
            // CJK Compatibility Ideographs
            | '\u{F900}'..='\u{FAFF}'
            // Halfwidth Katakana
            | '\u{FF66}'..='\u{FF9F}'
            // CJK Unified Ideographs Extensions B–I & Compatibility Supplement
            | '\u{20000}'..='\u{323AF}'
        )
}

fn is_cjk_combining_mark(ch: char) -> bool {
    matches!(ch, '\u{3099}'..='\u{309A}')
}

fn is_combining_diacritic(ch: char) -> bool {
    matches!(ch, '\u{0300}'..='\u{036F}')
}

fn fold_fullwidth_ascii(ch: char) -> char {
    match ch {
        '\u{FF10}'..='\u{FF19}' => char::from_u32(u32::from(ch) - 0xFF10 + u32::from('0')).unwrap(),
        '\u{FF21}'..='\u{FF3A}' => char::from_u32(u32::from(ch) - 0xFF21 + u32::from('A')).unwrap(),
        '\u{FF41}'..='\u{FF5A}' => char::from_u32(u32::from(ch) - 0xFF41 + u32::from('a')).unwrap(),
        other => other,
    }
}

fn is_cjk_prose_punctuation(ch: char) -> bool {
    matches!(
        ch,
        '、' | '。'
            | '「'
            | '」'
            | '『'
            | '』'
            | '・'
            | '（'
            | '）'
            | '【'
            | '】'
            | '，'
            | '．'
            | '！'
            | '？'
            | '：'
            | '；'
            | '〜'
            | '～'
    )
}

fn has_code_punctuation(query: &str) -> bool {
    query.chars().any(|ch| {
        !ch.is_alphanumeric()
            && !ch.is_whitespace()
            && !is_cjk_combining_mark(ch)
            && !is_combining_diacritic(ch)
            && !matches!(ch, '-' | '\'' | '"')
            && !is_cjk_prose_punctuation(ch)
    })
}

fn escape_like(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for ch in value.chars() {
        match ch {
            '\\' | '%' | '_' => {
                out.push('\\');
                out.push(ch);
            }
            other => out.push(other),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fts_text_preserves_latin_and_segments_cjk_and_furigana() {
        assert_eq!(
            fts_index_text("What does Vec<T> allocate?"),
            "What does Vec<T> allocate?"
        );
        assert_eq!(fts_index_readings("What does Vec<T> allocate?"), "");

        assert_eq!(
            fts_index_text("{答|こた}えに{丸|まる}をつける"),
            "答 え に 丸 を つ け る"
        );
        assert_eq!(
            fts_index_readings("{答|こた}えに{丸|まる}をつける"),
            "こ た え に ま る を つ け る"
        );

        assert_eq!(
            fts_index_text("Rustで非同期処理を書く"),
            "Rust で 非 同 期 処 理 を 書 く"
        );
        assert_eq!(fts_index_text("学习Rust编程语言"), "学 习 Rust 编 程 语 言");
        assert_eq!(fts_index_text("FSRS알고리즘"), "FSRS 알 고 리 즘");
        assert_eq!(fts_index_text("Ｎ５の単語"), "N5 の 単 語");
        assert_eq!(
            fts_index_text("Keep `{答|こた}` in code and {丸|まる} outside"),
            "Keep `{ 答| こ た}` in code and 丸 outside"
        );
        assert_eq!(
            fts_index_readings("Keep `{答|こた}` in code and {丸|まる} outside"),
            "Keep `{ 答| こ た}` in code and ま る outside"
        );
        // Non-CJK braces like set-builder notation are not treated as furigana.
        assert_eq!(fts_index_text("{x | x > 0}"), "{x | x > 0}");
        assert_eq!(fts_index_readings("{x | x > 0}"), "");
    }

    #[test]
    fn build_fts_query_handles_latin_cjk_and_mixed_inputs() {
        assert_eq!(
            build_fts_query("ownership rules").as_deref(),
            Some("\"ownership\"* \"rules\"*")
        );
        assert_eq!(build_fts_query("猫").as_deref(), Some("\"猫\""));
        assert_eq!(build_fts_query("勉強").as_deref(), Some("\"勉 強\""));
        assert_eq!(
            build_fts_query("Rust 非同期").as_deref(),
            Some("\"Rust\"* \"非 同 期\"")
        );
        assert_eq!(
            build_fts_query("Rustで非同期").as_deref(),
            Some("\"Rust で 非 同 期\"")
        );
        assert_eq!(build_fts_query("学習Ru").as_deref(), Some("\"学 習 Ru\"*"));
        assert_eq!(build_fts_query("Ｎ５").as_deref(), Some("\"N5\"*"));
        assert_eq!(build_fts_query("\""), None);
    }
}
