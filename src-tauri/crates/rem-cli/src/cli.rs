use std::ffi::OsString;
use std::path::PathBuf;

use clap::{Args, Parser, Subcommand, ValueEnum};
use rem_sync::{OAuthProvider, DEFAULT_CLOUD_SERVER_URL};
use serde::Deserialize;

#[derive(Parser)]
#[command(
    name = "rem",
    version,
    about = "Capture, approve, and study cards in your rem collection"
)]
pub struct Cli {
    #[command(subcommand)]
    pub command: Command,
}

#[derive(Subcommand)]
pub enum Command {
    /// Inspect and create decks in the local collection.
    Deck(DeckArgs),
    /// Capture, inspect, and update cards in the local collection.
    Card(CardArgs),
    /// Propose and inspect cards awaiting human approval.
    Draft(DraftArgs),
    /// Ingest, inspect, export, and sweep binary media assets.
    Media(MediaArgs),
    /// Quick terminal review of due text/Markdown cards (use desktop/iOS for rich media or custom study).
    Study(StudyArgs),
    /// Import an Anki deck archive (.apkg) into the local collection.
    Import(ImportArgs),
    /// Synchronize the local collection with a cloud sync server.
    Sync(SyncArgs),
    /// Inspect and install bundled AI agent skills for local agents.
    Skill(SkillArgs),
}

impl Command {
    pub fn meta(&self) -> (&'static str, OutputFormat) {
        match self {
            Self::Deck(DeckArgs {
                command: DeckCommand::List(args),
            }) => ("deck.list", args.output),
            Self::Deck(DeckArgs {
                command: DeckCommand::Create(args),
            }) => ("deck.create", args.output),
            Self::Card(CardArgs {
                command: CardCommand::Add(args),
            }) => ("card.add", args.output),
            Self::Card(CardArgs {
                command: CardCommand::Search(args),
            }) => ("card.search", args.output),
            Self::Card(CardArgs {
                command: CardCommand::Occlude(args),
            }) => ("card.occlude", args.output),
            Self::Card(CardArgs {
                command: CardCommand::Show(args),
            }) => ("card.show", args.output),
            Self::Card(CardArgs {
                command: CardCommand::Update(args),
            }) => ("card.update", args.output),
            Self::Draft(DraftArgs {
                command: DraftCommand::Add(args),
            }) => ("draft.add", args.output),
            Self::Draft(DraftArgs {
                command: DraftCommand::Occlude(args),
            }) => ("draft.occlude", args.output),
            Self::Draft(DraftArgs {
                command: DraftCommand::List(args),
            }) => ("draft.list", args.output),
            Self::Draft(DraftArgs {
                command: DraftCommand::Review(_),
            }) => ("draft.review", OutputFormat::Text),
            Self::Media(MediaArgs {
                command: MediaCommand::Add(args),
            }) => ("media.add", args.output),
            Self::Media(MediaArgs {
                command: MediaCommand::List(args),
            }) => ("media.list", args.output),
            Self::Media(MediaArgs {
                command: MediaCommand::Export(args),
            }) => ("media.export", args.output),
            Self::Media(MediaArgs {
                command: MediaCommand::Sweep(args),
            }) => ("media.sweep", args.output),
            Self::Study(_) => ("study", OutputFormat::Text),
            Self::Import(args) => ("import", args.output),
            Self::Sync(args) => match &args.command {
                None => ("sync.run", args.output),
                Some(SyncCommand::Run(inner)) => ("sync.run", inner.output),
                Some(SyncCommand::Status(inner)) => ("sync.status", inner.output),
                Some(SyncCommand::Login(inner)) => ("sync.login", inner.output),
                Some(SyncCommand::Logout(inner)) => ("sync.logout", inner.output),
            },
            Self::Skill(SkillArgs {
                command: SkillCommand::List(args),
            }) => ("skill.list", args.output),
            Self::Skill(SkillArgs {
                command: SkillCommand::Install(args),
            }) => ("skill.install", args.output),
            Self::Skill(SkillArgs {
                command: SkillCommand::Uninstall(args),
            }) => ("skill.uninstall", args.output),
            Self::Skill(SkillArgs {
                command: SkillCommand::Show(args),
            }) => ("skill.show", args.output),
        }
    }
}

