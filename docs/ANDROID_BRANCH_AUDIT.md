# Android Branch Cross-Module Audit

_Base commit: `main` (`832d98b`, `v1.5.5`) · Scope: all non-`android/` files modified on the Android branch_

## Executive Summary

Every non-`android/` file modified on this branch (42 files total relative to `main`) was audited to verify strict necessity before merging to `main`.

- **39 files — Necessary (Preserved):** Runtime FFI/TLS bootstrap (`src-tauri/crates/rem-ffi`), Google Play billing client & tests (`src-tauri/crates/rem-sync`), Cloudflare Workers Google Play Billing / RTDN / web account deletion & cross-provider guards (`sync-server/`), cross-platform `google_play` billing provider UI (`src/features/settings/SettingsPage.tsx`, `ios/RemApp/Features/Settings/SettingsView.swift`), Release Please version sync (`release-please-config.json`), Android JNI/toolchain/release-invariant scripts (`tools/`), shared Markdown parity test fixtures (`docs/fixtures/markdown_parity.json`), and canonical documentation/layout CSS (`README.md`, `docs/CURRENT_STATE_AND_FUTURE_VISION.md`, `site/styles.css`).
- **3 files — Cleaned / Adjusted:**
  - `docs/ANDROID_APP_PLAN.md` — **Removed** (branch-only engineering scratchpad superseded by the implementation, `android/README.md`, and `docs/CURRENT_STATE_AND_FUTURE_VISION.md`).
  - `site/index.html` — **Adjusted** because `.github/workflows/pages.yml` auto-deploys `site/` on merge to `main`; Android is now clearly framed as an **open-source preview (Google Play coming soon)** with honest source-build links instead of implying a live Play Store download.
  - `site/showcase.js` — **Adjusted** to detect Android consistently across both `navigator.userAgentData.platform` and `navigator.userAgent` without affecting platform tab switching or desktop GitHub Release asset resolution.
- **Repository CI / Ignore Wiring & External Provisioning:** Root `.gitignore`, `.github/workflows/{ci,build,release,android-play}.yml`, and `.github/dependabot.yml` have now been applied on this branch; remaining external provisioning steps (`sync-server` D1/secrets, GitHub Actions Android Play secrets, and Google Play Console setup) are tracked below.

---

## Classification Legend

| Verdict | Meaning |
| --- | --- |
| **Necessary** | Required for Android runtime, FFI/TLS, Google Play billing, cross-platform entitlement parity, release automation, or automated tests. Preserved unchanged. |
| **Cleaned / Removed** | Obsolete branch-only artifact removed so `main` stays clean. |
| **Cleaned / Adjusted** | Retained, with scope/copy/behavior refined to match pre-Play-Store shipping reality on `main`. |
| **Maintainer Follow-up** | External provisioning step (`sync-server` secrets, GitHub Actions Android Play secrets, Google Play Console setup) to complete outside git. |

---

## File-by-File Necessity Matrix (Non-`android/` Changes)

### 1. Rust FFI & Sync Core (`src-tauri/`)

