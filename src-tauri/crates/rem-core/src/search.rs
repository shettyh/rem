use std::borrow::Cow;
use std::collections::{HashMap, VecDeque};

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
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub deck_icon: Option<String>,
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
                    // Fall back cleanly only when FTS5's query parser rejects an unusual
                    // Unicode token; propagate operational/integrity errors such as
                    // SQLITE_BUSY, SQLITE_LOCKED, or SQLITE_CORRUPT.
                    Err(CollectionError::Sqlite(ref err)) if is_fts5_syntax_error(err) => {}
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
        "SELECT {CARD_COLUMNS_ALIASED}, d.name AS deck_name, d.color AS deck_color, d.icon AS deck_icon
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
        "SELECT {CARD_COLUMNS_ALIASED}, d.name AS deck_name, d.color AS deck_color, d.icon AS deck_icon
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
        deck_icon: row.get("deck_icon")?,
    })
}

fn is_fts5_syntax_error(err: &rusqlite::Error) -> bool {
    match err {
        rusqlite::Error::SqliteFailure(sqlite_err, Some(msg))
            if sqlite_err.extended_code == rusqlite::ffi::SQLITE_ERROR =>
        {
            let lower = msg.to_ascii_lowercase();
            lower.contains("fts5: syntax error")
                || lower.contains("unterminated string")
                || lower.contains("malformed match expression")
        }
        _ => false,
    }
}

/// Unwrap Anki cloze markers (`{{cN::answer}}` / `{{cN::answer::hint}}`) before furigana and
/// CJK segmentation so phrase queries span cloze boundaries seamlessly while preserving hints.
fn unwrap_cloze_for_fts(text: &str) -> Cow<'_, str> {
    if !text.contains("{{") {
        return Cow::Borrowed(text);
    }
    let spans = crate::cloze::parse_cloze_spans(text);
    if spans.is_empty() {
        return Cow::Borrowed(text);
    }

    let mut out = String::with_capacity(text.len());
    let mut hints: Vec<&str> = Vec::new();
    let mut cursor = 0usize;
    for span in &spans {
        if span.start > cursor {
            out.push_str(&text[cursor..span.start]);
        }
        out.push_str(&span.answer);
        if let Some(hint) = span.hint.as_deref() {
            if !hint.is_empty() {
                hints.push(hint);
            }
        }
        cursor = span.end;
    }
    if cursor < text.len() {
        out.push_str(&text[cursor..]);
    }
    // Separate hints with blank lines so they stay searchable without breaking phrase
    // continuity in the main text or letting unmatched backticks cross into prose.
    for hint in hints {
        out.push_str("\n\n");
        out.push_str(hint);
    }
    Cow::Owned(out)
}

/// Normalize text for FTS5 indexing: unwrap cloze markers, strip valid CJK `{base|reading}`
/// furigana to its base text, NFC-compose Japanese kana combining marks, and insert token
/// boundaries around CJK characters while leaving Latin words untouched.
pub(crate) fn fts_index_text(text: &str) -> String {
    let unwrapped = unwrap_cloze_for_fts(text);
    let (base, _) = split_furigana_surfaces(&unwrapped);
    segment_cjk_for_fts(&base)
}

