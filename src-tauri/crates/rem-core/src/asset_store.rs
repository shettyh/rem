use std::collections::HashSet;
use std::path::Path;

use rusqlite::{params, Connection, OptionalExtension, Row, Transaction};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::collection::write_transaction;
use crate::store::bump_sync_revision;
use crate::{Asset, Collection, CollectionError, Id};

/// Maximum single asset size (25 MB), shared across desktop IPC, `.apkg` import, and CLI media commands.
pub const MAX_ASSET_BYTES: usize = 25 * 1024 * 1024;

/// Binary payload + MIME type passed to transactional write helpers so asset ingestion commits
/// atomically with card/draft mutations.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NewAssetInput {
    pub bytes: Vec<u8>,
    pub mime: String,
}

/// Lightweight metadata for a stored binary asset (without loading BLOB bytes or scanning references).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AssetMetadata {
    pub hash: Id,
    pub mime: String,
    pub size_bytes: u64,
    pub created_at: i64,
}

/// Metadata summary for a stored binary asset (avoids loading BLOB bytes into memory).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AssetSummary {
    pub hash: Id,
    pub mime: String,
    pub size_bytes: u64,
    pub created_at: i64,
    pub referenced: bool,
}

/// Compute the lowercase 64-character SHA-256 hex digest used as an asset's content address.
pub fn sha256_hex(bytes: &[u8]) -> String {
    hex::encode(Sha256::digest(bytes))
}

fn looks_like_bmp(bytes: &[u8]) -> bool {
    if bytes.len() < 26 || &bytes[0..2] != b"BM" || bytes[6..10] != [0, 0, 0, 0] {
        return false;
    }
    let pixel_offset = u32::from_le_bytes([bytes[10], bytes[11], bytes[12], bytes[13]]) as usize;
    let dib_header_size = u32::from_le_bytes([bytes[14], bytes[15], bytes[16], bytes[17]]);
    pixel_offset >= 26
        && pixel_offset <= bytes.len()
        && matches!(dib_header_size, 12 | 40 | 52 | 56 | 108 | 124)
}

fn detect_iso_bmff_mime(bytes: &[u8]) -> Option<&'static str> {
    if bytes.len() < 12 || &bytes[4..8] != b"ftyp" {
        return None;
    }
    let box_size = u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) as usize;
    if box_size != 0 && box_size < 12 {
        return None;
    }
    let major = &bytes[8..12];
    match major {
        b"avif" | b"avis" => Some("image/avif"),
        b"heic" | b"heix" | b"hevc" | b"hevx" => Some("image/heic"),
        b"heif" | b"mif1" | b"msf1" => {
            let scan_end = if box_size == 0 {
                bytes.len().min(64)
            } else {
                box_size.min(bytes.len()).min(64)
            };
            let mut offset = 16;
            while offset + 4 <= scan_end {
                match &bytes[offset..offset + 4] {
                    b"avif" | b"avis" => return Some("image/avif"),
                    b"heic" | b"heix" | b"hevc" | b"hevx" => return Some("image/heic"),
                    _ => offset += 4,
                }
            }
            Some("image/heif")
        }
        b"M4A " | b"M4B " | b"M4P " => Some("audio/mp4"),
        _ => None,
    }
}

/// Resolve the MIME type to store for a downloaded remote asset. When the server coerces
/// non-allowlisted types (e.g. `image/svg+xml`) to `application/octet-stream` or omits
/// `Content-Type`, fall back to local magic-byte sniffing so rendered blobs keep their type.
pub(crate) fn resolve_remote_asset_mime(mime: &str, bytes: &[u8]) -> String {
    let trimmed = mime.trim();
    let media_type = trimmed.split(';').next().unwrap_or("").trim();
    if media_type.is_empty() || media_type.eq_ignore_ascii_case("application/octet-stream") {
        detect_media_mime("", bytes)
    } else {
        trimmed.to_owned()
    }
}