| File | Status | Verdict | Rationale |
| --- | --- | --- | --- |
| `src-tauri/Cargo.lock` | Modified | **Necessary** | Records `jni 0.22.4` and `rustls-platform-verifier` target-scoped Android dependencies added to `rem-ffi`. |
| `src-tauri/crates/rem-ffi/Cargo.toml` | Modified | **Necessary** | Adds `[target.'cfg(target_os = "android")'.dependencies]` for `jni = "0.22"` and `rustls-platform-verifier = "0.7"`, plus updates crate description for Swift & Kotlin UniFFI bindings. Zero impact on desktop/iOS targets. |
| `src-tauri/crates/rem-ffi/src/android_tls.rs` | Added | **Necessary** | `#![cfg(target_os = "android")]` JNI entry point (`Java_com_shettyh_rem_ffi_AndroidTlsInit_nativeInitTls`) initializing `rustls-platform-verifier` with Android's `Context` so `reqwest` validates TLS via Android's `TrustManager` and Network Security Config. |
| `src-tauri/crates/rem-ffi/src/lib.rs` | Modified | **Necessary** | Wires `android_tls` module on Android, renames `IOS_OAUTH_REDIRECT_URI` to `MOBILE_OAUTH_REDIRECT_URI` (same `rem://auth/callback`), adds `connect_dev_token` and `verify_google_purchase`, exposes `dev_token`/`subscription_required`/`upgrade_url` on `AuthProvidersDto`, and adds end-to-end HTTP integration test coverage. |
| `src-tauri/crates/rem-ffi/src/types.rs` | Modified | **Necessary** | Extends `AuthProvidersDto` with `dev_token`, `subscription_required`, and `upgrade_url` required by Android self-hosted & hosted sign-in flows. |
| `src-tauri/crates/rem-sync/src/auth_client.rs` | Modified | **Necessary** | Adds `Send + Sync` supertrait to `AuthClient` and implements `verify_google_purchase` (`POST /v1/billing/google/verify`). |
| `src-tauri/crates/rem-sync/src/lib.rs` | Modified | **Necessary** | Re-exports `VerifyGooglePurchaseRequest`, `verify_google_purchase_authenticated`, and `verify_google_purchase_with_client`. |
| `src-tauri/crates/rem-sync/src/protocol.rs` | Modified | **Necessary** | Defines `VerifyGooglePurchaseRequest` (`purchaseToken`, `productId`) wire struct. |
| `src-tauri/crates/rem-sync/src/session.rs` | Modified | **Necessary** | Adds `verify_google_purchase_authenticated` and `verify_google_purchase_with_client` with automatic OAuth JWT refresh via `with_authed_token`. |
| `src-tauri/crates/rem-sync/tests/auth_session.rs` | Modified | **Necessary** | Adds mock `AuthClient::verify_google_purchase` implementations and verifies JWT 401 refresh behavior for Google Play purchase verification. |
| `src-tauri/crates/rem-sync/tests/cloud_sync_v1_1.rs` | Modified | **Necessary** | Adds required `AuthClient::verify_google_purchase` trait method stub on `MockRefreshAuthClient`. |
| `src-tauri/crates/rem-sync/tests/http_and_poke.rs` | Modified | **Necessary** | Verifies wire contract (`POST /v1/billing/google/verify`, camelCase payload, trimmed Bearer header) and error mapping (`400`/`401`/`403`/`409`) for `HttpAuthClient::verify_google_purchase`. |
| `src-tauri/crates/rem-sync/tests/sync_client.rs` | Modified | **Necessary** | Adds required `AuthClient::verify_google_purchase` trait method stubs on test mocks. |
| `src-tauri/crates/rem-sync/tests/sync_simulation.rs` | Modified | **Necessary** | Adds required `AuthClient::verify_google_purchase` trait method stub on `SimAuthClient`. |

### 2. Sync Server & Google Play Billing Backend (`sync-server/`)

| File | Status | Verdict | Rationale |
| --- | --- | --- | --- |
| `sync-server/migrations/0010_google_play_billing.sql` | Added | **Necessary** | D1 migration adding unique partial index on active `google_play` purchase tokens, persistent `revoked_google_purchases` anti-replay table, and `google_purchase_token`/`google_revoked` columns on `pending_account_deletions`. |
| `sync-server/src/googleBilling.ts` | Added | **Necessary** | Implements `POST /v1/billing/google/verify` (Android Publisher API v3 verification + v1 acknowledgement), `POST /v1/webhooks/google-rtdn` (OIDC-pinned Pub/Sub push verification + idempotent event processing), cross-provider guards, and `cancelGooglePlaySubscriptionByToken` for account deletion. |
| `sync-server/src/index.ts` | Modified | **Necessary** | Mounts `/v1/webhooks/google-rtdn` and authenticated `/v1/billing/google/verify` routes. |
| `sync-server/src/types.ts` | Modified | **Necessary** | Adds Google Play env bindings (`GOOGLE_PLAY_*`, `GOOGLE_RTDN_*`) and `GoogleVerifyRequest` interface. |
| `sync-server/src/entitlements.ts` | Modified | **Necessary** | Registers `'google_play'` as a paid provider alongside `'apple'` and `'polar'` across `makeEntitlementInfo`, `checkSyncEntitlement`, and `handleStartTrial` anti-abuse guards. |
| `sync-server/src/appleBilling.ts` | Modified | **Necessary** | Protects active/trialing/past-due-in-grace `'google_play'` subscriptions from being overwritten by Apple verify calls or unsolicited Apple webhooks. |
| `sync-server/src/polar.ts` | Modified | **Necessary** | Prevents Polar checkout creation and unsolicited Polar webhooks from clobbering active `'google_play'` subscriptions. |
| `sync-server/src/oauth.ts` | Modified | **Necessary** | Backfills `trial_claims` for `'google_play'` users on account deletion and durably cancels active Google Play subscriptions via `pending_account_deletions` (with schema-missing fallback for pre-0010 test schemas). |
| `sync-server/src/maintenance.ts` | Modified | **Necessary** | Adds 9-day retention cleanup (`GOOGLE_PLAY_BILLING_EVENT_RETENTION_MS`) for `billing_events` rows with `provider = 'google_play'`. |
| `sync-server/src/cloudPage.ts` | Modified | **Necessary** | Renders `'google_play'` subscription status/past-due details and implements Google Play policy-mandated web cloud account deletion (`DELETE /v1/account` with typed `DELETE` confirmation) on `/premium`. |
| `sync-server/src/legalPages.ts` | Modified | **Necessary** | Updates `/privacy`, `/terms`, and `/support` for Google Play Console compliance (in-app & web account deletion URL, Google Play subscription management & terms). |
| `sync-server/README.md` | Modified | **Necessary** | Documents new Google Play routes, environment variables/secrets, and daily cron cleanup retention. |
| `sync-server/test/googleBilling.test.ts` | Added | **Necessary** | Comprehensive unit/integration test suite covering Google Play purchase verification, RTDN Pub/Sub OIDC auth, replay protection, cross-provider guards, and account deletion cancellation. |
| `sync-server/test/appleBilling.test.ts` | Modified | **Necessary** | Updates legal page compliance test assertions to verify Android/Google Play and web deletion link presence while preserving App Store compliance checks. |
| `sync-server/test/migrationsHelper.ts` | Modified | **Necessary** | Registers `0010_google_play_billing.sql` in `ALL_MIGRATIONS` so all worker tests run against the full schema. |

