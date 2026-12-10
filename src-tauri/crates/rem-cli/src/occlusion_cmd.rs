use std::collections::HashSet;
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};

use rem_core::{
    compose_occlusion_document, extract_asset_refs, has_image_occlusion, is_valid_asset_ref,
    normalize_user_tags, parse_occlusion_blocks, sanitize_header_before_occlusion,
    strip_occlusion_markup, validate_occlusion_block, Card, CardBatchOutcome, CardPatch,
    Collection, DraftProposalOutcome, DraftSource, DuplicatePolicy, NewCardInput, NewDraftInput,
    OcclusionBlock, OcclusionMask, OcclusionMode, OcclusionShapeType, ProposalMetadata,
    ProposalMode,
};
use serde::{Deserialize, Serialize};

use crate::cli::{
    CliOcclusionMode, ImageAlign, OccludeCardArgs, OccludeDraftArgs, OutputFormat, ShowCardArgs,
    UpdateCardArgs,
};
use crate::media_cmd::{
    default_alt_from_path, image_markdown, read_and_prepare_media, to_new_asset_inputs,
    validate_referenced_assets, MediaRefSummary, PreparedMedia,
};
use crate::output::{
    input_error, now_millis, resolve_deck, write_json, CliError, DeckSummary, Success,
    OUTPUT_VERSION,
};

