# rem Android Companion

Native Kotlin 2.1+ & Jetpack Compose (Material 3) Android app for `rem` (phones, foldables, and tablets; `minSdk = 34`, `targetSdk = 35`, `compileSdk = 35`, `com.shettyh.rem`, pure 64-bit `arm64-v8a` + `x86_64`), sharing 100% of the Rust `rem-core` (SQLite WAL + FSRS-7 `StudySession` + FTS5 + `.apkg` importer) and `rem-sync` (Cloudflare Cloud Sync) crates via UniFFI (`src-tauri/crates/rem-ffi`) and `rustls-platform-verifier`.

Distribution follows a single Google Play Store `.aab` path with day-1 Google Play Billing Library v7 (`rem_premium_yearly`) and full `sync-server` `'google_play'` verification, RTDN, and account deletion support — while automatically honoring existing cross-platform entitlements (30-day no-card trial, Polar, Apple StoreKit 2, and free self-hosted servers) via `fetch_account`.

## Local Toolchain Setup

### Prerequisites

- **JDK 17 or 21** (full JDK with `javac`; set `JAVA_HOME`)
- **Android SDK** with Platform 35 and Build Tools 35 (`export ANDROID_HOME=...`)
- **Android NDK r27+** (required for 16 KB ELF page-size alignment on Android 15+; e.g. `ndk;27.3.13750724`)
- **CMake & Ninja** (required to cross-compile `aws-lc-sys` in `rem-sync`)
- **Rust stable** with 64-bit Android targets and `cargo-ndk`:
  ```sh
  rustup target add aarch64-linux-android x86_64-linux-android
  cargo install cargo-ndk
  ```

Example macOS / Linux installation commands:

```sh
# macOS (Homebrew + Android SDK cmdline-tools)
brew install openjdk@21 cmake ninja
sdkmanager "platforms;android-35" "build-tools;35.0.0" "ndk;27.3.13750724"

# Linux (Debian / Ubuntu)
sudo apt-get install -y openjdk-21-jdk cmake ninja-build
sdkmanager "platforms;android-35" "build-tools;35.0.0" "ndk;27.3.13750724"
```

Verify everything with the repo preflight script:

```sh
bash tools/check-android-env.sh
```

## Build, Test & Run Locally

### 1. Build native JNI libraries & UniFFI Kotlin bindings

```sh
# Build 16 KB-aligned 64-bit debug .so libraries (arm64-v8a + x86_64) + Kotlin bindings
bash tools/build-android-jni.sh --debug --abis arm64-v8a,x86_64
```

Useful flags:
- `--debug` — debug Rust profile (omit for optimized Release `.so` libraries)
- `--abis arm64-v8a,x86_64` — comma-separated 64-bit ABIs (pass `--abis x86_64` for fast emulator-only runs)
- `--bindings-only` — skip Android NDK cross-compilation and generate `android/core-ffi/src/main/generated/uniffi/rem_ffi/rem_ffi.kt` from the host `rem-ffi` library (ideal for host JVM / Robolectric unit tests)

`android/settings.gradle.kts` automatically locates the `rustls-platform-verifier-android` Cargo-bundled Maven repository via `cargo metadata` inside `dependencyResolutionManagement.repositories` (and respects `RUSTLS_PLATFORM_VERIFIER_MAVEN_DIR` if overridden).

### 2. Run Gradle tests, UX Sweep suites, Lint & builds

Use the unified local CI runner (mirroring iOS CI stages):

```sh
# Fast local CI (release-tools + JVM/Robolectric unit & UX sweep suites + :app:lintDebug)
bash tools/ci-android.sh --fast

# Full CI (adds JNI build + R8 :app:assembleRelease + 16 KB ELF alignment verification)
bash tools/ci-android.sh --full
```

Or run individual Gradle tasks directly:

