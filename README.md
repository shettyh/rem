# rem

**Calm, local-first spaced repetition for Mac, Windows, Linux, iPhone, iPhone Duo, iPad, and Android — compatible with Anki `.apkg` decks, Image Occlusion, Cloze, LaTeX math, audio, adaptive FSRS-7 scheduling, Widgets, Share Sheet, optional AI agent capture, and real-time Cloud Sync.**

[![CI](https://github.com/shettyh/rem/actions/workflows/ci.yml/badge.svg)](https://github.com/shettyh/rem/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/shettyh/rem)](https://github.com/shettyh/rem/releases/latest)
[![License](https://img.shields.io/github/license/shettyh/rem?cacheSeconds=300)](LICENSE)
[![Tauri 2](https://img.shields.io/badge/Tauri-2-24C8DB?logo=tauri&logoColor=white)](https://tauri.app)

[Website & Download](https://shettyh.github.io/rem/) · [App Store (iPhone & iPad)](https://apps.apple.com/app/rem-spaced-repetition/id6837915213) · [Android](android/README.md) · [GitHub Releases](https://github.com/shettyh/rem/releases/latest) · [Agent skill](skills/rem-card-capture/SKILL.md) · [CLI reference](docs/cli.md) · [rem Premium](https://rem-sync.shettyh.fyi/premium)

<p align="center">
  <img src="site/assets/rem-demo.webp" alt="rem walkthrough: Today dashboard, interactive Image Occlusion reveal, Cloze and LaTeX math with source citations, AI agent Drafts approval, and instant Cmd+K full-text search" width="900" />
</p>
<p align="center">
  <em>Today dashboard → Image Occlusion → Cloze &amp; LaTeX with provenance → human-gated AI Drafts → instant <code>⌘K</code> search.</em>
</p>

Use **rem** for anything worth remembering long-term — medicine, research papers, languages, exams, or software engineering. Bring your existing **Anki `.apkg` decks** with review history, images, audio, Cloze, and Image Occlusion intact, author rich cards on desktop, iPhone, iPhone Duo, iPad, or Android, and study 100% offline for free with adaptive **FSRS-7** scheduling.

If you also use AI agents (Claude Code, Codex, Cursor, pi, and others), pair the bundled `rem` CLI with the installable [`rem-card-capture`](skills/rem-card-capture/SKILL.md) skill so your agent can propose a few crisp, source-cited drafts into your local **Drafts** inbox — nothing is scheduled or synced until you try, edit, and approve it.

- **Anki `.apkg` compatible** — import existing Anki decks on desktop, iPhone, Duo, iPad, Android, or CLI — or tap any `.apkg` file in Finder, Files, Safari, or Android file managers to open it directly in rem with cards, review history, nested `::` subdecks, Cloze, Image Occlusion, images, and audio preserved.
- **Built for any subject** — Cloze deletions with hints, interactive Image Occlusion (draw rectangle/ellipse masks on desktop, iPhone, Duo, iPad, or Android), LaTeX math, Japanese furigana, inline audio playback, and syntax-highlighted code.
- **Native mobile apps (iOS, iPadOS & Android)** — universal SwiftUI iOS & iPadOS 18+ app (with iPad `NavigationSplitView` multitasking, foldable iPhone Duo continuity, Home & Lock Screen Widgets, and `Save to rem` Share Sheet) plus a native Kotlin & Jetpack Compose Material 3 Android 14+ app for phones, foldables, and tablets (with adaptive navigation, Jetpack Glance widgets, interactive Share Target, and Google Play Billing).
- **100% free offline, optional live sync** — all study features work locally without an account; optionally sync decks, progress, and media across devices via [rem Premium](https://rem-sync.shettyh.fyi/premium) or your own free self-hosted server.
- **Optional AI Agent Skill + CLI** — turn papers, lecture notes, or coding sessions into ≤3 source-grounded drafts for human approval, or review plain-text cards from the terminal (`rem study`).
- **See it in action** — explore the interactive tour and platform downloader at **[shettyh.github.io/rem](https://shettyh.github.io/rem/)**.

> [!IMPORTANT]
> rem ships as a native desktop app for macOS, Windows, and Linux (with a bundled `rem` CLI), a universal iPhone, iPhone Duo, and iPad app on the [App Store](https://apps.apple.com/app/rem-spaced-repetition/id6837915213), and a native Android 14+ companion app (`android/`). The browser build is only the source for Tauri's webview and is not a supported version of the app.

## Working with AI agents (Optional Skill + CLI)

Most flashcard workflows break down at capture time: copying notes into another app interrupts flow, while unguided LLMs generate bloated cards you dread reviewing.

Combining the **`rem` CLI** with the **`rem-card-capture` skill** turns any CLI-capable agent (Claude Code, Codex, pi, Cursor, Amp, or your own scripts) into a disciplined study partner using the papers, lecture notes, docs, or code already in its context.

### 1. Install the CLI and agent skill

```sh
# macOS (installs rem.app + links `rem` CLI onto PATH)
brew install --cask shettyh/tap/rem

# Teach your local agents the capture workflow & card-writing craft
npx skills add shettyh/rem --skill rem-card-capture --global
```

*(On Linux or Windows, see [Installation](#installation) below. Omit `--global` to install the skill only in the current project.)*

### 2. Capture naturally from your reading or work

Because the agent already sees your files, notes, and conversation, you can ask in plain language:

- **From lecture notes or textbooks:** *"Distill the cardiac conduction concepts from these notes into my `Medicine::Cardiology` deck."*
- **While reading a research paper:** *"Capture the key findings and statistical distinctions from this paper into rem drafts, skipping anything already covered."*
- **After debugging or reading a spec:** *"Capture the concurrency invariant we just fixed into my `Systems::Rust` deck."*
- **Opted-in ambient capture:** Tell your agent (or project instructions) to propose up to 3 rem drafts after substantial study or work sessions — the skill explicitly forbids unrequested ambient capture unless you opt in.

### 3. What the skill + CLI enforce behind the scenes

| Layer | What it guarantees |
| --- | --- |
| **Card-writing craft** ([`SKILL.md`](skills/rem-card-capture/SKILL.md)) | Caps batches at **≤3 durable cards** (zero is valid and preferred over filler). Applies the **3-month / 5-second test** (self-contained fronts with no *"we"* or *"this PR"*, crisp answer-first backs), uses **mechanism / contrast / diagnosis / command** prompts instead of vague essays, yes/no coin flips, or list dumps, and formats plain Markdown (plus optional images and Image Occlusion) that renders cleanly on desktop, iPhone, iPad, and `rem study`. |
| **Provenance & rationale** | Attaches `rationale` (*why this matters*, kept out of the answer) and exact `sources` (file paths with line ranges, commits, or URLs) so every proposal is auditable in **Drafts**. |
| **Machine-safe CLI contract** ([`docs/cli.md`](docs/cli.md)) | Lists and creates nested decks (`rem deck list`, `rem deck create --output json`), searches existing cards (`rem card search --output json`), inspects pending drafts (`rem draft list --output json`), attaches content-addressed media or Image Occlusion (`rem media add`, `rem draft occlude`), validates atomic batches with `--dry-run --output json` first, handles exact duplicates as retry-safe exit-0 no-ops (`duplicateCard` / `duplicateDraft`), and emits `version: 1` JSON responses. |
| **Human authority** | Agent-authored drafts stay strictly local (no scheduling state, no stats impact, excluded from backup and Cloud sync) until you try the front, edit if needed, and accept them in the desktop **Drafts** inbox or `rem draft review` TUI. |

### 4. Direct CLI scripting, terminal review, and sync

The same `rem` binary works while the desktop app is closed — for agent drafts, direct trusted scripts, terminal study, and cloud sync:

```sh
# Inspect or create nested decks, search existing cards, and list pending drafts
rem deck list --output json
rem deck create "Medicine::Cardiology" --color "#2fa86b" --output json
rem card search 'ownership' --output json
rem draft list --output json

# Triage pending drafts front-first in the terminal (with $EDITOR handoff)
rem draft review

# Validate & submit source-grounded agent drafts atomically
rem draft add --deck <deck-id> --producer claude-code \
  --input-json - --dry-run --output json <<'JSON'
[{
  "front": "Why don't pending rem drafts sync to Cloud or appear in backups?",
  "back": "Drafts are unapproved local operational state without scheduling data; a card enters sync only after human acceptance.",
  "tags": ["rem", "sync"],
  "rationale": "Clarifies the trust boundary between agent proposals and synced study data.",
  "sources": [{ "locator": "docs/cli.md#L88-L92", "label": "CLI reference" }]
}]
JSON

# Directly add scheduled cards (with optional images or occlusion) when bypassing Drafts
rem card add --deck <deck-id> --front 'Question' --back 'Answer' --tag topic

# Study in your terminal with the shared Rust FSRS-7 StudySession
rem study
rem study --deck <id-or-exact-name>

# Import existing Anki decks (.apkg) with media, cloze, math, and review history
rem import deck.apkg --dry-run
rem import deck.apkg

# Sync incrementally across desktop, iPhone, Duo, iPad & Android (OS Keychain or REM_SYNC_TOKEN)
rem sync status
rem sync
```

See the full [`rem-card-capture` skill](skills/rem-card-capture/SKILL.md) and [CLI reference](docs/cli.md) for JSON schemas, error codes, and stable exit codes.

## Features

- **Anki `.apkg` & `.colpkg` import** — import existing Anki decks directly on desktop, iPhone, Duo, iPad, Android, or CLI (`rem import`), or tap any `.apkg` file in Finder / Files / Safari / AirDrop / Android file managers to open it directly in rem — converting HTML to clean Markdown while preserving nested `::` decks, Cloze and reversed cards, built-in Image Occlusion and Image Occlusion Enhanced cards, LaTeX math, images, audio, and FSRS-7 review history.
- **Image Occlusion** — draw rectangle and ellipse masks directly on diagrams via the unified editor on desktop, iPhone, Duo, iPad, or Android (*Hide All* / *Hide One* modes, interactive reveal, and zoomable lightbox), propose occlusion drafts via the CLI (`rem draft occlude`), or import Anki Image Occlusion decks.
- **Adaptive FSRS-7 & Custom Study** — modern spaced repetition scheduling with Anki-aligned learning steps, configurable retention targets, daily limits, sibling burying, leech handling, Custom Study modes for exams, smart daily reminders, and per-deck parameter optimization across desktop, iPhone, Duo, iPad, and Android.
- **Rich cards for every subject** — WYSIWYG desktop editor and native iOS/iPadOS & Android editors supporting Markdown, `{{c1::cloze::hint}}` deletions, LaTeX math, Japanese `{base|reading}` furigana, offline images/GIFs, inline audio clips, Cloze-aware previews & Image Occlusion thumbnails in deck lists, nested `Parent::Child` subdecks, tags, and highlighted code.
- **Instant full-text search** — find any card across all decks by question, answer, tags, or rationale (including CJK and furigana matching) via <kbd>Cmd+K</kbd> / <kbd>Ctrl+K</kbd> on desktop, in the dedicated iOS/iPadOS and Android Search tabs, or from the CLI (`rem card search`).
- **Native iPhone, iPhone Duo & iPad app** — available on the [App Store](https://apps.apple.com/app/rem-spaced-repetition/id6837915213) for iOS / iPadOS 18+, featuring 100% free offline study, native Liquid Glass 4-tab chrome, iPad `NavigationSplitView` deck browsing, Split View / Slide Over / Stage Manager multitasking, foldable iPhone Duo continuity & side-rail controls, hardware keyboard shortcuts, Home & Lock Screen Widgets, system Share Sheet capture (`Save to rem`), direct `.apkg` handoff, unified in-sheet Image Occlusion authoring, LaTeX math, audio playback, 7D/30D/90D charts + 7-day upcoming workload forecast, native Sign in with Apple, and smart daily reminders.
- **Native Android app (phones, foldables & tablets)** — native Kotlin 2.1+ & Jetpack Compose Material 3 app (`android/`, Android 14+ / API 34+, 64-bit `arm64-v8a` + `x86_64`) backed by the same Rust `rem-core` / `rem-sync` UniFFI engine, featuring 100% free offline study, adaptive `NavigationBar` / `NavigationRail` + `ListDetailPaneScaffold` tablet/foldable layouts, offline LaTeX math, in-app Image Occlusion authoring, Media3 audio playback, Jetpack Glance Home Screen widgets, interactive Share Target, streaming `.apkg` handoff, permissionless daily reminders, hardware keyboard shortcuts, and optional Google Play Billing (`$4.99/year`).
- **Optional AI Agent Skill + CLI** — installable [`rem-card-capture`](skills/rem-card-capture/SKILL.md) skill and JSON CLI (`rem deck create`, `rem media add`, `rem draft add` / `occlude`, `rem draft review`, `rem study`) for duplicate-safe draft batches, front-first approval, and optional lightweight terminal study.
- **Actionable statistics** — review activity, 7-day upcoming due-load forecast, recall rate, streaks, grade distribution, and per-deck breakdowns across desktop, iPhone, Duo, iPad, and Android.
- **Local-first by default, optional live Cloud Sync** — decks, media, and review history live locally on your device with full JSON backup export/import. Optionally enable live Cloud Sync (with 500 MB media storage) across desktop, CLI, iPhone, Duo, iPad, and Android via hosted [rem Premium](https://rem-sync.shettyh.fyi/premium) (30-day no-card free trial, $5/year on desktop/web or $4.99/year on iOS & Android) or your own free self-hosted Apache-2.0 [sync server](sync-server/README.md).
- **Calm, native design** — Quiet Paper aesthetics with native macOS chrome, light/dark/high-contrast themes, collapsible icon-rail sidebar with deck progress rings on desktop, native Apple semantic styling & Liquid Glass on iOS/iPadOS 18+, Material 3 adaptive layouts on Android 14+, and distraction-free review.

## Installation

### Desktop installers (Mac, Windows, Linux) — recommended

Pick your platform on the **[rem website](https://shettyh.github.io/rem/#install)** for a direct one-click download, or grab any package from [GitHub Releases](https://github.com/shettyh/rem/releases/latest):

| Platform | Desktop packages (includes bundled `rem` CLI) | Standalone CLI archives |
| --- | --- | --- |
| macOS | Apple Silicon and Intel `.dmg` (signed & notarized) | Apple Silicon and Intel `.tar.gz` |
| Windows | `.exe` installer and `.msi` | x86_64 `.zip` |
| Linux | `.AppImage`, `.deb`, and `.rpm` | x86_64 `.tar.gz` |

If you drag `rem.app` from the macOS `.dmg` manually, you can link the `rem` CLI onto your `PATH` in one click from **Settings → App & updates**.

### iPhone, iPhone Duo & iPad (App Store)

Download **rem** for iPhone, iPhone Duo, and iPad (iOS / iPadOS 18+) directly from the **[App Store](https://apps.apple.com/app/rem-spaced-repetition/id6837915213)**. Every local study feature is 100% free offline.

*(Developers who want to inspect or build the open-source SwiftUI app locally with Xcode can see [`ios/README.md`](ios/README.md).)*

### Android (Phones, Foldables & Tablets)

The native Kotlin & Jetpack Compose Android companion app (`com.shettyh.rem`, Android 14+ / API 34+, 64-bit `arm64-v8a` + `x86_64`) targets Google Play Store distribution (`.aab`) with 100% free offline study and optional Google Play Billing for Cloud Sync.

*(See [`android/README.md`](android/README.md) for local toolchain setup, JNI/Gradle build commands, and Play Console release instructions.)*

### Developer CLI installs (Homebrew & shell script)

**macOS (Homebrew):**

```sh
brew install --cask shettyh/tap/rem
```

This installs `/Applications/rem.app` (signed & notarized) and links the bundled `rem` CLI onto your `PATH`. In-app updates keep both the desktop app and the `rem` CLI in sync automatically.

**macOS and Linux (shell installer):**

```sh
curl -fsSL https://raw.githubusercontent.com/shettyh/rem/main/install.sh | sh
```

On macOS, this downloads the `.dmg`, installs `/Applications/rem.app`, and symlinks the bundled `rem` CLI into `~/.local/bin/rem`. On Linux, this installs the desktop AppImage as `rem-app` and the CLI as `rem` (AppImage requires FUSE: `sudo apt install libfuse2` on Debian/Ubuntu).

### Automatic updates

macOS `.app`, Windows `.exe` (NSIS), and Linux `.AppImage` builds automatically check GitHub Releases (`latest.json`) for signed updates, download them in the background, and prompt you in the sidebar and **Settings → App & updates** when ready to restart (`.msi`, `.deb`, and `.rpm` packages update by installing the newer release). You can toggle **Automatic updates** off in **Settings → App & updates** to check and install updates manually instead. On macOS, when the `rem` CLI is linked to `/Applications/rem.app` (via Homebrew or **Settings → App & updates**), updating the desktop app keeps the CLI in sync automatically.

### Agent skill

After installing the `rem` CLI, install the `rem-card-capture` skill for your local AI agents:

```sh
npx skills add shettyh/rem --skill rem-card-capture --global
```

The [Skills CLI](https://github.com/vercel-labs/skills) detects supported agents such as Claude Code, Codex, Cursor, and pi and installs the skill in their user-level directories. Omit `--global` to install it only in the current project.

### Code signing

macOS desktop releases (`.dmg`) and CLI archives are signed with an Apple Developer ID certificate and notarized with Apple. Windows installers and CLI binaries are currently unsigned (SmartScreen may prompt on first run).

## Getting started

1. Create a deck from the **Today** screen.
2. Add cards directly in the editor — or install the [`rem-card-capture` skill](#working-with-ai-agents-optional-skill--cli) so your AI agents can propose source-grounded drafts into **Drafts**.
3. Start a review (desktop, `rem study`, iPhone, iPhone Duo, iPad, or Android) and reveal each answer with <kbd>Space</kbd> or a tap.
4. Grade your recall with the on-screen controls or keyboard shortcuts (<kbd>1</kbd>–<kbd>4</kbd>).
5. Optionally configure JSON backups or Cloud sync from **Settings**.

## Data and sync

rem stores local data in SQLite through its native Rust layer (`rem-core`) across desktop, CLI, iOS/iPadOS, and Android. JSON backup files preserve decks, cards, scheduling state, and review history. Unapproved drafts stay strictly local and are excluded from backup and cloud sync.

Cloud sync is optional and local-first by default (`Local only` vs. `Cloud sync` in **Settings**). When enabled, mutations are recorded in a transactional SQLite outbox with per-domain hybrid logical clocks (HLCs) and synced incrementally across desktop, CLI (`rem sync`), iPhone, Duo, iPad, and Android without halting conflict dialogs — with Cloud Sync v1.1 real-time WebSocket pokes and fast gzipped compacted snapshot bootstrap for new or long-offline devices:

- **Hosted [rem Premium](https://rem-sync.shettyh.fyi/premium)** — sign in with Google or Apple (native Sign in with Apple on iOS, OAuth + PKCE on desktop/CLI/Android, tokens stored only in your OS Keychain / Android Keystore). Includes a one-time 30-day free trial with no card required, then $5/year (Polar on desktop/web) or $4.99/year (App Store on iOS / Google Play on Android).
- **Self-hosted (free, open source)** — deploy the Apache-2.0 [`sync-server/`](sync-server/README.md) (Cloudflare Workers + per-user SQLite Durable Objects + D1 + R2) on your own Cloudflare account and point `rem` at your server URL.

## Development

### Prerequisites

- [Node.js 22](https://nodejs.org)
- [Rust stable](https://www.rust-lang.org/tools/install)
- The [Tauri v2 platform prerequisites](https://v2.tauri.app/start/prerequisites/)

### Run locally

```sh
git clone https://github.com/shettyh/rem.git
cd rem
npm ci
npm run app:dev
```

Use `npm run app:dev`, not `npm run dev`. The latter starts only the internal Vite server consumed by the native webview.

### Useful commands

| Command | Purpose |
| --- | --- |
| `npm run app:dev` | Run the native app in development mode |
| `npm run app:build` | Build native installers for the current platform |
| `npm test` | Run unit and real-browser UI tests |
| `npm run typecheck` | Type-check the frontend |
| `npm run build` | Type-check and build the frontend webview |
| `cd src-tauri && cargo test` | Run Rust tests |
| `cd src-tauri && cargo run -p rem-cli -- --help` | Run the CLI from source |
| `cd sync-server && npm test` | Run Cloudflare Workers sync server tests |
| `bash tools/build-sync-wasm.sh` | Rebuild the `rem-sync-reduce` WASM bundle for `sync-server` (`--check` to verify) |
| `bash tools/build-ios-xcframework.sh --debug` | Build `RemCore.xcframework` & Swift UniFFI bindings for iOS |
| `bash tools/check-android-env.sh` | Verify local JDK 17+, Android SDK/NDK r27+, `cmake`, `ninja`, `cargo-ndk` & Rust targets |
| `bash tools/build-android-jni.sh --debug` | Build 16 KB-aligned 64-bit `librem_ffi.so` libraries & Kotlin UniFFI bindings for Android |

Browser tests require Playwright's Chromium binary:

```sh
npx playwright install chromium
```

## Releasing

Releases are gated by a Release Please pull request:

1. Give feature and fix pull requests [Conventional Commit](https://www.conventionalcommits.org/) titles and squash-merge them into `main` so each change produces one clean changelog entry.
2. Release Please opens or updates a `chore: release vX.Y.Z` pull request with the generated changelog and synchronized Node, Rust, Tauri, iOS, and Android (`android/version.properties`) versions.
3. Review that pull request and wait for CI to pass. Merge it when the accumulated changes are ready to ship.
4. The release workflow creates a draft GitHub Release, builds the macOS, Linux, and Windows installers and CLI archives, uploads the universal iOS & iPadOS build to TestFlight, and (once Android Play workflow & secrets are enabled per [`android/README.md`](android/README.md)) uploads the signed `.aab` to Google Play.
5. The workflow publishes the desktop release only after every desktop/CLI build succeeds (leaving it as a draft on failure so it cannot become `latest` accidentally) and updates the Homebrew tap Cask.

Do not edit versions or create release tags manually. `feat` commits produce minor releases, `fix` commits produce patch releases, and breaking changes produce major releases. The repository must allow GitHub Actions to create pull requests under **Settings → Actions → General → Workflow permissions**.

macOS release signing/notarization and iOS TestFlight uploads require repository secrets under **Settings → Secrets and variables → Actions**: `APPLE_CERTIFICATE` (base64-encoded Developer ID `.p12`), `APPLE_CERTIFICATE_PASSWORD`, `APPLE_SIGNING_IDENTITY`, `APPLE_API_KEY`, `APPLE_API_ISSUER`, and `APPLE_API_KEY_PRIVATE_KEY` (contents of `AuthKey_<KEY_ID>.p8`). iOS TestFlight uploads reuse the three `APPLE_API_*` secrets via Xcode Cloud Signing (no separate iOS `.p12` certificate needed).

## Architecture

rem keeps domain logic and infrastructure behind small interfaces so that product features do not depend directly on a database or scheduling implementation.

```text
src/
  app/         application entry point and routes
  domain/      card/deck models and FSRS step/optimizer helpers
  data/        Storage interface, native Tauri adapter, backup, updater, and Cloud sync client
  features/    decks, cards, drafts, review, settings, and statistics
  ui/          app shell, shared components, themes, and design tokens
src-tauri/     native shell, rem-core (SQLite + FSRS-7 + sync engine), rem-sync, rem-sync-reduce (native & WASM CRDT reducer), rem-ffi (UniFFI), and rem-cli
ios/           native universal SwiftUI iPhone, iPhone Duo & iPad app (plus RemWidgets & RemShareExtension) backed by RemCore.xcframework
android/       native Kotlin & Jetpack Compose Material 3 Android 14+ app (phones, foldables & tablets, Glance widgets, Share Target) backed by rem-ffi UniFFI bindings
sync-server/   open-source Cloudflare Workers + Durable Objects + D1 + R2 sync backend
skills/        installable AI agent skills (rem-card-capture)
site/          landing page and interactive Desktop + iPhone + Duo + iPad + Agent showcase
```

The desktop frontend uses React, TypeScript, and Vite inside a Tauri v2 native shell, the universal iPhone, iPhone Duo, and iPad app is built in native SwiftUI (`ios/`), and the Android 14+ app is built in native Kotlin & Jetpack Compose (`android/`). The shared Rust `rem-core` crate owns SQLite (including FTS5 search), FSRS-7 calculation and optimization, the transactional sync outbox, and the complete `StudySession` state machine used by desktop, `rem study` terminal UI, iOS/iPadOS, and Android (via UniFFI in `rem-ffi`); `rem-sync-reduce` provides the pure-Rust CRDT reducer shared natively and compiled to WASM for `sync-server` snapshot compaction; `rem-sync` owns HTTPS/WebSocket sync, snapshot bootstrap, asset upload/download, and OAuth/Keychain/Keystore sessions across all surfaces.

## Contributing

Issues and pull requests are welcome. For substantial changes, please open an issue first so the approach can be discussed before implementation.

Before submitting a pull request, run the same core checks used by CI:

```sh
npm test
npm run build
(
  cd src-tauri
  cargo fmt --all --check
  cargo clippy --workspace --all-targets -- -D warnings
  cargo test --workspace
)
```

## License

Licensed under the [Apache License 2.0](LICENSE).
