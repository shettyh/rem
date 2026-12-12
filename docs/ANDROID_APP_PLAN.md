# rem Android Companion — Detailed Engineering & Product Plan

_Branch: `feat/android-app` · Worktree: `.worktrees/feat-android-app` · Base: `main` (`24c22a2`)_

## 1. Objective & Product Principles

Build a first-class, native **Android** companion app for `rem` (phones, foldables, and tablets) that reaches functional and aesthetic parity with the universal iOS/iPadOS app (`ios/`) while sharing 100% of the Rust domain, scheduling, storage, import, and sync logic via UniFFI (`src-tauri/crates/rem-ffi`).

### Core principles (aligned with `docs/CURRENT_STATE_AND_FUTURE_VISION.md`)
- **One review & data core:** All FSRS-7 scheduling, SQLite v10 persistence (`CURRENT_SCHEMA_VERSION = 10`), FTS5 search, `.apkg`/`.colpkg` import, JSON backup, and Cloud Sync execute inside `rem-core` and `rem-sync` via `rem-ffi`. Zero duplicated business logic in Kotlin.
- **Native Kotlin + Jetpack Compose (Quiet Paper + Material 3):** Never ship a WebView/Tauri-mobile shell. Use idiomatic Compose, Material 3 adaptive navigation, Android Keystore, Chrome Custom Tabs, Storage Access Framework, and Jetpack Glance widgets.
- **Offline-first & free locally:** Every study, capture, rich-media, and `.apkg` import feature works 100% offline with no account.
- **Play Store & Google Play Billing from day 1:** Keep a single, clean Google Play distribution path (`com.shettyh.rem`, signed `.aab`, no flavor split) with native Google Play Billing Library v7 + `sync-server` verification & Real-Time Developer Notifications (RTDN), while honoring existing cross-platform entitlements (30-day no-card trial, Polar, Apple StoreKit 2, and free self-hosting) automatically via `fetch_account`. *(Note: This explicitly supersedes Phase 6 item 3 of `docs/CURRENT_STATE_AND_FUTURE_VISION.md`, which previously suggested starting with a GitHub Releases APK + Polar checkout before Play Billing; `CURRENT_STATE_AND_FUTURE_VISION.md` will be updated in Phase 7.4.)*
- **Surgical repo changes:** Keep changes to Rust crates and `sync-server` minimal, well-tested, and strictly cross-platform.

### Explicit non-goals
- No Tauri mobile or WebView card renderer.
- No arbitrary Anki HTML/CSS/JS template execution.
- No separate mobile sync protocol or duplicated FSRS scheduler.
- No unmoderated public deck marketplace.

---

## 2. Verified Codebase Audit & Android-Specific Technical Findings

An inspection of `src-tauri/crates/`, `src-tauri/Cargo.lock`, `ios/`, `sync-server/`, `.github/workflows/`, and `release-please-config.json` surfaced seven concrete constraints that shape this plan:

1. **`rem-ffi` is already 95% ready for Kotlin:**
   - `src-tauri/crates/rem-ffi/Cargo.toml` already builds `crate-type = ["staticlib", "cdylib", "rlib"]` using `uniffi = "0.33"`, depends on `rem-sync` with `default-features = false` (excluding desktop `keyring` and `tungstenite`), and `src-tauri/crates/uniffi-bindgen/src/main.rs` delegates directly to `uniffi::uniffi_bindgen_main()`. Generating Kotlin bindings only requires passing `--language kotlin`.
   - `RemClient` and `RemStudySession` already export the core domain surface: Today summary, Deck CRUD & FSRS optimization, Card CRUD/cloze/search, Assets, Study & Custom Study sessions, Stats (`upcoming_7d`), Backup JSON, streaming `.apkg` preview/import by path (`preview_apkg_path`, `import_apkg_path`), OAuth PKCE (`begin_oauth`, `finish_oauth`), Sync (`sync_status`, `sync_now`, `prepare_poke_auth`), Account/Trial, and `FfiCredentialStore`.
   - Small `rem-ffi` additions needed for Android: rename `IOS_OAUTH_REDIRECT_URI` -> `MOBILE_OAUTH_REDIRECT_URI`, add Android `rustls-platform-verifier` JNI init, add `verify_google_purchase` (Phase 5), and expose `connect_dev_token` + `AuthProvidersDto.dev_token` (enabling both self-hosted `DEV_AUTH_TOKEN` setups and local emulator sync E2E).
2. **OAuth redirect URI works with zero `sync-server` changes:**
   - `sync-server/src/oauth.ts` (`isAllowedClientRedirectUri`) already whitelists `rem://auth/callback`, matching `rem-ffi`.
3. **Critical Rust TLS finding (`reqwest 0.13.5` + `rustls-platform-verifier 0.7.0` + `jni 0.22`):**
   - `src-tauri/Cargo.lock` pulls `rustls-platform-verifier 0.7.0` (which depends on **`jni 0.22.4`**, API-incompatible with `jni 0.21`) and `rustls-platform-verifier-android 0.1.1`.
   - **`rustls:rustls-platform-verifier` is not published on Maven Central or Google Maven.** The AAR is bundled inside Cargo's registry cache (`rustls-platform-verifier-android`'s `maven/` directory) and must be located via `cargo metadata --manifest-path ../src-tauri/Cargo.toml --format-version 1` and registered centrally in **`android/settings.gradle.kts`** inside `dependencyResolutionManagement.repositories` (keeping `RepositoriesMode.FAIL_ON_PROJECT_REPOS`, ensuring `:app` resolves the transitive AAR cleanly, and staying outside `android/**/build/` so `./gradlew clean` never deletes it).
   - **Locked decision (Option A):** Add `[target.'cfg(target_os = "android")'.dependencies]` for `rustls-platform-verifier = "0.7"` and `jni = "0.22"` in `src-tauri/crates/rem-ffi/Cargo.toml`, expose a JNI initializer calling `rustls_platform_verifier::android::init_hosted`, and invoke `System.loadLibrary("rem_ffi")` + `AndroidTlsInit.init(applicationContext)` once inside a thread-safe `Once` initializer in `NativeRemEngine` (lazy on `Dispatchers.IO`, never unconditionally inside `RemApplication.onCreate()`, so host-JVM Robolectric tests with `TestRemApplication` never crash with `UnsatisfiedLinkError` and SQLite open never blocks main-thread cold start).
4. **Native library cross-compilation, JNA 5.17+, 16 KB ELF alignment & R8 rules:**
   - `rem-core` bundles SQLite (`rusqlite` `bundled`), and `rem-sync` uses `aws-lc-rs` / `aws-lc-sys 0.44.0`, which requires **`cmake`** and **`ninja`** alongside `cargo-ndk` + Android NDK r27+.
   - Google Play mandates **16 KB ELF page alignment** for all 64-bit native libraries on Android 15+ devices. Both `librem_ffi.so` (linked with `-C link-arg=-Wl,-z,max-page-size=16384`) **and** JNA's bundled `libjnidispatch.so` must be 16 KB-aligned — therefore we must pin **`net.java.dev.jna:jna:5.17.0@aar` (or newer)**, configure `ndk.abiFilters` (`arm64-v8a`, `x86_64`) to strip unused ABIs from `jna@aar`, and assert 16 KB `LOAD` alignment on **every** `.so` extracted from the final APK/AAB.
   - Release builds with R8 (`isMinifyEnabled = true`) require explicit ProGuard/R8 keep rules (`consumer-rules.pro` / `proguard-rules.pro`) for `com.sun.jna.**`, `* implements com.sun.jna.**`, `uniffi.rem_ffi.**` (including `FfiCredentialStore` callback bridges), and `org.rustls.platformverifier.**`.
5. **Single-process storage & Android Auto Backup safety:**
   - Unlike iOS (which required an App Group container `group.com.shettyh.rem` and cross-process migration for `RemWidgets` and `RemShareExtension`), Android App Widgets (Glance) and Share Target (`ShareCaptureActivity`) run in the **same app process and sandbox** (`context.filesDir/rem/rem.sqlite`) sharing a single `RemEngine` singleton in `RemApplication`.
   - However, both the `rem` SQLite directory (`domain="file" path="rem"`, containing active SQLite WAL + `sync_meta.device_id`) and encrypted credential storage (`domain="file" path="datastore"`, plus `domain="sharedpref"` if Tink is used) **must be excluded** using exact non-glob paths in **both** `<cloud-backup>` and `<device-transfer>` inside `data_extraction_rules.xml` (and `backup_rules.xml`) so WAL files are never backed up mid-write and `sync_meta.device_id` is never duplicated onto a second device.
6. **Full `sync-server` integration required for `'google_play'` paid provider:**
   - `sync-server` currently hardcodes `'apple'` and `'polar'` across `entitlements.ts` (`isPaidProvider`, `makeEntitlementInfo`, `handleStartTrial`), `appleBilling.ts`, `polar.ts` (cross-provider guards), `oauth.ts` (`trial_claims` backfill + account deletion), `maintenance.ts` (`billing_events` purge), `cloudPage.ts`, Desktop `SettingsPage.tsx`, and iOS `SettingsView.swift`. Adding Google Play Billing cleanly requires updating all of these plus a new D1 migration `sync-server/migrations/0010_google_play_billing.sql`.
