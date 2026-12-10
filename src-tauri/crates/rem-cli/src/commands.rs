use std::collections::HashSet;
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};

use rem_core::{
    has_image_occlusion, parse_occlusion_blocks, strip_occlusion_markup, validate_occlusion_block,
    CardBatchOutcome, CardDraft, CardSearchHit, Collection, DraftProposalOutcome, DraftSource,
    DuplicatePolicy, NewCardInput, NewDraftInput, ProposalMetadata, ProposalMode,
};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};

use crate::cli::{
    AddCardArgs, AddDraftArgs, ImageAlign, ImportArgs, OutputFormat, SearchCardsArgs,
};
use crate::media_cmd::{
    default_alt_from_path, image_markdown, read_and_prepare_media, to_new_asset_inputs,
    validate_referenced_assets, PreparedMedia,
};
use crate::occlusion_cmd::{
    build_occlusion_from_json, validate_occlusion_block_asset_mime, JsonOcclusionInput,
};
use crate::output::{
    input_error, now_millis, resolve_deck, write_json, CliError, DeckSummary, Success, EXIT_INPUT,
    OUTPUT_VERSION,
};

#[derive(Serialize)]
struct DeckListData {
    decks: Vec<DeckSummary>,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum OneOrMany<T> {
    One(T),
    Many(Vec<T>),
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct JsonImageSpec {
    path: String,
    #[serde(default)]
    alt: Option<String>,
    #[serde(default)]
    align: Option<ImageAlign>,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum JsonImageAttachment {
    Path(String),
    Spec(JsonImageSpec),
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct JsonDraftSource {
    locator: String,
    #[serde(default)]
    label: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct JsonCardInput {
    #[serde(default)]
    front: String,
    #[serde(default)]
    back: String,
    #[serde(default)]
    tags: Vec<String>,
    #[serde(default)]
    front_images: Vec<JsonImageAttachment>,
    #[serde(default)]
    back_images: Vec<JsonImageAttachment>,
    #[serde(default)]
    image_align: ImageAlign,
    #[serde(default)]
    occlusion: Option<JsonOcclusionInput>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct JsonDraftInput {
    #[serde(default)]
    front: String,
    #[serde(default)]
    back: String,
    #[serde(default)]
    tags: Vec<String>,
    #[serde(default)]
    rationale: Option<String>,
    #[serde(default)]
    sources: Vec<JsonDraftSource>,
    #[serde(default)]
    front_images: Vec<JsonImageAttachment>,
    #[serde(default)]
    back_images: Vec<JsonImageAttachment>,
    #[serde(default)]
    image_align: ImageAlign,
    #[serde(default)]
    occlusion: Option<JsonOcclusionInput>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ItemOutcome {
    #[serde(skip_serializing_if = "Option::is_none")]
    id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    cloze_index: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    sibling_group_id: Option<String>,
    status: &'static str,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct CardAddData {
    deck: DeckSummary,
    dry_run: bool,
    cards: Vec<ItemOutcome>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DraftAddData {
    deck: DeckSummary,
    dry_run: bool,
    drafts: Vec<ItemOutcome>,
}

#[derive(Serialize)]
struct DraftListData {
    drafts: Vec<CardDraft>,
}

#[derive(Serialize)]
struct CardSearchData {
    hits: Vec<CardSearchHit>,
}

pub fn list_decks(collection: &Collection, output: OutputFormat) -> Result<(), CliError> {
    let decks = collection
        .list_decks()?
        .into_iter()
        .map(|deck| DeckSummary {
            id: deck.id,
            name: deck.name,
        })
        .collect::<Vec<_>>();
    match output {
        OutputFormat::Text if decks.is_empty() => println!("No decks."),
        OutputFormat::Text => {
            for deck in decks {
                println!("{}\t{}", deck.id, deck.name);
            }
        }
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "deck.list",
            data: DeckListData { decks },
        }),
    }
    Ok(())
}

pub fn add_card(collection: &Collection, args: AddCardArgs) -> Result<(), CliError> {
    let deck = resolve_deck(collection, &args.deck)?;
    let mut pending_assets = Vec::new();
    let mut pending_hashes = HashSet::new();

    let inputs = if let Some(path) = args.input_json {
        read_json_cards(collection, &path, &mut pending_assets, &mut pending_hashes)?
    } else {
        let (front_base, back_base) =
            resolve_front_back(args.front, args.front_file, args.back, args.back_file)?;
        let front = append_image_paths(
            &front_base,
            &args.front_images,
            args.image_align,
            &mut pending_assets,
            &mut pending_hashes,
        )?;
        let back = append_image_paths(
            &back_base,
            &args.back_images,
            args.image_align,
            &mut pending_assets,
            &mut pending_hashes,
        )?;
        vec![NewCardInput {
            front,
            back,
            tags: args.tags,
        }]
    };

    for input in &inputs {
        if input.front.trim().is_empty() {
            return Err(rem_core::CollectionError::InvalidInput(
                "card front must not be blank".into(),
            )
            .into());
        }
        for span in parse_occlusion_blocks(&input.front) {
            validate_occlusion_block(&span.block)?;
            validate_occlusion_block_asset_mime(collection, &span.block, &pending_assets)?;
        }
        validate_referenced_assets(collection, &input.front, &pending_hashes)?;
        validate_referenced_assets(collection, &input.back, &pending_hashes)?;
    }

    let duplicate_policy = if args.allow_duplicate {
        DuplicatePolicy::Allow
    } else {
        DuplicatePolicy::Skip
    };
    let now = now_millis();
    let batch_outcomes = if args.dry_run {
        collection.preview_cards_expanding_occlusion(&deck.id, inputs, now, duplicate_policy)?
    } else {
        let asset_inputs = to_new_asset_inputs(&pending_assets);
        collection.create_cards_expanding_occlusion_with_assets(
            &deck.id,
            inputs,
            &asset_inputs,
            now,
            duplicate_policy,
        )?
    };

    let mut cards = Vec::with_capacity(batch_outcomes.len());
    let mut is_occlusion_flags = Vec::with_capacity(batch_outcomes.len());
    for outcome in batch_outcomes {
        match outcome {
            CardBatchOutcome::Created(card) => {
                is_occlusion_flags.push(has_image_occlusion(&card.front));
                cards.push(ItemOutcome {
                    id: (!args.dry_run).then_some(card.id),
                    cloze_index: card.cloze_index,
                    sibling_group_id: (!args.dry_run).then_some(card.sibling_group_id).flatten(),
                    status: if args.dry_run {
                        "wouldCreate"
                    } else {
                        "created"
                    },
                });
            }
            CardBatchOutcome::Duplicate(card) => {
                is_occlusion_flags.push(has_image_occlusion(&card.front));
                let is_existing = !args.dry_run || collection.get_card(&card.id)?.is_some();
                cards.push(ItemOutcome {
                    id: is_existing.then_some(card.id),
                    cloze_index: card.cloze_index,
                    sibling_group_id: is_existing.then_some(card.sibling_group_id).flatten(),
                    status: "duplicate",
                });
            }
        }
    }

    match args.output {
        OutputFormat::Text => {
            for (card, is_occlusion) in cards.into_iter().zip(is_occlusion_flags) {
                let kind = if is_occlusion { "IO" } else { "Cloze" };
                match (card.id, card.cloze_index) {
                    (Some(id), Some(idx)) => println!("{}\t{id}\t{kind} {idx}", card.status),
                    (None, Some(idx)) => println!("{}\t{kind} {idx}", card.status),
                    (Some(id), None) => println!("{}\t{id}", card.status),
                    (None, None) => println!("{}", card.status),
                }
            }
        }
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "card.add",
            data: CardAddData {
                deck: DeckSummary {
                    id: deck.id,
                    name: deck.name,
                },
                dry_run: args.dry_run,
                cards,
            },
        }),
    }
    Ok(())
}

pub fn search_cards(collection: &Collection, args: SearchCardsArgs) -> Result<(), CliError> {
    let deck_id = match args.deck {
        Some(reference) => Some(resolve_deck(collection, &reference)?.id),
        None => None,
    };
    let hits = collection.search_cards(&args.query, deck_id.as_deref(), args.limit as usize)?;
    match args.output {
        OutputFormat::Text if hits.is_empty() => println!("No matching cards."),
        OutputFormat::Text => {
            for hit in hits {
                let stripped = strip_occlusion_markup(&hit.card.front);
                let front = stripped.lines().next().unwrap_or_default();
                println!("{}\t{}\t{}", hit.card.id, hit.deck_name, front);
            }
        }
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "card.search",
            data: CardSearchData { hits },
        }),
    }
    Ok(())
}

pub fn add_draft(collection: &Collection, args: AddDraftArgs) -> Result<(), CliError> {
    let deck = resolve_deck(collection, &args.deck)?;
    let mut pending_assets = Vec::new();
    let mut pending_hashes = HashSet::new();

    let inputs = if let Some(path) = args.input_json {
        read_json_drafts(collection, &path, &mut pending_assets, &mut pending_hashes)?
    } else {
        let (front_base, back_base) =
            resolve_front_back(args.front, args.front_file, args.back, args.back_file)?;
        let front = append_image_paths(
            &front_base,
            &args.front_images,
            args.image_align,
            &mut pending_assets,
            &mut pending_hashes,
        )?;
        let back = append_image_paths(
            &back_base,
            &args.back_images,
            args.image_align,
            &mut pending_assets,
            &mut pending_hashes,
        )?;
        vec![NewDraftInput {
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
        }]
    };

    for input in &inputs {
        if input.front.trim().is_empty() {
            return Err(rem_core::CollectionError::InvalidInput(
                "draft front must not be blank".into(),
            )
            .into());
        }
        for span in parse_occlusion_blocks(&input.front) {
            validate_occlusion_block(&span.block)?;
            validate_occlusion_block_asset_mime(collection, &span.block, &pending_assets)?;
        }
        for source in &input.sources {
            if source.locator.trim().is_empty() {
                return Err(rem_core::CollectionError::InvalidInput(
                    "draft source locator must not be blank".into(),
                )
                .into());
            }
        }
        validate_referenced_assets(collection, &input.front, &pending_hashes)?;
        validate_referenced_assets(collection, &input.back, &pending_hashes)?;
    }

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
        inputs,
        ProposalMetadata {
            proposed_by: args.producer,
        },
        &asset_inputs,
        now,
        mode,
    )?;
    let existing_draft_ids = collection
        .list_drafts()?
        .into_iter()
        .map(|draft| draft.id)
        .collect::<HashSet<_>>();
    let drafts = result
        .outcomes
        .into_iter()
        .map(|outcome| match outcome {
            DraftProposalOutcome::Created(draft) => ItemOutcome {
                id: (!args.dry_run).then_some(draft.id),
                cloze_index: None,
                sibling_group_id: None,
                status: if args.dry_run {
                    "wouldCreate"
                } else {
                    "created"
                },
            },
            DraftProposalOutcome::DuplicateDraft(draft) => ItemOutcome {
                id: existing_draft_ids.contains(&draft.id).then_some(draft.id),
                cloze_index: None,
                sibling_group_id: None,
                status: "duplicateDraft",
            },
            DraftProposalOutcome::DuplicateCard(card) => ItemOutcome {
                id: Some(card.id),
                cloze_index: None,
                sibling_group_id: None,
                status: "duplicateCard",
            },
        })
        .collect::<Vec<_>>();
    match args.output {
        OutputFormat::Text => {
            for draft in drafts {
                match draft.id {
                    Some(id) => println!("{}\t{id}", draft.status),
                    None => println!("{}", draft.status),
                }
            }
        }
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "draft.add",
            data: DraftAddData {
                deck: DeckSummary {
                    id: deck.id,
                    name: deck.name,
                },
                dry_run: args.dry_run,
                drafts,
            },
        }),
    }
    Ok(())
}

