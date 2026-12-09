use std::collections::BTreeSet;

use serde::{Deserialize, Serialize};

use crate::CollectionError;

/// Fenced code block language identifier for Markdown-native Image Occlusion blocks.
pub const OCCLUSION_FENCE_LANG: &str = "rem-occlusion";

/// Upper bound on masks per occlusion block to protect rendering and persistence from malformed input.
pub const MAX_OCCLUSION_MASKS: usize = 200;

/// Minimum normalized mask width/height (0.2% of image dimension).
const MIN_MASK_EXTENT: f64 = 0.002;

/// Visibility behavior for non-active masks during review.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum OcclusionMode {
    /// Hide all masks on the front; highlight the active mask to guess (Anki "Hide All, Guess One").
    #[default]
    #[serde(rename = "hide-all")]
    HideAll,
    /// Hide only the active mask on the front; leave other labels visible (Anki "Hide One, Guess One").
    #[serde(rename = "hide-one")]
    HideOne,
}

impl OcclusionMode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::HideAll => "hide-all",
            Self::HideOne => "hide-one",
        }
    }
}

/// Supported geometric mask primitives (extensible to polygons in future revisions).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum OcclusionShapeType {
    #[default]
    #[serde(rename = "rect")]
    Rect,
    #[serde(rename = "ellipse")]
    Ellipse,
}

/// One normalized occlusion mask placed over an image (`0.0..=1.0` coordinates).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct OcclusionMask {
    /// Positive 1-based group/card index. Multiple shapes with the same `id` form one group.
    pub id: u32,
    #[serde(rename = "type", default)]
    pub shape_type: OcclusionShapeType,
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
}

/// Parsed, sanitized Image Occlusion block stored inside a ```` ```rem-occlusion ```` Markdown fence.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct OcclusionBlock {
    pub v: u32,
    pub image: String,
    #[serde(default)]
    pub mode: OcclusionMode,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub alt: Option<String>,
    #[serde(default)]
    pub masks: Vec<OcclusionMask>,
}

/// Byte span of a parsed ```` ```rem-occlusion ```` block inside Markdown source.
#[derive(Debug, Clone, PartialEq)]
pub struct OcclusionBlockSpan {
    pub start: usize,
    pub end: usize,
    pub block: OcclusionBlock,
}

/// Returns true if `value` is a valid lowercase `asset:<64-char-sha256>` reference.
pub fn is_valid_asset_ref(value: &str) -> bool {
    let Some(hash) = value.strip_prefix("asset:") else {
        return false;
    };
    hash.len() == 64
        && hash
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

/// Strictly validate an [`OcclusionBlock`] for user/CLI creation (returning a descriptive
/// `CollectionError::InvalidInput` instead of silently dropping invalid masks).
pub fn validate_occlusion_block(block: &OcclusionBlock) -> Result<OcclusionBlock, CollectionError> {
    if block.v != 1 {
        return Err(CollectionError::InvalidInput(format!(
            "unsupported occlusion version: {} (expected 1)",
            block.v
        )));
    }
    let image = block.image.trim();
    if !is_valid_asset_ref(image) {
        return Err(CollectionError::InvalidInput(format!(
            "invalid occlusion image asset reference: {image}"
        )));
    }
    if block.masks.is_empty() {
        return Err(CollectionError::InvalidInput(
            "occlusion block must contain at least one mask".into(),
        ));
    }
    if block.masks.len() > MAX_OCCLUSION_MASKS {
        return Err(CollectionError::InvalidInput(format!(
            "occlusion block exceeds maximum of {MAX_OCCLUSION_MASKS} masks (got {})",
            block.masks.len()
        )));
    }
    let mut sanitized_masks = Vec::with_capacity(block.masks.len());
    for (index, mask) in block.masks.iter().enumerate() {
        let pos = index + 1;
        if mask.id == 0 {
            return Err(CollectionError::InvalidInput(format!(
                "mask #{pos} id must be >= 1"
            )));
        }
        if !mask.x.is_finite() || !mask.y.is_finite() || !mask.w.is_finite() || !mask.h.is_finite()
        {
            return Err(CollectionError::InvalidInput(format!(
                "mask #{pos} coordinates must be finite numbers"
            )));
        }
        if mask.x < 0.0 || mask.x > 1.0 || mask.y < 0.0 || mask.y > 1.0 {
            return Err(CollectionError::InvalidInput(format!(
                "mask #{pos} x and y must be within 0.0..=1.0 (got x={}, y={})",
                mask.x, mask.y
            )));
        }
        if mask.w < MIN_MASK_EXTENT || mask.h < MIN_MASK_EXTENT {
            return Err(CollectionError::InvalidInput(format!(
                "mask #{pos} w and h must be >= {MIN_MASK_EXTENT} (got w={}, h={})",
                mask.w, mask.h
            )));
        }
        if mask.x + mask.w > 1.0 + 1e-6 || mask.y + mask.h > 1.0 + 1e-6 {
            return Err(CollectionError::InvalidInput(format!(
                "mask #{pos} extends outside normalized 0.0..=1.0 image bounds (x+w={}, y+h={})",
                mask.x + mask.w,
                mask.y + mask.h
            )));
        }
        let sanitized = sanitize_mask(mask.clone()).ok_or_else(|| {
            CollectionError::InvalidInput(format!("mask #{pos} has invalid geometry"))
        })?;
        sanitized_masks.push(sanitized);
    }
    let alt = block
        .alt
        .as_ref()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty());
    Ok(OcclusionBlock {
        v: 1,
        image: image.to_owned(),
        mode: block.mode,
        alt,
        masks: sanitized_masks,
    })
}