7. **Local developer toolchain note:**
   - The current dev machine does not yet have `ANDROID_HOME`, Android NDK, `cmake`/`ninja` (if missing), `cargo-ndk`, or Rust Android targets (`aarch64-linux-android`, `x86_64-linux-android`) installed. Phase 0 installs and verifies them via `tools/check-android-env.sh`.

---

## 3. Target Architecture & Repository Layout

### Android platform targets & stack
| Concern | Choice | Rationale |
|---|---|---|
| Language & UI | Kotlin 2.1+ & Jetpack Compose (BOM) + Material 3 | Native performance, adaptive layouts, first-class Compose testing |
| SDK versions | `minSdk = 34` (Android 14+), `targetSdk = 35`, `compileSdk = 35` | Modern Android baseline (matching iOS 18+): pure 64-bit, predictive back, native Photo Picker, modern Keystore/Edge-to-Edge/Notifications, zero legacy compat shims |
| Application ID | `com.shettyh.rem` (debug: `com.shettyh.rem.debug`) | Matches iOS bundle ID; allows debug + release side-by-side install |
| ABIs | `arm64-v8a` (prod devices), `x86_64` (emulators/ChromeOS) | Pure 64-bit on Android 14+ (no 32-bit `armeabi-v7a` build/size tax); enforced via `ndk.abiFilters` |
| FFI bridge | UniFFI 0.33 Kotlin bindings + `net.java.dev.jna:jna:5.17.0@aar` (or newer) | Generated via existing `uniffi-bindgen`; 5.17.0+ guarantees 16 KB-aligned `libjnidispatch.so` |
| TLS | `rustls-platform-verifier 0.7` + `jni 0.22` + bundled local Maven AAR | Native Android system trust store supporting both hosted Cloud Sync and self-hosted private CAs |
| Concurrency | Kotlin Coroutines + `StateFlow` (`Dispatchers.IO` for all `RemClient` calls) | `RemClient` uses blocking SQLite & `reqwest`; IO dispatcher keeps UI jank-free |
| Credential storage | Android Keystore (`AES-256-GCM` via Google Tink or direct `KeyStore` Cipher) + DataStore | Implements `FfiCredentialStore` without deprecated `EncryptedSharedPreferences` |
| Images & GIFs | Coil 3 (`coil-compose`, `coil-gif`) with custom `RemAssetFetcher` calling `getAsset(hash)` | Memory/disk caching, animated GIF support, zero temp file leaks |
| Audio playback | AndroidX Media3 (`media3-exoplayer`) via LRU asset file cache | Reliable MP3/OGG/M4A/WAV playback with deterministic player release on card change/dismiss |
| LaTeX math | Native Apache-2.0 Compose renderer ported from `ios/RemApp/Markdown/ClozeAndMathRenderer.swift` | 100% offline, Apache-2.0 license-clean (avoids unmaintained GPLv2+CE `JLaTeXMath`), exact iOS parity, `InlineTextContent` support for inline math |
| WebSocket pokes | OkHttp 4 `WebSocket` gated by `ProcessLifecycleOwner` | Foreground-only, header-only auth, exact parity with `SyncPokeClient.swift` |
| OAuth | AndroidX Browser (`CustomTabsIntent`) + dedicated `OAuthRedirectActivity` | Secure system browser cookies, PKCE flow via `rem://auth/callback`, clean dismissal handling |
| Widgets | Jetpack Glance (`glance-appwidget`) + midnight `AlarmManager.setWindow` / `calendarDay` staleness | Compose-style declarative widgets sharing the same `RemEngine` singleton |
| Reminders | Permissionless inexact `AlarmManager.setWindow` (15-min window) / `WorkManager` | Zero exact-alarm permission friction or Play Store `USE_EXACT_ALARM` policy risk on Android 14+ |
| Billing & Distribution | Google Play Billing Library v7 + Play Console `.aab` | Single clean Play Store build (no flavor split); honors cross-platform Polar/Apple/trial entitlements via `sync-server` |

### Directory structure
```text
rem/
├── android/
│   ├── build.gradle.kts
│   ├── settings.gradle.kts                 # Registers Cargo-resolved rustls-platform-verifier-android maven repo under dependencyResolutionManagement
│   ├── gradle.properties
│   ├── version.properties                  # Managed by Release Please ("type": "generic" markers)
│   ├── gradle/
│   │   ├── libs.versions.toml              # Centralized dependency catalog (jna >= 5.17.0, etc.)
│   │   └── wrapper/
│   ├── core-ffi/                           # Thin Android library wrapping UniFFI + Rust .so + TLS AAR
│   │   ├── build.gradle.kts                # Declares rustls:rustls-platform-verifier + jna@aar dependencies
│   │   ├── consumer-rules.pro              # R8 keep rules for JNA, uniffi.rem_ffi.**, rustls verifier
│   │   └── src/
│   │       ├── main/
│   │       │   ├── generated/uniffi/rem_ffi/rem_ffi.kt   # Gitignored, generated by script
│   │       │   ├── jniLibs/{arm64-v8a,x86_64}/librem_ffi.so # Gitignored
│   │       │   └── kotlin/com/shettyh/rem/ffi/
│   │       │       ├── RemEngine.kt        # Interface + NativeRemEngine (lazy IO Mutex, Once JNI/TLS init)
│   │       │       ├── AndroidTlsInit.kt   # JNI bootstrap for rustls-platform-verifier (Option A)
│   │       │       └── AndroidCredentialStore.kt # Keystore-backed FfiCredentialStore + PKCE state store
│   │       └── test/                       # JVM unit tests / FakeRemEngine for UI tests
│   └── app/
│       ├── build.gradle.kts                # minSdk 34, targetSdk 35, abiFilters, R8 minify in release
│       ├── proguard-rules.pro              # App-level R8 rules
│       └── src/
│           ├── debug/res/xml/network_security_config.xml # Main rules + debug-only cleartext for 127.0.0.1/localhost E2E
│           ├── main/
│           │   ├── AndroidManifest.xml
│           │   ├── res/
│           │   │   ├── xml/network_security_config.xml   # System-only CAs for rem-sync.shettyh.fyi; system+user CAs for self-hosted
│           │   │   ├── xml/backup_rules.xml              # Non-glob excludes: rem, datastore (+ Tink prefs if used)
│           │   │   ├── xml/data_extraction_rules.xml     # Same non-glob excludes in both <cloud-backup> & <device-transfer>
│           │   │   └── ...                               # Adaptive icon (opaque bg + transparent fg + mono), themes, widget metadata
│           │   └── kotlin/com/shettyh/rem/
│           │       ├── RemApplication.kt   # Overridable RemEngine provider (no eager JNI load in onCreate for Robolectric)
│           │       ├── MainActivity.kt     # Edge-to-edge singleTop host, intent/deep-link/.apkg router
│           │       ├── ui/
│           │       │   ├── theme/          # Quiet Paper tokens (RemColors, RemTypography, RemTheme)
│           │       │   ├── navigation/     # Adaptive 4-tab shell + ListDetailPaneScaffold + shortcuts
│           │       │   └── components/     # Toasts, empty states, deck icons, confirmation dialogs
│           │       ├── markdown/           # Block/inline parser, Cloze, Furigana, Native Math, Audio, Occlusion, Lightbox
│           │       ├── features/
│           │       │   ├── onboarding/     # FirstRunScreen
│           │       │   ├── today/          # TodayScreen + TodayViewModel
│           │       │   ├── decks/          # DecksScreen, DeckDetailScreen, DeckTree, Options, CustomStudy, Import
│           │       │   ├── review/         # ReviewScreen, ReviewViewModel, ProvenanceSheet, ReviewMenuSheet
│           │       │   ├── capture/        # QuickCaptureScreen/Sheet, EditorToolbar, OcclusionEditor
│           │       │   ├── search/         # SearchScreen, Highlighting, Deck+Card matching, Tag filters
│           │       │   ├── stats/          # StatsScreen, 7D/30D/90D + Grade Dist + By-Deck + 7-day forecast charts
│           │       │   └── settings/       # SettingsScreen, Auth/OAuth, Sync, Backup, Reminders, Paywall
│           │       ├── billing/            # GooglePlayBillingManager (Play Billing Library v7)
│           │       ├── sync/               # SyncController, SyncPokeClient (OkHttp WS), OAuthManager, OAuthRedirectActivity
│           │       ├── share/              # ShareCaptureActivity (interactive ACTION_SEND capture sheet)
│           │       ├── widget/             # GlanceDueWidget, GlanceWidgetUpdater, MidnightRolloverReceiver
│           │       └── reminders/          # DailyReminderScheduler (setWindow) + NotificationReceiver (goAsync)
│           ├── test/                       # Fast JVM + Robolectric (TestRemApplication + FakeRemEngine) / Roborazzi tests
│           └── androidTest/                # Instrumented + Emulator E2E & screenshot tests
├── sync-server/
│   ├── migrations/
│   │   └── 0010_google_play_billing.sql    # Unique Google purchase token index + revoked_google_purchases
│   └── src/
│       └── googleBilling.ts                # /v1/billing/google/verify + /v1/webhooks/google-rtdn
├── tools/
│   ├── build-android-jni.sh                # cargo-ndk build + uniffi-bindgen --language kotlin + 16KB ELF check
│   └── check-android-env.sh                # Verifies JDK 17+, SDK, NDK r27+, cmake, ninja, cargo-ndk, rust targets
└── docs/
    └── ANDROID_APP_PLAN.md                 # This plan
```