fn takes_value_flag(flag: &str) -> bool {
    matches!(
        flag,
        "--output"
            | "--deck"
            | "--parent"
            | "--color"
            | "--front"
            | "--front-file"
            | "--front-image"
            | "--back"
            | "--back-file"
            | "--back-image"
            | "--image-align"
            | "--tag"
            | "--input-json"
            | "--rationale"
            | "--source"
            | "--producer"
            | "--image"
            | "--mask"
            | "--masks-json"
            | "--mode"
            | "--header"
            | "--footer"
            | "--alt"
            | "--mime"
            | "--to"
            | "--server"
            | "--provider"
            | "--token"
            | "--limit"
            | "--skill"
            | "--target"
    )
}

pub fn requests_json(args: &[OsString]) -> bool {
    if matches!(requested_command(args), "study" | "draft.review") {
        return false;
    }
    let mut index = 1;
    while index < args.len() {
        let argument = args[index].to_string_lossy();
        if argument == "--" {
            break;
        }
        if argument == "--output=json" {
            return true;
        }
        if argument == "--output" {
            if args
                .get(index + 1)
                .is_some_and(|value| value.to_string_lossy() == "json")
            {
                return true;
            }
            index += 2;
            continue;
        }
        if takes_value_flag(&argument) {
            index += 2;
            continue;
        }
        index += 1;
    }
    false
}

pub fn requested_command(args: &[OsString]) -> &'static str {
    let mut positionals: Vec<String> = Vec::with_capacity(2);
    let mut index = 1;
    while index < args.len() && positionals.len() < 2 {
        let argument = args[index].to_string_lossy();
        if argument == "--" {
            break;
        }
        if takes_value_flag(&argument) {
            index += 2;
            continue;
        }
        if argument.starts_with('-') {
            index += 1;
            continue;
        }
        positionals.push(argument.into_owned());
        index += 1;
    }

    match (
        positionals.first().map(String::as_str),
        positionals.get(1).map(String::as_str),
    ) {
        (Some("deck"), Some("list")) => "deck.list",
        (Some("deck"), Some("create")) => "deck.create",
        (Some("card"), Some("add")) => "card.add",
        (Some("card"), Some("search")) => "card.search",
        (Some("card"), Some("occlude")) => "card.occlude",
        (Some("card"), Some("show")) => "card.show",
        (Some("card"), Some("update")) => "card.update",
        (Some("draft"), Some("add")) => "draft.add",
        (Some("draft"), Some("occlude")) => "draft.occlude",
        (Some("draft"), Some("list")) => "draft.list",
        (Some("draft"), Some("review")) => "draft.review",
        (Some("media"), Some("add")) => "media.add",
        (Some("media"), Some("list")) => "media.list",
        (Some("media"), Some("export")) => "media.export",
        (Some("media"), Some("sweep")) => "media.sweep",
        (Some("sync"), Some("status")) => "sync.status",
        (Some("sync"), Some("login")) => "sync.login",
        (Some("sync"), Some("logout")) => "sync.logout",
        (Some("sync"), _) => "sync.run",
        (Some("skill"), Some("list")) => "skill.list",
        (Some("skill"), Some("install")) => "skill.install",
        (Some("skill"), Some("uninstall")) => "skill.uninstall",
        (Some("skill"), Some("show")) => "skill.show",
        (Some("study"), _) => "study",
        (Some("import"), _) => "import",
        _ => "unknown",
    }
}

#[derive(Args)]
pub struct SyncArgs {
    #[command(subcommand)]
    pub command: Option<SyncCommand>,
    /// Select human-readable or versioned machine output (when running `rem sync`).
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Subcommand)]
pub enum SyncCommand {
    /// Push pending changes and pull remote updates.
    Run(SyncRunArgs),
    /// Show current cloud sync status and pending outbox count.
    Status(SyncStatusArgs),
    /// Sign in to a cloud sync server using OAuth or a personal/dev token.
    Login(SyncLoginArgs),
    /// Sign out and pause cloud sync (keeps all local cards).
    Logout(SyncLogoutArgs),
}

