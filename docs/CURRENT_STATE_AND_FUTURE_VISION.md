# rem — Current State & Future Vision

_Last reviewed: 2026-12-02 · post-`v1.2.0` (iOS 18+ universal iPhone/iPad native design language, 4-tab + iPad Split View navigation, desktop native chrome, and automated UX/WebKit/XCUITest coverage)_

This document is the canonical product snapshot for post-1.0 planning.

## Product vision

rem turns deliberate study and useful work into durable human memory. It pairs adaptive FSRS-7
scheduling with a calm local-first interface and an optional, human-gated bridge from AI agents to
the study plan:

```text
agent or learner captures material
        ↓
(if agent) proposes ≤3 source-grounded recall prompts into local Drafts
        ↓
human tries, inspects, edits, accepts, or rejects each draft
        ↓
accepted or authored cards enter normal FSRS-7 scheduling
        ↓
human studies across desktop, iOS, or terminal
```

The product makes five things especially easy:

1. **Capture** a durable card from desktop, iOS, or terminal without interrupting flow.
2. **Turn agent work into learning opportunities** without silently scheduling generated content.
3. **Review** the right cards in a calm, fast session across desktop, iOS, and terminal.
4. **Understand and tune** the study plan without requiring scheduling expertise.
5. **Own and move the data** (including Anki `.apkg` decks and JSON backups) without depending on an
   account, hosted service, or model provider.

### Product principles

- **The human is the learner and approval authority.** Agents may formulate learning opportunities,
  but generated content stays a local draft until a human accepts it.
- **Local-first and user-owned.** SQLite is primary. Every local study feature works 100% offline
  for free; backup and sync remain inspectable and portable.
- **Correct model for the job.** FSRS-7 schedules reviews; an LLM does not.
- **Provider-neutral agent integration.** A versioned CLI is the public seam. rem does not require
  or embed an agent runtime or model provider.
- **One review implementation.** Desktop, iOS, and terminal adapters use the same Rust
  `StudySession` so scheduling, caps, learning steps, leeches, and concurrency behavior cannot drift.
- **Simple before clever.** Prefer calm Markdown primitives and dependable workflows over template
  scripting or speculative automation.
- **Stable seams.** Scheduling, persistence, sync transport, FFI, and agent-facing operations stay
  behind small intent-level interfaces.

## Current state (post-`v1.0.0`)

rem ships as a local-first spaced-repetition suite built around a shared Rust core (`rem-core`,
`rem-sync`, and `rem-sync-reduce`):

- **Desktop app:** Tauri v2 desktop application (macOS, Windows, Linux) with React, TypeScript, and
  Vite rendering the webview; Rust owns native persistence, scheduling, study sessions, `.apkg` /
  `.colpkg` OS file-open handoff, opt-in daily reminders, and cloud sync. The browser build is an
  internal webview/test adapter, not a supported browser product.
- **Terminal CLI:** Bundled and standalone `rem` CLI for agent/script capture, draft triage
  (`rem draft review`), `.apkg` import, cloud sync, and lightweight, scope-frozen terminal study
  (`rem study`).
- **iOS & iPadOS app:** Universal SwiftUI app (`ios/`, iOS 18.0+, `TARGETED_DEVICE_FAMILY: "1,2"`)
  for iPhone, foldable iPhone Duo, and iPad, backed by `rem-core` and `rem-sync` via UniFFI
  (`src-tauri/crates/rem-ffi` packaged as `RemCore.xcframework`), with companion WidgetKit
  (`RemWidgets`) and Share Sheet (`RemShareExtension`) targets.

### Agent-first capture and draft approval

- `rem deck list`, `rem card add`, `rem card search`, `rem draft add`, and `rem draft list` work
  while the desktop app is closed and emit stable versioned JSON (`version: 1`); `rem draft review`
  provides an interactive terminal triage TUI with `$EDITOR` handoff.
- Card and draft batches validate atomically, resolve deck IDs or exact names, normalize tags,
  support `--dry-run`, and return retry-safe exact-duplicate outcomes.
- Agent proposals live in a separate local `CardDraft` table with rationale, source locators,
  producer, timestamps, and optimistic revision — excluded from counts, stats, backups, and sync.
- Desktop **Drafts** and `rem draft review` are front-first: try the prompt, reveal answer and
  provenance, edit if needed, then accept or reject. Acceptance creates a normal card while
  retaining `rationale`, `sources`, and `proposed_by` across Desktop, iOS, TUI, backup, and sync.