/// Detect a media asset's MIME type from file magic bytes, falling back to the filename extension.
pub fn detect_media_mime(filename: &str, bytes: &[u8]) -> String {
    if bytes.starts_with(&[0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A]) {
        return "image/png".into();
    }
    if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        return "image/jpeg".into();
    }
    if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        return "image/gif".into();
    }
    if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        return "image/webp".into();
    }
    if bytes.starts_with(&[b'I', b'I', 0x2A, 0x00])
        || bytes.starts_with(&[b'I', b'I', 0x2B, 0x00])
        || bytes.starts_with(&[b'M', b'M', 0x00, 0x2A])
        || bytes.starts_with(&[b'M', b'M', 0x00, 0x2B])
    {
        return "image/tiff".into();
    }
    if let Some(bmff_mime) = detect_iso_bmff_mime(bytes) {
        return bmff_mime.into();
    }
    if looks_like_bmp(bytes) {
        return "image/bmp".into();
    }
    if looks_like_svg(bytes) {
        return "image/svg+xml".into();
    }
    if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WAVE" {
        return "audio/wav".into();
    }
    if bytes.len() >= 12
        && &bytes[0..4] == b"FORM"
        && (&bytes[8..12] == b"AIFF" || &bytes[8..12] == b"AIFC")
    {
        return "audio/aiff".into();
    }
    // Check ID3 tag or valid MPEG frame header (rejecting UTF-16LE BOM 0xFF 0xFE and reserved bits).
    let looks_like_mpeg_frame = bytes.len() >= 4
        && bytes[0] == 0xFF
        && (bytes[1] & 0xE0) == 0xE0
        && bytes[1] != 0xFE
        && (bytes[1] & 0x18) != 0x08
        && (bytes[1] & 0x06) != 0x00
        && (bytes[2] & 0xF0) != 0xF0
        && (bytes[2] & 0x0C) != 0x0C;
    if bytes.starts_with(b"ID3") || looks_like_mpeg_frame {
        return "audio/mpeg".into();
    }
    if bytes.starts_with(b"OggS") {
        return "audio/ogg".into();
    }
    if bytes.starts_with(b"fLaC") {
        return "audio/flac".into();
    }

    let ext = Path::new(filename)
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    match ext.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "svg" => "image/svg+xml",
        "bmp" => "image/bmp",
        "tif" | "tiff" => "image/tiff",
        "heic" => "image/heic",
        "heif" => "image/heif",
        "avif" => "image/avif",
        "mp3" => "audio/mpeg",
        "m4a" => "audio/mp4",
        "aac" => "audio/aac",
        "ogg" | "oga" | "opus" => "audio/ogg",
        "wav" => "audio/wav",
        "aif" | "aiff" => "audio/aiff",
        "flac" => "audio/flac",
        "webm" => "audio/webm",
        _ => "application/octet-stream",
    }
    .to_owned()
}

fn looks_like_svg(bytes: &[u8]) -> bool {
    let prefix = &bytes[..bytes.len().min(4096)];
    let head = match std::str::from_utf8(prefix) {
        Ok(text) => text,
        // Truncate cleanly if a valid multi-byte UTF-8 sequence straddles the prefix cap.
        Err(err) if err.error_len().is_none() => {
            std::str::from_utf8(&prefix[..err.valid_up_to()]).unwrap_or("")
        }
        Err(_) => return false,
    };
    let mut rest = head.trim_start_matches('\u{feff}').trim_start();
    loop {
        if let Some(after_pi) = rest.strip_prefix("<?") {
            let Some(end) = after_pi.find("?>") else {
                return false;
            };
            rest = after_pi[end + 2..].trim_start();
            continue;
        }
        if let Some(after_comment) = rest.strip_prefix("<!--") {
            let Some(end) = after_comment.find("-->") else {
                return false;
            };
            rest = after_comment[end + 3..].trim_start();
            continue;
        }
        if rest.len() >= 9 && rest.as_bytes()[..9].eq_ignore_ascii_case(b"<!doctype") {
            let after_kw = &rest[9..];
            let has_ws = after_kw
                .as_bytes()
                .first()
                .is_some_and(u8::is_ascii_whitespace);
            if has_ws {
                let trimmed_name = after_kw.trim_start();
                if trimmed_name.len() >= 3
                    && trimmed_name.as_bytes()[..3].eq_ignore_ascii_case(b"svg")
                    && trimmed_name
                        .as_bytes()
                        .get(3)
                        .is_some_and(|b| b.is_ascii_whitespace() || matches!(b, b'>' | b'['))
                {
                    return true;
                }
            }
            let Some(end) = after_kw.find('>') else {
                return false;
            };
            rest = after_kw[end + 1..].trim_start();
            continue;
        }
        break;
    }

    rest.len() >= 4
        && rest.as_bytes()[..4].eq_ignore_ascii_case(b"<svg")
        && rest
            .as_bytes()
            .get(4)
            .is_some_and(|b| b.is_ascii_whitespace() || matches!(b, b'>' | b'/'))
}