pub fn list_drafts(collection: &Collection, output: OutputFormat) -> Result<(), CliError> {
    let drafts = collection.list_drafts()?;
    match output {
        OutputFormat::Text if drafts.is_empty() => println!("No drafts."),
        OutputFormat::Text => {
            for draft in drafts {
                let stripped = strip_occlusion_markup(&draft.front);
                let front = stripped.lines().next().unwrap_or_default();
                println!("{}\t{}\t{}", draft.id, draft.deck_id, front);
            }
        }
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "draft.list",
            data: DraftListData { drafts },
        }),
    }
    Ok(())
}

pub fn import_apkg(collection: &Collection, args: ImportArgs) -> Result<(), CliError> {
    let now = now_millis();
    if args.dry_run {
        let preview = collection.preview_apkg_file(&args.file, now)?;
        match args.output {
            OutputFormat::Text => {
                println!(
                    "Dry run: {} card(s), {} media file(s), {} review log(s)",
                    preview.total_cards, preview.media_count, preview.review_logs
                );
                if !preview.added.is_empty() {
                    println!("Would add decks: {}", preview.added.join(", "));
                }
                if !preview.replaced.is_empty() {
                    println!("Would replace decks: {}", preview.replaced.join(", "));
                }
                for warning in &preview.warnings {
                    println!("Warning: {warning}");
                }
            }
            OutputFormat::Json => write_json(&Success {
                version: OUTPUT_VERSION,
                command: "import",
                data: serde_json::json!({
                    "dryRun": true,
                    "added": preview.added,
                    "replaced": preview.replaced,
                    "totalCards": preview.total_cards,
                    "mediaCount": preview.media_count,
                    "reviewLogs": preview.review_logs,
                    "warnings": preview.warnings,
                }),
            }),
        }
        return Ok(());
    }

    let result = collection.import_apkg_file(&args.file, now)?;
    match args.output {
        OutputFormat::Text => {
            println!(
                "Imported {} card(s), {} review log(s), {} media file(s) across {} deck(s).",
                result.imported_cards,
                result.imported_reviews,
                result.imported_media,
                result.added.len() + result.replaced.len()
            );
            if !result.added.is_empty() {
                println!("Added decks: {}", result.added.join(", "));
            }
            if !result.replaced.is_empty() {
                println!("Replaced decks: {}", result.replaced.join(", "));
            }
            for warning in &result.warnings {
                println!("Warning: {warning}");
            }
        }
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "import",
            data: serde_json::json!({
                "dryRun": false,
                "added": result.added,
                "replaced": result.replaced,
                "importedCards": result.imported_cards,
                "importedReviews": result.imported_reviews,
                "importedMedia": result.imported_media,
                "warnings": result.warnings,
            }),
        }),
    }
    Ok(())
}