/// Ensure header text placed above ```` ```rem-occlusion ```` cannot leave an unclosed Markdown
/// code fence open (which would swallow the occlusion block).
pub fn sanitize_header_before_occlusion(header: &str) -> String {
    let normalized = header.replace("\r\n", "\n").replace('\r', "\n");
    let mut open_fence: Option<(u8, usize)> = None;
    for line in normalized.split('\n') {
        match open_fence {
            None => {
                if let Some((ch, len, _info)) = parse_fence_opener(line) {
                    open_fence = Some((ch, len));
                }
            }
            Some((ch, len)) => {
                if is_fence_closer(line, ch, len) {
                    open_fence = None;
                }
            }
        }
    }
    match open_fence {
        None => normalized,
        Some((ch, len)) => {
            let closer = (ch as char).to_string().repeat(len);
            format!("{}\n{closer}", normalized.trim_end())
        }
    }
}

/// Compose optional header Markdown, a canonical ```` ```rem-occlusion ```` block, and optional
/// footer Markdown. Explicit `block.alt` is preserved; otherwise `alt` is derived from the first
/// line of `header` when present.
pub fn compose_occlusion_document(
    header: &str,
    block: &OcclusionBlock,
    footer: &str,
) -> Result<String, serde_json::Error> {
    let sanitized_header = sanitize_header_before_occlusion(header.trim());
    let trimmed_header = sanitized_header.trim();
    let trimmed_footer = footer.trim();
    let explicit_alt = block
        .alt
        .as_ref()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty());
    let derived_alt = if trimmed_header.is_empty() {
        None
    } else {
        let first_line = trimmed_header.lines().next().unwrap_or("");
        if parse_fence_opener(first_line).is_some() {
            None
        } else {
            let stripped = first_line.trim_start_matches('#').trim();
            (!stripped.is_empty()).then(|| stripped.to_owned())
        }
    };
    let mut block_with_alt = block.clone();
    block_with_alt.alt = explicit_alt.or(derived_alt);

    let mut parts = Vec::new();
    if !trimmed_header.is_empty() {
        parts.push(trimmed_header.to_owned());
    }
    parts.push(serialize_occlusion_block(&block_with_alt)?);
    if !trimmed_footer.is_empty() {
        parts.push(trimmed_footer.to_owned());
    }
    Ok(parts.join("\n\n"))
}