impl Collection {
    pub fn put_asset(&self, bytes: &[u8], mime: &str, now: i64) -> Result<Asset, CollectionError> {
        self.put_asset_with_status(bytes, mime, now)
            .map(|(asset, _)| asset)
    }

    /// Store a binary asset by SHA-256 content address, returning `(asset, inserted)` atomically
    /// (`inserted == false` if an asset with the same SHA-256 already existed).
    pub fn put_asset_with_status(
        &self,
        bytes: &[u8],
        mime: &str,
        now: i64,
    ) -> Result<(Asset, bool), CollectionError> {
        let mut connection = self
            .connection
            .lock()
            .map_err(|_| CollectionError::Poisoned)?;
        let transaction = write_transaction(&mut connection)?;
        let (asset, inserted) = put_asset_in_tx(&transaction, bytes, mime, now)?;
        if inserted {
            bump_sync_revision(&transaction)?;
        }
        transaction.commit()?;
        Ok((asset, inserted))
    }

    pub fn get_asset(&self, hash: &str) -> Result<Option<Asset>, CollectionError> {
        let connection = self
            .connection
            .lock()
            .map_err(|_| CollectionError::Poisoned)?;
        connection
            .query_row(
                "SELECT hash, mime, bytes, created_at FROM assets WHERE hash = ?1",
                [hash],
                asset_from_row,
            )
            .optional()
            .map_err(Into::into)
    }

    pub fn has_asset(&self, hash: &str) -> Result<bool, CollectionError> {
        let connection = self
            .connection
            .lock()
            .map_err(|_| CollectionError::Poisoned)?;
        let exists: bool = connection.query_row(
            "SELECT EXISTS(SELECT 1 FROM assets WHERE hash = ?1)",
            [hash],
            |row| row.get(0),
        )?;
        Ok(exists)
    }

    /// Fetch an asset's metadata (`hash`, `mime`, `size_bytes`, `created_at`) in O(1) without
    /// loading BLOB bytes or scanning cards/drafts/outbox for references.
    pub fn get_asset_metadata(&self, hash: &str) -> Result<Option<AssetMetadata>, CollectionError> {
        let connection = self
            .connection
            .lock()
            .map_err(|_| CollectionError::Poisoned)?;
        let row = connection
            .query_row(
                "SELECT hash, mime, LENGTH(bytes), created_at FROM assets WHERE hash = ?1",
                [hash],
                |row| {
                    Ok(AssetMetadata {
                        hash: row.get(0)?,
                        mime: row.get(1)?,
                        size_bytes: row.get::<_, i64>(2)?.max(0) as u64,
                        created_at: row.get(3)?,
                    })
                },
            )
            .optional()?;
        Ok(row)
    }