---

## 4. Design System & Adaptive UX Parity

Mirror `ios/RemApp/Theme/RemTokens.swift` while respecting Material 3 ergonomics on Android:

- **Color palette (WCAG AA >= 4.5:1 in Light & Dark):**
  - Brand Accent: Light `#5A47E8` / Dark `#6F5DF4`, `onAccent`: `#FFFFFF`
  - Accent Tint: Light `#5A47E8` @ 11% / Dark `#6F5DF4` @ 20%
  - Inline Search Highlight Text: Light `#4A39D6` / Dark `#C4BCFF`
  - Code Block Surface: Light `#1E1E22` / Dark `#141416`, Foreground `#ECEAF6`
  - FSRS Grades:
    - Again: `#C8232C` (Light) / `#FF5C61` (Dark)
    - Hard: `#A35200` (Light) / `#F59F3D` (Dark)
    - Good: `#137A47` (Light) / `#34C77B` (Dark)
    - Easy: Accent (`#5A47E8` / `#6F5DF4`)
  - Deck Color Palette: `#5a47e8`, `#1e9b5e`, `#d97914`, `#dc2a2f`, `#3ba0e8`, `#6f6965`
  - Theme Modes: `System`, `Light`, `Dark` (clean Quiet Paper neutral surfaces; avoid washing out semantic grade/accent clarity with arbitrary wallpaper tinting).
- **Navigation & Responsive Breakpoints:**
  - **4 static top-level destinations:** `Today` (with due-count badge capped at `99+`), `Decks`, `Stats`, `Search`.
  - **Settings:** Top app bar gear icon (opens Settings route/dialog) + `Ctrl+,` keyboard shortcut.
  - **Compact widths (phones / folded foldables):** Material 3 `NavigationBar` at bottom, single-column `NavHost`, full-screen modal Review & Quick Capture.
  - **Medium/Expanded widths (unfolded foldables, tablets, landscape):** `NavigationRail` on leading edge, `ListDetailPaneScaffold` inside `Decks` (deck tree + detail side-by-side), side-by-side Write/Preview in Card Editor, reading-measure cap (`maxWidth = 760.dp`, matching `RemTokens.swift` `RemLayout.contentMeasure`) on `ReviewScreen`, `TodayScreen`, and `SearchScreen`.
  - **Configuration & process-death continuity:** Active `RemStudySession` lives in `ReviewViewModel` (surviving fold/unfold/rotation), and critical form/route state (`QuickCapture` draft fields `front`, `back`, `selectedDeckId`, `tags`, `editingCardId` and `ReviewViewModel` launch params `deckId` / `CustomStudySpec`) is persisted in `SavedStateHandle` so Android background process death never loses user drafts or session context.
- **Accessibility & Input:**
  - Edge-to-edge rendering (`enableEdgeToEdge()`) with proper `statusBarsPadding`, `navigationBarsPadding`, and `imePadding`.
  - Native Android 14+ predictive back support.
  - Card text size setting (`Small`, `Medium`, `Large`) compounding cleanly with Android system `fontScale`.
  - TalkBack semantics (`contentDescription`, `stateDescription`, `testTag` identifiers mirroring iOS accessibility identifiers).
  - Hardware keyboard shortcuts: `Space` (reveal), `1`–`4` (Again/Hard/Good/Easy), `Ctrl+Z` (undo), `S` (suspend), `Ctrl+N` (quick capture), `Ctrl+K` (search), `Ctrl+,` (settings), `Esc` (dismiss).
  - Subtle haptics (`HapticFeedbackType`) on grade, reveal, undo, and session complete (respecting system haptics settings).

---

## 5. Phased Implementation Plan

Each phase ends with a concrete user-visible milestone and automated verification gate.

### Phase 0 — Rust FFI Cross-Compilation & Android Build Skeleton
**Goal:** Produce verified 64-bit Android `.so` artifacts + UniFFI Kotlin bindings + working Android TLS (`rustls-platform-verifier`) + Keystore credential store, proven end-to-end on an API 35 emulator.

1. **Toolchain & `.gitignore` setup:**
   - Install/configure local Android SDK (API 35), NDK r27+, `cmake`, `ninja`, `cargo-ndk`, and Rust targets (`aarch64-linux-android`, `x86_64-linux-android`).
   - Add `tools/check-android-env.sh` validating JDK 17+, `ANDROID_HOME`, NDK r27+, `cmake`, `ninja`, `cargo-ndk`, and both 64-bit Rust Android targets.
   - Update root `.gitignore` for `android/.gradle/`, `android/**/build/`, `android/local.properties`, `android/core-ffi/src/main/jniLibs/`, `android/core-ffi/src/main/generated/`, `*.jks`, `*.keystore`, and `keystore.properties`.