### 3. Cross-Platform Client Settings (`src/`, `ios/`)

| File | Status | Verdict | Rationale |
| --- | --- | --- | --- |
| `src/features/settings/SettingsPage.tsx` | Modified | **Necessary** | Displays `"Managed via Google Play"`, Google Play past-due renewal instructions, and accurate account-deletion warning when a Desktop user holds an Android-purchased subscription. |
| `ios/RemApp/Features/Settings/SettingsView.swift` | Modified | **Necessary** | Maps `"google_play"` to `"Google Play"` in `CloudSyncFormatter.billingProviderDisplayName` and adds past-due copy so iOS users subscribed via Android see accurate billing provenance. |

### 4. Release Automation & Developer Tooling (`release-please-config.json`, `tools/`)

| File | Status | Verdict | Rationale |
| --- | --- | --- | --- |
| `release-please-config.json` | Modified | **Necessary** | Adds `android/version.properties` (`type: "generic"`) to `extra-files` so Release Please keeps Android `VERSION_NAME` synchronized with Node, Rust, Tauri, and iOS. |
| `tools/build-android-jni.sh` | Added | **Necessary** | Builds 16 KB ELF page-aligned 64-bit `librem_ffi.so` (`arm64-v8a`, `x86_64`) via `cargo-ndk` and generates UniFFI Kotlin bindings (`android/core-ffi/src/main/generated/`). |
| `tools/check-android-env.sh` | Added | **Necessary** | Validates local JDK 17+, Android SDK, NDK r27+, `cmake`, `ninja`, `cargo-ndk`, and 64-bit Rust targets with actionable diagnostics. |
| `tools/test-release-tools.mjs` | Modified | **Necessary** | Enforces Release Please version sync with `android/version.properties`, deterministic monotonic 32-bit `VERSION_CODE` bounds, `minSdk = 34` / `targetSdk = 35` / `compileSdk = 35`, 64-bit ABIs, JNA >= 5.17.0 (16 KB alignment), Auto Backup exclusions, Network Security Config pinning, and R8 keep rules. |

### 5. Documentation & GitHub Pages Site (`README.md`, `docs/`, `site/`)