fn round4(v: f64) -> f64 {
    let rounded = (v * 10_000.0).round() / 10_000.0;
    if rounded == 0.0 {
        0.0
    } else {
        rounded
    }
}

fn sanitize_mask(mut mask: OcclusionMask) -> Option<OcclusionMask> {
    if mask.id == 0 {
        return None;
    }
    if !mask.x.is_finite() || !mask.y.is_finite() || !mask.w.is_finite() || !mask.h.is_finite() {
        return None;
    }
    if mask.w < MIN_MASK_EXTENT || mask.h < MIN_MASK_EXTENT {
        return None;
    }
    let x = round4(mask.x.clamp(0.0, 1.0 - MIN_MASK_EXTENT));
    let y = round4(mask.y.clamp(0.0, 1.0 - MIN_MASK_EXTENT));
    let max_w = round4((1.0 - x).max(MIN_MASK_EXTENT));
    let max_h = round4((1.0 - y).max(MIN_MASK_EXTENT));
    let w = round4(mask.w).clamp(MIN_MASK_EXTENT, max_w);
    let h = round4(mask.h).clamp(MIN_MASK_EXTENT, max_h);
    mask.x = x;
    mask.y = y;
    mask.w = w;
    mask.h = h;
    mask.label = mask
        .label
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty());
    Some(mask)
}

/// Parse and sanitize a raw JSON payload from inside a ```` ```rem-occlusion ```` fence.
///
/// Matches the TypeScript and Swift parsers: unknown `mode`/`type` values fall back to
/// `"hide-all"`/`"rect"`, and individual malformed masks are dropped without invalidating
/// the rest of the block.
pub fn parse_occlusion_json(raw: &str) -> Option<OcclusionBlock> {
    let value: serde_json::Value = serde_json::from_str(raw.trim()).ok()?;
    let obj = value.as_object()?;
    if obj.get("v").and_then(|v| v.as_u64()) != Some(1) {
        return None;
    }
    let image = obj.get("image").and_then(|v| v.as_str())?.trim();
    if !is_valid_asset_ref(image) {
        return None;
    }
    let mode = match obj.get("mode").and_then(|v| v.as_str()) {
        Some("hide-one") => OcclusionMode::HideOne,
        _ => OcclusionMode::HideAll,
    };
    let alt = obj
        .get("alt")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty());

    let mut masks = Vec::new();
    if let Some(arr) = obj.get("masks").and_then(|v| v.as_array()) {
        for item in arr {
            if masks.len() >= MAX_OCCLUSION_MASKS {
                break;
            }
            if let Some(mask) = parse_mask_value(item) {
                masks.push(mask);
            }
        }
    }

    Some(OcclusionBlock {
        v: 1,
        image: image.to_owned(),
        mode,
        alt,
        masks,
    })
}

fn parse_mask_value(value: &serde_json::Value) -> Option<OcclusionMask> {
    let obj = value.as_object()?;
    let id_u64 = obj.get("id")?.as_u64()?;
    let id = u32::try_from(id_u64).ok()?;
    let shape_type = match obj.get("type").and_then(|v| v.as_str()) {
        Some("ellipse") => OcclusionShapeType::Ellipse,
        _ => OcclusionShapeType::Rect,
    };
    let x = obj.get("x")?.as_f64()?;
    let y = obj.get("y")?.as_f64()?;
    let w = obj.get("w")?.as_f64()?;
    let h = obj.get("h")?.as_f64()?;
    let label = obj
        .get("label")
        .and_then(|v| v.as_str())
        .map(|s| s.to_owned());
    sanitize_mask(OcclusionMask {
        id,
        shape_type,
        x,
        y,
        w,
        h,
        label,
    })
}