#[derive(Deserialize)]
#[serde(untagged)]
enum OneOrMany<T> {
    One(T),
    Many(Vec<T>),
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct JsonOcclusionMask {
    pub id: u32,
    #[serde(rename = "type", default)]
    pub shape_type: OcclusionShapeType,
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    #[serde(default)]
    pub label: Option<String>,
}

impl From<JsonOcclusionMask> for OcclusionMask {
    fn from(value: JsonOcclusionMask) -> Self {
        Self {
            id: value.id,
            shape_type: value.shape_type,
            x: value.x,
            y: value.y,
            w: value.w,
            h: value.h,
            label: value.label,
        }
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct JsonOcclusionInput {
    pub image: String,
    #[serde(default)]
    pub mode: OcclusionMode,
    #[serde(default)]
    pub alt: Option<String>,
    pub masks: Vec<JsonOcclusionMask>,
    #[serde(default)]
    pub footer: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct OcclusionCardOutcome {
    #[serde(skip_serializing_if = "Option::is_none")]
    id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    cloze_index: Option<u32>,
    status: &'static str,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct CardOccludeData {
    deck: DeckSummary,
    dry_run: bool,
    asset: MediaRefSummary,
    #[serde(skip_serializing_if = "Option::is_none")]
    sibling_group_id: Option<String>,
    block: OcclusionBlock,
    cards: Vec<OcclusionCardOutcome>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DraftOutcome {
    #[serde(skip_serializing_if = "Option::is_none")]
    id: Option<String>,
    status: &'static str,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DraftOccludeData {
    deck: DeckSummary,
    dry_run: bool,
    asset: MediaRefSummary,
    block: OcclusionBlock,
    draft: DraftOutcome,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SiblingSummary {
    id: String,
    cloze_index: Option<u32>,
    suspended: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct CardShowData {
    card: Card,
    deck: DeckSummary,
    assets: Vec<MediaRefSummary>,
    occlusion_blocks: Vec<OcclusionBlock>,
    siblings: Vec<SiblingSummary>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct CardUpdateData {
    dry_run: bool,
    card: Card,
    affected_cards: Vec<Card>,
    occlusion_blocks: Vec<OcclusionBlock>,
}

impl From<CliOcclusionMode> for OcclusionMode {
    fn from(value: CliOcclusionMode) -> Self {
        match value {
            CliOcclusionMode::HideAll => Self::HideAll,
            CliOcclusionMode::HideOne => Self::HideOne,
        }
    }
}

fn validate_no_nested_occlusion(markdown: &str, field: &str) -> Result<(), CliError> {
    if has_image_occlusion(markdown)
        || has_image_occlusion(&sanitize_header_before_occlusion(markdown.trim()))
    {
        return Err(input_error(
            "invalid_input",
            format!("occlusion {field} must not contain a nested rem-occlusion block"),
        ));
    }
    Ok(())
}

fn compose_single_occlusion_document(
    header: &str,
    validated: &OcclusionBlock,
    footer: &str,
) -> Result<(String, OcclusionBlock), CliError> {
    validate_no_nested_occlusion(header, "header")?;
    validate_no_nested_occlusion(footer, "footer")?;
    let composed = compose_occlusion_document(header, validated, footer).map_err(|error| {
        input_error(
            "invalid_input",
            format!("failed to build occlusion block: {error}"),
        )
    })?;
    let mut spans = parse_occlusion_blocks(&composed);
    if spans.len() != 1 {
        return Err(input_error(
            "invalid_input",
            "composed occlusion document must contain exactly one rem-occlusion block".into(),
        ));
    }
    Ok((composed, spans.remove(0).block))
}

pub fn validate_occlusion_block_asset_mime(
    collection: &Collection,
    block: &OcclusionBlock,
    pending_assets: &[PreparedMedia],
) -> Result<(), CliError> {
    let Some(hash) = block.image.trim().strip_prefix("asset:") else {
        return Ok(());
    };
    if let Some(existing) = collection.get_asset_metadata(hash)? {
        if !existing.mime.starts_with("image/") {
            return Err(input_error(
                "unsupported_media_type",
                format!(
                    "occlusion asset asset:{hash} has MIME '{}', expected image/*",
                    existing.mime
                ),
            ));
        }
        return Ok(());
    }
    if let Some(pending) = pending_assets.iter().find(|asset| asset.hash == hash) {
        if !pending.mime.starts_with("image/") {
            return Err(input_error(
                "unsupported_media_type",
                format!(
                    "occlusion asset asset:{hash} has MIME '{}', expected image/*",
                    pending.mime
                ),
            ));
        }
    }
    Ok(())
}

/// Parse `[id:][rect|ellipse:]x,y,w,h[:label]` into `(has_explicit_id, OcclusionMask)`.
fn parse_mask_spec_inner(raw: &str, default_id: u32) -> Result<(bool, OcclusionMask), CliError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(input_error(
            "invalid_mask",
            "mask specification must not be empty".into(),
        ));
    }

    let mut rest = trimmed;
    let mut id = default_id;
    let mut has_explicit_id = false;
    let mut shape_type = OcclusionShapeType::Rect;

    // 1. Optional leading `<id>:` (segment before first `:` has no `,` and is all ASCII digits).
    if let Some((first, after)) = rest.split_once(':') {
        let first_trim = first.trim();
        if !first_trim.is_empty()
            && !first_trim.contains(',')
            && first_trim.bytes().all(|b| b.is_ascii_digit())
        {
            let parsed_id: u32 = first_trim.parse().map_err(|_| {
                input_error(
                    "invalid_mask",
                    format!("invalid mask id '{first_trim}' in '{raw}'"),
                )
            })?;
            if parsed_id == 0 {
                return Err(input_error(
                    "invalid_mask",
                    format!("mask id must be >= 1 in '{raw}'"),
                ));
            }
            id = parsed_id;
            has_explicit_id = true;
            rest = after;
        }
    }

    // 2. Optional `<rect|ellipse>:` (segment before next `:` has no `,`).
    if let Some((first, after)) = rest.split_once(':') {
        let first_trim = first.trim();
        if !first_trim.contains(',') {
            shape_type = match first_trim.to_ascii_lowercase().as_str() {
                "rect" => OcclusionShapeType::Rect,
                "ellipse" => OcclusionShapeType::Ellipse,
                other => {
                    return Err(input_error(
                        "invalid_mask",
                        format!(
                            "unsupported mask shape '{other}' in '{raw}' (expected 'rect' or 'ellipse')"
                        ),
                    ));
                }
            };
            rest = after;
        }
    }

    // 3. Required `x,y,w,h` followed by optional `:label`.
    let (coords_raw, label) = match rest.split_once(':') {
        Some((coords, lbl)) => {
            let trimmed_label = lbl.trim();
            (
                coords,
                (!trimmed_label.is_empty()).then(|| trimmed_label.to_owned()),
            )
        }
        None => (rest, None),
    };

    let parts: Vec<&str> = coords_raw.split(',').collect();
    if parts.len() != 4 {
        return Err(input_error(
            "invalid_mask",
            format!(
                "invalid mask coordinates '{coords_raw}' in '{raw}'; expected [id:][rect|ellipse:]x,y,w,h[:label]"
            ),
        ));
    }

    let parse_coord = |part: &str, name: &str| -> Result<f64, CliError> {
        let val: f64 = part.trim().parse().map_err(|_| {
            input_error(
                "invalid_mask",
                format!("invalid mask {name} value '{part}' in '{raw}'"),
            )
        })?;
        if !val.is_finite() {
            return Err(input_error(
                "invalid_mask",
                format!("mask {name} must be a finite number in '{raw}'"),
            ));
        }
        Ok(val)
    };

    Ok((
        has_explicit_id,
        OcclusionMask {
            id,
            shape_type,
            x: parse_coord(parts[0], "x")?,
            y: parse_coord(parts[1], "y")?,
            w: parse_coord(parts[2], "w")?,
            h: parse_coord(parts[3], "h")?,
            label,
        },
    ))
}

pub fn load_masks_from_args(
    mask_specs: &[String],
    masks_json: Option<&Path>,
) -> Result<Vec<OcclusionMask>, CliError> {
    if let Some(path) = masks_json {
        let contents = if path == Path::new("-") {
            let mut buf = String::new();
            std::io::stdin().read_to_string(&mut buf).map_err(|error| {
                input_error(
                    "input_read_failed",
                    format!("could not read masks JSON from stdin: {error}"),
                )
            })?;
            buf
        } else {
            fs::read_to_string(path).map_err(|error| {
                input_error(
                    "input_read_failed",
                    format!("could not read masks JSON file {}: {error}", path.display()),
                )
            })?
        };
        let parsed = serde_json::from_str::<OneOrMany<JsonOcclusionMask>>(&contents)
            .map_err(|error| input_error("invalid_json", format!("invalid masks JSON: {error}")))?;
        let items = match parsed {
            OneOrMany::One(item) => vec![item],
            OneOrMany::Many(items) => items,
        };
        if items.is_empty() {
            return Err(input_error(
                "invalid_input",
                "masks JSON must contain at least one mask".into(),
            ));
        }
        return Ok(items.into_iter().map(Into::into).collect());
    }

    if mask_specs.is_empty() {
        return Err(input_error(
            "invalid_input",
            "specify at least one --mask or --masks-json".into(),
        ));
    }

    let mut parsed = Vec::with_capacity(mask_specs.len());
    let mut used_ids = HashSet::new();
    for spec in mask_specs {
        let (explicit, mask) = parse_mask_spec_inner(spec, 1)?;
        if explicit {
            used_ids.insert(mask.id);
        }
        parsed.push((explicit, mask));
    }
    let mut next_auto_id: u32 = 1;
    let mut masks = Vec::with_capacity(parsed.len());
    for (explicit, mut mask) in parsed {
        if !explicit {
            while used_ids.contains(&next_auto_id) {
                next_auto_id = next_auto_id.saturating_add(1);
            }
            mask.id = next_auto_id;
            used_ids.insert(next_auto_id);
            next_auto_id = next_auto_id.saturating_add(1);
        }
        masks.push(mask);
    }
    Ok(masks)
}

pub fn resolve_occlusion_image(
    collection: &Collection,
    raw: &str,
    pending_assets: &mut Vec<PreparedMedia>,
    pending_hashes: &mut HashSet<String>,
) -> Result<MediaRefSummary, CliError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(input_error(
            "invalid_input",
            "occlusion image path or asset:<sha256> reference must not be blank".into(),
        ));
    }
    if trimmed.starts_with("asset:") {
        if !is_valid_asset_ref(trimmed) {
            return Err(input_error(
                "invalid_asset_ref",
                format!(
                    "invalid occlusion image reference '{trimmed}'; expected asset:<64-char-lowercase-sha256>"
                ),
            ));
        }
        let hash = trimmed.strip_prefix("asset:").unwrap();
        if let Some(existing) = collection.get_asset_metadata(hash)? {
            if !existing.mime.starts_with("image/") {
                return Err(input_error(
                    "unsupported_media_type",
                    format!(
                        "occlusion asset asset:{hash} has MIME '{}', expected image/*",
                        existing.mime
                    ),
                ));
            }
            return Ok(MediaRefSummary {
                hash: existing.hash.clone(),
                asset_ref: format!("asset:{}", existing.hash),
                mime: existing.mime,
                size_bytes: existing.size_bytes,
            });
        }
        if let Some(pending) = pending_assets.iter().find(|asset| asset.hash == hash) {
            if !pending.mime.starts_with("image/") {
                return Err(input_error(
                    "unsupported_media_type",
                    format!(
                        "occlusion asset asset:{hash} has MIME '{}', expected image/*",
                        pending.mime
                    ),
                ));
            }
            return Ok(MediaRefSummary {
                hash: pending.hash.clone(),
                asset_ref: format!("asset:{}", pending.hash),
                mime: pending.mime.clone(),
                size_bytes: pending.size_bytes,
            });
        }
        return Err(input_error(
            "asset_not_found",
            format!("referenced occlusion asset not found in collection: {trimmed}"),
        ));
    }

    let prepared = read_and_prepare_media(Path::new(trimmed), None, true)?;
    let summary = MediaRefSummary {
        hash: prepared.hash.clone(),
        asset_ref: format!("asset:{}", prepared.hash),
        mime: prepared.mime.clone(),
        size_bytes: prepared.size_bytes,
    };
    pending_hashes.insert(prepared.hash.clone());
    pending_assets.push(prepared);
    Ok(summary)
}

pub fn build_occlusion_from_json(
    collection: &Collection,
    header: &str,
    input: JsonOcclusionInput,
    pending_assets: &mut Vec<PreparedMedia>,
    pending_hashes: &mut HashSet<String>,
) -> Result<(String, OcclusionBlock, MediaRefSummary), CliError> {
    let asset = resolve_occlusion_image(collection, &input.image, pending_assets, pending_hashes)?;
    let block = OcclusionBlock {
        v: 1,
        image: asset.asset_ref.clone(),
        mode: input.mode,
        alt: input.alt,
        masks: input.masks.into_iter().map(Into::into).collect(),
    };
    let validated = validate_occlusion_block(&block)?;
    let footer = input.footer.as_deref().unwrap_or("");
    let (composed, canonical_block) =
        compose_single_occlusion_document(header, &validated, footer)?;
    Ok((composed, canonical_block, asset))
}

fn read_optional_markdown(
    literal: Option<String>,
    file: Option<PathBuf>,
    field: &str,
) -> Result<String, CliError> {
    match (literal, file) {
        (Some(text), None) => Ok(text),
        (None, Some(path)) => fs::read_to_string(&path).map_err(|error| {
            input_error(
                "input_read_failed",
                format!("could not read {field} file {}: {error}", path.display()),
            )
        }),
        (None, None) => Ok(String::new()),
        (Some(_), Some(_)) => unreachable!("clap prevents both literal and file for {field}"),
    }
}

pub fn occlude_card(collection: &Collection, args: OccludeCardArgs) -> Result<(), CliError> {
    let deck = resolve_deck(collection, &args.deck)?;
    let masks = load_masks_from_args(&args.masks, args.masks_json.as_deref())?;
    let back = read_optional_markdown(args.back, args.back_file, "back")?;

    let mut pending_assets = Vec::new();
    let mut pending_hashes = HashSet::new();
    let asset = resolve_occlusion_image(
        collection,
        &args.image,
        &mut pending_assets,
        &mut pending_hashes,
    )?;

    let raw_block = OcclusionBlock {
        v: 1,
        image: asset.asset_ref.clone(),
        mode: args.mode.into(),
        alt: args.alt,
        masks,
    };
    let validated = validate_occlusion_block(&raw_block)?;
    let header = args.header.as_deref().unwrap_or("");
    let footer = args.footer.as_deref().unwrap_or("");
    let (front, canonical_block) = compose_single_occlusion_document(header, &validated, footer)?;

    validate_referenced_assets(collection, &front, &pending_hashes)?;
    validate_referenced_assets(collection, &back, &pending_hashes)?;

    let duplicate_policy = if args.allow_duplicate {
        DuplicatePolicy::Allow
    } else {
        DuplicatePolicy::Skip
    };
    let input = NewCardInput {
        front,
        back,
        tags: args.tags,
    };
    let now = now_millis();

    let batch_outcomes = if args.dry_run {
        collection.preview_cards_expanding_occlusion(
            &deck.id,
            vec![input],
            now,
            duplicate_policy,
        )?
    } else {
        let asset_inputs = to_new_asset_inputs(&pending_assets);
        collection.create_cards_expanding_occlusion_with_assets(
            &deck.id,
            vec![input],
            &asset_inputs,
            now,
            duplicate_policy,
        )?
    };

    let sibling_group_id = batch_outcomes.first().and_then(|outcome| match outcome {
        CardBatchOutcome::Created(card) => (!args.dry_run)
            .then_some(card.sibling_group_id.clone())
            .flatten(),
        CardBatchOutcome::Duplicate(card) => {
            let is_existing =
                !args.dry_run || collection.get_card(&card.id).ok().flatten().is_some();
            is_existing
                .then_some(card.sibling_group_id.clone())
                .flatten()
        }
    });

    let mut cards = Vec::with_capacity(batch_outcomes.len());
    for outcome in batch_outcomes {
        match outcome {
            CardBatchOutcome::Created(card) => cards.push(OcclusionCardOutcome {
                id: (!args.dry_run).then_some(card.id),
                cloze_index: card.cloze_index,
                status: if args.dry_run {
                    "wouldCreate"
                } else {
                    "created"
                },
            }),
            CardBatchOutcome::Duplicate(card) => {
                let id = if args.dry_run && collection.get_card(&card.id)?.is_none() {
                    None
                } else {
                    Some(card.id)
                };
                cards.push(OcclusionCardOutcome {
                    id,
                    cloze_index: card.cloze_index,
                    status: "duplicate",
                });
            }
        }
    }

    match args.output {
        OutputFormat::Text => {
            for card in &cards {
                let io = card
                    .cloze_index
                    .map(|idx| format!("IO {idx}"))
                    .unwrap_or_else(|| "IO".into());
                match &card.id {
                    Some(id) => println!("{}\t{id}\t{io}", card.status),
                    None => println!("{}\t{io}", card.status),
                }
            }
        }
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "card.occlude",
            data: CardOccludeData {
                deck: DeckSummary {
                    id: deck.id,
                    name: deck.name,
                },
                dry_run: args.dry_run,
                asset,
                sibling_group_id,
                block: canonical_block,
                cards,
            },
        }),
    }
    Ok(())
}

pub fn occlude_draft(collection: &Collection, args: OccludeDraftArgs) -> Result<(), CliError> {
    let deck = resolve_deck(collection, &args.deck)?;
    let masks = load_masks_from_args(&args.masks, args.masks_json.as_deref())?;
    let back = read_optional_markdown(args.back, args.back_file, "back")?;

    let mut pending_assets = Vec::new();
    let mut pending_hashes = HashSet::new();
    let asset = resolve_occlusion_image(
        collection,
        &args.image,
        &mut pending_assets,
        &mut pending_hashes,
    )?;

    let raw_block = OcclusionBlock {
        v: 1,
        image: asset.asset_ref.clone(),
        mode: args.mode.into(),
        alt: args.alt,
        masks,
    };
    let validated = validate_occlusion_block(&raw_block)?;
    let header = args.header.as_deref().unwrap_or("");
    let footer = args.footer.as_deref().unwrap_or("");
    let (front, canonical_block) = compose_single_occlusion_document(header, &validated, footer)?;

    for locator in &args.sources {
        if locator.trim().is_empty() {
            return Err(rem_core::CollectionError::InvalidInput(
                "draft source locator must not be blank".into(),
            )
            .into());
        }
    }

    validate_referenced_assets(collection, &front, &pending_hashes)?;
    validate_referenced_assets(collection, &back, &pending_hashes)?;

    let input = NewDraftInput {
        front,
        back,
        tags: args.tags,
        rationale: args.rationale,
        sources: args
            .sources
            .into_iter()
            .map(|locator| DraftSource {
                locator,
                label: None,
            })
            .collect(),
    };

    let now = now_millis();
    let mode = if args.dry_run {
        ProposalMode::Preview
    } else {
        ProposalMode::Create
    };
    let asset_inputs = if args.dry_run {
        Vec::new()
    } else {
        to_new_asset_inputs(&pending_assets)
    };
    let result = collection.propose_drafts_with_assets(
        &deck.id,
        vec![input],
        ProposalMetadata {
            proposed_by: args.producer,
        },
        &asset_inputs,
        now,
        mode,
    )?;
    let outcome = result
        .outcomes
        .into_iter()
        .next()
        .expect("one draft outcome");
    let draft = match outcome {
        DraftProposalOutcome::Created(draft) => DraftOutcome {
            id: (!args.dry_run).then_some(draft.id),
            status: if args.dry_run {
                "wouldCreate"
            } else {
                "created"
            },
        },
        DraftProposalOutcome::DuplicateDraft(draft) => DraftOutcome {
            id: Some(draft.id),
            status: "duplicateDraft",
        },
        DraftProposalOutcome::DuplicateCard(card) => DraftOutcome {
            id: Some(card.id),
            status: "duplicateCard",
        },
    };

    match args.output {
        OutputFormat::Text => match &draft.id {
            Some(id) => println!("{}\t{id}", draft.status),
            None => println!("{}", draft.status),
        },
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "draft.occlude",
            data: DraftOccludeData {
                deck: DeckSummary {
                    id: deck.id,
                    name: deck.name,
                },
                dry_run: args.dry_run,
                asset,
                block: canonical_block,
                draft,
            },
        }),
    }
    Ok(())
}

