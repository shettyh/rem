use std::collections::HashSet;
use std::fs::{self, File, OpenOptions};
use std::io::{ErrorKind, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use rem_core::{
    detect_media_mime, extract_asset_refs, is_valid_asset_ref, sha256_hex, Collection,
    NewAssetInput, MAX_ASSET_BYTES,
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

const MAX_MIME_LEN: usize = 128;

pub fn validate_mime(raw: &str) -> Result<String, CliError> {
    let normalized = raw.trim().to_ascii_lowercase();
    if normalized.len() > MAX_MIME_LEN {
        return Err(input_error(
            "invalid_mime",
            format!("MIME type exceeds maximum length ({MAX_MIME_LEN} bytes)"),
        ));
    }
    let Some((major, minor)) = normalized.split_once('/') else {
        return Err(input_error(
            "invalid_mime",
            format!("invalid MIME type '{raw}'; expected image/* or audio/* (e.g. image/png)"),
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
            format!("invalid MIME type '{raw}'; expected image/* or audio/* (e.g. image/png)"),
        ));
    }
    if !matches!(major, "image" | "audio") {
        return Err(input_error(
            "unsupported_media_type",
            format!("unsupported MIME type '{normalized}'; only image/* and audio/* are supported"),
        ));
    }
    Ok(normalized)
}

pub fn read_and_prepare_media(
    path: &Path,
    mime_override: Option<&str>,
    require_image: bool,
) -> Result<PreparedMedia, CliError> {
    let meta = fs::metadata(path).map_err(|error| {
        input_error(
            "input_read_failed",
            format!("could not read media file {}: {error}", path.display()),
        )
    })?;
    if !meta.is_file() {
        return Err(input_error(
            "invalid_input",
            format!("media path is not a regular file: {}", path.display()),
        ));
    }
    if meta.len() > MAX_ASSET_BYTES as u64 {
        return Err(input_error(
            "asset_too_large",
            format!(
                "media file {} exceeds the maximum supported size (25 MB)",
                path.display()
            ),
        ));
    }
    let file = File::open(path).map_err(|error| {
        input_error(
            "input_read_failed",
            format!("could not read media file {}: {error}", path.display()),
        )
    })?;
    let mut bytes = Vec::with_capacity(meta.len() as usize);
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
            '[' | ']' | '(' | ')' | '\\' | '<' | '>' | '`' | '\r' | '\n' => ' ',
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

pub fn to_new_asset_inputs(assets: &[PreparedMedia]) -> Vec<NewAssetInput> {
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for asset in assets {
        if seen.insert(asset.hash.as_str()) {
            out.push(NewAssetInput {
                bytes: asset.bytes.clone(),
                mime: asset.mime.clone(),
            });
        }
    }
    out
}

pub fn add_media(collection: &Collection, args: MediaAddArgs) -> Result<(), CliError> {
    let prepared = read_and_prepare_media(&args.file, args.mime.as_deref(), false)?;
    let (status, mime, size_bytes, created_at) = if args.dry_run {
        if let Some(existing) = collection.get_asset_metadata(&prepared.hash)? {
            (
                "existing",
                existing.mime,
                existing.size_bytes,
                Some(existing.created_at),
            )
        } else {
            (
                "wouldCreate",
                prepared.mime.clone(),
                prepared.size_bytes,
                None,
            )
        }
    } else {
        let (stored, inserted) =
            collection.put_asset_with_status(&prepared.bytes, &prepared.mime, now_millis())?;
        (
            if inserted { "created" } else { "existing" },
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

static TEMP_EXPORT_COUNTER: AtomicU64 = AtomicU64::new(0);

fn unique_sibling_temp_path(dest: &Path) -> PathBuf {
    let parent = dest.parent().filter(|p| !p.as_os_str().is_empty());
    let pid = std::process::id();
    let seq = TEMP_EXPORT_COUNTER.fetch_add(1, Ordering::Relaxed);
    let suffix = format!(".rem-tmp-{pid}-{seq}");
    let raw_name = dest.file_name().and_then(|n| n.to_str()).unwrap_or("asset");
    // Bound temp filename length well below POSIX NAME_MAX (255 bytes) so --force overwrites
    // succeed even when the destination filename is near 255 bytes.
    let max_prefix = 200usize.saturating_sub(suffix.len());
    let mut end = raw_name.len().min(max_prefix);
    while end > 0 && !raw_name.is_char_boundary(end) {
        end -= 1;
    }
    let prefix = if end == 0 { "asset" } else { &raw_name[..end] };
    let tmp_name = format!(".{prefix}{suffix}");
    match parent {
        Some(dir) => dir.join(tmp_name),
        None => PathBuf::from(tmp_name),
    }
}

pub fn export_media(collection: &Collection, args: MediaExportArgs) -> Result<(), CliError> {
    let hash = parse_asset_hash(&args.asset)?;
    let asset = collection
        .get_asset(&hash)?
        .ok_or_else(|| input_error("asset_not_found", format!("asset not found: asset:{hash}")))?;

    match fs::symlink_metadata(&args.to) {
        Ok(meta) if meta.is_dir() => {
            return Err(input_error(
                "invalid_input",
                format!("output path is a directory: {}", args.to.display()),
            ));
        }
        Ok(_) if !args.force => {
            return Err(input_error(
                "output_exists",
                format!(
                    "output path already exists (pass --force to overwrite): {}",
                    args.to.display()
                ),
            ));
        }
        Ok(_) => {}
        Err(error) if error.kind() == ErrorKind::NotFound => {}
        Err(error) => {
            return Err(input_error(
                "output_write_failed",
                format!(
                    "could not inspect output path {}: {error}",
                    args.to.display()
                ),
            ));
        }
    }

    if !args.force {
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&args.to)
            .map_err(|error| {
                if error.kind() == ErrorKind::AlreadyExists {
                    input_error(
                        "output_exists",
                        format!(
                            "output path already exists (pass --force to overwrite): {}",
                            args.to.display()
                        ),
                    )
                } else {
                    input_error(
                        "output_write_failed",
                        format!("could not write asset to {}: {error}", args.to.display()),
                    )
                }
            })?;
        if let Err(error) = file.write_all(&asset.bytes) {
            let _ = fs::remove_file(&args.to);
            return Err(input_error(
                "output_write_failed",
                format!("could not write asset to {}: {error}", args.to.display()),
            ));
        }
    } else {
        let tmp_path = unique_sibling_temp_path(&args.to);
        let write_result = (|| -> std::io::Result<()> {
            let mut file = OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&tmp_path)?;
            file.write_all(&asset.bytes)?;
            file.flush()?;
            drop(file);
            fs::rename(&tmp_path, &args.to)?;
            Ok(())
        })();
        if let Err(error) = write_result {
            let _ = fs::remove_file(&tmp_path);
            return Err(input_error(
                "output_write_failed",
                format!("could not write asset to {}: {error}", args.to.display()),
            ));
        }
    }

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
    let orphans = if args.dry_run {
        collection.orphan_asset_summaries()?
    } else {
        collection.sweep_orphan_assets_detailed()?
    };
    let removed_count = orphans.len();
    let reclaimed_bytes: u64 = orphans.iter().map(|asset| asset.size_bytes).sum();
    let hashes = orphans
        .into_iter()
        .map(|asset| asset.hash)
        .collect::<Vec<_>>();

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
