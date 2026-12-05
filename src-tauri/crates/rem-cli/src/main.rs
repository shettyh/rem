mod cli;
mod commands;
mod deck_cmd;
mod media_cmd;
mod occlusion_cmd;
mod output;
mod skill_cmd;
mod sync_cmd;
mod terminal;

use std::env;
use std::process::ExitCode;

use clap::Parser;
use rem_core::Collection;

use crate::cli::{
    requested_command, requests_json, CardArgs, CardCommand, Cli, Command, DeckArgs, DeckCommand,
    DraftArgs, DraftCommand, MediaArgs, MediaCommand, OutputFormat, SkillArgs, SkillCommand,
    SyncCommand,
};
use crate::output::{
    database_path, write_json, CliError, ErrorBody, ErrorEnvelope, OUTPUT_VERSION,
};

fn main() -> ExitCode {
    let raw_args = env::args_os().collect::<Vec<_>>();
    let cli = match Cli::try_parse_from(&raw_args) {
        Ok(cli) => cli,
        Err(error) => {
            let exit_code = error.exit_code();
            let _ = error.print();
            if exit_code != 0 && requests_json(&raw_args) {
                write_json(&ErrorEnvelope {
                    version: OUTPUT_VERSION,
                    command: requested_command(&raw_args),
                    error: ErrorBody {
                        code: "usage_error",
                        message: "invalid command arguments".into(),
                        candidates: vec![],
                    },
                });
            }
            return ExitCode::from(exit_code as u8);
        }
    };
    let (command, output) = cli.command.meta();
    match run(cli) {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("error: {}", error.message);
            for candidate in &error.candidates {
                eprintln!("  {}\t{}", candidate.id, candidate.name);
            }
            if matches!(output, OutputFormat::Json) {
                write_json(&ErrorEnvelope {
                    version: OUTPUT_VERSION,
                    command,
                    error: ErrorBody {
                        code: error.code,
                        message: error.message,
                        candidates: error.candidates,
                    },
                });
            }
            ExitCode::from(error.exit_code)
        }
    }
}

fn run(cli: Cli) -> Result<(), CliError> {
    if let Command::Skill(SkillArgs { command }) = cli.command {
        return match command {
            SkillCommand::List(args) => skill_cmd::list_skills(args),
            SkillCommand::Install(args) => skill_cmd::install_skills(args),
            SkillCommand::Uninstall(args) => skill_cmd::uninstall_skills(args),
            SkillCommand::Show(args) => skill_cmd::show_skill(args),
        };
    }
    let path = database_path()?;
    let collection = Collection::open(path)?;
    match cli.command {
        Command::Deck(DeckArgs {
            command: DeckCommand::List(args),
        }) => commands::list_decks(&collection, args.output),
        Command::Deck(DeckArgs {
            command: DeckCommand::Create(args),
        }) => deck_cmd::create_deck(&collection, args),
        Command::Card(CardArgs {
            command: CardCommand::Add(args),
        }) => commands::add_card(&collection, *args),
        Command::Card(CardArgs {
            command: CardCommand::Search(args),
        }) => commands::search_cards(&collection, args),
        Command::Card(CardArgs {
            command: CardCommand::Occlude(args),
        }) => occlusion_cmd::occlude_card(&collection, *args),
        Command::Card(CardArgs {
            command: CardCommand::Show(args),
        }) => occlusion_cmd::show_card(&collection, args),
        Command::Card(CardArgs {
            command: CardCommand::Update(args),
        }) => occlusion_cmd::update_card(&collection, *args),
        Command::Draft(DraftArgs {
            command: DraftCommand::Add(args),
        }) => commands::add_draft(&collection, *args),
        Command::Draft(DraftArgs {
            command: DraftCommand::Occlude(args),
        }) => occlusion_cmd::occlude_draft(&collection, *args),
        Command::Draft(DraftArgs {
            command: DraftCommand::List(args),
        }) => commands::list_drafts(&collection, args.output),
        Command::Draft(DraftArgs {
            command: DraftCommand::Review(args),
        }) => terminal::review_drafts(&collection, args),
        Command::Media(MediaArgs {
            command: MediaCommand::Add(args),
        }) => media_cmd::add_media(&collection, args),
        Command::Media(MediaArgs {
            command: MediaCommand::List(args),
        }) => media_cmd::list_media(&collection, args),
        Command::Media(MediaArgs {
            command: MediaCommand::Export(args),
        }) => media_cmd::export_media(&collection, args),
        Command::Media(MediaArgs {
            command: MediaCommand::Sweep(args),
        }) => media_cmd::sweep_media(&collection, args),
        Command::Study(args) => terminal::study(&collection, args),
        Command::Import(args) => commands::import_apkg(&collection, args),
        Command::Sync(args) => match args.command {
            None => sync_cmd::run_sync(&collection, args.output),
            Some(SyncCommand::Run(inner)) => sync_cmd::run_sync(&collection, inner.output),
            Some(SyncCommand::Status(inner)) => {
                sync_cmd::show_sync_status(&collection, inner.output)
            }
            Some(SyncCommand::Login(inner)) => sync_cmd::sync_login(&collection, inner),
            Some(SyncCommand::Logout(inner)) => sync_cmd::sync_logout(&collection, inner.output),
        },
        Command::Skill(_) => unreachable!("handled before opening collection"),
    }
}