pub fn show_card(collection: &Collection, args: ShowCardArgs) -> Result<(), CliError> {
    let card = collection
        .get_card(&args.id)?
        .ok_or_else(|| input_error("card_not_found", format!("card not found: {}", args.id)))?;
    let deck = collection.get_deck(&card.deck_id)?;
    let deck_summary = DeckSummary {
        id: card.deck_id.clone(),
        name: deck.map(|d| d.name).unwrap_or_default(),
    };

    let mut hashes: Vec<String> = extract_asset_refs(&card.front)
        .into_iter()
        .chain(extract_asset_refs(&card.back))
        .collect::<HashSet<_>>()
        .into_iter()
        .collect();
    hashes.sort();

    let mut assets = Vec::new();
    for hash in hashes {
        if let Some(summary) = collection.get_asset_metadata(&hash)? {
            assets.push(MediaRefSummary {
                hash: summary.hash.clone(),
                asset_ref: format!("asset:{}", summary.hash),
                mime: summary.mime,
                size_bytes: summary.size_bytes,
            });
        }
    }

    let occlusion_blocks: Vec<OcclusionBlock> = parse_occlusion_blocks(&card.front)
        .into_iter()
        .map(|span| span.block)
        .collect();

    let siblings = match &card.sibling_group_id {
        Some(group_id) => collection
            .list_card_siblings(group_id)?
            .into_iter()
            .map(|sib| SiblingSummary {
                id: sib.id,
                cloze_index: sib.cloze_index,
                suspended: sib.suspended,
            })
            .collect(),
        None => Vec::new(),
    };

    match args.output {
        OutputFormat::Text => {
            println!("ID:\t{}", card.id);
            println!("Deck:\t{} ({})", deck_summary.name, deck_summary.id);
            if !card.tags.is_empty() {
                println!("Tags:\t{}", card.tags.join(", "));
            }
            if card.suspended {
                println!("Status:\tsuspended");
            }
            if let Some(idx) = card.cloze_index {
                let kind = if !occlusion_blocks.is_empty() {
                    "IO"
                } else {
                    "Cloze"
                };
                println!("Ordinal:\t{kind} {idx}");
            }
            if !siblings.is_empty() {
                let sib_list = siblings
                    .iter()
                    .map(|s| match s.cloze_index {
                        Some(idx) if s.suspended => format!("{}:#{} (suspended)", s.id, idx),
                        Some(idx) => format!("{}:#{}", s.id, idx),
                        None => s.id.clone(),
                    })
                    .collect::<Vec<_>>()
                    .join(", ");
                println!("Siblings:\t{sib_list}");
            }
            println!("\n--- FRONT ---");
            if !occlusion_blocks.is_empty() {
                println!("{}", strip_occlusion_markup(&card.front));
                for block in &occlusion_blocks {
                    println!(
                        "Occlusion: {} (mode: {}, {} mask(s))",
                        block.image,
                        block.mode.as_str(),
                        block.masks.len()
                    );
                    for mask in &block.masks {
                        let shape = match mask.shape_type {
                            OcclusionShapeType::Rect => "rect",
                            OcclusionShapeType::Ellipse => "ellipse",
                        };
                        match &mask.label {
                            Some(label) => println!(
                                "  #{} {shape} ({:.4}, {:.4}, {:.4}, {:.4}) — {label}",
                                mask.id, mask.x, mask.y, mask.w, mask.h
                            ),
                            None => println!(
                                "  #{} {shape} ({:.4}, {:.4}, {:.4}, {:.4})",
                                mask.id, mask.x, mask.y, mask.w, mask.h
                            ),
                        }
                    }
                }
            } else {
                println!("{}", card.front);
            }
            if !card.back.trim().is_empty() {
                println!("\n--- BACK ---");
                println!("{}", card.back);
            }
            if !assets.is_empty() {
                println!("\n--- ASSETS ---");
                for asset in &assets {
                    println!("{}\t{}\t{}", asset.asset_ref, asset.mime, asset.size_bytes);
                }
            }
        }
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "card.show",
            data: CardShowData {
                card,
                deck: deck_summary,
                assets,
                occlusion_blocks,
                siblings,
            },
        }),
    }
    Ok(())
}