fn resolve_front_back(
    front: Option<String>,
    front_file: Option<PathBuf>,
    back: Option<String>,
    back_file: Option<PathBuf>,
) -> Result<(String, String), CliError> {
    let front = match (front, front_file) {
        (Some(front), None) => front,
        (None, Some(path)) => read_markdown(&path, "front")?,
        (None, None) => String::new(),
        (Some(_), Some(_)) => unreachable!("clap prevents multiple front sources"),
    };
    let back = match (back, back_file) {
        (Some(back), None) => back,
        (None, Some(path)) => read_markdown(&path, "back")?,
        (None, None) => String::new(),
        (Some(_), Some(_)) => unreachable!("clap prevents multiple back sources"),
    };
    Ok((front, back))
}

fn append_image_paths(
    base: &str,
    paths: &[PathBuf],
    align: ImageAlign,
    pending_assets: &mut Vec<PreparedMedia>,
    pending_hashes: &mut HashSet<String>,
) -> Result<String, CliError> {
    if paths.is_empty() {
        return Ok(base.to_owned());
    }
    let mut parts = Vec::new();
    if !base.trim().is_empty() {
        parts.push(base.trim_end().to_owned());
    }
    for path in paths {
        let prepared = read_and_prepare_media(path, None, true)?;
        let alt = default_alt_from_path(path);
        let snippet = image_markdown(&prepared.hash, &alt, align);
        pending_hashes.insert(prepared.hash.clone());
        pending_assets.push(prepared);
        parts.push(snippet);
    }
    Ok(parts.join("\n\n"))
}