```sh
cd android

# Host JVM & Robolectric unit/Compose tests (uses TestRemApplication + FakeRemEngine)
./gradlew :core-ffi:testDebugUnitTest :app:testDebugUnitTest

# iOS-parity Quiet Paper UX & E2E flow sweep suites only
./gradlew :app:testDebugUnitTest --tests "com.shettyh.rem.ux.*"

# Android Lint (--no-daemon --max-workers=1 avoids AGP Compose lint-cache races)
./gradlew :app:lintDebug --no-daemon --max-workers=1

# Debug APK (side-by-side applicationId com.shettyh.rem.debug)
./gradlew :app:assembleDebug

# R8-minified Release APK / Play Store AAB
./gradlew :app:assembleRelease
./gradlew :app:bundleRelease
```

### 3. Verify 16 KB ELF page alignment on packaged APK / AAB

Google Play mandates 16 KB ELF `LOAD` alignment for all 64-bit native libraries (`librem_ffi.so` **and** JNA's `libjnidispatch.so`) with zero leaked 32-bit ABIs:

```sh
bash -euo pipefail -c '
  ARCHIVE="android/app/build/outputs/apk/release/app-release-unsigned.apk"
  TMP_DIR="$(mktemp -d)"
  trap "rm -rf \"$TMP_DIR\"" EXIT
  unzip -q "$ARCHIVE" "*.so" -d "$TMP_DIR"
  READELF="$(command -v llvm-readelf || command -v readelf)"
  while IFS= read -r so; do
    case "$so" in
      */arm64-v8a/*|*/x86_64/*) ;;
      *) echo "ERROR: unexpected non-64-bit ABI library: $so" >&2; exit 1 ;;
    esac
    "$READELF" -lW "$so" | awk -v f="$so" "
      \$1 == \"LOAD\" {
        align = strtonum(\$NF)
        if (align < 16384 || align % 16384 != 0) {
          printf \"ERROR: %s LOAD align=%s (<16384)\n\", f, \$NF > \"/dev/stderr\"
          exit 1
        }
        seen++
      }
      END { if (seen == 0) { printf \"ERROR: no LOAD segments in %s\n\", f > \"/dev/stderr\"; exit 1 } }
    "
    echo "OK 16KB: $so"
  done < <(find "$TMP_DIR" -name "*.so" | sort)
'
```

### 4. Local Release Signing (Optional)

Release signing reads either environment variables (`ANDROID_KEYSTORE_PATH`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`) or a gitignored `android/keystore.properties` file:

```properties
storeFile=/absolute/path/to/rem-upload.jks
storePassword=...
keyAlias=rem-upload
keyPassword=...
```

Generate a fresh upload keystore for Play App Signing:

```sh
keytool -genkeypair -v \
  -keystore rem-upload.jks \
  -keyalg RSA -keysize 4096 -validity 10000 \
  -alias rem-upload
```

### 5. Local Emulator Sync E2E

Debug builds include `android/app/src/debug/res/xml/network_security_config.xml` permitting cleartext HTTP solely to `127.0.0.1` and `localhost`. Forward a local `sync-server` port to the emulator and sign in via `DEV_AUTH_TOKEN` (`connect_dev_token`):

```sh
adb reverse tcp:8787 tcp:8787
# Then point Settings -> Cloud Sync -> Custom server at http://127.0.0.1:8787
```

## Versioning & Google Play Readiness

- **Release Please sync:** `android/version.properties` wraps `VERSION_NAME=X.Y.Z` in `# x-release-please-start-version` / `# x-release-please-end` markers and is registered in `release-please-config.json` (`"type": "generic"`). Do not edit versions manually.
- **Deterministic 32-bit `VERSION_CODE`:** Computed in `android/app/build.gradle.kts` as:
  ```text
  VERSION_CODE = major * 10_000_000 + minor * 100_000 + patch * 1_000 + buildOffset
  ```
  Enforced bounds: `major in 0..209`, `minor in 0..99`, `patch in 0..99`, `buildOffset in 0..999`, and `VERSION_CODE <= 2_100_000_000` (verified by `node tools/test-release-tools.mjs`). Pass `ANDROID_BUILD_OFFSET=<1..999>` (or `-PandroidBuildOffset=<1..999>`) for manual Play re-uploads of the same semver.
- **64-bit & 16 KB alignment:** `minSdk = 34`, `targetSdk = 35`, `compileSdk = 35`, `ndk.abiFilters = ["arm64-v8a", "x86_64"]`, `useLegacyPackaging = false`, `net.java.dev.jna:jna:5.17.0@aar`+, and `-Wl,-z,max-page-size=16384`.
- **R8 shrinking:** `:core-ffi/consumer-rules.pro` and `:app/proguard-rules.pro` keep `com.sun.jna.**`, `* implements com.sun.jna.**`, `uniffi.rem_ffi.**`, and `org.rustls.platformverifier.**`.
- **Auto Backup & Device Transfer safety:** `data_extraction_rules.xml` and `backup_rules.xml` exclude exact non-glob paths `domain="file" path="rem"` (live SQLite WAL + `sync_meta.device_id`) and `domain="file" path="datastore"` (Keystore-encrypted credentials) in **both** `<cloud-backup>` and `<device-transfer>`.
- **Network security:** Release `network_security_config.xml` pins `rem-sync.shettyh.fyi` to `<certificates src="system" />` only (no cleartext) and allows `system` + `user` CAs in `<base-config cleartextTrafficPermitted="false">` for self-hosted servers.
- **Play Payments policy:** Android UI hides external Polar checkout/portal URLs (`upgradeUrl`, `canSubscribePolar`, Polar `canManageBilling`) and offers native Google Play Billing + 30-day no-card trial while automatically honoring existing web/iOS/self-hosted entitlements via `fetch_account`.

## One-Time Google Play Console & Cloud Pub/Sub RTDN Setup

### 1. Create App Record & Perform the First Manual `.aab` Upload

1. In [Google Play Console](https://play.google.com/console), create the app record with package name **`com.shettyh.rem`**.
2. Opt in to **Play App Signing** (recommended default).
3. Build a signed release bundle locally (`bash tools/build-android-jni.sh --abis arm64-v8a,x86_64 && cd android && ./gradlew :app:bundleRelease`) and **manually upload the very first `.aab`** (`android/app/build/outputs/bundle/release/app-release.aab`) to the **Internal testing** track in Play Console.
   > **Important:** Google Play rejects automated Developer API uploads until at least one signed `.aab` has been uploaded manually through the Play Console UI to initialize Play App Signing and draft release state.

### 2. Configure the Subscription Product (`rem_premium_yearly`)

1. In Play Console → **Monetize with Play → Products → Subscriptions**, create subscription ID **`rem_premium_yearly`**.
2. Add base plan ID **`yearly`**:
   - Billing period: **1 year** (`$4.99/year`, auto-renewing)
   - Grace period: optional (supported by `sync-server` `SUBSCRIPTION_IN_GRACE_PERIOD`)
   - **Subscription Pause: Disabled** (`sync-server` fails closed on `SUBSCRIPTION_STATE_PAUSED` to keep cross-platform entitlement states clean).
3. Activate the base plan so `BillingClient.queryProductDetailsAsync` returns an active `offerToken`.

### 3. Data Safety & Account Deletion URL

In Play Console → **App content → Data safety**:
- Submit **`https://rem-sync.shettyh.fyi/premium`** as the **Delete account URL** (logged-in users can permanently delete their cloud account on `/premium` via `DELETE /v1/account`, in addition to in-app deletion inside Android **Settings → Cloud Sync**).
- Privacy Policy URL: `https://rem-sync.shettyh.fyi/privacy`
- Terms of Use URL: `https://rem-sync.shettyh.fyi/terms`
- Support URL: `https://rem-sync.shettyh.fyi/support`

### 4. Configure Cloud Pub/Sub Real-Time Developer Notifications (RTDN)

1. In Google Cloud Console (same GCP project linked to Play Console), enable **Google Play Android Developer API** (`androidpublisher.googleapis.com`) and **Cloud Pub/Sub API** (`pubsub.googleapis.com`).
2. Create a Pub/Sub topic (e.g. `projects/<gcp-project>/topics/rem-play-rtdn`) and grant **`google-play-developer-notifications@system.gserviceaccount.com`** the **Pub/Sub Publisher** (`roles/pubsub.publisher`) role on that topic.
3. In Play Console → **Monetize with Play → Monetization setup**, enter the full topic name (`projects/<gcp-project>/topics/rem-play-rtdn`) and send a test notification after configuring `sync-server`.
4. Create a dedicated GCP service account for Pub/Sub push authentication, e.g. **`play-rtdn-pusher@<gcp-project>.iam.gserviceaccount.com`**.
5. Create a **Push** subscription on the topic:
   - Endpoint URL: `https://rem-sync.shettyh.fyi/v1/webhooks/google-rtdn`
   - Enable **Enable authentication** (OIDC token):
     - Service account: `play-rtdn-pusher@<gcp-project>.iam.gserviceaccount.com`
     - Audience: `https://rem-sync.shettyh.fyi/v1/webhooks/google-rtdn`
   - `sync-server` verifies the OIDC JWT signature against Google's JWKS and pins `iss` (`https://accounts.google.com` / `accounts.google.com`), `aud === GOOGLE_RTDN_AUDIENCE`, `email_verified === true`, and exact `email === GOOGLE_RTDN_SERVICE_ACCOUNT_EMAIL`.

### 5. Create Google Play Android Developer API Service Account

1. In GCP IAM & Admin → Service Accounts, create a service account (e.g. `rem-play-api@<gcp-project>.iam.gserviceaccount.com`) and export a JSON key.
2. In Play Console → **Users and permissions → Invite new users**, invite that service account email and grant app-scoped permissions on `com.shettyh.rem`:
   - For `sync-server` billing verification/cancellation: **View financial data, orders, and cancellation survey responses** + **Manage orders and subscriptions**.
   - For GitHub Actions release uploads (either the same service account or a separate release-only service account): **Release to testing tracks** (and **Release apps to production** if promoting via workflow dispatch).

## Required Secrets (GitHub Actions & Cloudflare Wrangler)

### GitHub Actions Secrets (**Settings → Secrets and variables → Actions**)

| Secret | Description |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | Base64-encoded upload keystore (`base64 -i rem-upload.jks \| tr -d '\n'`) |
| `ANDROID_KEYSTORE_PASSWORD` | Upload keystore password |
| `ANDROID_KEY_ALIAS` | Upload key alias (e.g. `rem-upload`) |
| `ANDROID_KEY_PASSWORD` | Upload key password |
| `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` | Raw JSON key for the Play Developer API service account with release permissions |

### Cloudflare Wrangler Secrets & Vars (`sync-server/`)

First apply the Google Play D1 migration (`sync-server/migrations/0010_google_play_billing.sql`):

```sh
cd sync-server
npx wrangler d1 migrations apply rem-sync-auth --remote
```

Configure the runtime vars/secrets on the `sync-server` Worker:

| Variable / Secret | Value / Description |
| --- | --- |
| `GOOGLE_PLAY_PACKAGE_NAME` | `com.shettyh.rem` (var or secret) |
| `GOOGLE_PLAY_PRODUCT_ID` | `rem_premium_yearly` (var or secret) |
| `GOOGLE_RTDN_AUDIENCE` | `https://rem-sync.shettyh.fyi/v1/webhooks/google-rtdn` (var or secret) |
| `GOOGLE_RTDN_SERVICE_ACCOUNT_EMAIL` | `play-rtdn-pusher@<gcp-project>.iam.gserviceaccount.com` (var or secret) |
| `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` | `npx wrangler secret put GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` (GCP service account JSON with Play Developer API order/subscription permissions) |

---

## Maintainer Follow-Up Patches (Protected Paths)

The repository's `.gitignore` and `.github/workflows/*` files are protected paths and must be applied by the maintainer outside automated swarm runs. Apply the exact patches below after merging the Android branch.

### 1. `.gitignore`

Append the following Android ignore rules to root `.gitignore`:

```gitignore
# Android
android/.gradle/
android/**/build/
android/local.properties
android/core-ffi/src/main/jniLibs/
android/core-ffi/src/main/generated/
*.jks
*.keystore
keystore.properties
```

### 2. `.github/workflows/build.yml`

Add Android paths to `on.push.paths-ignore` (matching `'ios/**'`) so Android-only changes do not trigger desktop installer builds:

```yaml
    paths-ignore:
      - 'docs/**'
      - 'site/**'
      - 'ios/**'
      - 'android/**'
      - 'tools/build-android-jni.sh'
      - 'tools/check-android-env.sh'
      - 'tools/ci-android.sh'
      - 'sync-server/**'
      - 'skills/**'
      - '**.md'
      - 'LICENSE'
```

### 3. `.github/workflows/ci.yml`

Mirrors iOS's sharded CI matrix (`ios_matrix`) so Android PRs run JVM/Robolectric unit tests, Quiet Paper UX & flow sweeps (`AndroidNativeUXSweepTest` + `AndroidUXFlowSweepTest`), and Android Lint in parallel with the Rust JNI + R8 + 16 KB ELF verification shard:

1. In `jobs.changes.outputs`, add:
   ```yaml
      android: ${{ steps.filter.outputs.android }}
      android_matrix: ${{ steps.filter.outputs.android_matrix }}
   ```
2. In `jobs.changes` Python scope filter:
   - Extend `emit(flags, ios_ui=True, android_ui=True)` to emit `android_matrix`:
     ```python
              if android_ui:
                  android_targets = [
                      {"shard": "unit-and-lint", "label": "Unit · UX Sweep · Lint"},
                      {"shard": "jni-and-release", "label": "JNI · R8 · 16KB ELF"},
                  ]
              else:
                  android_targets = [
                      {"shard": "full", "label": "JNI · Unit · Lint · R8 16KB"},
                  ]
              android_matrix_json = json.dumps(android_targets, separators=(",", ":"))
              # Inside `with open(out_path, "a", encoding="utf-8") as f:`
              print(f"scope android_matrix={android_matrix_json}")
              f.write(f"android_matrix={android_matrix_json}\n")
     ```
   - Add `"android": True,` to `all_true`.
   - Extend `release_tools_patterns` with:
     ```python
              "release-please-config.json",
              "android/version.properties",
              "android/app/build.gradle.kts",
              "android/gradle/libs.versions.toml",
              "android/core-ffi/consumer-rules.pro",
              "android/app/proguard-rules.pro",
              "android/app/src/main/res/xml/**",
              "android/app/src/test/kotlin/com/shettyh/rem/ux/**",
              "android/app/src/main/kotlin/com/shettyh/rem/ui/navigation/RemNavHost.kt",
              ".github/workflows/android-play.yml",
     ```
   - Rename `ios_core_patterns` to `mobile_core_patterns` (same patterns covering `Cargo.toml`, `Cargo.lock`, and `rem-core`, `rem-sync`, `rem-sync-reduce`, `rem-ffi`, `uniffi-bindgen`) and compute Android change detection:
     ```python
          android_tool_patterns = [
              "tools/build-android-jni.sh",
              "tools/check-android-env.sh",
              "tools/ci-android.sh",
              ".github/workflows/ci.yml",
          ]
          android_ui_changed = any(
              path.startswith("android/")
              and not path.endswith(".md")
              and path != "android/version.properties"
              for path in files
          ) or matches(android_tool_patterns)
          android_changed = android_ui_changed or matches(mobile_core_patterns)
     ```
   - Add `"android": android_changed,` to `flags` and pass `android_ui=android_ui_changed` to `emit(...)`.
3. Add the sharded `android` job to `.github/workflows/ci.yml`:

```yaml
  android:
    name: Android (${{ matrix.label }})
    needs: changes
    if: needs.changes.outputs.android == 'true'
    runs-on: ubuntu-latest
    timeout-minutes: 35
    env:
      CARGO_PROFILE_DEV_DEBUG: '0'
      ANDROID_NDK_VERSION: '27.3.13750724'
    strategy:
      fail-fast: false
      matrix:
        include: ${{ fromJSON(needs.changes.outputs.android_matrix) }}
    steps:
      - uses: actions/checkout@v7

      - uses: actions/setup-node@v7
        if: matrix.shard != 'jni-and-release'
        with:
          node-version: 22

      - uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: '21'

      - uses: android-actions/setup-android@v3

      - name: Install Android SDK 35 & build tools
        run: |
          set -euo pipefail
          yes | sdkmanager --licenses >/dev/null || true
          sdkmanager "platforms;android-35" "build-tools;35.0.0"

      - name: Install Android NDK r27+, CMake & Ninja
        if: matrix.shard != 'unit-and-lint'
        run: |
          set -euo pipefail
          sudo apt-get update
          sudo apt-get install -y --no-install-recommends cmake ninja-build
          sdkmanager "ndk;${ANDROID_NDK_VERSION}"
          echo "ANDROID_NDK_HOME=${ANDROID_HOME}/ndk/${ANDROID_NDK_VERSION}" >> "$GITHUB_ENV"

      - uses: dtolnay/rust-toolchain@stable
        if: matrix.shard != 'unit-and-lint'
        with:
          targets: x86_64-linux-android

      - uses: swatinem/rust-cache@v2
        if: matrix.shard != 'unit-and-lint'
        with:
          workspaces: ./src-tauri -> target
          key: android-x86_64-debug-nodebug

      - name: Install cargo-ndk
        if: matrix.shard != 'unit-and-lint'
        uses: taiki-e/install-action@v2
        with:
          tool: cargo-ndk

      - uses: gradle/actions/setup-gradle@v4

      - name: Run Android CI shard (${{ matrix.shard }})
        env:
          SHARD: ${{ matrix.shard }}
        run: |
          set -euo pipefail
          case "$SHARD" in
            unit-and-lint)
              bash tools/ci-android.sh --fast
              ;;
            jni-and-release)
              bash tools/ci-android.sh --jni-release-only --debug-jni --abis x86_64
              ;;
            full)
              bash tools/ci-android.sh --full --debug-jni --abis x86_64
              ;;
            *)
              echo "::error::Unknown Android CI shard: $SHARD"
              exit 1
              ;;
          esac
```

### 4. `.github/workflows/release.yml`

Append the `android_play` job alongside `ios_testflight` (keeping `if:` free of `secrets` references — secret-presence gating lives inside step 1 of `android-play.yml` so unconfigured secrets never block Desktop/CLI/iOS releases):

```yaml
  android_play:
    if: needs.release_please.outputs.release_created == 'true'
    needs: release_please
    uses: ./.github/workflows/android-play.yml
    with:
      tag_name: ${{ needs.release_please.outputs.tag_name }}
    secrets: inherit
```

### 5. `.github/workflows/android-play.yml`

Create `.github/workflows/android-play.yml`:

```yaml
name: Android Google Play

# Builds the native Kotlin/Compose Android companion app (`android/`) backed by
# Release 64-bit `librem_ffi.so` libraries (`arm64-v8a`, `x86_64`) with 16 KB ELF
# alignment, signs the R8-minified `.aab`, verifies every `.so` inside the bundle,
# and uploads to Google Play Console.
#
# Called automatically by release.yml on v* releases (skipping gracefully if Play
# secrets are not yet configured) and callable manually via workflow_dispatch.
on:
  workflow_call:
    inputs:
      tag_name:
        description: 'Release git tag to build and upload (e.g. v1.5.5)'
        required: true
        type: string
      track:
        description: 'Google Play track (internal, alpha, beta, production)'
        required: false
        default: 'internal'
        type: string
      build_offset:
        description: 'Optional VERSION_CODE offset (0..999) for manual re-uploads'
        required: false
        default: '0'
        type: string
      dry_run:
        description: 'Build and verify AAB without uploading to Google Play'
        required: false
        default: false
        type: boolean
  workflow_dispatch:
    inputs:
      track:
        description: 'Google Play track'
        required: false
        default: 'internal'
        type: choice
        options:
          - internal
          - alpha
          - beta
          - production
      build_offset:
        description: 'Optional VERSION_CODE offset (0..999)'
        required: false
        default: '0'
        type: string
      dry_run:
        description: 'Build and verify AAB without uploading to Google Play'
        required: false
        default: false
        type: boolean

concurrency:
  group: android-play-${{ inputs.tag_name || github.ref }}
  cancel-in-progress: false

permissions:
  contents: read

jobs:
  play_release:
    name: Build & Upload Android AAB (${{ inputs.track || 'internal' }})
    runs-on: ubuntu-latest
    timeout-minutes: 45
    env:
      ANDROID_NDK_VERSION: '27.3.13750724'
    steps:
      - name: Check Android Play signing & upload secrets
        id: secrets_check
        env:
          EVENT_NAME: ${{ github.event_name }}
          DRY_RUN: ${{ inputs.dry_run }}
          ANDROID_KEYSTORE_BASE64: ${{ secrets.ANDROID_KEYSTORE_BASE64 }}
          ANDROID_KEYSTORE_PASSWORD: ${{ secrets.ANDROID_KEYSTORE_PASSWORD }}
          ANDROID_KEY_ALIAS: ${{ secrets.ANDROID_KEY_ALIAS }}
          ANDROID_KEY_PASSWORD: ${{ secrets.ANDROID_KEY_PASSWORD }}
          GOOGLE_PLAY_SERVICE_ACCOUNT_JSON: ${{ secrets.GOOGLE_PLAY_SERVICE_ACCOUNT_JSON }}
        run: |
          set -euo pipefail
          if [ "$DRY_RUN" = "true" ]; then
            echo "ready=true" >> "$GITHUB_OUTPUT"
            echo "can_sign=false" >> "$GITHUB_OUTPUT"
            exit 0
          fi

          missing=()
          for var in ANDROID_KEYSTORE_BASE64 ANDROID_KEYSTORE_PASSWORD ANDROID_KEY_ALIAS ANDROID_KEY_PASSWORD GOOGLE_PLAY_SERVICE_ACCOUNT_JSON; do
            if [ -z "${!var:-}" ]; then
              missing+=("$var")
            fi
          done

          if [ "${#missing[@]}" -gt 0 ]; then
            if [ "$EVENT_NAME" = "workflow_dispatch" ]; then
              echo "::error::Missing required GitHub secret(s) for Google Play upload: ${missing[*]}"
              exit 1
            fi
            echo "::notice::Skipping Google Play upload on release; missing secret(s): ${missing[*]}"
            echo "ready=false" >> "$GITHUB_OUTPUT"
            echo "can_sign=false" >> "$GITHUB_OUTPUT"
            exit 0
          fi

          echo "ready=true" >> "$GITHUB_OUTPUT"
          echo "can_sign=true" >> "$GITHUB_OUTPUT"

      - uses: actions/checkout@v7
        if: steps.secrets_check.outputs.ready == 'true'
        with:
          ref: ${{ inputs.tag_name || github.ref }}

      - uses: actions/setup-java@v4
        if: steps.secrets_check.outputs.ready == 'true'
        with:
          distribution: temurin
          java-version: '21'

      - uses: android-actions/setup-android@v3
        if: steps.secrets_check.outputs.ready == 'true'

      - name: Install Android SDK 35, NDK r27+ & build tools
        if: steps.secrets_check.outputs.ready == 'true'
        run: |
          set -euo pipefail
          sudo apt-get update
          sudo apt-get install -y --no-install-recommends cmake ninja-build
          yes | sdkmanager --licenses >/dev/null || true
          sdkmanager "platforms;android-35" "build-tools;35.0.0" "ndk;${ANDROID_NDK_VERSION}"
          echo "ANDROID_NDK_HOME=${ANDROID_HOME}/ndk/${ANDROID_NDK_VERSION}" >> "$GITHUB_ENV"

      - uses: dtolnay/rust-toolchain@stable
        if: steps.secrets_check.outputs.ready == 'true'
        with:
          targets: aarch64-linux-android,x86_64-linux-android

      - uses: swatinem/rust-cache@v2
        if: steps.secrets_check.outputs.ready == 'true'
        with:
          workspaces: ./src-tauri -> target
          key: android-release-64bit

      - name: Install cargo-ndk
        if: steps.secrets_check.outputs.ready == 'true'
        uses: taiki-e/install-action@v2
        with:
          tool: cargo-ndk

      - name: Build Release JNI libraries (arm64-v8a + x86_64) & Kotlin bindings
        if: steps.secrets_check.outputs.ready == 'true'
        run: bash tools/build-android-jni.sh --abis arm64-v8a,x86_64

      - uses: gradle/actions/setup-gradle@v4
        if: steps.secrets_check.outputs.ready == 'true'

      - name: Decode upload keystore
        if: steps.secrets_check.outputs.can_sign == 'true'
        env:
          ANDROID_KEYSTORE_BASE64: ${{ secrets.ANDROID_KEYSTORE_BASE64 }}
        run: |
          set -euo pipefail
          keystore_path="$RUNNER_TEMP/rem-upload.jks"
          printf '%s' "$ANDROID_KEYSTORE_BASE64" | tr -d '[:space:]' | base64 --decode > "$keystore_path"
          chmod 600 "$keystore_path"
          echo "ANDROID_KEYSTORE_PATH=$keystore_path" >> "$GITHUB_ENV"

      - name: Build Release AAB
        if: steps.secrets_check.outputs.ready == 'true'
        working-directory: android
        env:
          ANDROID_BUILD_OFFSET: ${{ inputs.build_offset || '0' }}
          ANDROID_KEYSTORE_PASSWORD: ${{ secrets.ANDROID_KEYSTORE_PASSWORD }}
          ANDROID_KEY_ALIAS: ${{ secrets.ANDROID_KEY_ALIAS }}
          ANDROID_KEY_PASSWORD: ${{ secrets.ANDROID_KEY_PASSWORD }}
        run: ./gradlew :app:bundleRelease --stacktrace

      - name: Verify 16 KB ELF alignment & 64-bit ABIs inside AAB
        if: steps.secrets_check.outputs.ready == 'true'
        run: |
          set -euo pipefail
          AAB="android/app/build/outputs/bundle/release/app-release.aab"
          test -f "$AAB"
          TMP_SO="$RUNNER_TEMP/android-aab-so"
          rm -rf "$TMP_SO" && mkdir -p "$TMP_SO"
          unzip -q "$AAB" "*.so" -d "$TMP_SO"
          READELF="$(find "${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt" -maxdepth 3 -name llvm-readelf | head -n 1)"
          test -n "$READELF"
          for expected in \
            "base/lib/arm64-v8a/librem_ffi.so" \
            "base/lib/x86_64/librem_ffi.so" \
            "base/lib/arm64-v8a/libjnidispatch.so" \
            "base/lib/x86_64/libjnidispatch.so"; do
            test -f "$TMP_SO/$expected"
          done
          while IFS= read -r so; do
            case "$so" in
              */arm64-v8a/*|*/x86_64/*) ;;
              *) echo "::error::Unexpected non-64-bit library in AAB: $so"; exit 1 ;;
            esac
            "$READELF" -lW "$so" | awk -v f="$so" '
              $1 == "LOAD" {
                align = strtonum($NF)
                if (align < 16384 || align % 16384 != 0) {
                  printf "::error::%s has LOAD alignment %s (< 16384)\n", f, $NF
                  exit 1
                }
                seen++
              }
              END { if (seen == 0) { printf "::error::No LOAD segments in %s\n", f; exit 1 } }
            '
            echo "Verified 16 KB ELF alignment: $so"
          done < <(find "$TMP_SO" -name "*.so" | sort)

      - name: Upload signed AAB to Google Play
        if: steps.secrets_check.outputs.can_sign == 'true' && !inputs.dry_run
        uses: r0adkll/upload-google-play@v1
        with:
          serviceAccountJsonPlainText: ${{ secrets.GOOGLE_PLAY_SERVICE_ACCOUNT_JSON }}
          packageName: com.shettyh.rem
          releaseFiles: android/app/build/outputs/bundle/release/app-release.aab
          track: ${{ inputs.track || 'internal' }}
          status: completed

      - name: Clean up signing keystore
        if: always()
        run: rm -f "$RUNNER_TEMP/rem-upload.jks"
```