fn extract_occlusion_parts(markdown: &str) -> Option<(String, OcclusionBlock, String)> {
    let spans = parse_occlusion_blocks(markdown);
    let first = spans.into_iter().next()?;
    let header = markdown[..first.start].trim().to_owned();
    let footer = markdown[first.end..].trim().to_owned();
    Some((header, first.block, footer))
}

fn append_images_to_markdown(
    base: &str,
    image_paths: &[PathBuf],
    align: ImageAlign,
    pending_assets: &mut Vec<PreparedMedia>,
    pending_hashes: &mut HashSet<String>,
) -> Result<String, CliError> {
    if image_paths.is_empty() {
        return Ok(base.to_owned());
    }
    let mut parts = Vec::new();
    if !base.trim().is_empty() {
        parts.push(base.trim_end().to_owned());
    }
    for path in image_paths {
        let prepared = read_and_prepare_media(path, None, true)?;
        let alt = default_alt_from_path(path);
        let snippet = image_markdown(&prepared.hash, &alt, align);
        pending_hashes.insert(prepared.hash.clone());
        pending_assets.push(prepared);
        parts.push(snippet);
    }
    Ok(parts.join("\n\n"))
}

pub fn update_card(collection: &Collection, args: UpdateCardArgs) -> Result<(), CliError> {
    let existing = collection
        .get_card(&args.id)?
        .ok_or_else(|| input_error("card_not_found", format!("card not found: {}", args.id)))?;

    let has_occlusion_flags = args.image.is_some()
        || args.mode.is_some()
        || !args.masks.is_empty()
        || args.masks_json.is_some()
        || args.header.is_some()
        || args.footer.is_some()
        || args.alt.is_some();

    let has_text_front_flags =
        args.front.is_some() || args.front_file.is_some() || !args.front_images.is_empty();
    let has_back_flags =
        args.back.is_some() || args.back_file.is_some() || !args.back_images.is_empty();
    let has_tag_flags = !args.tags.is_empty() || args.clear_tags;

    if !has_occlusion_flags && !has_text_front_flags && !has_back_flags && !has_tag_flags {
        return Err(input_error(
            "invalid_input",
            "specify at least one field to update".into(),
        ));
    }

    let existing_occlusion_count = parse_occlusion_blocks(&existing.front).len();
    let is_existing_occlusion_sibling = existing_occlusion_count > 0
        && existing.sibling_group_id.is_some()
        && existing.cloze_index.is_some();
    let is_multi_block_occlusion = is_existing_occlusion_sibling && existing_occlusion_count > 1;

    let mut pending_assets = Vec::new();
    let mut pending_hashes = HashSet::new();

    let new_front = if has_occlusion_flags {
        if !is_existing_occlusion_sibling {
            return Err(input_error(
                "invalid_input",
                "cannot apply occlusion update flags to a non-occlusion card; create an occlusion card with `rem card occlude`".into(),
            ));
        }
        if is_multi_block_occlusion {
            return Err(input_error(
                "invalid_input",
                "cannot apply structured occlusion flags to a card with multiple rem-occlusion blocks; update the full front with --front or --front-file instead".into(),
            ));
        }
        let (old_header, mut block, old_footer) = extract_occlusion_parts(&existing.front)
            .ok_or_else(|| {
                input_error(
                    "invalid_input",
                    "card does not contain a valid rem-occlusion block".into(),
                )
            })?;

        if let Some(image_arg) = &args.image {
            let asset = resolve_occlusion_image(
                collection,
                image_arg,
                &mut pending_assets,
                &mut pending_hashes,
            )?;
            block.image = asset.asset_ref;
        }
        if let Some(mode) = args.mode {
            block.mode = mode.into();
        }
        if !args.masks.is_empty() || args.masks_json.is_some() {
            block.masks = load_masks_from_args(&args.masks, args.masks_json.as_deref())?;
        }
        if let Some(alt) = args.alt {
            let trimmed = alt.trim().to_owned();
            block.alt = (!trimmed.is_empty()).then_some(trimmed);
        } else if args.header.is_some() {
            let old_derived = old_header
                .lines()
                .next()
                .map(|line| line.trim_start_matches('#').trim())
                .filter(|s| !s.is_empty());
            if block.alt.as_deref() == old_derived {
                block.alt = None;
            }
        }
        let header = args.header.unwrap_or(old_header);
        let footer = args.footer.unwrap_or(old_footer);
        let validated = validate_occlusion_block(&block)?;
        let (composed, _canonical) =
            compose_single_occlusion_document(&header, &validated, &footer)?;
        composed
    } else if has_text_front_flags {
        if is_existing_occlusion_sibling
            && !is_multi_block_occlusion
            && (args.front.is_some() || args.front_file.is_some())
        {
            return Err(input_error(
                "invalid_input",
                "cannot replace --front/--front-file directly on an Image Occlusion card; use --header, --footer, --image, --mode, --mask, --masks-json, or --alt instead".into(),
            ));
        }
        let base_front = if args.front.is_some() || args.front_file.is_some() {
            read_optional_markdown(args.front, args.front_file, "front")?
        } else {
            existing.front.clone()
        };
        let composed = append_images_to_markdown(
            &base_front,
            &args.front_images,
            args.image_align,
            &mut pending_assets,
            &mut pending_hashes,
        )?;
        let composed_spans = parse_occlusion_blocks(&composed);
        if !composed_spans.is_empty() && !is_existing_occlusion_sibling {
            return Err(input_error(
                "invalid_input",
                "cannot convert a non-occlusion card into an occlusion card via `rem card update`; create a new occlusion card with `rem card occlude`".into(),
            ));
        }
        if is_multi_block_occlusion {
            if composed_spans.is_empty() {
                return Err(input_error(
                    "invalid_input",
                    "updated front for a multi-block Image Occlusion card must contain at least one valid rem-occlusion block".into(),
                ));
            }
            for span in &composed_spans {
                validate_occlusion_block(&span.block)?;
                validate_occlusion_block_asset_mime(collection, &span.block, &pending_assets)?;
            }
        }
        composed
    } else {
        existing.front.clone()
    };

    if new_front.trim().is_empty() {
        return Err(input_error(
            "invalid_input",
            "card front must not be blank".into(),
        ));
    }

    let new_back = if has_back_flags {
        let base_back = if args.back.is_some() || args.back_file.is_some() {
            read_optional_markdown(args.back, args.back_file, "back")?
        } else {
            existing.back.clone()
        };
        append_images_to_markdown(
            &base_back,
            &args.back_images,
            args.image_align,
            &mut pending_assets,
            &mut pending_hashes,
        )?
    } else {
        existing.back.clone()
    };

    let new_user_tags = if args.clear_tags {
        Vec::new()
    } else if !args.tags.is_empty() {
        let normalized = normalize_user_tags(args.tags);
        if normalized.is_empty() {
            return Err(input_error(
                "invalid_input",
                "provided --tag values contain no valid user tags (use --clear-tags to remove all user tags)".into(),
            ));
        }
        normalized
    } else {
        normalize_user_tags(existing.tags.clone())
    };

    validate_referenced_assets(collection, &new_front, &pending_hashes)?;
    validate_referenced_assets(collection, &new_back, &pending_hashes)?;

    let occlusion_blocks: Vec<OcclusionBlock> = parse_occlusion_blocks(&new_front)
        .into_iter()
        .map(|span| span.block)
        .collect();

    let now = now_millis();
    let (updated_card, affected_cards) = if args.dry_run {
        if existing.sibling_group_id.is_some() && existing.cloze_index.is_some() {
            let affected = collection.preview_update_cloze_note(
                &existing.id,
                &new_front,
                &new_back,
                new_user_tags,
                now,
            )?;
            let primary = affected
                .iter()
                .find(|c| c.id == existing.id)
                .cloned()
                .or_else(|| affected.first().cloned())
                .unwrap_or(existing);
            (primary, affected)
        } else {
            let mut preview = existing.clone();
            preview.front = new_front;
            preview.back = new_back;
            let had_leech = existing.tags.iter().any(|t| t == "leech");
            let mut merged = new_user_tags;
            if had_leech {
                merged.insert(0, "leech".into());
            }
            preview.tags = merged;
            (preview.clone(), vec![preview])
        }
    } else {
        let asset_inputs = to_new_asset_inputs(&pending_assets);
        if existing.sibling_group_id.is_some() && existing.cloze_index.is_some() {
            let affected = collection.update_cloze_note_with_assets(
                &existing.id,
                &new_front,
                &new_back,
                new_user_tags,
                &asset_inputs,
                now,
            )?;
            let primary = affected
                .iter()
                .find(|c| c.id == existing.id)
                .cloned()
                .or_else(|| affected.first().cloned())
                .unwrap_or(existing);
            (primary, affected)
        } else {
            let had_leech = existing.tags.iter().any(|t| t == "leech");
            let mut merged = new_user_tags;
            if had_leech {
                merged.insert(0, "leech".into());
            }
            collection.update_card_with_assets(
                &existing.id,
                CardPatch {
                    front: Some(new_front),
                    back: Some(new_back),
                    tags: Some(merged),
                    ..CardPatch::default()
                },
                &asset_inputs,
                now,
            )?;
            let refreshed = collection.get_card(&existing.id)?.unwrap_or(existing);
            (refreshed.clone(), vec![refreshed])
        }
    };

    match args.output {
        OutputFormat::Text => {
            let status = if args.dry_run {
                "wouldUpdate"
            } else {
                "updated"
            };
            println!(
                "{status}\t{}\t{} card(s)",
                updated_card.id,
                affected_cards.len()
            );
        }
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "card.update",
            data: CardUpdateData {
                dry_run: args.dry_run,
                card: updated_card,
                affected_cards,
                occlusion_blocks,
            },
        }),
    }
    Ok(())
}