fn append_json_images(
    base: &str,
    images: &[JsonImageAttachment],
    default_align: ImageAlign,
    pending_assets: &mut Vec<PreparedMedia>,
    pending_hashes: &mut HashSet<String>,
) -> Result<String, CliError> {
    if images.is_empty() {
        return Ok(base.to_owned());
    }
    let mut parts = Vec::new();
    if !base.trim().is_empty() {
        parts.push(base.trim_end().to_owned());
    }
    for attachment in images {
        let (path_str, alt_override, align) = match attachment {
            JsonImageAttachment::Path(path) => (path.as_str(), None, default_align),
            JsonImageAttachment::Spec(spec) => (
                spec.path.as_str(),
                spec.alt.as_deref(),
                spec.align.unwrap_or(default_align),
            ),
        };
        let path = Path::new(path_str);
        let prepared = read_and_prepare_media(path, None, true)?;
        let alt = alt_override
            .map(str::to_owned)
            .unwrap_or_else(|| default_alt_from_path(path));
        let snippet = image_markdown(&prepared.hash, &alt, align);
        pending_hashes.insert(prepared.hash.clone());
        pending_assets.push(prepared);
        parts.push(snippet);
    }
    Ok(parts.join("\n\n"))
}

struct JsonContentFields {
    front: String,
    back: String,
    front_images: Vec<JsonImageAttachment>,
    back_images: Vec<JsonImageAttachment>,
    image_align: ImageAlign,
    occlusion: Option<JsonOcclusionInput>,
}

