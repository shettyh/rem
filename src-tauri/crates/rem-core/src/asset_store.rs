use std::collections::HashSet;

use rusqlite::{params, Connection, OptionalExtension, Row, Transaction};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::collection::write_transaction;
use crate::store::bump_sync_revision;
use crate::{Asset, Collection, CollectionError, Id};

/// Maximum single asset size (25 MB), shared across desktop IPC, `.apkg` import, and CLI media commands.
pub const MAX_ASSET_BYTES: usize = 25 * 1024 * 1024;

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
    if bytes.len() >= 2 && &bytes[0..2] == b"BM" {
        return "image/bmp".into();
    }
    if looks_like_svg(bytes) {
        return "image/svg+xml".into();
    }
    if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WAVE" {
        return "audio/wav".into();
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

    let ext = filename
        .rsplit('.')
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    match ext.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "svg" => "image/svg+xml",
        "bmp" => "image/bmp",
        "mp3" => "audio/mpeg",
        "m4a" => "audio/mp4",
        "aac" => "audio/aac",
        "ogg" | "oga" | "opus" => "audio/ogg",
        "wav" => "audio/wav",
        "flac" => "audio/flac",
        "webm" => "audio/webm",
        _ => "application/octet-stream",
    }
    .to_owned()
}

fn looks_like_svg(bytes: &[u8]) -> bool {
    let prefix = &bytes[..bytes.len().min(512)];
    let head = match std::str::from_utf8(prefix) {
        Ok(text) => text,
        // Truncate cleanly if a valid multi-byte UTF-8 sequence straddles the 512-byte prefix cap.
        Err(err) if err.error_len().is_none() => {
            std::str::from_utf8(&prefix[..err.valid_up_to()]).unwrap_or("")
        }
        Err(_) => return false,
    };
    let trimmed = head.trim_start_matches('\u{feff}').trim_start();
    let lower = trimmed.to_ascii_lowercase();
    lower.starts_with("<svg")
        || (lower.starts_with("<?xml") && lower.contains("<svg"))
        || (lower.starts_with("<!doctype svg"))
}

impl Collection {
    pub fn put_asset(&self, bytes: &[u8], mime: &str, now: i64) -> Result<Asset, CollectionError> {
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
        Ok(asset)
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

    pub fn get_asset_summary(&self, hash: &str) -> Result<Option<AssetSummary>, CollectionError> {
        let connection = self
            .connection
            .lock()
            .map_err(|_| CollectionError::Poisoned)?;
        let row = connection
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
        let referenced = referenced_asset_hashes(&connection)?.contains(&hash);
        Ok(Some(AssetSummary {
            hash,
            mime,
            size_bytes: size_bytes.max(0) as u64,
            created_at,
            referenced,
        }))
    }

    pub fn list_assets(&self) -> Result<Vec<AssetSummary>, CollectionError> {
        let connection = self
            .connection
            .lock()
            .map_err(|_| CollectionError::Poisoned)?;
        let referenced = referenced_asset_hashes(&connection)?;
        let mut statement = connection.prepare(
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
        let mut connection = self
            .connection
            .lock()
            .map_err(|_| CollectionError::Poisoned)?;
        let transaction = write_transaction(&mut connection)?;
        let referenced = referenced_asset_hashes(&transaction)?;
        let hashes = {
            let mut statement = transaction.prepare("SELECT hash FROM assets")?;
            let hashes = statement
                .query_map([], |row| row.get::<_, String>(0))?
                .collect::<Result<Vec<_>, _>>()?;
            hashes
        };
        let orphans: Vec<String> = hashes
            .into_iter()
            .filter(|hash| !referenced.contains(hash))
            .collect();
        for hash in &orphans {
            transaction.execute("DELETE FROM assets WHERE hash = ?1", [hash])?;
        }
        if !orphans.is_empty() {
            bump_sync_revision(&transaction)?;
        }
        transaction.commit()?;
        Ok(orphans.len())
    }
}

/// Collect every `asset:<sha256>` hash referenced by live cards, pending drafts, or pending
/// `sync_outbox` operations so listing, dry-run sweep, and orphan sweeping stay 100% consistent.
fn referenced_asset_hashes(connection: &Connection) -> rusqlite::Result<HashSet<String>> {
    let mut referenced = HashSet::new();
    {
        let mut statement = connection.prepare("SELECT front, back FROM cards")?;
        let markdown = statement
            .query_map([], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
            })?
            .collect::<Result<Vec<_>, _>>()?;
        for (front, back) in markdown {
            referenced.extend(asset_refs(&front));
            referenced.extend(asset_refs(&back));
        }
    }
    {
        let mut statement = connection.prepare("SELECT front, back FROM card_drafts")?;
        let markdown = statement
            .query_map([], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
            })?
            .collect::<Result<Vec<_>, _>>()?;
        for (front, back) in markdown {
            referenced.extend(asset_refs(&front));
            referenced.extend(asset_refs(&back));
        }
    }
    {
        // Preserve assets still referenced by pending sync_outbox ops so they can be
        // uploaded before those ops are pushed to the sync server.
        let mut statement = connection.prepare("SELECT payload_json FROM sync_outbox")?;
        let payloads = statement
            .query_map([], |row| row.get::<_, String>(0))?
            .collect::<Result<Vec<_>, _>>()?;
        for payload in payloads {
            referenced.extend(asset_refs(&payload));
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