/// Produce the reading-expanded surface for FTS5 indexing when `text` contains at least one
/// valid CJK `{base|reading}` furigana span; otherwise returns an empty string.
pub(crate) fn fts_index_readings(text: &str) -> String {
    let unwrapped = unwrap_cloze_for_fts(text);
    let (_, readings) = split_furigana_surfaces(&unwrapped);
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

    // Precompute fenced code blocks and paragraph-scoped inline code spans first so an
    // unmatched backtick can never swallow prose across a fenced block or blank-line break.
    let code_ranges = if text.contains('`') || text.contains("~~~") {
        find_markdown_code_ranges(text)
    } else {
        Vec::new()
    };

    let bytes = text.as_bytes();
    let len = bytes.len();
    let mut base_out = String::with_capacity(len);
    let mut reading_out = String::with_capacity(len);
    let mut found_furigana = false;

    let mut i = 0usize;
    let mut code_idx = 0usize;

    while i < len {
        while code_idx < code_ranges.len() && code_ranges[code_idx].1 <= i {
            code_idx += 1;
        }
        if let Some(&(start, end)) = code_ranges.get(code_idx) {
            if i == start {
                let slice = &text[start..end];
                base_out.push_str(slice);
                reading_out.push_str(slice);
                i = end;
                code_idx += 1;
                continue;
            }
        }
        let limit = code_ranges.get(code_idx).map_or(len, |&(start, _)| start);

        // Potential `{base|reading}` furigana span.
        if bytes[i] == b'{' {
            let mut j = i + 1;
            let mut pipe_pos: Option<usize> = None;
            let mut matched_end: Option<usize> = None;
            while j < limit {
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
                    continue;
                }
                // Structurally `{a|b}` without CJK (e.g. `{x | x > 0}`): emit literally.
                let slice = &text[i..=end];
                base_out.push_str(slice);
                reading_out.push_str(slice);
                i = end + 1;
                continue;
            }

            // Unclosed or invalid `{`: emit `[i..j]` literally and let the outer loop handle `j`.
            let advance = j.max(i + 1);
            let slice = &text[i..advance];
            base_out.push_str(slice);
            reading_out.push_str(slice);
            i = advance;
            continue;
        }

        // Fast-copy plain bytes up to the next `{` or code range.
        let start = i;
        while i < limit && bytes[i] != b'{' {
            i += 1;
        }
        let slice = &text[start..i];
        base_out.push_str(slice);
        reading_out.push_str(slice);
    }

    if found_furigana {
        (base_out, Some(reading_out))
    } else {
        (text.to_owned(), None)
    }
}

/// Locate all Markdown fenced code blocks (`` ``` `` / `~~~`) and inline backtick code spans
/// in linear O(N) time, returning sorted non-overlapping byte ranges `[start, end)`.
///
/// Inline backtick spans are scoped to a single paragraph outside fenced blocks, so an unmatched
/// backtick cannot match across a fenced code boundary or a blank-line paragraph break (`\n\n`).
fn find_markdown_code_ranges(text: &str) -> Vec<(usize, usize)> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    let mut fenced: Vec<(usize, usize)> = Vec::new();
    let mut pos = 0usize;

    while pos < len {
        let line_start = pos;
        let line_end = find_line_end(bytes, pos);
        let next_pos = if line_end < len { line_end + 1 } else { len };
        let line = text[line_start..line_end].trim_end_matches('\r');

        if let Some((fence_char, fence_len)) = parse_fence_opener(line) {
            let mut scan = next_pos;
            let mut block_end = len;
            while scan < len {
                let c_start = scan;
                let c_end = find_line_end(bytes, scan);
                let c_next = if c_end < len { c_end + 1 } else { len };
                let c_line = text[c_start..c_end].trim_end_matches('\r');
                if is_fence_closer(c_line, fence_char, fence_len) {
                    block_end = c_next;
                    break;
                }
                scan = c_next;
            }
            fenced.push((line_start, block_end));
            pos = block_end;
            continue;
        }
        pos = next_pos;
    }

    // Match inline backticks within each paragraph segment outside fenced code blocks.
    let mut inline: Vec<(usize, usize)> = Vec::new();
    let mut gap_start = 0usize;
    for &(f_start, f_end) in &fenced {
        collect_inline_code_in_gap(bytes, gap_start, f_start, &mut inline);
        gap_start = f_end;
    }
    collect_inline_code_in_gap(bytes, gap_start, len, &mut inline);

    let mut ranges = fenced;
    ranges.extend(inline);
    ranges.sort_by_key(|&(start, _)| start);
    ranges
}