2. **`rem-ffi` & `rem-sync` Android readiness:**
   - Rename `IOS_OAUTH_REDIRECT_URI` -> `MOBILE_OAUTH_REDIRECT_URI` in `src-tauri/crates/rem-ffi/src/lib.rs` (value unchanged: `"rem://auth/callback"`).
   - Add `[target.'cfg(target_os = "android")'.dependencies]` in `src-tauri/crates/rem-ffi/Cargo.toml` for `rustls-platform-verifier = "0.7"` and `jni = "0.22"` (matching `Cargo.lock`'s `rustls-platform-verifier 0.7.0` -> `jni 0.22.4`), and expose a JNI entry point `Java_com_shettyh_rem_ffi_AndroidTlsInit_nativeInitTls` calling `rustls_platform_verifier::android::init_hosted`.
   - Add `connect_dev_token(server_url, token, reset_existing_binding, now_ms)` and `AuthProvidersDto.dev_token` to `rem-ffi` (wrapping `rem_sync::verify_dev_token` + `connect_collection`) so self-hosted `DEV_AUTH_TOKEN` setups and local emulator E2E work cleanly.
   - Verify `rem-core` (`rusqlite` bundled + FTS5 + `zip` + `ruzstd` + `fsrs`) and `rem-sync` (`reqwest` + `aws-lc-rs`) compile cleanly for both `aarch64-linux-android` and `x86_64-linux-android`.
3. **Build script (`tools/build-android-jni.sh`):**
   - Flags: `--debug`, `--abis <list>` (default `arm64-v8a,x86_64`; fast CI unit/emulator mode can pass `--abis x86_64`).
   - Pass `-C link-arg=-Wl,-z,max-page-size=16384` for Android 15+ 16 KB page alignment; verify ELF `LOAD` alignment (`2**14` / `0x4000`) via `llvm-readelf` / `readelf`.
   - Run `cargo run --release -p uniffi-bindgen -- generate --library <so> --language kotlin --out-dir ...` to emit `rem_ffi.kt`.
   - Resolve `rustls-platform-verifier-android`'s bundled `maven/` path via `cargo metadata --manifest-path ../src-tauri/Cargo.toml --format-version 1` centrally in **`android/settings.gradle.kts`** (`dependencyResolutionManagement.repositories`, preserving `RepositoriesMode.FAIL_ON_PROJECT_REPOS` so both `:core-ffi` and `:app` resolve the transitive AAR cleanly across `./gradlew clean`).
4. **Gradle project skeleton (`android/`):**
   - Create root Gradle Kotlin DSL project, `libs.versions.toml` (pinning `net.java.dev.jna:jna:5.17.0@aar` or newer), `version.properties` (with `# x-release-please-start-version` / `# x-release-please-end` markers), `:core-ffi`, and `:app` (`minSdk = 34`, `targetSdk = 35`, `compileSdk = 35`, `ndk.abiFilters` restricted to 64-bit ABIs, `useLegacyPackaging = false`).
   - Add `:core-ffi/consumer-rules.pro` and `:app/proguard-rules.pro` keeping `com.sun.jna.**`, `* implements com.sun.jna.**`, `uniffi.rem_ffi.**`, and `org.rustls.platformverifier.**`.
   - Add `backup_rules.xml` & `data_extraction_rules.xml` using exact non-glob rules inside **both** `<cloud-backup>` and `<device-transfer>`: `<exclude domain="file" path="rem" />`, `<exclude domain="file" path="datastore" />`, and (if Tink is used) `<exclude domain="sharedpref" path="<tink_prefs>.xml" />`.
   - Add release `android/app/src/main/res/xml/network_security_config.xml` pinning `<domain-config cleartextTrafficPermitted="false">` for `rem-sync.shettyh.fyi` to `<certificates src="system" />` only, with `<base-config cleartextTrafficPermitted="false">` trusting `<certificates src="system" />` + `<certificates src="user" />` so self-hosted servers with private/corporate CAs work natively in release builds; mirror those rules in `android/app/src/debug/res/xml/network_security_config.xml` alongside `<domain-config cleartextTrafficPermitted="true">` for `127.0.0.1` and `localhost` (since debug XML overrides main XML as a whole file).
   - Implement `RemEngine` interface + `NativeRemEngine` singleton holding a lazy `Dispatchers.IO` coroutine-`Mutex`-guarded `RemClient` and a thread-safe `Once` native bootstrap (`System.loadLibrary("rem_ffi")` + `AndroidTlsInit.init(applicationContext)`), exposed via an overridable provider on `RemApplication` (with `TestRemApplication` + `FakeRemEngine` configured in `app/src/test/resources/robolectric.properties` so host-JVM Robolectric tests never touch Android Bionic `.so` binaries and cold start never performs main-thread SQLite I/O); implement `AndroidCredentialStore` (Keystore AES-256-GCM + DataStore with graceful corruption recovery).
   - Generate Android launcher assets from `tools/icon/`: adaptive icon with an **opaque full-bleed square background** (stripping `source.html`'s `25.5%` squircle border-radius), a **transparent-background foreground** inside the `66dp/108dp` safe zone, a monochrome themed silhouette, and an opaque `512x512` Play Store icon.

**Verification gate:**
- `bash tools/build-android-jni.sh --debug --abis arm64-v8a,x86_64` succeeds for **both** 64-bit ABIs and passes 16 KB ELF alignment checks.
- `./gradlew :core-ffi:testDebugUnitTest :app:assembleDebug` succeeds, and an automated check confirms every `.so` inside the built APK (`librem_ffi.so` AND `libjnidispatch.so`) is 16 KB-aligned with no leaked 32-bit ABIs.
- Instrumented test on an API 35 x86_64 emulator verifies: (1) `RemClient.open()` + deck/card/study session persistence across reopen, (2) live HTTPS call via `fetch_auth_providers` using `rustls-platform-verifier` (no TLS panic), and (3) `AndroidCredentialStore` save/load/delete + corrupted-ciphertext graceful fallback.

---

### Phase 1 — Core Offline Study App (MVP)
**Goal:** Usable, calm, local-first Android study app covering onboarding, Today, Decks, Deck Options, Custom Study, and full FSRS-7 Review.

1. **Design system & App Shell:**
   - Implement `RemTheme` (Quiet Paper light/dark tokens, typography, shapes, card text size preference).
   - Implement adaptive 4-tab shell (`Today`, `Decks`, `Stats`, `Search`) with `Settings` top-bar trigger, bottom `NavigationBar` on compact and `NavigationRail` on medium/expanded, reading-measure cap (`760.dp`), and toast overlay.
   - Implement `FirstRunScreen` (welcome, offline-first value prop, optional quick import `.apkg`, create first deck or skip to Today).
2. **Today Screen (`TodayScreen`):**
   - Daily due summary hero card driven by `TodaySummaryDto`: `totalDue`, `newDue`, `reviewDue`, `estimatedMinutes`, `reviewedToday`, `recallTodayPercent`, and `currentStreakDays`.
   - Primary "Study All Due" CTA + deck-by-deck due rows (`TodaySummaryDto.decks`) with emoji/color icon and rolled-up counts.
   - Pull-to-refresh (triggers sync when signed in; refreshes summary locally).
   - Quick Capture `+` button in top bar / FAB.
3. **Decks & Deck Detail (`DecksScreen`, `DeckDetailScreen`):**
   - Port `DeckTree` hierarchy logic (`Parent::Child` `::` nesting, expand/collapse state, rolled-up due/card counts).
   - Two-pane `ListDetailPaneScaffold` on expanded widths; stack navigation on compact widths.
   - Create / edit deck sheet (name, parent path, emoji icon picker via `DeckIconPatchDto`, 6-color palette).
   - Delete deck / delete deck tree (`delete_deck` / `delete_deck_tree`) with confirmation.
   - `DeckDetailScreen`: Study CTA, Custom Study CTA, Deck Options CTA, card list with front/back preview, tags, suspended/leech badges, tap to edit or swipe/menu to delete.
   - `DeckOptionsSheet`: edits deck name, icon (`DeckIconPatchDto`), color, delete deck, and every `DeckSettingsPatchDto` field: `new_per_day`, `max_reviews`, `learn_steps`, `relearn_steps`, `insertion_order` (`Sequential`/`Random`), `minimum_interval` (`1..=365`), `maximum_interval` (`1..=36500`), `desired_retention`, `bury_related`, `show_timer`, `leech_threshold`, `leech_action`, plus FSRS weight optimization (`get_deck_fsrs_status`, `optimize_deck_fsrs`, `reset_deck_fsrs`).
   - `CustomStudySheet`: `study-ahead`, `increase-new`, `review-forgotten`, `preview-new`.
4. **Focused Review Screen (`ReviewScreen`):**
   - Backed 100% by `RemStudySession` held in `ReviewViewModel` (launch args persisted in `SavedStateHandle`).
   - Progress bar + card counter + deck badge + optional elapsed timer (auto-pauses on `Lifecycle.Event.ON_PAUSE` or when Info/Edit/Lightbox overlay is open).
   - Front -> "Show Answer" (`Space`) -> Front + Divider + Back + 4 FSRS grade buttons (`Again`, `Hard`, `Good`, `Easy`) with predicted intervals from `StudyViewDto`.
   - Preview-new mode (`advance_preview`).
   - Handle `StudyGradeOutcomeDto.conflictCardId != null` (show `"Skipped card edited elsewhere"` toast and do not increment session pass count, matching `ReviewScreen.swift`).
   - Display leech notice banner from `StudyViewDto.leechNotice` (`outcome.view.leechNotice`).
   - Atomic Undo (`undo_last_grade` / `Ctrl+Z`), mid-session Suspend (`suspend_current` / `S`), Edit current card (reloads via `reload_current`), Card Info / Provenance bottom sheet showing `CardDto` fields (`due`, `state`, `reps`, `lapses`, `rationale`, `sources`, `proposed_by`).
   - Session Complete celebration screen (reviewed count, pass rate, elapsed time, Done CTA).

**Verification gate:**
- Unit tests for `DeckTree` hierarchy/rollups, `ReviewViewModel` (reveal, grade, `conflictCardId`, `leechNotice`, undo, suspend, timer pause, preview mode), and `TodayViewModel`.
- Compose UI tests verifying full study session flow (start -> reveal -> grade -> undo -> complete) in both compact phone and expanded tablet layouts.

---

### Phase 2 — Rich Card Content Rendering (Markdown, Cloze, Furigana, Math, Media & Image Occlusion)
**Goal:** Full visual fidelity for every card format authored on Desktop, iOS, CLI, or imported from Anki — 100% Apache-2.0 and offline.

1. **Markdown Block & Inline Parser (`markdown/`):**
   - Port `ios/RemApp/Markdown/MarkdownBlockParser.swift` behavior:
     - Headings (`H1`–`H6`), paragraphs, bold/italic/bold-italic/strikethrough/inline code/links, blockquotes, bullet & ordered lists, GFM tables (horizontally scrollable), horizontal rules, fenced code blocks (monospace + lightweight syntax highlighting + copy button).
2. **Cloze & Japanese Furigana:**
   - Parse `{{cN::answer::hint}}`:
     - On front: active `clozeIndex` renders `[...]` or `[hint]` pill in accent tint; inactive clozes show plain answer text.
     - On back: active `clozeIndex` renders highlighted answer pill.
   - Parse `{base|reading}` Japanese furigana with a custom Compose ruby `Layout` placing `reading` centered above `base` without clipping or breaking line wraps.
3. **Offline Apache-2.0 LaTeX Math (`$...$`, `$$...$$`, `\(...\)`, `\[...\]`):**
   - Port iOS's zero-dependency Apache-2.0 native math formatter & structural renderer (`ios/RemApp/Markdown/ClozeAndMathRenderer.swift`) into Kotlin/Compose:
     - Inline math embedded seamlessly inside paragraphs via Compose `InlineTextContent` (measured `Placeholder` dimensions + baseline alignment) alongside bold/italic/cloze/furigana spans.
     - Display math rendered as centered structured Compose math blocks (fractions, superscripts/subscripts, roots, matrices, symbols) with graceful plain-text fallback on malformed LaTeX and theme-aware `onSurface` foreground.
4. **Content-Addressed Assets (`asset:<64-hex>`):**
   - `RemAssetFetcher` for Coil 3 fetching bytes via `RemClient.getAsset(hash)` (supports PNG/JPEG/WebP/animated GIF).
   - Image alignment fragment support (`![alt](asset:<64-hex>#left|#center|#right)` matching iOS/Desktop).
   - **Image Lightbox:** Full-screen pinch-to-zoom & pan viewer (`detectTransformGestures` + double-tap zoom), spoiler-safe for occluded cards (respects current reveal state).
   - **Inline & Standalone Audio Player:** Match **any** non-image Markdown link targeting `asset:<64-hex>` (`[label](asset:<64-hex>)`, stripping an optional `Audio:` prefix, whether standalone or embedded inside a paragraph), rendering an inline play/pause/progress pill backed by `Media3 ExoPlayer` (caching decoded asset bytes under `cacheDir/audio/<hash>` with LRU eviction, single-active-player audio focus, and deterministic `DisposableEffect` release on card advance or screen dismissal).
5. **Image Occlusion (` ```rem-occlusion `):**
   - Match the exact `rem-core/src/occlusion.rs` v1 JSON schema:
     - Required `"v": 1`, `"image": "asset:<64-hex>"`, hyphenated `"mode": "hide-all" | "hide-one"`, optional `"alt"`, and `"masks": [{ id: u32 (>= 1), type: "rect" | "ellipse", x, y, w, h, label? }]`.
     - No `"group"` field — multi-shape grouping is represented by multiple masks sharing the same 1-based `id` (mapping directly to `CardDto.cloze_index`).
     - Enforce `MIN_MASK_EXTENT = 0.002` and `MAX_OCCLUSION_MASKS = 200`.
   - Render over live container-bound image geometry with animated reveal, interactive tap-to-toggle on revealed side, and spoiler-safe lightbox zoom.

**Verification gate:**
- Create a shared cross-platform fixture file (`docs/fixtures/markdown_parity.json`) exercised by JVM unit tests covering Markdown blocks, nested inline spans, cloze indexing/hints, furigana ruby pairs, LaTeX delimiters (including `$$E=mc^2$$ inline text`), `[label](asset:<hash>)` standalone/inline audio, `#left/#center/#right` image alignment, and `rem-occlusion` v1 JSON parsing (`v: 1`, `hide-all`/`hide-one`, shared-`id` multi-mask grouping).
- Robolectric + Roborazzi Compose render tests for code, table, cloze, furigana, inline/display math, audio, and Image Occlusion cards in Light & Dark modes, plus unit tests verifying `ExoPlayer` release on card change/dismiss.

---

### Phase 3 — Quick Capture, Card Editor & Global Search
**Goal:** Frictionless card creation/editing (including Image Occlusion authoring) and instant FTS5 search.

1. **Quick Capture & Card Editor (`features/capture/`):**
   - Persist draft state (`front`, `back`, `selectedDeckId`, `tags`, `editingCardId`) in `SavedStateHandle` to survive background process death as well as rotation/fold transitions.
   - Write / Preview mode toggle on compact screens; side-by-side Live Preview on expanded tablet/foldable screens.
   - Deck selector (defaults to active deck or last-used deck, with quick create deck option).
   - Front & Back Markdown editors with live syntax tinting (`VisualTransformation` for cloze/math/markdown tokens) and IME-docked formatting bar (`imePadding()`): Bold, Italic, Code, Cloze wrap (`{{cN::...}}` auto-incrementing index), Math `$...$`, Heading, List, Photo (`PickVisualMedia`), Audio (`OpenDocument` `audio/*`), and Image Occlusion.
   - Media size & compression hygiene: downscale/compress picked photos (max `1600px` dimension, JPEG/WebP) and enforce `<= 10 MB` cap on images and audio before calling `put_asset` (matching `sync-server`'s `DEFAULT_MAX_ASSET_BYTES = 10 MiB` limit so Cloud Sync never hits `413 asset_too_large`).
   - Wrapping tag chip input with autocomplete derived from `list_cards(selectedDeckId)` (matching `CardEditorViewModel.swift`).
   - **In-app Image Occlusion Mask Editor:** Pick photo -> draw/drag/resize/move rectangle & ellipse masks on normalized `0..1` canvas -> toggle *Hide All* (`"hide-all"`) / *Hide One* (`"hide-one"`) -> link multiple shapes under a shared 1-based `id` -> sanitize any header text above the fence (closing unclosed code fences per `rem-core/src/occlusion.rs`) -> serialize valid `"v": 1` JSON with 4-decimal rounding.
   - Authoring & editing workflows: support **"Save & Add Another"** batch creation, dispatch `create_card_or_cloze` on create, dispatch `update_cloze_note` vs `update_card` cleanly when editing cloze/occlusion sibling notes vs standard cards, confirm discarding unsaved changes, and sweep newly uploaded session-only assets (`sweep_orphan_assets`) when cancelling an unsaved draft.
2. **Global Search (`features/search/`):**
   - Dedicated `Search` tab surfacing matching **decks** above matching **cards** (matching `ios/RemApp/Features/Search/SearchView.swift`).
   - Card search backed by `RemClient.search_cards(query, deck_id, limit)` (SQLite FTS5 `cards_fts` with CJK/furigana support + `LIKE` fallback), with debounced query execution (cancelling stale coroutines), deck filter chip (server/Rust side), client-side tag filter chips over hits, inline match highlighting (`searchHighlightText` over `accentTint`), card state badges, and tap to open preview/editor or jump to deck.

**Verification gate:**
- Unit tests for cloze auto-numbering, `rem-occlusion` v1 JSON serialization/sanitization round-trip (`v: 1`, `hide-all`/`hide-one`, shared `id`, header fence closure), image downscaling & 10 MB cap enforcement, `SavedStateHandle` draft restoration, and search debounce/cancellation race safety.
- UI tests for creating basic, cloze, image-attached, and image-occlusion cards (including "Save & Add Another"), then finding both decks and cards via Search.

---

### Phase 4 — Stats, `.apkg` / JSON Import-Export & OS File Handoff
**Goal:** Full insight charts and frictionless Anki migration / data portability.

1. **Stats Screen (`features/stats/`):**
   - Time-range segmented selector (`7D`, `30D`, `90D`) + optional deck filter (supporting nested `Parent::Child` subtrees).
   - Driven strictly by `StatsDto` (matching `ios/RemApp/Features/Stats/StatsView.swift`):
     - Summary KPI cards: `reviews`, `recallRatePercent`, `currentStreakDays`, `activeDays`.
     - Custom Compose `Canvas` charts (clean, theme-aware, TalkBack-accessible):
       - Daily review activity bar chart (`dailyActivity: List<DailyActivityDto>` `{ day, count }`)
       - 7-day upcoming due-load forecast (`upcoming7d: List<ForecastDayDto>`)
     - Grade distribution breakdown (`againCount`, `hardCount`, `goodCount`, `easyCount` using FSRS semantic grade colors).
     - Per-deck breakdown list (`byDeck: List<DeckStatsDto>`).
   - Storage summary (`get_storage_summary`) and orphan asset cleanup (`sweep_orphan_assets`) in Settings.
2. **Backup & Restore (JSON):**
   - Export via Android SAF (`ActivityResultContracts.CreateDocument("application/json")`) calling `export_backup_json`.
   - Import via SAF (`OpenDocument`) -> `preview_backup_json` confirmation dialog (replace vs merge preview counts) -> `import_backup_json`.
3. **Anki `.apkg` / `.colpkg` Import & OS File Handoff:**
   - Stream SAF `content://` URI to a temporary file in `cacheDir/imports/` on `Dispatchers.IO` (never loading multi-hundred-MB decks into JVM heap!), call `preview_apkg_path`, show deck/card/media/revlog summary confirmation sheet, call `import_apkg_path`, and delete the temp file in `finally`.
   - Validate all external `ACTION_VIEW` URIs against sandbox exfiltration by inspecting the opened `ParcelFileDescriptor` (`Os.fstat(pfd.fileDescriptor).st_uid == Process.myUid()` and `Os.readlink("/proc/self/fd/${pfd.fd}")` checked against canonicalized `dataDir` and `deviceProtectedDataDir`, defeating `/data/data/...` symlink and malicious `ContentProvider` bypasses).
   - Register **two separate** `<intent-filter>` blocks on `MainActivity` (plus always-available in-app SAF `OpenDocument` import):
     1. Explicit Anki MIME types (`application/apkg`, `application/colpkg`, `application/vnd.anki`, `application/x-apkg`, `application/x-colpkg`) on `scheme="content"` and `scheme="file"` with no path constraint (validating `OpenableColumns.DISPLAY_NAME` / ZIP magic bytes in Kotlin so opaque Gmail/Drive/Chrome `content://` URIs work cleanly).
     2. Extension fallback using `android:pathSuffix=".apkg"` and `android:pathSuffix=".colpkg"` (not `pathPattern`) with `scheme="content"` & `scheme="file"`, `host="*"`, and `mimeType="*/*"`.

**Verification gate:**
- Unit/instrumented tests importing a fixture `.apkg` (with nested decks, cloze, math, and media) and round-tripping a JSON backup.
- Intent-handling tests verifying opaque `content://` and `.apkg` URI handoff, sandbox-URI rejection, modal-collision queuing, and unsupported-scheme rejection.

---

### Phase 5 — Cloud Sync, OAuth, Real-Time Pokes & Google Play Billing
**Goal:** Seamless multi-device sync with Desktop, CLI, and iOS, plus day-1 Google Play `rem Premium` subscriptions with full backend hardening.

1. **OAuth PKCE & Account Management (`sync/OAuthManager.kt`, `sync/OAuthRedirectActivity.kt`):**
   - Fetch enabled providers via `fetch_auth_providers(serverUrl)`.
   - Support hosted default (`default_cloud_server_url()`), custom self-hosted `sync-server` URLs, and self-hosted `DEV_AUTH_TOKEN` sign-in (`connect_dev_token`) when `providers.devToken == true`.
   - Launch `begin_oauth` `authorizeUrl` in Chrome Custom Tabs (`CustomTabsIntent`), declaring `<queries>` for `CustomTabsService` and falling back to standard `ACTION_VIEW` browser intent if no Custom Tabs provider is installed.
   - Use a dedicated `OAuthRedirectActivity` (`exported="true"`, `noHistory="true"`, `launchMode="singleTop"`) with an `<intent-filter>` scoped strictly to `android:scheme="rem" android:host="auth"` and `android:path="/callback"` + `android:path="/callback/"` (while `MainActivity`'s deep-link `<intent-filter>` uses explicit `android:host="today"` and `android:host="review"` — never a hostless `scheme="rem"`, avoiding any intent-filter collision). Forward the callback intent to `MainActivity` (`launchMode="singleTop"`) via `FLAG_ACTIVITY_CLEAR_TOP | FLAG_ACTIVITY_SINGLE_TOP`.
   - Persist pending PKCE state `{ serverUrl, state, pkceVerifier, expiresAtMs }` (10-min TTL) in `AndroidCredentialStore` so Android process death / `"Don't keep activities"` while Chrome Custom Tabs or a 2FA app is foregrounded never loses OAuth state; consume forwarded callback intents in both `MainActivity.onCreate` and `MainActivity.onNewIntent` **before** running the `ON_RESUME` Custom Tab silent-dismissal reset, and clear stored PKCE state on completion or cancel.
   - Verify `state`, call `finish_oauth`, and handle `RemFfiError.AccountMismatch` with an explicit confirmation dialog (`resetExistingBinding`) matching Desktop/iOS safety rules.
   - Sign out (`sign_out`) and permanent cloud account deletion (`delete_cloud_account`) with double confirmation (warning users with active Play Store subscriptions that canceling in Play Store is also handled/verified).
2. **Sync Engine & Foreground WebSocket Pokes (`sync/SyncController.kt`, `sync/SyncPokeClient.kt`):**
   - Implement `SyncPokeClient` over OkHttp `WebSocket`:
     - Connects **only** while app is in foreground (`ProcessLifecycleOwner` `ON_START` -> connect, `ON_STOP` -> disconnect immediately; zero background battery drain).
     - Header-only authentication (`Authorization: Bearer ...`, `X-Rem-Device-Id: ...`) from `prepare_poke_auth` — never in query params.
     - 30s `"ping"` heartbeat, exponential backoff (capped at 30s), close-code handling (`4000` connection-limit cooldown, `4001` account deleted, `4002` session revoked), and 401 token refresh retry.
   - Auto-sync triggers: on app foreground, on incoming poke (`latestSeq > lastSyncedSeq`), debounced after local mutations/review completion, and manual "Sync Now" button.
   - Surface clear sync status badge in Today header & Settings (Syncing, Synced, Offline, Pending changes count, Subscription required, Error with retry).
3. **Google Play Billing & Full `sync-server` Integration (Day 1):**
   - **Android client (`billing/GooglePlayBillingManager.kt`):**
     - Integrate Google Play Billing Library v7 for product `rem_premium_yearly` (`basePlanId = "yearly"`, `$4.99/year`, matching iOS StoreKit 2; disable subscription Pause in Play Console).
     - Select explicit `SubscriptionOfferDetails.offerToken` when launching `BillingFlowParams` with `obfuscatedAccountId` bound to `accountId`.
     - Handle `Purchase.PurchaseState.PENDING` cleanly in UI (pending banner, never erroring or acknowledging early).
     - Call `queryPurchasesAsync` on app startup and foreground resume (`ProcessLifecycleOwner`) gated on `syncStatus.signedIn == true` and `purchaseState == PURCHASED`, posting automatically to `verify_google_purchase` **only** when `!purchase.isAcknowledged` or cached entitlement state is not active/in-grace `'google_play'`, and memoizing terminal `400`/`403`/`409` rejections per `(accountId, purchaseToken)` for the process session (mirroring `StoreKitManager.isTerminalAppleVerificationError` so routine app switching never burns `sync-server`'s `30 req/min` billing rate limit). Manual **"Restore purchases"** always forces a live `verify_google_purchase` call.
     - Support 30-day no-card trial (`start_trial`), restore purchases, and Play Store subscription management deep link (`https://play.google.com/store/account/subscriptions`).
     - **Play Payments policy compliance:** Strictly ignore `RemFfiError.SubscriptionRequired.upgradeUrl`, `EntitlementInfoDto.canSubscribePolar`, and Polar `canManageBilling` URLs inside the Android app; honor existing cross-platform entitlements (Polar, Apple StoreKit 2, active trial, self-hosted server) automatically via `fetch_account`, displaying plain non-linked `"Managed on web"` / `"Managed on Apple"` status text for non-Google subscriptions.
   - **D1 migration (`sync-server/migrations/0010_google_play_billing.sql`):**
     - Add partial `UNIQUE` index on `user_entitlements(provider_subscription_id) WHERE provider = 'google_play' AND provider_subscription_id IS NOT NULL AND provider_subscription_id != ''` to prevent cross-account purchase-token replay.
     - Add persistent `revoked_google_purchases(purchase_token TEXT PRIMARY KEY, revoked_order_id TEXT, revoked_at INTEGER NOT NULL, reason TEXT NOT NULL)` table surviving account deletion (mirroring `revoked_apple_transactions`).
     - Extend `pending_account_deletions` for durable, retryable Google Play subscription cancellation: `ALTER TABLE pending_account_deletions ADD COLUMN google_purchase_token TEXT;` and `ALTER TABLE pending_account_deletions ADD COLUMN google_revoked INTEGER NOT NULL DEFAULT 1;` (`DEFAULT 1` keeps pre-0010 rows terminal; new deletions bind `googlePurchaseToken === null ? 1 : 0`).
   - **Backend (`sync-server/src/googleBilling.ts`) + cross-file updates:**
     - `POST /v1/billing/google/verify`: validates purchase token via Google Play Developer API `purchases.subscriptionsv2.get` (using service-account OAuth2 JWT), verifies package name, product ID, `subscriptionState`, `lineItems[].expiryTime`, `autoRenewEnabled`, `externalAccountIdentifiers.obfuscatedExternalAccountId`, rejects revoked/replayed tokens, retires `linkedPurchaseToken` on resubscribe/replacement, acknowledges via **v1** `purchases.subscriptions.acknowledge` whenever `acknowledgementState == ACKNOWLEDGEMENT_STATE_PENDING`, and upserts D1 entitlement (`provider = 'google_play'`) guarded by `WHERE NOT EXISTS (SELECT 1 FROM revoked_google_purchases ...)` (blocking re-activation for a revoked order or permanently revoked token while permitting a strictly newer unrevoked renewal `latestOrderId != revoked_order_id` when `revoked_order_id IS NOT NULL`).
     - `POST /v1/webhooks/google-rtdn`: verifies Google Cloud Pub/Sub OIDC push JWT with pinned `iss` (`https://accounts.google.com` / `accounts.google.com`), `aud === env.GOOGLE_RTDN_AUDIENCE`, `email_verified === true`, **and `email === env.GOOGLE_RTDN_SERVICE_ACCOUNT_EMAIL`** (preventing arbitrary-GCP-project webhook spoofing). Handles `testNotification`, `voidedPurchaseNotification`, and all subscription notifications (`SUBSCRIPTION_PURCHASED`, `SUBSCRIPTION_RENEWED`, `SUBSCRIPTION_RECOVERED`, `SUBSCRIPTION_RESTARTED`, `SUBSCRIPTION_DEFERRED`, `SUBSCRIPTION_CANCELED`, `SUBSCRIPTION_ON_HOLD`, `SUBSCRIPTION_IN_GRACE_PERIOD`, `SUBSCRIPTION_PAUSED`, `SUBSCRIPTION_REVOKED`, `SUBSCRIPTION_EXPIRED`):
       - On `voidedPurchaseNotification` and `SUBSCRIPTION_REVOKED`: record `(purchaseToken, orderId /* null on SUBSCRIPTION_REVOKED */, eventTimeMs, reason)` in `revoked_google_purchases`, **immediately expire** any matching D1 entitlement (`UPDATE user_entitlements SET status = 'canceled', current_period_end = MIN(COALESCE(current_period_end, ?2), ?2), cancel_at_period_end = 1, updated_at = MAX(updated_at, ?3) WHERE provider = 'google_play' AND provider_subscription_id = ?1`) without letting `subscriptionsv2.get` re-grant access for the voided order, and call `closeUserWebSocketsBestEffort(env, userId, 'entitlement_revoked')` (mirroring `appleBilling.ts`).
       - On other subscription notifications: fetch authoritative state via `purchases.subscriptionsv2.get`, fail closed on `SUBSCRIPTION_STATE_PAUSED` / `PENDING`, reconcile D1 entitlements idempotently with the same `revoked_google_purchases` `NOT EXISTS` guard on active/in-grace upserts, **and call v1 `purchases.subscriptions.acknowledge` (using `lineItems[0].productId`) whenever `acknowledgementState == ACKNOWLEDGEMENT_STATE_PENDING` on an active/in-grace purchase whose D1 upsert succeeded** (preventing 72-hour auto-refunds when the app closes before `/verify`, while leaving cross-provider conflicts unacknowledged so accidental double-purchases auto-refund).
     - Update `sync-server` paid-provider & account-deletion logic everywhere `'apple'` / `'polar'` is enumerated: `entitlements.ts` (`isPaidProvider`, `makeEntitlementInfo`, `handleStartTrial`), `appleBilling.ts` & `polar.ts` (cross-provider overwrite & double-billing guards), `oauth.ts` (`shouldBackfillTrialFromEntitlement`, `trial_claims` SQL `WHERE`, and durable `purchases.subscriptionsv2.cancel` with `USER_REQUESTED_STOP_RENEWALS` in both `deleteAccountData` and `processPendingAccountDeletions`, treating `404`/`410`/already-canceled as idempotent success), `maintenance.ts` (`billing_events` purge), `index.ts` (routes + rate limits), `types.ts` (`Env` vars).
     - **Google Play Account Deletion & Privacy policy compliance (web URL):** Add a `"Delete cloud account"` button + double-confirmation flow on `sync-server/src/cloudPage.ts` (`/premium`) calling `authedFetch('/v1/account', { method: 'DELETE' })`, and update `sync-server/src/legalPages.ts` (`/privacy`, `/terms`, and `/support`) to disclose Android in-app deletion, Google Play subscriptions, and the web account-deletion URL `https://rem-sync.shettyh.fyi/premium` (submitted in Play Console Data Safety).
     - Update cross-platform billing labels for `provider === 'google_play'` ("Google Play") in `sync-server/src/cloudPage.ts`, `src/features/settings/SettingsPage.tsx`, and `ios/RemApp/Features/Settings/SettingsView.swift`.
     - Expose `verify_google_purchase(purchase_token, product_id, now_ms)` in `rem-sync` and `rem-ffi`.

**Verification gate:**
- Unit tests for `SyncPokeClient` (URL conversion, message parsing, close codes `4000`/`4001`/`4002`, backoff, lifecycle stop), OAuth callback/state validation + PKCE process-death recovery + Custom Tab dismissal recovery, `GooglePlayBillingManager` gated resume verification & terminal error memoization, and `sync-server/src/googleBilling.ts` (verify, v1 acknowledge in both `/verify` and `/webhooks/google-rtdn`, `linkedPurchaseToken`, replay protection, OIDC email/aud pinning, RTDN state transitions including `PAUSED`/`GRACE_PERIOD`/`VOIDED`, durable `pending_account_deletions` cancellation retry, `/premium` web account deletion, and cross-provider guards in `entitlements.ts`/`appleBilling.ts`/`polar.ts`).
- End-to-end sync verification against local `sync-server` (mirroring `tools/run-sync-e2e.sh`) using `adb reverse tcp:<port> tcp:<port>` + debug-only `network_security_config.xml` + `connect_dev_token`, confirming card/review/asset sync between Desktop/CLI and Android emulator.

---

### Phase 6 — Android System Integrations (Widgets, Share Sheet, Reminders, Deep Links)
**Goal:** Match iOS companion polish with native Android OS affordances.

1. **Home Screen Widgets (`widget/` via Jetpack Glance):**
   - Small/Compact widget: Due count + streak + quick-review tap (`rem://review`).
   - Medium widget: Due count + top 3 due decks + tap to open deck (`rem://review?deck=<id>`).
   - **Midnight rollover & staleness:** Store `calendarDay` in the widget snapshot (mirroring `WidgetSnapshot.isFromToday` in `ios/RemShared/RemWidgetSnapshot.swift`) so stale yesterday counts are never shown after midnight; refresh widgets on review completion, card creation, import, sync, an inexact midnight `AlarmManager.setWindow` scheduled for `startOfTomorrow + 5s` (`MidnightRolloverReceiver`), `appwidget-provider` `updatePeriodMillis`, and `BOOT_COMPLETED` / `TIME_SET` / `TIMEZONE_CHANGED` / `MY_PACKAGE_REPLACED` broadcasts (never relying on unreliable Android 14+ manifest `ACTION_DATE_CHANGED`).
2. **System Share Target (`share/ShareCaptureActivity.kt`):**
   - Handle `ACTION_SEND` (`text/plain`, `image/*`) and `ACTION_SEND_MULTIPLE` (`image/*`, max 4 images) from Chrome, PDF readers, Notes, or Gallery.
   - Present an interactive modal capture sheet (deck selector — auto-creating `"Inbox"` if `list_decks()` is empty on first run, mirroring `RemStore.swift` — plus pre-filled editable front/back, image previews, and Save/Cancel, mirroring `ios/RemShareExtension/ShareCaptureView.swift`) — never blindly writing to SQLite without user confirmation.
   - Guard against sandbox exfiltration via opened-FD inspection (`Os.fstat(pfd.fileDescriptor).st_uid == Process.myUid()` and `Os.readlink("/proc/self/fd/${pfd.fd}")` checked against canonicalized `dataDir` and `deviceProtectedDataDir`).
   - Downscale/compress shared images (max `1600px`, `<= 10 MB`) in memory/cache and only call `put_asset` + `create_card_or_cloze` on **Save** (never calling `sweep_orphan_assets()` on Share sheet cancel, avoiding deleting unsaved assets attached to an active `QuickCapture` draft in the shared process).
3. **Daily Study Reminders (`reminders/`):**
   - Opt-in toggle + time picker in Settings.
   - Declare `<uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED" />` in `AndroidManifest.xml`, and request `POST_NOTIFICATIONS` permission only when the user enables reminders (with graceful explanation if denied).
   - Use permissionless inexact windowed alarms (`AlarmManager.setWindow` with 15-minute window) or `WorkManager` — **never** declare `USE_EXACT_ALARM` or `SCHEDULE_EXACT_ALARM` (avoiding Android 14+ `SecurityException` and Google Play policy rejection).
   - Perform the `get_today_summary` due check (`totalDue > 0`) off the main thread via `BroadcastReceiver.goAsync()` + `Dispatchers.IO` (or `WorkManager`), and reschedule on `BOOT_COMPLETED`, `TIMEZONE_CHANGED`, `TIME_SET`, and `MY_PACKAGE_REPLACED`.
4. **Deep Links (`rem://`):**
   - Support `rem://today`, `rem://review`, `rem://review?deck=<id>` on `MainActivity` (explicit `android:host="today"` and `android:host="review"` filters), strictly partitioned from `rem://auth/callback` (`OAuthRedirectActivity`).
   - Queue deep links safely if a modal/import confirmation is active; show "All caught up" toast instead of opening an empty review session when due count is 0.

**Verification gate:**
- Unit tests for deep-link parsing & modal-collision queuing, widget `calendarDay` midnight rollover staleness, share-intent payload extraction + internal-sandbox URI rejection + image downscaling, and reminder off-main-thread trigger/reschedule logic.
- Emulator test verifying interactive Share sheet -> Save -> widget state update.

---

### Phase 7 — CI/CD, Signing, Release Automation & Distribution
**Goal:** Production-grade automated checks on every PR and automated Google Play releases via Release Please.

1. **CI Pipeline (`.github/workflows/ci.yml` & `.github/workflows/build.yml`):**
   - Update `jobs.changes` in `.github/workflows/ci.yml`:
     - Add `"android": True` to `all_true`.
     - Mirror `ios_ui_changed` using Python prefix/suffix checks (avoiding `fnmatch` `**` pitfalls): `android_ui_changed = any(path.startswith("android/") and not path.endswith(".md") and path != "android/version.properties" for path in changed)`.
     - Trigger `android` on `android_ui_changed`, `tools/build-android-jni.sh`, `tools/check-android-env.sh`, `.github/workflows/ci.yml`, and shared `mobile_core_patterns` (renamed from `ios_core_patterns`, including `src-tauri/Cargo.toml`, `src-tauri/Cargo.lock`, and `src-tauri/crates/{rem-core,rem-sync,rem-sync-reduce,rem-ffi,uniffi-bindgen}/**`).
     - Extend `release_tools_patterns` with `release-please-config.json`, `android/version.properties`, `android/app/build.gradle.kts`, `.github/workflows/android-play.yml`, and any Android manifest/icon paths asserted by `tools/test-release-tools.mjs`.
   - Add `'android/**'`, `'tools/build-android-jni.sh'`, and `'tools/check-android-env.sh'` to `paths-ignore` in `.github/workflows/build.yml` (matching `'ios/**'`) so Android-only merges do not trigger desktop installer builds.
   - Add `android` job running on `ubuntu-latest` (fast & low-cost Linux runner):
     1. Install Rust `x86_64-linux-android` target + `cargo-ndk` + Android NDK r27+ + `cmake`/`ninja` (cached).
     2. Run `bash tools/build-android-jni.sh --debug --abis x86_64` (including 16 KB ELF alignment check).
     3. Run `./gradlew :core-ffi:testDebugUnitTest :app:testDebugUnitTest :app:lintDebug` (including Robolectric/Roborazzi Compose UI tests via `TestRemApplication`).
     4. Verify R8 release shrinking (`./gradlew :app:assembleRelease` unsigned or debug-signed check + 16 KB alignment verification on all packaged `.so`s).
     5. Optional/nightly or PR-labeled Android Emulator (API 35 x86_64 with KVM on Linux) `connectedDebugAndroidTest` + rendered screenshot artifact upload (phone + tablet/foldable widths, light & dark).
2. **Version Sync (`release-please-config.json`):**
   - Register `android/version.properties` in `release-please-config.json` `extra-files` with `"type": "generic"` (using `# x-release-please-start-version` / `# x-release-please-end` markers around `VERSION_NAME=x.y.z`, mirroring `ios/Config/Version.xcconfig`).
   - Compute a single strictly monotonic 32-bit `VERSION_CODE` deterministically in Gradle: `major * 10_000_000 + minor * 100_000 + patch * 1_000 + buildOffset` (supports `major <= 209`, `minor <= 99`, `patch <= 99`, `buildOffset <= 999`, staying strictly within Google Play's `2,100,000,000` ceiling with zero semver collisions; `buildOffset` defaults to `0` and is bumpable via `ANDROID_BUILD_OFFSET` on manual re-uploads).
   - Extend `tools/test-release-tools.mjs` to assert `android/version.properties` parity and `VERSION_CODE <= 2_100_000_000` monotonicity/bounds.
3. **Release Workflow (`.github/workflows/android-play.yml`, called by `release.yml`, mirroring `ios-testflight.yml`):**
   - Build release `.so` for `arm64-v8a` and `x86_64` with LTO/strip (`cargo-ndk`) and verify 16 KB ELF alignment across the entire `.aab` (`librem_ffi.so` + `libjnidispatch.so`).
   - Build & sign release `.aab` with R8 enabled using upload keystore secrets (`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`) and upload directly to Google Play Internal Testing track via Play Developer API (`GOOGLE_PLAY_SERVICE_ACCOUNT_JSON`).
   - In `release.yml`, call `android-play.yml` with `if: needs.release_please.outputs.release_created == 'true'` and `secrets: inherit` (never referencing `secrets` in a job-level `if:`, which is invalid GitHub Actions syntax); place the secret-presence guard in **step 1 inside `android-play.yml`** via `env:` (mirroring `sync-server-deploy.yml`) so unconfigured Play secrets log a `::notice::` and exit `0` on `release.yml` calls (never blocking Desktop/CLI/iOS releases) while failing with `::error::` on non-`dry_run` `workflow_dispatch`.
   - Support manual `workflow_dispatch` with `track` (`internal` / `alpha` / `beta` / `production`), optional `build_offset`, and `dry_run` flag.
   - Document one-time Google Play Console & Cloud Pub/Sub setup in `android/README.md`: create `com.shettyh.rem` app record, **manually upload the very first signed `.aab`** in Play Console (required by Google before Developer API uploads work) to initialize Play App Signing, configure `rem_premium_yearly` (`yearly` base plan, Pause disabled), submit `https://rem-sync.shettyh.fyi/premium` as the Data Safety Account Deletion web URL, create Cloud Pub/Sub RTDN push subscription (`https://<sync-server>/v1/webhooks/google-rtdn`) with dedicated service-account OIDC token, and configure GitHub + Cloudflare Wrangler secrets.
4. **Documentation & Site Updates:**
   - Add `android/README.md` (mirroring `ios/README.md`).
   - Update `sync-server/README.md` (documenting `/v1/billing/google/verify`, `/v1/webhooks/google-rtdn`, `0010_google_play_billing.sql`, and `GOOGLE_*` Wrangler secrets).
   - Update `docs/CURRENT_STATE_AND_FUTURE_VISION.md` (recording Android completion and superseding Phase 6 item 3's earlier APK-first note), `README.md`, and `site/`.

**Verification gate:**
- `node tools/test-release-tools.mjs` passes with `android/version.properties` & 32-bit `VERSION_CODE` assertions.
- `./gradlew :app:bundleRelease :app:assembleRelease` succeeds with R8 minification enabled, and automated verification confirms every `.so` inside the signed `.aab` (`librem_ffi.so`, `libjnidispatch.so` for `arm64-v8a` & `x86_64`) passes 16 KB ELF alignment with no leaked ABIs.
- `android-play.yml` passes in `dry_run: true` mode, and `ci.yml` `android` job passes green on PR.

---

## 6. Key Risks & Mitigations

| Risk | Mitigation |
|---|---|
| `reqwest 0.13` / `rustls-platform-verifier 0.7` (`jni 0.22` + local Cargo Maven AAR) | Pin `jni = "0.22"`, register `rustls-platform-verifier-android`'s `maven/` dir via `cargo metadata` in `android/settings.gradle.kts` (`dependencyResolutionManagement`), initialize once lazily with `applicationContext` in `NativeRemEngine` (never eagerly in `RemApplication.onCreate()`), ship release `network_security_config.xml` (system-only for `rem-sync.shettyh.fyi`, system+user for self-hosted), and verify live HTTPS in Phase 0 emulator test. |
| `aws-lc-sys 0.44` cross-compile issues on Android NDK | Require `cmake`, `ninja`, NDK r27+, and `cargo-ndk` in `tools/check-android-env.sh` and CI; build both `arm64-v8a` and `x86_64` in Phase 0 gate. |
| Android 15+ 16 KB page-size rejection (including JNA) | Pin `jna:5.17.0@aar`+, enforce `-Wl,-z,max-page-size=16384`, set `useLegacyPackaging = false` + `ndk.abiFilters`, and assert 16 KB alignment on every `.so` extracted from the APK/AAB. |
| Release-only R8/ProGuard crashes on JNA/UniFFI/TLS | Ship `:core-ffi/consumer-rules.pro` & `:app/proguard-rules.pro` from Phase 0 and run R8 release build verification in CI. |
| OOM importing large `.apkg` media decks on mobile | Stream SAF `InputStream` to cache file and call `preview_apkg_path` / `import_apkg_path` (never `ByteArray` in memory). |
| Auto Backup WAL corruption or `device_id` cloning | Exclude `domain="file" path="rem"` and `datastore` (non-glob) in both `<cloud-backup>` and `<device-transfer>` of `data_extraction_rules.xml` & `backup_rules.xml`; recover gracefully from Keystore key invalidation in `AndroidCredentialStore`. |
| Google Play RTDN spoofing / 72h auto-refund / Data Safety / Play Payments policy | Pin RTDN OIDC `iss` + `aud` + `email_verified` + exact service-account `email`; verify via `subscriptionsv2.get` + acknowledge via v1 `:acknowledge` in **both** `/verify` and `/webhooks/google-rtdn`; add D1 `0010_google_play_billing.sql` + durable `pending_account_deletions` Google cancel; add `/premium` web account deletion; hide all external Polar URLs inside Android. |
| Surface maintenance tax (3rd UI codebase) | Keep all domain logic in `rem-ffi`, share `docs/fixtures/markdown_parity.json`, and keep Gradle/DI simple (single Play build, no flavor split, no heavy DI frameworks). |

---

## 7. Locked Decisions

1. **Distribution & Billing:** Single Google Play Store path from day 1 — signed `.aab`, Google Play Billing Library v7 (`rem_premium_yearly`, `yearly` base plan), and full `sync-server` `'google_play'` integration (`0010_google_play_billing.sql`, `googleBilling.ts`, cross-provider guards, RTDN with pinned OIDC email + v1 `:acknowledge`, durable account-deletion cancellation, and `/premium` web deletion). No `direct`/`play` flavor split; existing Polar/Apple/trial entitlements honored automatically via `fetch_account`.
2. **Android TLS (Option A):** Wire `rustls-platform-verifier 0.7` (`jni = "0.22"` + Cargo-bundled local Maven AAR) initialized once lazily via `NativeRemEngine` with `applicationContext` + release `network_security_config.xml` (system-only for hosted `rem-sync.shettyh.fyi`, system+user for self-hosted private/corporate CAs).
3. **Minimum Android version & ABIs:** `minSdk = 34` (Android 14+), `targetSdk = 35`, `compileSdk = 35`; pure 64-bit ABIs (`arm64-v8a`, `x86_64`).
4. **Local setup:** Install and configure local Android SDK/NDK, `cmake`/`ninja`, `cargo-ndk`, and 64-bit Rust Android targets when Phase 0 begins (on explicit go-ahead).
