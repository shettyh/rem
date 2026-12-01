use std::collections::HashSet;
use std::fs::{self, File};
use std::io::Read;
use std::path::Path;

use rem_core::{
    detect_media_mime, extract_asset_refs, is_valid_asset_ref, sha256_hex, Collection,
    MAX_ASSET_BYTES,
};
use serde::Serialize;

use crate::cli::{
    ImageAlign, MediaAddArgs, MediaExportArgs, MediaListArgs, MediaSweepArgs, OutputFormat,
};
use crate::output::{input_error, now_millis, write_json, CliError, Success, OUTPUT_VERSION};

#[derive(Debug, Clone)]
pub struct PreparedMedia {
    pub hash: String,
    pub mime: String,
    pub bytes: Vec<u8>,
    pub size_bytes: u64,
    pub filename: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MediaAssetPayload {
    pub hash: String,
    #[serde(rename = "ref")]
    pub asset_ref: String,
    pub markdown: String,
    pub mime: String,
    pub size_bytes: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub created_at: Option<i64>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MediaRefSummary {
    pub hash: String,
    #[serde(rename = "ref")]
    pub asset_ref: String,
    pub mime: String,
    pub size_bytes: u64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct MediaAddData {
    dry_run: bool,
    status: &'static str,
    asset: MediaAssetPayload,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct MediaListItem {
    hash: String,
    #[serde(rename = "ref")]
    asset_ref: String,
    mime: String,
    size_bytes: u64,
    created_at: i64,
    referenced: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct MediaListData {
    assets: Vec<MediaListItem>,
    total_count: usize,
    total_bytes: u64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct MediaExportData {
    hash: String,
    #[serde(rename = "ref")]
    asset_ref: String,
    mime: String,
    size_bytes: u64,
    path: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct MediaSweepData {
    dry_run: bool,
    removed_count: usize,
    reclaimed_bytes: u64,
    hashes: Vec<String>,
}

pub fn parse_asset_hash(raw: &str) -> Result<String, CliError> {
    let trimmed = raw.trim();
    let candidate = trimmed.strip_prefix("asset:").unwrap_or(trimmed);
    let as_ref = format!("asset:{candidate}");
    if !is_valid_asset_ref(&as_ref) {
        return Err(input_error(
            "invalid_asset_ref",
            format!(
                "invalid asset reference '{raw}'; expected a 64-character lowercase SHA-256 hex digest or asset:<sha256>"
            ),
        ));
    }
    Ok(candidate.to_owned())
}

pub fn validate_mime(raw: &str) -> Result<String, CliError> {
    let normalized = raw.trim().to_ascii_lowercase();
    let Some((major, minor)) = normalized.split_once('/') else {
        return Err(input_error(
            "invalid_mime",
            format!("invalid MIME type '{raw}'; expected type/subtype (e.g. image/png)"),
        ));
    };
    let valid_part = |s: &str| {
        !s.is_empty()
            && s.bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'+' | b'.' | b'_'))
    };
    if !valid_part(major) || !valid_part(minor) {
        return Err(input_error(
            "invalid_mime",
            format!("invalid MIME type '{raw}'; expected type/subtype (e.g. image/png)"),
        ));
    }
    Ok(normalized)
}

pub fn read_and_prepare_media(
    path: &Path,
    mime_override: Option<&str>,
    require_image: bool,
) -> Result<PreparedMedia, CliError> {
    let file = File::open(path).map_err(|error| {
        input_error(
            "input_read_failed",
            format!("could not read media file {}: {error}", path.display()),
        )
    })?;
    let mut bytes = Vec::new();
    file.take(MAX_ASSET_BYTES as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(|error| {
            input_error(
                "input_read_failed",
                format!("could not read media file {}: {error}", path.display()),
            )
        })?;
    if bytes.is_empty() {
        return Err(input_error(
            "invalid_input",
            format!("media file is empty: {}", path.display()),
        ));
    }
    if bytes.len() > MAX_ASSET_BYTES {
        return Err(input_error(
            "asset_too_large",
            format!(
                "media file {} exceeds the maximum supported size (25 MB)",
                path.display()
            ),
        ));
    }

    let filename = path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("asset")
        .to_owned();
    let mime = match mime_override {
        Some(explicit) => validate_mime(explicit)?,
        None => {
            let detected = detect_media_mime(&filename, &bytes);
            if detected == "application/octet-stream" {
                return Err(input_error(
                    "unsupported_media_type",
                    format!(
                        "could not detect supported image or audio type for {} (pass --mime to override)",
                        path.display()
                    ),
                ));
            }
            detected
        }
    };
    if require_image && !mime.starts_with("image/") {
        return Err(input_error(
            "unsupported_media_type",
            format!(
                "expected an image file for {}, detected MIME type '{mime}'",
                path.display()
            ),
        ));
    }
    let hash = sha256_hex(&bytes);
    let size_bytes = bytes.len() as u64;
    Ok(PreparedMedia {
        hash,
        mime,
        bytes,
        size_bytes,
        filename,
    })
}

pub fn default_alt_from_path(path: &Path) -> String {
    let raw = path
        .file_stem()
        .and_then(|stem| stem.to_str())
        .unwrap_or("image");
    sanitize_markdown_label(raw)
}

pub fn sanitize_markdown_label(raw: &str) -> String {
    raw.chars()
        .map(|c| match c {
            '[' | ']' | '(' | ')' | '\r' | '\n' => ' ',
            other => other,
        })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

pub fn image_markdown(hash: &str, alt: &str, align: ImageAlign) -> String {
    let clean_alt = sanitize_markdown_label(alt);
    match align {
        ImageAlign::Center => format!("![{clean_alt}](asset:{hash})"),
        ImageAlign::Left => format!("![{clean_alt}](asset:{hash}#left)"),
        ImageAlign::Right => format!("![{clean_alt}](asset:{hash}#right)"),
    }
}

pub fn media_markdown(hash: &str, mime: &str, filename: &str) -> String {
    if mime.starts_with("audio/") {
        let clean = sanitize_markdown_label(filename);
        let label = if clean.is_empty() {
            "Audio".to_owned()
        } else {
            clean
        };
        format!("[Audio: {label}](asset:{hash})")
    } else {
        let stem = Path::new(filename)
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("image");
        image_markdown(hash, stem, ImageAlign::Center)
    }
}

pub fn validate_referenced_assets(
    collection: &Collection,
    markdown: &str,
    pending_hashes: &HashSet<String>,
) -> Result<(), CliError> {
    let mut missing: Vec<String> = extract_asset_refs(markdown)
        .into_iter()
        .filter(|hash| !pending_hashes.contains(hash))
        .collect();
    missing.sort();
    for hash in missing {
        if !collection.has_asset(&hash)? {
            return Err(input_error(
                "asset_not_found",
                format!(
                    "referenced asset not found in collection: asset:{hash} (ingest it first with `rem media add <file>`)"
                ),
            ));
        }
    }
    Ok(())
}

pub fn persist_prepared_assets(
    collection: &Collection,
    assets: &[PreparedMedia],
    now: i64,
) -> Result<(), CliError> {
    let mut seen = HashSet::new();
    for asset in assets {
        if seen.insert(asset.hash.as_str()) {
            collection.put_asset(&asset.bytes, &asset.mime, now)?;
        }
    }
    Ok(())
}

pub fn add_media(collection: &Collection, args: MediaAddArgs) -> Result<(), CliError> {
    let prepared = read_and_prepare_media(&args.file, args.mime.as_deref(), false)?;
    let (status, mime, size_bytes, created_at) =
        if let Some(existing) = collection.get_asset_summary(&prepared.hash)? {
            (
                "existing",
                existing.mime,
                existing.size_bytes,
                Some(existing.created_at),
            )
        } else if args.dry_run {
            (
                "wouldCreate",
                prepared.mime.clone(),
                prepared.size_bytes,
                None,
            )
        } else {
            let stored = collection.put_asset(&prepared.bytes, &prepared.mime, now_millis())?;
            (
                "created",
                stored.mime,
                stored.bytes.len() as u64,
                Some(stored.created_at),
            )
        };

    let asset_ref = format!("asset:{}", prepared.hash);
    let markdown = media_markdown(&prepared.hash, &mime, &prepared.filename);

    match args.output {
        OutputFormat::Text => {
            println!("{status}\t{asset_ref}\t{mime}\t{size_bytes}");
        }
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "media.add",
            data: MediaAddData {
                dry_run: args.dry_run,
                status,
                asset: MediaAssetPayload {
                    hash: prepared.hash,
                    asset_ref,
                    markdown,
                    mime,
                    size_bytes,
                    created_at,
                },
            },
        }),
    }
    Ok(())
}

pub fn list_media(collection: &Collection, args: MediaListArgs) -> Result<(), CliError> {
    let summaries = collection
        .list_assets()?
        .into_iter()
        .filter(|asset| !args.unused || !asset.referenced)
        .collect::<Vec<_>>();
    let total_count = summaries.len();
    let total_bytes: u64 = summaries.iter().map(|asset| asset.size_bytes).sum();

    match args.output {
        OutputFormat::Text if summaries.is_empty() => {
            if args.unused {
                println!("No unused media assets.");
            } else {
                println!("No media assets.");
            }
        }
        OutputFormat::Text => {
            for asset in summaries {
                let state = if asset.referenced { "used" } else { "unused" };
                println!(
                    "{}\t{}\t{}\t{state}",
                    asset.hash, asset.mime, asset.size_bytes
                );
            }
        }
        OutputFormat::Json => {
            let assets = summaries
                .into_iter()
                .map(|asset| {
                    let asset_ref = format!("asset:{}", asset.hash);
                    MediaListItem {
                        hash: asset.hash,
                        asset_ref,
                        mime: asset.mime,
                        size_bytes: asset.size_bytes,
                        created_at: asset.created_at,
                        referenced: asset.referenced,
                    }
                })
                .collect();
            write_json(&Success {
                version: OUTPUT_VERSION,
                command: "media.list",
                data: MediaListData {
                    assets,
                    total_count,
                    total_bytes,
                },
            });
        }
    }
    Ok(())
}

pub fn export_media(collection: &Collection, args: MediaExportArgs) -> Result<(), CliError> {
    let hash = parse_asset_hash(&args.asset)?;
    let asset = collection
        .get_asset(&hash)?
        .ok_or_else(|| input_error("asset_not_found", format!("asset not found: asset:{hash}")))?;
    if args.to.exists() && !args.force {
        return Err(input_error(
            "output_exists",
            format!(
                "output path already exists (pass --force to overwrite): {}",
                args.to.display()
            ),
        ));
    }
    fs::write(&args.to, &asset.bytes).map_err(|error| {
        input_error(
            "output_write_failed",
            format!("could not write asset to {}: {error}", args.to.display()),
        )
    })?;

    let size_bytes = asset.bytes.len() as u64;
    let asset_ref = format!("asset:{}", asset.hash);
    let path_str = args.to.display().to_string();
    match args.output {
        OutputFormat::Text => {
            println!("exported\t{asset_ref}\t{path_str}\t{size_bytes}");
        }
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "media.export",
            data: MediaExportData {
                hash: asset.hash,
                asset_ref,
                mime: asset.mime,
                size_bytes,
                path: path_str,
            },
        }),
    }
    Ok(())
}

pub fn sweep_media(collection: &Collection, args: MediaSweepArgs) -> Result<(), CliError> {
    let orphans = collection.orphan_asset_summaries()?;
    let removed_count = orphans.len();
    let reclaimed_bytes: u64 = orphans.iter().map(|asset| asset.size_bytes).sum();
    let hashes = orphans
        .into_iter()
        .map(|asset| asset.hash)
        .collect::<Vec<_>>();
    if !args.dry_run && removed_count > 0 {
        collection.sweep_orphan_assets()?;
    }

    match args.output {
        OutputFormat::Text => {
            if args.dry_run {
                println!(
                    "Dry run: would remove {removed_count} unused asset(s) ({reclaimed_bytes} bytes)."
                );
            } else if removed_count == 0 {
                println!("No unused media assets to remove.");
            } else {
                println!("Removed {removed_count} unused asset(s) ({reclaimed_bytes} bytes).");
            }
        }
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "media.sweep",
            data: MediaSweepData {
                dry_run: args.dry_run,
                removed_count,
                reclaimed_bytes,
                hashes,
            },
        }),
    }
    Ok(())
}