fn collect_inline_code_in_gap(
    bytes: &[u8],
    gap_start: usize,
    gap_end: usize,
    out: &mut Vec<(usize, usize)>,
) {
    if gap_start >= gap_end {
        return;
    }

    let mut para_start = gap_start;
    let mut pos = gap_start;
    while pos < gap_end {
        let line_start = pos;
        let mut line_end = pos;
        while line_end < gap_end && bytes[line_end] != b'\n' {
            line_end += 1;
        }
        let next_pos = if line_end < gap_end {
            line_end + 1
        } else {
            gap_end
        };
        let is_blank = bytes[line_start..line_end]
            .iter()
            .all(|&b| matches!(b, b' ' | b'\t' | b'\r'));
        if is_blank {
            match_inline_backticks_in_paragraph(bytes, para_start, line_start, out);
            para_start = next_pos;
        }
        pos = next_pos;
    }
    match_inline_backticks_in_paragraph(bytes, para_start, gap_end, out);
}

fn match_inline_backticks_in_paragraph(
    bytes: &[u8],
    start: usize,
    end: usize,
    out: &mut Vec<(usize, usize)>,
) {
    if start >= end || !bytes[start..end].contains(&b'`') {
        return;
    }

    let mut runs_by_len: HashMap<usize, VecDeque<(usize, usize)>> = HashMap::new();
    let mut all_runs: Vec<(usize, usize)> = Vec::new();
    let mut i = start;
    while i < end {
        if bytes[i] == b'`' {
            let run_start = i;
            while i < end && bytes[i] == b'`' {
                i += 1;
            }
            let run_len = i - run_start;
            all_runs.push((run_start, i));
            runs_by_len
                .entry(run_len)
                .or_default()
                .push_back((run_start, i));
        } else {
            i += 1;
        }
    }

    let mut cursor = start;
    for (run_start, run_end) in all_runs {
        if run_start < cursor {
            continue;
        }
        let run_len = run_end - run_start;
        if let Some(queue) = runs_by_len.get_mut(&run_len) {
            while queue.front().is_some_and(|&(s, _)| s <= run_start) {
                queue.pop_front();
            }
            if let Some(&(_close_start, close_end)) = queue.front() {
                queue.pop_front();
                out.push((run_start, close_end));
                cursor = close_end;
            }
        }
    }
}

fn parse_fence_opener(line: &str) -> Option<(u8, usize)> {
    let bytes = line.as_bytes();
    let mut i = 0;
    while i < bytes.len() && i < 3 && bytes[i] == b' ' {
        i += 1;
    }
    let ch = *bytes.get(i)?;
    if ch != b'`' && ch != b'~' {
        return None;
    }
    let mut count = 0;
    while i + count < bytes.len() && bytes[i + count] == ch {
        count += 1;
    }
    if count < 3 {
        return None;
    }
    let rest = line[i + count..].trim();
    if ch == b'`' && rest.contains('`') {
        return None;
    }
    Some((ch, count))
}

fn is_fence_closer(line: &str, fence_char: u8, min_len: usize) -> bool {
    let bytes = line.as_bytes();
    let mut i = 0;
    while i < bytes.len() && i < 3 && bytes[i] == b' ' {
        i += 1;
    }
    let mut count = 0;
    while i + count < bytes.len() && bytes[i + count] == fence_char {
        count += 1;
    }
    count >= min_len && line[i + count..].trim().is_empty()
}

fn find_line_end(bytes: &[u8], mut pos: usize) -> usize {
    while pos < bytes.len() && bytes[pos] != b'\n' {
        pos += 1;
    }
    pos
}

/// NFC-compose Japanese kana followed by combining voiced (`U+3099`) or semi-voiced (`U+309A`)
/// sound marks (e.g., `か\u{3099}` -> `が`, `ハ\u{309A}` -> `パ`) so NFD and NFC text match
/// identically in FTS5.
fn compose_kana_combining_marks(text: &str) -> Cow<'_, str> {
    if !text.contains(['\u{3099}', '\u{309A}']) {
        return Cow::Borrowed(text);
    }
    let mut out = String::with_capacity(text.len());
    for ch in text.chars() {
        if is_cjk_combining_mark(ch) {
            if let Some(prev) = out.chars().last() {
                if let Some(composed) = compose_kana_pair(prev, ch) {
                    out.pop();
                    out.push(composed);
                    continue;
                }
            }
        }
        out.push(ch);
    }
    Cow::Owned(out)
}