#[derive(Args)]
pub struct SyncRunArgs {
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct SyncStatusArgs {
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Clone, Copy, ValueEnum)]
pub enum CliOAuthProvider {
    Google,
    Apple,
}

impl From<CliOAuthProvider> for OAuthProvider {
    fn from(value: CliOAuthProvider) -> Self {
        match value {
            CliOAuthProvider::Google => Self::Google,
            CliOAuthProvider::Apple => Self::Apple,
        }
    }
}

#[derive(Args)]
pub struct SyncLoginArgs {
    /// Sync server base URL (defaults to hosted rem Cloud; set for self-hosted servers).
    #[arg(long, default_value = DEFAULT_CLOUD_SERVER_URL)]
    pub server: String,
    /// OAuth provider to use in the browser.
    #[arg(
        long,
        value_enum,
        conflicts_with = "token",
        required_unless_present = "token"
    )]
    pub provider: Option<CliOAuthProvider>,
    /// Self-hosted / personal bearer token (or set REM_SYNC_TOKEN).
    #[arg(
        long,
        conflicts_with = "provider",
        required_unless_present = "provider"
    )]
    pub token: Option<String>,
    /// Print the browser sign-in URL instead of automatically launching a browser.
    #[arg(long)]
    pub no_browser: bool,
    /// Reset an existing sync binding if switching to a different account or server.
    #[arg(long)]
    pub reset_binding: bool,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct SyncLogoutArgs {
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct StudyArgs {
    /// Study one deck by ID or exact unique name; defaults to all decks.
    #[arg(long)]
    pub deck: Option<String>,
}

#[derive(Args)]
pub struct ImportArgs {
    /// Path to an Anki .apkg archive.
    pub file: PathBuf,
    /// Preview decks, cards, media, and warnings without modifying the collection.
    #[arg(long)]
    pub dry_run: bool,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct DeckArgs {
    #[command(subcommand)]
    pub command: DeckCommand,
}

#[derive(Subcommand)]
pub enum DeckCommand {
    /// List deck IDs and exact names.
    List(ListDecksArgs),
    /// Create a deck (or nested Parent::Child deck).
    Create(CreateDeckArgs),
}

#[derive(Args)]
pub struct CardArgs {
    #[command(subcommand)]
    pub command: CardCommand,
}

#[derive(Subcommand)]
pub enum CardCommand {
    /// Add one card or an atomic JSON batch.
    Add(Box<AddCardArgs>),
    /// Search cards across all decks (or within one deck).
    Search(SearchCardsArgs),
    /// Create Image Occlusion sibling cards from an image and mask regions.
    Occlude(Box<OccludeCardArgs>),
    /// Inspect one card, its referenced media assets, occlusion blocks, and siblings.
    Show(ShowCardArgs),
    /// Update a card's content, images, tags, or Image Occlusion masks.
    Update(Box<UpdateCardArgs>),
}

#[derive(Args)]
pub struct DraftArgs {
    #[command(subcommand)]
    pub command: DraftCommand,
}

#[derive(Subcommand)]
pub enum DraftCommand {
    /// Add one draft or an atomic JSON batch.
    Add(Box<AddDraftArgs>),
    /// Propose an Image Occlusion draft for human approval.
    Occlude(Box<OccludeDraftArgs>),
    /// List pending drafts.
    List(ListDraftsArgs),
    /// Interactively triage pending drafts in the terminal (front-first).
    Review(ReviewDraftsArgs),
}

#[derive(Args)]
pub struct MediaArgs {
    #[command(subcommand)]
    pub command: MediaCommand,
}

#[derive(Subcommand)]
pub enum MediaCommand {
    /// Ingest a local image or audio file into content-addressed asset:<sha256> storage.
    Add(MediaAddArgs),
    /// List stored media assets and whether they are referenced.
    List(MediaListArgs),
    /// Export a stored asset's raw bytes to a file.
    Export(MediaExportArgs),
    /// Remove unused assets not referenced by cards, drafts, or pending sync ops.
    Sweep(MediaSweepArgs),
}

#[derive(Args)]
pub struct MediaAddArgs {
    /// Path to a local media file (image or audio, max 25 MB).
    pub file: PathBuf,
    /// Override detected MIME type (e.g. image/png, audio/mpeg).
    #[arg(long)]
    pub mime: Option<String>,
    /// Validate and compute asset:<sha256> without writing to the collection.
    #[arg(long)]
    pub dry_run: bool,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct MediaListArgs {
    /// Show only unreferenced (orphan) assets.
    #[arg(long)]
    pub unused: bool,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct MediaExportArgs {
    /// Asset hash (<sha256>) or reference (asset:<sha256>).
    pub asset: String,
    /// Destination file path to write the asset bytes to.
    #[arg(long)]
    pub to: PathBuf,
    /// Overwrite the destination file if it already exists.
    #[arg(long)]
    pub force: bool,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct MediaSweepArgs {
    /// Report unused assets that would be removed without deleting them.
    #[arg(long)]
    pub dry_run: bool,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Clone, Copy, Default, PartialEq, Eq, ValueEnum, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ImageAlign {
    #[default]
    Center,
    Left,
    Right,
}

#[derive(Clone, Copy, Default, PartialEq, Eq, ValueEnum)]
pub enum CliOcclusionMode {
    /// Hide all masks on the front and highlight the active mask to guess.
    #[default]
    #[value(name = "hide-all")]
    HideAll,
    /// Hide only the active mask on the front; leave other regions visible.
    #[value(name = "hide-one")]
    HideOne,
}

#[derive(Args)]
pub struct AddCardArgs {
    /// Deck ID or exact unique deck name.
    #[arg(long)]
    pub deck: String,
    /// Literal front Markdown.
    #[arg(
        long,
        conflicts_with_all = ["front_file", "input_json"],
        required_unless_present_any = ["front_file", "front_images", "input_json"]
    )]
    pub front: Option<String>,
    /// Read front Markdown from a UTF-8 file.
    #[arg(
        long,
        conflicts_with_all = ["front", "input_json"],
        required_unless_present_any = ["front", "front_images", "input_json"]
    )]
    pub front_file: Option<PathBuf>,
    /// Attach a local image file to the front; may be repeated.
    #[arg(long = "front-image", conflicts_with = "input_json")]
    pub front_images: Vec<PathBuf>,
    /// Literal back Markdown; defaults to empty.
    #[arg(long, conflicts_with_all = ["back_file", "input_json"])]
    pub back: Option<String>,
    /// Read back Markdown from a UTF-8 file.
    #[arg(long, conflicts_with_all = ["back", "input_json"])]
    pub back_file: Option<PathBuf>,
    /// Attach a local image file to the back; may be repeated.
    #[arg(long = "back-image", conflicts_with = "input_json")]
    pub back_images: Vec<PathBuf>,
    /// Image placement alignment for --front-image / --back-image attachments.
    #[arg(long, value_enum, default_value_t, conflicts_with = "input_json")]
    pub image_align: ImageAlign,
    /// Add a tag; may be repeated.
    #[arg(long = "tag", conflicts_with = "input_json")]
    pub tags: Vec<String>,
    /// Read one card or an array from a JSON file; use - for stdin.
    #[arg(
        long,
        conflicts_with_all = [
            "front",
            "front_file",
            "front_images",
            "back",
            "back_file",
            "back_images",
            "image_align",
            "tags"
        ]
    )]
    pub input_json: Option<PathBuf>,
    /// Intentionally create cards whose content already exists.
    #[arg(long)]
    pub allow_duplicate: bool,
    /// Resolve, validate, and deduplicate without writing.
    #[arg(long)]
    pub dry_run: bool,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct AddDraftArgs {
    /// Deck ID or exact unique deck name.
    #[arg(long)]
    pub deck: String,
    /// Literal front Markdown.
    #[arg(
        long,
        conflicts_with_all = ["front_file", "input_json"],
        required_unless_present_any = ["front_file", "front_images", "input_json"]
    )]
    pub front: Option<String>,
    /// Read front Markdown from a UTF-8 file.
    #[arg(
        long,
        conflicts_with_all = ["front", "input_json"],
        required_unless_present_any = ["front", "front_images", "input_json"]
    )]
    pub front_file: Option<PathBuf>,
    /// Attach a local image file to the front; may be repeated.
    #[arg(long = "front-image", conflicts_with = "input_json")]
    pub front_images: Vec<PathBuf>,
    /// Literal back Markdown; defaults to empty.
    #[arg(long, conflicts_with_all = ["back_file", "input_json"])]
    pub back: Option<String>,
    /// Read back Markdown from a UTF-8 file.
    #[arg(long, conflicts_with_all = ["back", "input_json"])]
    pub back_file: Option<PathBuf>,
    /// Attach a local image file to the back; may be repeated.
    #[arg(long = "back-image", conflicts_with = "input_json")]
    pub back_images: Vec<PathBuf>,
    /// Image placement alignment for --front-image / --back-image attachments.
    #[arg(long, value_enum, default_value_t, conflicts_with = "input_json")]
    pub image_align: ImageAlign,
    /// Add a tag; may be repeated.
    #[arg(long = "tag", conflicts_with = "input_json")]
    pub tags: Vec<String>,
    /// Explain why this is a durable learning opportunity.
    #[arg(long, conflicts_with = "input_json")]
    pub rationale: Option<String>,
    /// Add a source locator; may be repeated.
    #[arg(long = "source", conflicts_with = "input_json")]
    pub sources: Vec<String>,
    /// Identify the proposing agent or tool.
    #[arg(long)]
    pub producer: Option<String>,
    /// Read one draft or an array from a JSON file; use - for stdin.
    #[arg(
        long,
        conflicts_with_all = [
            "front",
            "front_file",
            "front_images",
            "back",
            "back_file",
            "back_images",
            "image_align",
            "tags",
            "rationale",
            "sources"
        ]
    )]
    pub input_json: Option<PathBuf>,
    /// Resolve, validate, and deduplicate without writing.
    #[arg(long)]
    pub dry_run: bool,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct OccludeCardArgs {
    /// Deck ID or exact unique deck name.
    #[arg(long)]
    pub deck: String,
    /// Local image file path or existing asset:<sha256> reference.
    #[arg(long)]
    pub image: String,
    /// Occlusion mask `[id:][rect|ellipse:]x,y,w,h[:label]`; may be repeated.
    #[arg(
        long = "mask",
        conflicts_with = "masks_json",
        required_unless_present = "masks_json"
    )]
    pub masks: Vec<String>,
    /// Read masks from a JSON file (or - for stdin).
    #[arg(long, conflicts_with = "masks", required_unless_present = "masks")]
    pub masks_json: Option<PathBuf>,
    /// Visibility mode for non-active masks during review.
    #[arg(long, value_enum, default_value_t)]
    pub mode: CliOcclusionMode,
    /// Optional header Markdown displayed above the occlusion diagram.
    #[arg(long)]
    pub header: Option<String>,
    /// Optional footer Markdown displayed below the occlusion diagram.
    #[arg(long)]
    pub footer: Option<String>,
    /// Optional accessible description / label for the diagram.
    #[arg(long)]
    pub alt: Option<String>,
    /// Optional extra/back Markdown.
    #[arg(long, conflicts_with = "back_file")]
    pub back: Option<String>,
    /// Read extra/back Markdown from a UTF-8 file.
    #[arg(long, conflicts_with = "back")]
    pub back_file: Option<PathBuf>,
    /// Add a tag; may be repeated.
    #[arg(long = "tag")]
    pub tags: Vec<String>,
    /// Intentionally create occlusion cards whose content already exists.
    #[arg(long)]
    pub allow_duplicate: bool,
    /// Validate image, masks, and duplicates without writing.
    #[arg(long)]
    pub dry_run: bool,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct OccludeDraftArgs {
    /// Deck ID or exact unique deck name.
    #[arg(long)]
    pub deck: String,
    /// Local image file path or existing asset:<sha256> reference.
    #[arg(long)]
    pub image: String,
    /// Occlusion mask `[id:][rect|ellipse:]x,y,w,h[:label]`; may be repeated.
    #[arg(
        long = "mask",
        conflicts_with = "masks_json",
        required_unless_present = "masks_json"
    )]
    pub masks: Vec<String>,
    /// Read masks from a JSON file (or - for stdin).
    #[arg(long, conflicts_with = "masks", required_unless_present = "masks")]
    pub masks_json: Option<PathBuf>,
    /// Visibility mode for non-active masks during review.
    #[arg(long, value_enum, default_value_t)]
    pub mode: CliOcclusionMode,
    /// Optional header Markdown displayed above the occlusion diagram.
    #[arg(long)]
    pub header: Option<String>,
    /// Optional footer Markdown displayed below the occlusion diagram.
    #[arg(long)]
    pub footer: Option<String>,
    /// Optional accessible description / label for the diagram.
    #[arg(long)]
    pub alt: Option<String>,
    /// Optional extra/back Markdown.
    #[arg(long, conflicts_with = "back_file")]
    pub back: Option<String>,
    /// Read extra/back Markdown from a UTF-8 file.
    #[arg(long, conflicts_with = "back")]
    pub back_file: Option<PathBuf>,
    /// Add a tag; may be repeated.
    #[arg(long = "tag")]
    pub tags: Vec<String>,
    /// Explain why this is a durable learning opportunity.
    #[arg(long)]
    pub rationale: Option<String>,
    /// Add a source locator; may be repeated.
    #[arg(long = "source")]
    pub sources: Vec<String>,
    /// Identify the proposing agent or tool.
    #[arg(long)]
    pub producer: Option<String>,
    /// Validate image, masks, and duplicates without writing.
    #[arg(long)]
    pub dry_run: bool,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct ShowCardArgs {
    /// Card ID to inspect.
    pub id: String,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct UpdateCardArgs {
    /// Card ID to update.
    pub id: String,
    /// Replace front Markdown literally.
    #[arg(
        long,
        conflicts_with_all = ["front_file", "image", "mode", "masks", "masks_json", "header", "footer", "alt"]
    )]
    pub front: Option<String>,
    /// Replace front Markdown from a UTF-8 file.
    #[arg(
        long,
        conflicts_with_all = ["front", "image", "mode", "masks", "masks_json", "header", "footer", "alt"]
    )]
    pub front_file: Option<PathBuf>,
    /// Append a local image file to the front; may be repeated.
    #[arg(
        long = "front-image",
        conflicts_with_all = ["image", "mode", "masks", "masks_json", "header", "footer", "alt"]
    )]
    pub front_images: Vec<PathBuf>,
    /// Replace back Markdown literally.
    #[arg(long, conflicts_with = "back_file")]
    pub back: Option<String>,
    /// Replace back Markdown from a UTF-8 file.
    #[arg(long, conflicts_with = "back")]
    pub back_file: Option<PathBuf>,
    /// Append a local image file to the back; may be repeated.
    #[arg(long = "back-image")]
    pub back_images: Vec<PathBuf>,
    /// Image placement alignment for --front-image / --back-image attachments.
    #[arg(long, value_enum, default_value_t)]
    pub image_align: ImageAlign,
    /// Replace user tags; may be repeated.
    #[arg(long = "tag", conflicts_with = "clear_tags")]
    pub tags: Vec<String>,
    /// Clear all user tags (system tags such as leech are preserved).
    #[arg(long, conflicts_with = "tags")]
    pub clear_tags: bool,
    /// Replace the occlusion image with a local image file or asset:<sha256> reference.
    #[arg(long)]
    pub image: Option<String>,
    /// Update the occlusion visibility mode (occlusion cards only).
    #[arg(long, value_enum)]
    pub mode: Option<CliOcclusionMode>,
    /// Replace occlusion masks with `[id:][rect|ellipse:]x,y,w,h[:label]`; may be repeated.
    #[arg(long = "mask", conflicts_with = "masks_json")]
    pub masks: Vec<String>,
    /// Replace occlusion masks from a JSON file (or - for stdin).
    #[arg(long, conflicts_with = "masks")]
    pub masks_json: Option<PathBuf>,
    /// Replace the header Markdown above the occlusion block.
    #[arg(long)]
    pub header: Option<String>,
    /// Replace the footer Markdown below the occlusion block.
    #[arg(long)]
    pub footer: Option<String>,
    /// Replace the occlusion accessible description / alt label.
    #[arg(long)]
    pub alt: Option<String>,
    /// Validate changes without writing.
    #[arg(long)]
    pub dry_run: bool,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct ListDecksArgs {
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct CreateDeckArgs {
    /// Deck name or nested Parent::Child path.
    pub name: String,
    /// Existing parent deck ID or exact unique name; prepends <parent>:: to name.
    #[arg(long)]
    pub parent: Option<String>,
    /// Optional 6-digit hex color (e.g. #7e6cff); defaults to an automatic palette color.
    #[arg(long)]
    pub color: Option<String>,
    /// Intentionally create another deck even if an exact name match already exists.
    #[arg(long)]
    pub allow_duplicate: bool,
    /// Validate and check for existing decks without writing.
    #[arg(long)]
    pub dry_run: bool,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct SearchCardsArgs {
    /// Search query (matches front, back, tags, and rationale).
    pub query: String,
    /// Restrict search to one deck by ID or exact unique name.
    #[arg(long)]
    pub deck: Option<String>,
    /// Maximum number of results to return (1–200, default 50).
    #[arg(long, default_value_t = 50, value_parser = clap::value_parser!(u64).range(1..=200))]
    pub limit: u64,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct ListDraftsArgs {
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct ReviewDraftsArgs {
    /// Review drafts for one deck by ID or exact unique name; defaults to all decks.
    #[arg(long)]
    pub deck: Option<String>,
}

#[derive(Args)]
pub struct SkillArgs {
    #[command(subcommand)]
    pub command: SkillCommand,
}

#[derive(Subcommand)]
pub enum SkillCommand {
    /// List bundled AI agent skills and detected local agent targets.
    List(ListSkillArgs),
    /// Install bundled AI agent skills into detected agents (or explicit targets).
    Install(InstallSkillArgs),
    /// Remove rem-bundled AI agent skills from detected agents (or explicit targets).
    Uninstall(UninstallSkillArgs),
    /// Print the raw SKILL.md content of a bundled skill.
    Show(ShowSkillArgs),
}

#[derive(Args)]
pub struct ListSkillArgs {
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct InstallSkillArgs {
    /// Install only the named bundled skill(s); defaults to all bundled skills.
    #[arg(long)]
    pub skill: Vec<String>,
    /// Target agent ID (agents, claude, codex, cursor, pi, antigravity, opencode) or skills directory path.
    #[arg(long)]
    pub target: Vec<String>,
    /// Install into ./.agents/skills in the current working directory.
    #[arg(long)]
    pub project: bool,
    /// Preview planned file changes without writing.
    #[arg(long)]
    pub dry_run: bool,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct UninstallSkillArgs {
    /// Remove only the named bundled skill(s); defaults to all bundled skills.
    #[arg(long)]
    pub skill: Vec<String>,
    /// Target agent ID (agents, claude, codex, cursor, pi, antigravity, opencode) or skills directory path.
    #[arg(long)]
    pub target: Vec<String>,
    /// Remove from ./.agents/skills in the current working directory.
    #[arg(long)]
    pub project: bool,
    /// Preview planned removals without deleting files.
    #[arg(long)]
    pub dry_run: bool,
    /// Select human-readable or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Args)]
pub struct ShowSkillArgs {
    /// Bundled skill name (e.g. rem-card-capture or rem-socratic-study).
    pub name: String,
    /// Select raw SKILL.md text or versioned machine output.
    #[arg(long, value_enum, default_value_t)]
    pub output: OutputFormat,
}

#[derive(Clone, Copy, Default, ValueEnum)]
pub enum OutputFormat {
    #[default]
    Text,
    Json,
}