fn compose_json_front_back(
    collection: &Collection,
    content: JsonContentFields,
    pending_assets: &mut Vec<PreparedMedia>,
    pending_hashes: &mut HashSet<String>,
) -> Result<(String, String), CliError> {
    let front_composed = match content.occlusion {
        Some(occ) => {
            if !content.front_images.is_empty() {
                return Err(input_error(
                    "invalid_input",
                    "cannot specify both frontImages and occlusion on the same item".into(),
                ));
            }
            let (composed, _block, _asset) = build_occlusion_from_json(
                collection,
                &content.front,
                occ,
                pending_assets,
                pending_hashes,
            )?;
            composed
        }
        None => append_json_images(
            &content.front,
            &content.front_images,
            content.image_align,
            pending_assets,
            pending_hashes,
        )?,
    };
    let back_composed = append_json_images(
        &content.back,
        &content.back_images,
        content.image_align,
        pending_assets,
        pending_hashes,
    )?;
    Ok((front_composed, back_composed))
}

fn read_json_items<T: DeserializeOwned>(path: &Path, kind: &str) -> Result<Vec<T>, CliError> {
    let contents = read_json_source(path)?;
    let inputs = serde_json::from_str::<OneOrMany<T>>(&contents)
        .map_err(|error| input_error("invalid_json", format!("invalid {kind} JSON: {error}")))?;
    let items = match inputs {
        OneOrMany::One(item) => vec![item],
        OneOrMany::Many(items) => items,
    };
    if items.is_empty() {
        return Err(input_error(
            "invalid_input",
            format!("{kind} JSON must contain at least one {kind}"),
        ));
    }
    Ok(items)
}

fn read_json_source(path: &Path) -> Result<String, CliError> {
    if path == Path::new("-") {
        let mut contents = String::new();
        std::io::stdin()
            .read_to_string(&mut contents)
            .map_err(|error| {
                input_error(
                    "input_read_failed",
                    format!("could not read stdin: {error}"),
                )
            })?;
        Ok(contents)
    } else {
        fs::read_to_string(path).map_err(|error| {
            input_error(
                "input_read_failed",
                format!("could not read JSON file {}: {error}", path.display()),
            )
        })
    }
}

fn read_json_cards(
    collection: &Collection,
    path: &Path,
    pending_assets: &mut Vec<PreparedMedia>,
    pending_hashes: &mut HashSet<String>,
) -> Result<Vec<NewCardInput>, CliError> {
    read_json_items::<JsonCardInput>(path, "card")?
        .into_iter()
        .map(|card| {
            let (front, back) = compose_json_front_back(
                collection,
                JsonContentFields {
                    front: card.front,
                    back: card.back,
                    front_images: card.front_images,
                    back_images: card.back_images,
                    image_align: card.image_align,
                    occlusion: card.occlusion,
                },
                pending_assets,
                pending_hashes,
            )?;
            Ok(NewCardInput {
                front,
                back,
                tags: card.tags,
            })
        })
        .collect()
}

fn read_json_drafts(
    collection: &Collection,
    path: &Path,
    pending_assets: &mut Vec<PreparedMedia>,
    pending_hashes: &mut HashSet<String>,
) -> Result<Vec<NewDraftInput>, CliError> {
    read_json_items::<JsonDraftInput>(path, "draft")?
        .into_iter()
        .map(|draft| {
            let (front, back) = compose_json_front_back(
                collection,
                JsonContentFields {
                    front: draft.front,
                    back: draft.back,
                    front_images: draft.front_images,
                    back_images: draft.back_images,
                    image_align: draft.image_align,
                    occlusion: draft.occlusion,
                },
                pending_assets,
                pending_hashes,
            )?;
            Ok(NewDraftInput {
                front,
                back,
                tags: draft.tags,
                rationale: draft.rationale,
                sources: draft
                    .sources
                    .into_iter()
                    .map(|source| DraftSource {
                        locator: source.locator,
                        label: source.label,
                    })
                    .collect(),
            })
        })
        .collect()
}

fn read_markdown(path: &Path, field: &str) -> Result<String, CliError> {
    fs::read_to_string(path).map_err(|error| CliError {
        code: "input_read_failed",
        message: format!("could not read {field} file {}: {error}", path.display()),
        candidates: vec![],
        exit_code: EXIT_INPUT,
    })
}