fn compose_kana_pair(base: char, mark: char) -> Option<char> {
    match (base, mark) {
        // Hiragana + U+3099 (dakuten)
        ('う', '\u{3099}') => Some('ゔ'),
        ('か', '\u{3099}') => Some('が'),
        ('き', '\u{3099}') => Some('ぎ'),
        ('く', '\u{3099}') => Some('ぐ'),
        ('け', '\u{3099}') => Some('げ'),
        ('こ', '\u{3099}') => Some('ご'),
        ('さ', '\u{3099}') => Some('ざ'),
        ('し', '\u{3099}') => Some('じ'),
        ('す', '\u{3099}') => Some('ず'),
        ('せ', '\u{3099}') => Some('ぜ'),
        ('そ', '\u{3099}') => Some('ぞ'),
        ('た', '\u{3099}') => Some('だ'),
        ('ち', '\u{3099}') => Some('ぢ'),
        ('つ', '\u{3099}') => Some('づ'),
        ('て', '\u{3099}') => Some('で'),
        ('と', '\u{3099}') => Some('ど'),
        ('は', '\u{3099}') => Some('ば'),
        ('ひ', '\u{3099}') => Some('び'),
        ('ふ', '\u{3099}') => Some('ぶ'),
        ('へ', '\u{3099}') => Some('べ'),
        ('ほ', '\u{3099}') => Some('ぼ'),
        ('ゝ', '\u{3099}') => Some('ゞ'),
        // Hiragana + U+309A (handakuten)
        ('は', '\u{309A}') => Some('ぱ'),
        ('ひ', '\u{309A}') => Some('ぴ'),
        ('ふ', '\u{309A}') => Some('ぷ'),
        ('へ', '\u{309A}') => Some('ぺ'),
        ('ほ', '\u{309A}') => Some('ぽ'),
        // Katakana + U+3099 (dakuten)
        ('ウ', '\u{3099}') => Some('ヴ'),
        ('カ', '\u{3099}') => Some('ガ'),
        ('キ', '\u{3099}') => Some('ギ'),
        ('ク', '\u{3099}') => Some('グ'),
        ('ケ', '\u{3099}') => Some('ゲ'),
        ('コ', '\u{3099}') => Some('ゴ'),
        ('サ', '\u{3099}') => Some('ザ'),
        ('シ', '\u{3099}') => Some('ジ'),
        ('ス', '\u{3099}') => Some('ズ'),
        ('セ', '\u{3099}') => Some('ゼ'),
        ('ソ', '\u{3099}') => Some('ゾ'),
        ('タ', '\u{3099}') => Some('ダ'),
        ('チ', '\u{3099}') => Some('ヂ'),
        ('ツ', '\u{3099}') => Some('ヅ'),
        ('テ', '\u{3099}') => Some('デ'),
        ('ト', '\u{3099}') => Some('ド'),
        ('ハ', '\u{3099}') => Some('バ'),
        ('ヒ', '\u{3099}') => Some('ビ'),
        ('フ', '\u{3099}') => Some('ブ'),
        ('ヘ', '\u{3099}') => Some('ベ'),
        ('ホ', '\u{3099}') => Some('ボ'),
        ('ワ', '\u{3099}') => Some('ヷ'),
        ('ヰ', '\u{3099}') => Some('ヸ'),
        ('ヱ', '\u{3099}') => Some('ヹ'),
        ('ヲ', '\u{3099}') => Some('ヺ'),
        ('ヽ', '\u{3099}') => Some('ヾ'),
        // Katakana + U+309A (handakuten)
        ('ハ', '\u{309A}') => Some('パ'),
        ('ヒ', '\u{309A}') => Some('ピ'),
        ('フ', '\u{309A}') => Some('プ'),
        ('ヘ', '\u{309A}') => Some('ペ'),
        ('ホ', '\u{309A}') => Some('ポ'),
        _ => None,
    }
}