/// Serialize a sanitized [`OcclusionBlock`] into a canonical ```` ```rem-occlusion ```` fenced block.
pub fn serialize_occlusion_block(block: &OcclusionBlock) -> Result<String, serde_json::Error> {
    let sanitized = OcclusionBlock {
        v: 1,
        image: block.image.trim().to_owned(),
        mode: block.mode,
        alt: block
            .alt
            .as_ref()
            .map(|s| s.trim().to_owned())
            .filter(|s| !s.is_empty()),
        masks: block
            .masks
            .iter()
            .cloned()
            .filter_map(sanitize_mask)
            .take(MAX_OCCLUSION_MASKS)
            .collect(),
    };
    let json = serde_json::to_string(&sanitized)?;
    Ok(format!("```{OCCLUSION_FENCE_LANG}\n{json}\n```"))
}

pub(crate) fn next_line_span(bytes: &[u8], pos: usize) -> (usize, usize) {
    let len = bytes.len();
    let mut end = pos;
    while end < len && bytes[end] != b'\n' && bytes[end] != b'\r' {
        end += 1;
    }
    let next = if end < len {
        if bytes[end] == b'\r' && end + 1 < len && bytes[end + 1] == b'\n' {
            end + 2
        } else {
            end + 1
        }
    } else {
        len
    };
    (end, next)
}

/// Parse all valid ```` ```rem-occlusion ```` fenced blocks in `markdown`.
pub fn parse_occlusion_blocks(markdown: &str) -> Vec<OcclusionBlockSpan> {
    let mut spans = Vec::new();
    let bytes = markdown.as_bytes();
    let len = bytes.len();
    let mut pos = 0;

    while pos < len {
        let line_start = pos;
        let (line_end, next_pos) = next_line_span(bytes, pos);
        let line = &markdown[line_start..line_end];

        if let Some((fence_char, fence_len, info)) = parse_fence_opener(line) {
            let body_start = next_pos;
            let mut scan = next_pos;
            let mut close_body_end = None;
            let mut close_block_end = None;

            while scan < len {
                let c_start = scan;
                let (c_end, c_next) = next_line_span(bytes, scan);
                let c_line = &markdown[c_start..c_end];
                if is_fence_closer(c_line, fence_char, fence_len) {
                    close_body_end = Some(c_start);
                    close_block_end = Some(c_next);
                    break;
                }
                scan = c_next;
            }

            if let (Some(body_end), Some(block_end)) = (close_body_end, close_block_end) {
                if info.eq_ignore_ascii_case(OCCLUSION_FENCE_LANG) {
                    let body = &markdown[body_start..body_end];
                    if let Some(block) = parse_occlusion_json(body) {
                        spans.push(OcclusionBlockSpan {
                            start: line_start,
                            end: block_end,
                            block,
                        });
                    }
                }
                pos = block_end;
                continue;
            } else {
                // Unclosed fence runs to EOF — nothing else can follow outside this code block.
                break;
            }
        }

        pos = next_pos;
    }

    spans
}

fn parse_fence_opener(line: &str) -> Option<(u8, usize, &str)> {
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
    // Backtick fences cannot contain backticks in info strings per CommonMark.
    if ch == b'`' && rest.contains('`') {
        return None;
    }
    let info = rest.split_whitespace().next().unwrap_or("");
    Some((ch, count, info))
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
    if count < min_len {
        return false;
    }
    line[i + count..].trim().is_empty()
}

/// Sorted, deduplicated positive mask group indices (`1, 2, ...`) present in `markdown`.
pub fn extract_occlusion_indices(markdown: &str) -> Vec<u32> {
    let mut indices = BTreeSet::new();
    for span in parse_occlusion_blocks(markdown) {
        for mask in span.block.masks {
            indices.insert(mask.id);
        }
    }
    indices.into_iter().collect()
}

/// Returns true if `markdown` contains at least one valid `rem-occlusion` block.
pub fn has_image_occlusion(markdown: &str) -> bool {
    !parse_occlusion_blocks(markdown).is_empty()
}

