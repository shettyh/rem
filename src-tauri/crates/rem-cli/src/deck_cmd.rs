use std::collections::HashSet;

use rem_core::{
    deck_ancestor_paths, normalize_deck_name, validate_deck_color, Collection, EnsureDeckOutcome,
    DECK_SEPARATOR,
};
use serde::Serialize;

use crate::cli::{CreateDeckArgs, OutputFormat};
use crate::output::{
    input_error, now_millis, resolve_deck, write_json, CliError, DeckSummary, Success, EXIT_DECK,
    OUTPUT_VERSION,
};

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DeckCreateData {
    status: &'static str,
    dry_run: bool,
    deck: DeckOutcome,
    created_ancestors: Vec<AncestorOutcome>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DeckOutcome {
    #[serde(skip_serializing_if = "Option::is_none")]
    id: Option<String>,
    name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    color: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct AncestorOutcome {
    #[serde(skip_serializing_if = "Option::is_none")]
    id: Option<String>,
    name: String,
}

pub fn create_deck(collection: &Collection, args: CreateDeckArgs) -> Result<(), CliError> {
    let validated_color = args.color.as_deref().map(validate_deck_color).transpose()?;
    let normalized_name = normalize_deck_name(&args.name)?;
    let full_name = match args.parent {
        Some(parent_ref) => {
            let parent = resolve_deck(collection, &parent_ref)?;
            if parent.name.ends_with(':') || normalized_name.starts_with(':') {
                return Err(input_error(
                    "invalid_input",
                    format!(
                        "cannot nest '{}' under '{}' because adjacent ':' characters produce an ambiguous ':::' deck path",
                        normalized_name, parent.name
                    ),
                ));
            }
            format!("{}{}{}", parent.name, DECK_SEPARATOR, normalized_name)
        }
        None => normalized_name,
    };
    let full_name = normalize_deck_name(&full_name)?;

    if args.dry_run {
        let existing_decks = collection.list_decks()?;
        if !args.allow_duplicate {
            let matches = existing_decks
                .iter()
                .filter(|deck| deck.name == full_name)
                .collect::<Vec<_>>();
            match matches.as_slice() {
                [existing] => {
                    emit_create_deck(
                        args.output,
                        DeckCreateData {
                            status: "existing",
                            dry_run: true,
                            deck: DeckOutcome {
                                id: Some(existing.id.clone()),
                                name: existing.name.clone(),
                                color: Some(existing.color.clone()),
                            },
                            created_ancestors: vec![],
                        },
                    );
                    return Ok(());
                }
                [] => {}
                _ => {
                    return Err(CliError {
                        code: "deck_ambiguous",
                        message: format!("deck name is ambiguous: {full_name}"),
                        candidates: matches
                            .into_iter()
                            .map(|deck| DeckSummary {
                                id: deck.id.clone(),
                                name: deck.name.clone(),
                            })
                            .collect(),
                        exit_code: EXIT_DECK,
                    });
                }
            }
        }

        let existing_names = existing_decks
            .iter()
            .map(|deck| deck.name.as_str())
            .collect::<HashSet<_>>();
        let created_ancestors = deck_ancestor_paths(&full_name)
            .into_iter()
            .filter(|ancestor| !existing_names.contains(ancestor.as_str()))
            .map(|name| AncestorOutcome { id: None, name })
            .collect::<Vec<_>>();
        emit_create_deck(
            args.output,
            DeckCreateData {
                status: "wouldCreate",
                dry_run: true,
                deck: DeckOutcome {
                    id: None,
                    name: full_name,
                    color: validated_color,
                },
                created_ancestors,
            },
        );
        return Ok(());
    }

    match collection.ensure_deck(
        &full_name,
        validated_color.as_deref(),
        None,
        args.allow_duplicate,
        now_millis(),
    )? {
        EnsureDeckOutcome::Existing(existing) => {
            emit_create_deck(
                args.output,
                DeckCreateData {
                    status: "existing",
                    dry_run: false,
                    deck: DeckOutcome {
                        id: Some(existing.id),
                        name: existing.name,
                        color: Some(existing.color),
                    },
                    created_ancestors: vec![],
                },
            );
        }
        EnsureDeckOutcome::Ambiguous(matches) => {
            return Err(CliError {
                code: "deck_ambiguous",
                message: format!("deck name is ambiguous: {full_name}"),
                candidates: matches
                    .into_iter()
                    .map(|deck| DeckSummary {
                        id: deck.id,
                        name: deck.name,
                    })
                    .collect(),
                exit_code: EXIT_DECK,
            });
        }
        EnsureDeckOutcome::Created(created) => {
            let created_ancestors = created
                .created_ancestors
                .into_iter()
                .map(|ancestor| AncestorOutcome {
                    id: Some(ancestor.id),
                    name: ancestor.name,
                })
                .collect::<Vec<_>>();

            emit_create_deck(
                args.output,
                DeckCreateData {
                    status: "created",
                    dry_run: false,
                    deck: DeckOutcome {
                        id: Some(created.deck.id),
                        name: created.deck.name,
                        color: Some(created.deck.color),
                    },
                    created_ancestors,
                },
            );
        }
    }
    Ok(())
}

fn emit_create_deck(output: OutputFormat, data: DeckCreateData) {
    match output {
        OutputFormat::Text => match &data.deck.id {
            Some(id) => println!("{}\t{id}\t{}", data.status, data.deck.name),
            None => println!("{}\t{}", data.status, data.deck.name),
        },
        OutputFormat::Json => write_json(&Success {
            version: OUTPUT_VERSION,
            command: "deck.create",
            data,
        }),
    }
}