    pub fn get_asset_summary(&self, hash: &str) -> Result<Option<AssetSummary>, CollectionError> {
        let mut connection = self
            .connection
            .lock()
            .map_err(|_| CollectionError::Poisoned)?;
        let transaction = connection.transaction()?;
        let row = transaction
            .query_row(
                "SELECT hash, mime, LENGTH(bytes), created_at FROM assets WHERE hash = ?1",
                [hash],
                |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, i64>(2)?,
                        row.get::<_, i64>(3)?,
                    ))
                },
            )
            .optional()?;
        let Some((hash, mime, size_bytes, created_at)) = row else {
            return Ok(None);
        };
        let referenced = referenced_asset_hashes(&transaction)?.contains(&hash);
        Ok(Some(AssetSummary {
            hash,
            mime,
            size_bytes: size_bytes.max(0) as u64,
            created_at,
            referenced,
        }))
    }

    pub fn list_assets(&self) -> Result<Vec<AssetSummary>, CollectionError> {
        let mut connection = self
            .connection
            .lock()
            .map_err(|_| CollectionError::Poisoned)?;
        let transaction = connection.transaction()?;
        let referenced = referenced_asset_hashes(&transaction)?;
        let mut statement = transaction.prepare(
            "SELECT hash, mime, LENGTH(bytes), created_at FROM assets ORDER BY created_at, hash",
        )?;
        let assets = statement
            .query_map([], |row| {
                let hash: String = row.get(0)?;
                let mime: String = row.get(1)?;
                let size_bytes: i64 = row.get(2)?;
                let created_at: i64 = row.get(3)?;
                let is_ref = referenced.contains(&hash);
                Ok(AssetSummary {
                    hash,
                    mime,
                    size_bytes: size_bytes.max(0) as u64,
                    created_at,
                    referenced: is_ref,
                })
            })?
            .collect::<Result<Vec<_>, _>>()?;
        Ok(assets)
    }

    pub fn orphan_asset_summaries(&self) -> Result<Vec<AssetSummary>, CollectionError> {
        Ok(self
            .list_assets()?
            .into_iter()
            .filter(|asset| !asset.referenced)
            .collect())
    }

    pub fn asset_stats(&self) -> Result<(u64, u64), CollectionError> {
        let connection = self
            .connection
            .lock()
            .map_err(|_| CollectionError::Poisoned)?;
        let (count, total_bytes): (i64, i64) = connection.query_row(
            "SELECT COUNT(*), COALESCE(SUM(LENGTH(bytes)), 0) FROM assets",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )?;
        Ok((count.max(0) as u64, total_bytes.max(0) as u64))
    }

    pub fn sweep_orphan_assets(&self) -> Result<usize, CollectionError> {
        Ok(self.sweep_orphan_assets_detailed()?.len())
    }

    /// Atomically identify and delete all orphan assets (not referenced by live cards, pending
    /// drafts, or pending `sync_outbox` ops) inside one transaction, returning the exact deleted
    /// asset summaries.
    pub fn sweep_orphan_assets_detailed(&self) -> Result<Vec<AssetSummary>, CollectionError> {
        let mut connection = self
            .connection
            .lock()
            .map_err(|_| CollectionError::Poisoned)?;
        let transaction = write_transaction(&mut connection)?;
        let referenced = referenced_asset_hashes(&transaction)?;
        let orphans = {
            let mut statement = transaction.prepare(
                "SELECT hash, mime, LENGTH(bytes), created_at FROM assets ORDER BY created_at, hash",
            )?;
            let mut rows = statement.query([])?;
            let mut out = Vec::new();
            while let Some(row) = rows.next()? {
                let hash: String = row.get(0)?;
                if !referenced.contains(&hash) {
                    out.push(AssetSummary {
                        hash,
                        mime: row.get(1)?,
                        size_bytes: row.get::<_, i64>(2)?.max(0) as u64,
                        created_at: row.get(3)?,
                        referenced: false,
                    });
                }
            }
            out
        };
        for asset in &orphans {
            transaction.execute("DELETE FROM assets WHERE hash = ?1", [&asset.hash])?;
        }
        if !orphans.is_empty() {
            bump_sync_revision(&transaction)?;
        }
        transaction.commit()?;
        Ok(orphans)
    }
}

/// Collect every `asset:<sha256>` hash referenced by live cards, pending drafts, or pending
/// `sync_outbox` operations so listing, dry-run sweep, and orphan sweeping stay 100% consistent.
fn referenced_asset_hashes(connection: &Connection) -> rusqlite::Result<HashSet<String>> {
    let mut referenced = HashSet::new();
    {
        let mut statement = connection.prepare("SELECT front, back FROM cards")?;
        let mut rows = statement.query([])?;
        while let Some(row) = rows.next()? {
            let front = row.get_ref(0)?.as_str()?;
            let back = row.get_ref(1)?.as_str()?;
            referenced.extend(asset_refs(front));
            referenced.extend(asset_refs(back));
        }
    }
    {
        let mut statement = connection.prepare("SELECT front, back FROM card_drafts")?;
        let mut rows = statement.query([])?;
        while let Some(row) = rows.next()? {
            let front = row.get_ref(0)?.as_str()?;
            let back = row.get_ref(1)?.as_str()?;
            referenced.extend(asset_refs(front));
            referenced.extend(asset_refs(back));
        }
    }
    {
        // Preserve assets still referenced by pending sync_outbox ops so they can be
        // uploaded before those ops are pushed to the sync server.
        let mut statement = connection.prepare("SELECT payload_json FROM sync_outbox")?;
        let mut rows = statement.query([])?;
        while let Some(row) = rows.next()? {
            let payload = row.get_ref(0)?.as_str()?;
            referenced.extend(asset_refs(payload));
        }
    }
    Ok(referenced)
}