- The installable `rem-card-capture` skill caps batches at ≤3 durable cards, treats zero as valid,
  and dry-runs before writing. Trusted scripts can use `rem card add` directly when explicit.

### Card editing and assets

- Desktop TipTap WYSIWYG-Markdown editor and iOS paper-canvas Write/Preview editor; clean Markdown
  remains the stored source of truth.
- Supports headings, emphasis, lists, tables, links, syntax-highlighted code, Japanese
  `{base|reading}` furigana, `{{cN::answer::hint}}` cloze deletions, and LaTeX math (`$...$`,
  `$$...$$`, `\(...\)`, `\[...\]` via local KaTeX on desktop and native SwiftUI math on iOS).
- Content-addressed (`asset:<sha256>`) images, GIFs, and audio clips (`[Audio: label](asset:<hash>)`)
  with inline playback, pinch/click lightbox zoom, backup round-trip, and R2 cloud sync.
- Markdown-native **Image Occlusion** (```` ```rem-occlusion ```` blocks with normalized `0..1`
  rectangle/ellipse masks, *Hide All* and *Hide One* modes, multi-mask grouping, and spoiler-safe
  lightbox zoom) authored via a custom SVG editor on desktop and native SwiftUI sheet on iOS.

### Decks, study, and insights

- Nested `Parent::Child` (`::`) deck hierarchies with collapsible trees, rolled-up counts, and
  ancestor-inclusive study and stats on Desktop and iOS.
- Cloze and Image Occlusion sibling groups (`sibling_group_id`, `cloze_index`) with persisted
  `DeckSettings.bury_related` across sessions/days and automatic restoration on undo.
- FSRS-7 calculation, per-deck weight optimization, and unified stats (`compute_stats`,
  `compute_today_summary`) live in `rem-core`.
- Shared Rust `StudySession` drives Desktop review, iOS `ReviewScreen`, and `rem study` TUI with
  atomic Undo, mid-session Suspend, learning/relearning steps, daily limits, Custom Study modes
  (`study-ahead`, `increase-new`, `review-forgotten`, `preview-new`), leech handling, optional
  answer timer (`show_timer`), and optimistic stale-card detection.
- Trigger-maintained SQLite FTS5 search (`cards_fts`) with furigana stripping and space-less CJK
  matching alongside `unicode61` (plus `LIKE` fallback for code punctuation) powers Desktop `⌘K`,
  the dedicated iOS Search tab (with inline match highlighting), and `rem card search`. Desktop
  typography pairs bundled `Instrument Serif` / `Space Mono` with clean non-Latin/CJK system font
  fallbacks.
- `StatsDto` exposes the `upcoming_7d` due-load forecast across `rem-core`, `rem-ffi`, Desktop, and
  iOS `StatsView`.

### iOS & iPadOS app (`ios/`)

- Universal SwiftUI app (`TARGETED_DEVICE_FAMILY: "1,2"`, iOS 18.0+, supporting all four iPad
  orientations for Split View / Stage Manager and foldable poses) built with pure native Apple
  semantic colors, materials, and iOS 26+ Liquid Glass chrome (Light/Dark/High-Contrast/Elevated
  sheets + Quiet Paper brand accent and grade tints).
- Unified 4-tab root shell (`Today`, `Decks`, `Stats` with 7D/30D/90D charts + 7-day forecast,
  `Search`) with `Settings` presented in a native form-sized modal sheet (`toolbar` gear / `⌘,`),
  plus two-column `NavigationSplitView` master-detail deck browsing inside `Decks` on iPad regular
  widths and single-column `NavigationStack` on compact widths without dropping active review or
  capture state across size-class transitions.
- Reading-measure caps on wide canvases (`ReviewScreen`, `TodayView`, `SearchView`), Dynamic Type
  scaling, live container-bound geometry for `ImageOcclusionView`, `ImageLightboxView`, and
  `QuickCaptureSheet`, and hardware keyboard shortcuts (`Space`, `1`–`4`, `⌘Z`, `S`, `⌘N`, `⌘K`,
  `⌘1`–`⌘4`, `⌘F`, `⌘R`, `⌘,`).
- Toolbar `+` Quick Capture, full-screen review, local daily reminders, JSON backup import/export,
  direct `.apkg` / `.colpkg` OS file handoff (`CFBundleDocumentTypes` /
  `UTImportedTypeDeclarations` + `.onOpenURL`), native Sign in with Apple, Google OAuth, and
  StoreKit 2 `rem Premium` subscriptions.
- Shared App Group SQLite container (`group.com.shettyh.rem`) with safe WAL checkpoint migration,
  powering **WidgetKit** Home Screen and Lock Screen due-count / streak widgets (`RemWidgets`,
  `com.shettyh.rem.widgets`) and the system **Share Sheet** capture extension (`RemShareExtension`,
  `com.shettyh.rem.share`) for saving selected text, URLs, or images from Safari, PDFs, or Notes.

### Data, backup, sync, billing, and delivery

- SQLite schema v6 via `rem-core` across Desktop, CLI, and iOS; React talks through a narrow
  TypeScript `Storage` seam (backed by an in-memory double in browser tests).
- Pure-Rust Anki `.apkg` / `.colpkg` importer (`anki2`, `anki21`, zstd `anki21b`) converts HTML to
  Markdown while preserving nested `::` decks, cloze/reversed cards, built-in Image Occlusion and
  Image Occlusion Enhanced notes, LaTeX math, media assets, and FSRS-7 `revlog` replay.
- Optional Cloud Sync (`rem-sync` ↔ Apache-2.0 Cloudflare Workers + SQLite `UserSyncDO` + D1 + R2
  in `sync-server/`) with per-domain HLCs, gzip wire payloads, push-time outbox coalescing, shared
  Rust/WASM snapshot compaction (`rem-sync-reduce` → `/v1/bootstrap`), grace-period R2 orphan asset
  GC, and Hibernatable WebSocket pokes (`GET /v1/sync/ws`).
- Hosted `rem Premium` supports a 30-day no-card trial, Polar checkout/webhooks on Desktop/Web
  (`$5/year`), and Apple StoreKit 2 + ASN v2 webhooks on iOS (`$4.99/year`), alongside free
  self-hosting.
- Release Please automates versioning across Desktop (`.dmg`, `.exe`/`.msi`, `.AppImage`/`.deb`/`.rpm`
  with signed Tauri auto-updates, Homebrew cask, and bundled `rem` CLI) and cloud-signed iOS
  TestFlight uploads.

## Known gaps and current limitations

| Area | Current limitation |
|---|---|
| Deck onboarding & URL import | OS `.apkg` / `.colpkg` handoff is implemented on Desktop and iOS, but there is no built-in curated starter deck catalog or direct HTTPS URL import yet for cold-start users. |
| UI localization | CJK/furigana search and non-Latin font fallbacks are implemented, but Desktop (`src/`) and iOS (`ios/`) UI chrome strings are still English-only. |
| Android companion | No Android app yet for Windows/Linux desktop users or Android mobile learners. |
| Manual signing & portal provisioning | Windows installers and CLI binaries still lack an Authenticode signature; Apple Developer Portal provisioning must register App Group `group.com.shettyh.rem` and extension App IDs (`com.shettyh.rem.widgets`, `com.shettyh.rem.share`) before shipping the updated TestFlight/App Store build. |
| Drafts & Anki Wave 2 | Pending drafts stay device-local without rejection-reason analytics; duplicate detection is exact rather than semantic; optional `.apkg` export and type-in-the-answer mode remain unbuilt. |

## Strategic positioning & engineering realities

### 1. Positioning: calm local-first study + frictionless Anki migration + optional agent capture

- **Broad learner appeal with sharp wedges:** `rem` serves medicine, languages, exams, research, and
  software engineering. On Apple devices, offering 100% free offline study with `.apkg` import,
  Image Occlusion, LaTeX, and FSRS-7 against $24.99 AnkiMobile is a major adoption wedge; on
  desktop and terminal, `rem` CLI + `rem-card-capture` owns the AI-agent-to-human-memory workflow.
- **Practical Anki parity without template bloat:** Supporting `.apkg` import, nested decks, cloze,
  Image Occlusion, math, and audio captures what learners actually need while rejecting arbitrary
  Anki HTML/CSS/JS templates so cards render calmly and identically everywhere.

### 2. Solo-maintainer surface discipline

`rem` already maintains five production surfaces (Desktop, CLI/TUI, iOS, `sync-server`, `site`) and
two billing providers (Polar + StoreKit 2).

- **Prioritize zero-infra multipliers first:** With universal **iPad + iPhone Duo** support, iOS
  Widgets & Share Sheet, and OS `.apkg` handoff now implemented, a static open-license starter-deck
  catalog and URL import are the next zero-infra multipliers that compound the existing apps
  without adding new backend services or billing stacks.
- **Gate permanent new surfaces on real pull:** Every cross-cutting feature multiplies across UI
  surfaces and FFI. Adding Android (a 3rd full UI codebase and potentially a 3rd billing stack)
  should wait until post-1.0 retention and inbound Windows/Linux demand justify the ongoing tax.
- **`rem study` feature freeze:** Desktop and iOS are the primary rich study surfaces; `rem study`
  remains frozen at lightweight text/Markdown terminal review (graceful placeholders for visual/audio
  cards). Non-study CLI commands (`deck`, `card`, `draft`, `import`, `sync`) remain first-class.

### 3. Deck sharing & AnkiWeb legal boundaries

- **No AnkiWeb scraping or proxying:** AnkiWeb has no public API, prohibits automated/third-party
  access in its Terms of Service (AnkiMobile sales fund AnkiWeb hosting), and Apple App Review
  rejects unauthorized third-party scraping. Furthermore, while `.apkg` is an unencumbered container
  format, shared deck *content* copyright belongs to individual authors (and frequently includes
  restricted third-party textbook/exam media).
- **No unmoderated UGC store on `sync-server`:** Hosting arbitrary public user-uploaded decks on R2
  creates DMCA/copyright takedown liability, R2 bandwidth abuse risk, and mandatory App Store UGC
  moderation/reporting overhead.
- **Clean alternative:** Pair OS-level `.apkg` file associations + URL import (so users can legally
  download any deck in Safari/browser and tap *Open in rem*) with a static, GitHub-hosted catalog of
  explicitly open-licensed (`CC0`, `CC-BY`, `CC-BY-SA`, `MIT`) starter decks carrying clear author
  attribution.

### 4. Incremental maintainability & test hygiene

- **Gravity-well files to split when touched:** `src/ui/styles.css`,
  `src/features/settings/SettingsPage.tsx`, `src-tauri/crates/rem-core/src/sync_store.rs`,
  `src-tauri/crates/rem-ffi/src/lib.rs`, `ios/RemApp/Features/Settings/SettingsView.swift`, and
  `ios/RemApp/App/AppState.swift`.
- **Remaining boundary test thin spots:** Add direct coverage around `src-tauri/src/sync.rs` command
  glue and `ios/` XCUITest UI flows (e.g., adaptive layout / review / import journeys) as those
  areas evolve.

## Future direction

### Recently completed — Phases 1 & 2

- **Phase 1 (OS `.apkg` Handoff, CJK Search & Post-1.0 Polish):** Implemented OS-level `.apkg` /
  `.colpkg` file associations on Desktop (`tauri.conf.json`) and iOS (`Info.plist` + `.onOpenURL`),
  CJK/furigana-aware FTS search in `rem-core`, non-Latin/CJK font fallback stacks in `src/ui/`,
  opt-in native daily reminders on Desktop, and `upcoming_7d` forecast in `rem-ffi` `StatsDto` and
  iOS `StatsView`. *(Remaining manual item: Windows Authenticode signing when release volume
  justifies certificate cost.)*
- **Phase 2 (Native iPad, iPhone Duo, WidgetKit & Share Sheet):** Implemented universal iPhone +
  iPhone Duo + iPad layout (`TARGETED_DEVICE_FAMILY: "1,2"`, iOS 18.0+, unified 4-tab shell +
  iPad `NavigationSplitView` deck browser, native Apple semantic colors & Liquid Glass chrome,
  size-class continuity, all four iPad orientations, reading-measure caps, live-bounds occlusion /
  lightbox geometry, hardware keyboard shortcuts), App Group SQLite migration
  (`group.com.shettyh.rem`), WidgetKit Home/Lock Screen widgets (`RemWidgets`), and the system Share
  Sheet capture extension (`RemShareExtension`). *(Remaining manual item: register App Group
  `group.com.shettyh.rem` and extension bundle IDs `com.shettyh.rem.widgets` /
  `com.shettyh.rem.share` in Apple Developer Portal before the next TestFlight/App Store release.)*

### Phase 3 — Curated Starter Decks & Stateless Sharing

1. **Curated open-license Starter Decks:** Add a lightweight *Browse Starter Decks* sheet (especially
   helpful on first run) backed by a static JSON manifest and `.apkg` bundles hosted on GitHub
   Releases / Pages — zero `sync-server` database or UGC moderation overhead. Include 15–25
   explicitly open-licensed (`CC0`, `CC-BY`, `CC-BY-SA`, `MIT`) decks with visible license and
   attribution across CS/systems, CC-BY anatomy/science (`rem-occlusion`), JMdict/KANJIDIC language
   decks (furigana), and LaTeX math, accepting community additions via license-reviewed GitHub PRs.
2. **Import from URL & native deck file sharing:** Allow importing a `.apkg` or `.rem` JSON backup
   from a direct HTTPS URL (and sharing exported decks via native share sheets) without hosting
   unmoderated user uploads.

**Outcome:** Cold-start learners can try rich FSRS-7 cards in 10 seconds or share decks via URLs/files
with zero legal or infrastructure risk.

### Phase 4 — UI Localization (Desktop & iOS)

1. **Desktop & iOS UI localization:** Adopt Xcode String Catalogs (`Localizable.xcstrings`) in
   `ios/` and lightweight React i18n (`Intl.PluralRules` / `Intl.DateTimeFormat`) in `src/`, plus
   localized App Store listings, starting with high-adoption LTR spaced-repetition locales
   (Japanese, German, Spanish, Brazilian Portuguese, Simplified Chinese, Korean). Audit CSS logical
   properties before considering RTL locales.
2. **English-frozen CLI & agent seams:** Keep `rem` CLI commands, `--output json` payloads,
   `rem-card-capture`, `rem study`, and `sync-server` API responses strictly English.

**Outcome:** Global accessibility on consumer study surfaces without fragmenting developer/agent
contracts.

### Phase 5 — Demand-Gated Study & Local Intelligence Extensions

Only pursue when sustained user feedback justifies the complexity:

1. **Anki Wave 2 follow-ups:** Optional `.apkg` export for round-trip portability and opt-in
   type-in-the-answer mode for spelling/language drills.
2. **Draft feedback & local semantic intelligence:** Optional draft rejection reasons / edit-rate
   summaries, rebuildable local embeddings for semantic duplicate suggestions and related-card
   discovery, and an optional local `CardGenerator` boundary feeding the human-approved Drafts inbox.

**Outcome:** Deeper recall modes and local semantic assistance without weakening human authority.

### Phase 6 — Android Companion (Demand-Gated Platform Expansion)

1. **Validate pull first:** Measure concrete demand from Windows/Linux desktop users and Android
   learners before committing to a 6th codebase (recognizing AnkiDroid is already free offline on
   Android, so `rem` competes on calm UX and Desktop/CLI/Agent Cloud Sync).
2. **Native Kotlin + Jetpack Compose over `rem-ffi`:** Generate Kotlin UniFFI bindings from
   `rem-ffi` (`aarch64-linux-android` / `x86_64-linux-android`, reusing bundled `rusqlite` and
   `rustls` in `rem-core` / `rem-sync`) paired with a native Jetpack Compose Quiet Paper UI rather
   than stretching the desktop-first Tauri/React webview onto phones.
3. **Staged distribution & billing:** Consider launching via signed GitHub Releases APK / Obtainium
   (reusing existing Polar web checkout + OAuth PKCE) before adding Google Play Billing + Real-Time
   Developer Notifications as a third billing state machine in `sync-server`.

**Outcome:** Full mobile parity for Windows/Linux/Android users when justified, built on the shared
Rust core without compromising native feel.

## Explicit non-goals

- Using an LLM as the scheduler, or automatically accepting/scheduling agent-generated content.
- Treating proposal count as a success metric; zero good proposals remains valid.
- Bundling an agent runtime or model provider before the public CLI proves insufficient.
- Supporting the browser build as a standalone product.
- Supporting arbitrary Anki HTML/CSS/JS card templates or add-on scripting.
- Scraping, proxying, or mirroring AnkiWeb shared decks, or running an unmoderated user-uploaded
  public deck store on `sync-server`.
- Localizing the `rem` CLI, `--output json` schemas, `rem-card-capture` skill, or `rem study` TUI
  away from English.
- Expanding `rem study` beyond lightweight text/Markdown terminal review.
- Shipping a mobile WebView wrapper for Android in place of a native client over `rem-ffi`.

## Planning rule

Each future slice should have one user-visible outcome, a small design/spec, tests at the agreed
public seams, and an explicit release or validation step. Update this document when a phase
materially changes.