| File | Status | Verdict | Rationale |
| --- | --- | --- | --- |
| `README.md` | Modified | **Necessary** | Documents Android architecture, local dev commands (`check-android-env.sh`, `build-android-jni.sh`), repo layout, and explicitly notes that Google Play upload activates only once maintainer workflow/secrets are configured. |
| `docs/CURRENT_STATE_AND_FUTURE_VISION.md` | Modified | **Necessary** | Updates the canonical product/architecture snapshot with the completed Android companion, supersedes the earlier Phase 6 APK-first note, and tracks remaining Play Console/CI maintainer items in Known Gaps. |
| `docs/fixtures/markdown_parity.json` | Added | **Necessary** | Shared 25-case cross-platform Markdown, Cloze, Furigana, LaTeX Math, Media, and Image Occlusion fixture actively exercised by `android/app/src/test/kotlin/com/shettyh/rem/markdown/MarkdownParityFixtureTest.kt`. |
| `docs/ANDROID_APP_PLAN.md` | Deleted | **Cleaned / Removed** | Obsolete branch-specific scratchpad (`feat/android-app` / `.worktrees/feat-android-app`) superseded by the shipped implementation, `android/README.md`, and `docs/CURRENT_STATE_AND_FUTURE_VISION.md`. No other files referenced it. |
| `docs/ANDROID_BRANCH_AUDIT.md` | Added | **Necessary** | Permanent audit record summarizing every non-`android/` change, cleanup decision, and maintainer follow-up. |
| `site/index.html` | Modified | **Cleaned / Adjusted** | Because `.github/workflows/pages.yml` auto-deploys `site/` on merge to `main`, refined Android copy across metadata, hero, features, download hub, and footer so Android is clearly presented as an **open-source preview (Google Play coming soon)** with source-build links (`Build preview from source`, `Browse Android source`) rather than implying a live Play Store download. |
| `site/showcase.js` | Modified | **Cleaned / Adjusted** | Hardened `detectPlatform()` to check both `navigator.userAgentData.platform` and `navigator.userAgent` for Android while keeping 5-tab switching, keyboard navigation, and desktop release asset resolution intact. |
| `site/styles.css` | Modified | **Necessary** | Updates `.platform-tabs` from 4 to 5 columns (`repeat(5, minmax(0, 1fr))`) and spans the 5th odd tab cleanly on mobile (`grid-column: 1 / -1`) so the Android tab renders without layout breakage. |

---

## Maintainer Follow-up Items (CI Wiring Status & External Provisioning)

1. **Root `.gitignore` — Applied:**
   - Android ignore rules (`android/.gradle/`, `android/.kotlin/`, `android/**/build/`, `android/local.properties`, `android/core-ffi/src/main/jniLibs/`, `android/core-ffi/src/main/generated/`, `*.jks`, `*.keystore`, `keystore.properties`) are now added to root `.gitignore` alongside `android/.gitignore`, while keeping currently tracked `android/core-ffi/src/main/generated/uniffi/rem_ffi/rem_ffi.kt` intact (optionally run `git rm --cached android/core-ffi/src/main/generated/uniffi/rem_ffi/rem_ffi.kt` if CI later regenerates Kotlin bindings unconditionally before unit tests).
2. **GitHub Actions Workflows & Dependabot — Applied:**
   - `.github/workflows/ci.yml`: sharded Android CI (`unit-and-lint` + `jni-and-release`, or `full` on shared Rust changes), `docs/fixtures/markdown_parity.json` scope trigger, expanded `release_tools_patterns`, and `dtolnay/rust-toolchain@stable` + `swatinem/rust-cache@v2` across all Android shards (so `android/settings.gradle.kts` resolves `rustls-platform-verifier` cleanly via `cargo metadata`).
   - `.github/workflows/build.yml`: ignores `android/**` and `tools/*android*.sh` in `paths-ignore`.
   - `.github/workflows/release.yml` & `.github/workflows/android-play.yml`: wires `android_play` alongside `ios_testflight`, with portable bash 16 KB ELF alignment verification (no GNU-only `awk` `strtonum()`) and graceful skipping when Play secrets are unset.
   - `.github/dependabot.yml`: adds weekly `gradle` updates for `/android`.
3. **`sync-server` Production Rollout (External Provisioning):**
   - `.github/workflows/sync-server-deploy.yml` will auto-apply `sync-server/migrations/0010_google_play_billing.sql` on merge to `main` (or run `wrangler d1 migrations apply rem-sync-auth --remote` manually).
   - Configure `GOOGLE_PLAY_PACKAGE_NAME`, `GOOGLE_PLAY_PRODUCT_ID`, `GOOGLE_RTDN_AUDIENCE`, `GOOGLE_RTDN_SERVICE_ACCOUNT_EMAIL`, and secret `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` per `sync-server/README.md` and `android/README.md`.
4. **Google Play Console, GitHub Actions Play Secrets & Post-Launch Website Update (External Provisioning):**
   - Create app `com.shettyh.rem` in Play Console, complete the first manual signed `.aab` upload, configure `rem_premium_yearly` (`yearly` base plan, Pause disabled) and Cloud Pub/Sub RTDN push subscription.
   - Add GitHub Actions secrets (`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`, `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON`) to activate automated Play uploads in `.github/workflows/android-play.yml`.
   - Once the Google Play Store listing is live, update the Android panel in `site/index.html` from **open-source preview / Build preview from source** to the live Google Play Store URL.