pub(crate) fn put_asset_in_tx(
    transaction: &Transaction<'_>,
    bytes: &[u8],
    mime: &str,
    now: i64,
) -> Result<(Asset, bool), CollectionError> {
    if bytes.len() > MAX_ASSET_BYTES {
        return Err(CollectionError::InvalidInput(format!(
            "asset exceeds maximum supported size ({MAX_ASSET_BYTES} bytes)"
        )));
    }
    let hash = sha256_hex(bytes);
    transaction.execute(
        "DELETE FROM pending_asset_downloads WHERE hash = ?1",
        [&hash],
    )?;
    if let Some(existing) = find_asset(transaction, &hash)? {
        return Ok((existing, false));
    }
    let asset = Asset {
        hash,
        mime: mime.to_owned(),
        bytes: bytes.to_vec(),
        created_at: now,
    };
    transaction.execute(
        "INSERT INTO assets(hash, mime, bytes, created_at) VALUES (?1, ?2, ?3, ?4)",
        params![asset.hash, asset.mime, asset.bytes, asset.created_at],
    )?;
    Ok((asset, true))
}

pub(crate) fn put_assets_in_tx(
    transaction: &Transaction<'_>,
    assets: &[NewAssetInput],
    now: i64,
) -> Result<bool, CollectionError> {
    let mut inserted_any = false;
    for asset in assets {
        let (_, inserted) = put_asset_in_tx(transaction, &asset.bytes, &asset.mime, now)?;
        inserted_any |= inserted;
    }
    Ok(inserted_any)
}

fn find_asset(transaction: &Transaction<'_>, hash: &str) -> rusqlite::Result<Option<Asset>> {
    transaction
        .query_row(
            "SELECT hash, mime, bytes, created_at FROM assets WHERE hash = ?1",
            [hash],
            asset_from_row,
        )
        .optional()
}

pub(crate) fn asset_from_row(row: &Row<'_>) -> rusqlite::Result<Asset> {
    Ok(Asset {
        hash: row.get(0)?,
        mime: row.get(1)?,
        bytes: row.get(2)?,
        created_at: row.get(3)?,
    })
}

pub(crate) use rem_sync_reduce::asset_refs;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detect_media_mime_sniffs_tiff_iso_bmff_and_aiff() {
        assert_eq!(
            detect_media_mime("", &[b'I', b'I', 0x2A, 0x00, 0x08, 0x00]),
            "image/tiff"
        );
        assert_eq!(
            detect_media_mime("", &[b'M', b'M', 0x00, 0x2A, 0x00, 0x08]),
            "image/tiff"
        );
        // ISO BMFF ftyp boxes
        let heic = b"\x00\x00\x00\x18ftypheic\x00\x00\x00\x00mif1heic";
        assert_eq!(detect_media_mime("", heic), "image/heic");
        let avif_mif1 = b"\x00\x00\x00\x18ftypmif1\x00\x00\x00\x00mif1avif";
        assert_eq!(detect_media_mime("", avif_mif1), "image/avif");
        let heif = b"\x00\x00\x00\x14ftypmif1\x00\x00\x00\x00mif1";
        assert_eq!(detect_media_mime("", heif), "image/heif");
        let m4a = b"\x00\x00\x00\x14ftypM4A \x00\x00\x00\x00M4A ";
        assert_eq!(detect_media_mime("", m4a), "audio/mp4");
        // Ogg Opus container starts with OggS
        assert_eq!(detect_media_mime("", b"OggS\x00\x02OpusHead"), "audio/ogg");
        // AIFF
        assert_eq!(
            detect_media_mime("", b"FORM\x00\x00\x00\x10AIFF"),
            "audio/aiff"
        );
        // Invalid box size (< 12) does not false-positive
        assert_eq!(
            detect_media_mime("", b"\x00\x00\x00\x04ftypheic"),
            "application/octet-stream"
        );
    }

    #[test]
    fn resolve_remote_asset_mime_infers_on_octet_stream_or_blank() {
        let svg = b"<svg xmlns=\"http://www.w3.org/2000/svg\"><circle r=\"4\"/></svg>";
        assert_eq!(
            resolve_remote_asset_mime("application/octet-stream", svg),
            "image/svg+xml"
        );
        assert_eq!(
            resolve_remote_asset_mime("Application/Octet-Stream; charset=binary", svg),
            "image/svg+xml"
        );
        assert_eq!(resolve_remote_asset_mime("   ", svg), "image/svg+xml");
        assert_eq!(resolve_remote_asset_mime("image/png", svg), "image/png");
        assert_eq!(
            resolve_remote_asset_mime("application/octet-stream", b"\x01\x02\x03\x04"),
            "application/octet-stream"
        );
    }
}