/// Insert whitespace token boundaries around CJK characters so SQLite FTS5 `unicode61` indexes
/// every CJK character as an individual positioned token while leaving Latin/other words intact.
fn segment_cjk_for_fts(text: &str) -> String {
    let normalized = compose_kana_combining_marks(text);
    let mut out = String::with_capacity(normalized.len());
    let mut prev_was_cjk = false;

    for ch in normalized.chars() {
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
    let normalized = compose_kana_combining_marks(raw);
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

    for ch in normalized.chars() {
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

/// Returns `true` only for code/markup operators where FTS5 tokenization would drop significant
/// syntax and exact substring search (`LIKE`) is required.
///
/// Everyday ASCII prose punctuation (`? ! , . ( ) : ; - ' "`) and CJK/Chinese prose punctuation
/// (`、。「」『』・（）【】，．！？：；〜～《》〈〉“”‘’…·`) intentionally stay on the FTS5 path
/// so furigana and CJK phrase queries work naturally.
fn has_code_punctuation(query: &str) -> bool {
    query.contains("::")
        || query.contains("->")
        || query.chars().any(|ch| {
            matches!(
                ch,
                '<' | '>'
                    | '{'
                    | '}'
                    | '|'
                    | '/'
                    | '\\'
                    | '='
                    | '+'
                    | '*'
                    | '&'
                    | '#'
                    | '$'
                    | '@'
                    | '['
                    | ']'
                    | '~'
                    | '`'
            )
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

    #[test]
    fn prose_punctuation_stays_on_fts5_and_only_code_operators_bypass() {
        for prose in [
            "答え?",
            "日本語 (N5)",
            "Note: hello, world!",
            "《紅楼夢》",
            "〈中文〉“引用”‘単’…·",
            "しています。、・「」『』【】，．！？：；〜～",
            "foo-bar's \"quote\"; 50%",
        ] {
            assert!(
                !has_code_punctuation(prose),
                "prose query {prose:?} must not bypass FTS5"
            );
        }

        for code in [
            "Pin<P>",
            "a > b",
            "{答|こた}",
            "std::vec",
            "fn() -> u32",
            "a/b",
            "a\\b",
            "x=1",
            "a+b",
            "a*b",
            "a&b",
            "#rust",
            "$HOME",
            "@user",
            "vec[0]",
            "~home",
            "`code`",
        ] {
            assert!(
                has_code_punctuation(code),
                "code query {code:?} must bypass FTS5"
            );
        }
    }

    #[test]
    fn unmatched_backtick_does_not_cross_fenced_code_or_paragraph_breaks() {
        let before_fence =
            "Stray ` then {答|こた}え\n```\ncode with ` and {星|ほし}\n```\nAfter ` and {丸|まる}";
        assert_eq!(
            fts_index_text(before_fence),
            "Stray ` then 答 え\n```\ncode with ` and { 星| ほ し}\n```\nAfter ` and 丸"
        );
        assert_eq!(
            fts_index_readings(before_fence),
            "Stray ` then こ た え\n```\ncode with ` and { 星| ほ し}\n```\nAfter ` and ま る"
        );

        let across_blank_line =
            "First paragraph ` and {答|こた}え\n\nSecond paragraph {丸|まる} and `";
        assert_eq!(
            fts_index_text(across_blank_line),
            "First paragraph ` and 答 え\n\nSecond paragraph 丸 and `"
        );
        assert_eq!(
            fts_index_readings(across_blank_line),
            "First paragraph ` and こ た え\n\nSecond paragraph ま る and `"
        );

        // Multi-line inline code within the SAME paragraph still protects `{答|こた}` literally.
        let same_para = "`line one\n{答|こた}` and {丸|まる}";
        assert_eq!(fts_index_text(same_para), "`line one\n{ 答| こ た}` and 丸");
        assert_eq!(
            fts_index_readings(same_para),
            "`line one\n{ 答| こ た}` and ま る"
        );
    }

    #[test]
    fn cloze_unwrapping_preserves_cjk_phrase_continuity_and_hints() {
        let cloze = "{{c1::{東京|とうきょう}}}は{{c2::{首都|しゅと}}}です";
        assert_eq!(fts_index_text(cloze), "東 京 は 首 都 で す");
        assert_eq!(
            fts_index_readings(cloze),
            "と う き ょ う は し ゅ と で す"
        );

        let with_hint = "{{c1::{東京|とうきょう}::日本の都市}}は{{c2::{首都|しゅと}}}です";
        assert_eq!(
            fts_index_text(with_hint),
            "東 京 は 首 都 で す\n\n日 本 の 都 市"
        );
    }

    #[test]
    fn nfd_and_nfc_japanese_voiced_kana_normalize_identically() {
        // NFD: か + U+3099 -> が, は + U+309A -> ぱ, ウ + U+3099 -> ヴ, ハ + U+309A -> パ
        let nfd = "か\u{3099}っこう は\u{309A}ん ウ\u{3099}ィ ハ\u{309A}ンツ ゝ\u{3099} ヽ\u{3099}";
        let nfc = "がっこう ぱん ヴィ パンツ ゞ ヾ";
        assert_eq!(compose_kana_combining_marks(nfd), nfc);
        assert_eq!(fts_index_text(nfd), fts_index_text(nfc));
        assert_eq!(build_fts_query(nfd), build_fts_query(nfc));
    }

    #[test]
    fn fts5_error_filter_swallows_only_syntax_errors_and_propagates_sqlite_busy() {
        let busy = rusqlite::Error::SqliteFailure(
            rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_BUSY),
            Some("database is locked".into()),
        );
        let locked = rusqlite::Error::SqliteFailure(
            rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_LOCKED),
            Some("database table is locked".into()),
        );
        let corrupt = rusqlite::Error::SqliteFailure(
            rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_CORRUPT),
            Some("database disk image is malformed".into()),
        );
        let missing_table = rusqlite::Error::SqliteFailure(
            rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_ERROR),
            Some("no such table: cards_fts".into()),
        );
        let fts_syntax = rusqlite::Error::SqliteFailure(
            rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_ERROR),
            Some("fts5: syntax error near \"*\"".into()),
        );

        assert!(!is_fts5_syntax_error(&busy));
        assert!(!is_fts5_syntax_error(&locked));
        assert!(!is_fts5_syntax_error(&corrupt));
        assert!(!is_fts5_syntax_error(&missing_table));
        assert!(is_fts5_syntax_error(&fts_syntax));

        // End-to-end: holding an EXCLUSIVE lock on the SQLite file causes `search_cards`
        // to propagate `SQLITE_BUSY` rather than silently swallowing it.
        let temp = tempfile::tempdir().unwrap();
        let db_path = temp.path().join("busy.sqlite3");
        let collection = Collection::open(&db_path).unwrap();
        let deck = collection.create_deck("Deck", 1_760_000_000_000).unwrap();
        collection
            .create_card(&deck.id, "勉強する", "to study", vec![], 1_760_000_000_001)
            .unwrap();

        {
            let conn = collection.connection.lock().unwrap();
            conn.busy_timeout(std::time::Duration::from_millis(0))
                .unwrap();
            conn.execute_batch("PRAGMA journal_mode = DELETE;").unwrap();
        }

        let locker = Connection::open(&db_path).unwrap();
        locker.execute_batch("BEGIN EXCLUSIVE;").unwrap();

        let err = collection
            .search_cards("勉強", None, 10)
            .expect_err("SQLITE_BUSY must propagate from search_cards");
        match err {
            CollectionError::Sqlite(rusqlite::Error::SqliteFailure(sqlite_err, _)) => {
                assert_eq!(sqlite_err.code, rusqlite::ErrorCode::DatabaseBusy);
            }
            other => panic!("expected SQLITE_BUSY, got {other:?}"),
        }

        locker.execute_batch("ROLLBACK").unwrap();
    }
}