/// Replace `rem-occlusion` blocks with readable plain-text placeholders for card lists and previews.
pub fn strip_occlusion_markup(markdown: &str) -> String {
    let spans = parse_occlusion_blocks(markdown);
    if spans.is_empty() {
        return markdown.to_owned();
    }
    let mut out = String::with_capacity(markdown.len());
    let mut cursor = 0;
    for span in spans {
        out.push_str(&markdown[cursor..span.start]);
        let groups: BTreeSet<u32> = span.block.masks.iter().map(|m| m.id).collect();
        let count = groups.len();
        let label = match &span.block.alt {
            Some(alt) => format!("[Image occlusion: {alt}]"),
            None if count == 1 => "[Image occlusion · 1 mask]".to_owned(),
            None if count > 1 => format!("[Image occlusion · {count} masks]"),
            None => "[Image occlusion]".to_owned(),
        };
        out.push_str(&label);
        out.push('\n');
        cursor = span.end;
    }
    out.push_str(&markdown[cursor..]);
    out.trim().to_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_hash() -> String {
        "a".repeat(64)
    }

    #[test]
    fn parses_valid_occlusion_block_and_extracts_sorted_unique_indices() {
        let hash = sample_hash();
        let md = format!(
            "TCP Header\n\n```rem-occlusion\n{{\"v\":1,\"image\":\"asset:{hash}\",\"mode\":\"hide-all\",\"alt\":\"TCP\",\"masks\":[{{\"id\":2,\"type\":\"ellipse\",\"x\":0.5,\"y\":0.4,\"w\":0.2,\"h\":0.1}},{{\"id\":1,\"type\":\"rect\",\"x\":0.1,\"y\":0.2,\"w\":0.3,\"h\":0.1}},{{\"id\":1,\"type\":\"rect\",\"x\":0.1,\"y\":0.35,\"w\":0.3,\"h\":0.1}}]}}\n```\n"
        );
        let spans = parse_occlusion_blocks(&md);
        assert_eq!(spans.len(), 1);
        assert_eq!(spans[0].block.mode, OcclusionMode::HideAll);
        assert_eq!(spans[0].block.masks.len(), 3);
        assert_eq!(extract_occlusion_indices(&md), vec![1, 2]);
        assert!(has_image_occlusion(&md));
    }

    #[test]
    fn clamps_coordinates_and_drops_invalid_masks() {
        let hash = sample_hash();
        let raw = format!(
            "{{\"v\":1,\"image\":\"asset:{hash}\",\"masks\":[{{\"id\":0,\"x\":0.1,\"y\":0.1,\"w\":0.2,\"h\":0.2}},{{\"id\":1,\"x\":-0.2,\"y\":0.9,\"w\":0.5,\"h\":0.5}},{{\"id\":2,\"x\":0.1,\"y\":0.1,\"w\":0.0001,\"h\":0.2}}]}}"
        );
        let block = parse_occlusion_json(&raw).expect("valid block");
        assert_eq!(block.masks.len(), 1);
        assert_eq!(block.masks[0].id, 1);
        assert_eq!(block.masks[0].x, 0.0);
        assert_eq!(block.masks[0].y, 0.9);
        assert_eq!(block.masks[0].w, 0.5);
        assert_eq!(block.masks[0].h, 0.1);
    }

    #[test]
    fn ignores_non_occlusion_fences_and_invalid_asset_refs() {
        let md = "```json\n{\"v\":1}\n```\n\n```rem-occlusion\n{\"v\":1,\"image\":\"https://evil.example/a.png\",\"masks\":[{\"id\":1,\"x\":0.1,\"y\":0.1,\"w\":0.2,\"h\":0.2}]}\n```\n";
        assert!(parse_occlusion_blocks(md).is_empty());
        assert!(!has_image_occlusion(md));
    }

    #[test]
    fn round_trips_serialization_and_strips_markup() {
        let hash = sample_hash();
        let block = OcclusionBlock {
            v: 1,
            image: format!("asset:{hash}"),
            mode: OcclusionMode::HideOne,
            alt: Some("CPU Pipeline".into()),
            masks: vec![OcclusionMask {
                id: 1,
                shape_type: OcclusionShapeType::Rect,
                x: 0.123456,
                y: 0.25,
                w: 0.3,
                h: 0.15,
                label: Some("Fetch".into()),
            }],
        };
        let fenced = serialize_occlusion_block(&block).expect("serialize");
        let parsed = parse_occlusion_blocks(&fenced);
        assert_eq!(parsed.len(), 1);
        assert_eq!(parsed[0].block.masks[0].x, 0.1235);
        assert_eq!(
            strip_occlusion_markup(&fenced),
            "[Image occlusion: CPU Pipeline]"
        );
    }

    #[test]
    fn validates_occlusion_block_strictly_and_composes_fence_safe_document() {
        let hash = sample_hash();
        let valid = OcclusionBlock {
            v: 1,
            image: format!("asset:{hash}"),
            mode: OcclusionMode::HideAll,
            alt: Some("Explicit Alt".into()),
            masks: vec![OcclusionMask {
                id: 1,
                shape_type: OcclusionShapeType::Rect,
                x: 0.1,
                y: 0.2,
                w: 0.3,
                h: 0.4,
                label: Some("Label".into()),
            }],
        };
        assert!(validate_occlusion_block(&valid).is_ok());

        // Rejects empty masks, bad id, out-of-bounds geometry, and invalid image ref
        let mut empty = valid.clone();
        empty.masks.clear();
        assert!(validate_occlusion_block(&empty).is_err());

        let mut oob = valid.clone();
        oob.masks[0].x = 0.8;
        oob.masks[0].w = 0.3;
        assert!(validate_occlusion_block(&oob).is_err());

        let mut bad_ref = valid.clone();
        bad_ref.image = "https://example.com/a.png".into();
        assert!(validate_occlusion_block(&bad_ref).is_err());

        // Header with unclosed code fence is closed before ```rem-occlusion and explicit alt wins
        let composed =
            compose_occlusion_document("# Header\n```rust\nlet x = 1;", &valid, "Footer").unwrap();
        let spans = parse_occlusion_blocks(&composed);
        assert_eq!(spans.len(), 1);
        assert_eq!(spans[0].block.alt.as_deref(), Some("Explicit Alt"));
        assert!(composed.ends_with("Footer"));

        // When explicit alt is absent, alt is derived from header first line without # prefix
        let mut no_alt = valid;
        no_alt.alt = None;
        let composed_derived = compose_occlusion_document("## TCP Header", &no_alt, "").unwrap();
        let derived_spans = parse_occlusion_blocks(&composed_derived);
        assert_eq!(derived_spans.len(), 1);
        assert_eq!(derived_spans[0].block.alt.as_deref(), Some("TCP Header"));

        // Edge-touching mask rounding keeps x+w <= 1.0 so validate_occlusion_block is idempotent
        let edge_block = OcclusionBlock {
            v: 1,
            image: format!("asset:{hash}"),
            mode: OcclusionMode::HideAll,
            alt: None,
            masks: vec![OcclusionMask {
                id: 1,
                shape_type: OcclusionShapeType::Rect,
                x: 0.50005,
                y: -0.0,
                w: 0.49995,
                h: 1.0,
                label: None,
            }],
        };
        let sanitized = validate_occlusion_block(&edge_block).expect("edge mask valid");
        assert!(sanitized.masks[0].x + sanitized.masks[0].w <= 1.0);
        assert!(sanitized.masks[0].y.is_sign_positive());
        assert!(validate_occlusion_block(&sanitized).is_ok());

        // Bare CR in header does not cause fence differential that swallows rem-occlusion
        let cr_composed = compose_occlusion_document("Title\r```", &sanitized, "").unwrap();
        let cr_spans = parse_occlusion_blocks(&cr_composed);
        assert_eq!(cr_spans.len(), 1);
        assert_eq!(cr_spans[0].block.masks.len(), 1);

        // Fence-only header does not become alt text
        let fence_header =
            compose_occlusion_document("```rust\nlet x = 1;", &sanitized, "").unwrap();
        let fence_spans = parse_occlusion_blocks(&fence_header);
        assert_eq!(fence_spans.len(), 1);
        assert_eq!(fence_spans[0].block.alt, None);
    }
}
