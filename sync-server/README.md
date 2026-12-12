# `rem-sync-server`

Open-source (Apache-2.0) Cloudflare Workers + SQLite Durable Objects + D1 + R2 sync backend for [`rem`](../README.md).

Each authenticated user is physically isolated in their own SQLite-backed Durable Object (`UserSyncDO`) with media assets (`users/<userId>/assets/<sha256>`) and gzipped compacted snapshots (`users/<userId>/snapshots/<snapshotSeq>.json.gz`) stored in R2, and OAuth/session/entitlement records in D1.

## Endpoints

| Route | Purpose |
| --- | --- |
| `GET /health` | Liveness check |
| `GET /premium`, `GET /cloud` | rem Premium overview & logged-in web portal (trial activation, billing & web cloud account deletion) |
| `GET /privacy`, `GET /terms`, `GET /support` | Privacy Policy, Terms of Use & Support pages (App Store Connect, Google Play Console & in-app sheets) |
| `GET /v1/auth/providers` | Reports enabled sign-in providers (`google`, `apple`, `devToken`) |
| `GET /v1/auth/:provider/start` | Starts Google or Apple OAuth + PKCE login (`127.0.0.1` loopback, `rem://auth/callback`, or same-origin `/premium` & `/cloud`) |
| `GET\|POST /v1/auth/:provider/callback` | Verifies OIDC ID token (JWKS), upserts D1 account, issues one-time PKCE code |
| `POST /v1/auth/exchange` | Exchanges one-time code + PKCE `codeVerifier` for 15-min JWT + rotating refresh token |
| `POST /v1/auth/apple/native` | Verifies native iOS Sign in with Apple `identityToken` (JWKS + SHA-256 `nonce`), optionally exchanges `authorizationCode` for a revocable Apple refresh token, upserts D1 account, and issues a 15-min JWT + rotating refresh token |
| `POST /v1/auth/refresh` | Rotates refresh token (with family reuse detection) and issues a fresh access JWT |
| `POST /v1/auth/logout` | Revokes refresh token family |
| `GET /v1/account` | Returns authenticated account profile (`id`, `email`, `providers`, `authMethod`, structured `entitlement`, and legacy fields) |
| `DELETE /v1/account` | Permanently deletes user R2 assets, `UserSyncDO` storage, and D1 auth/entitlement records |
| `POST /v1/trial/start` | Opt-in start of the one-time no-card free trial (`TRIAL_DAYS`, default `30`) |
| `POST /v1/billing/polar/checkout` | Creates a Polar Checkout Session for rem Premium (`$5/year`) and returns `{ checkoutUrl }` |
| `POST /v1/billing/polar/portal` | Creates a Polar Customer Portal session for existing Polar subscribers and returns `{ portalUrl }` |
| `POST /v1/webhooks/polar` | Receives Polar subscription webhooks (Standard Webhooks HMAC-SHA256 verified + idempotent via `billing_events`) |
| `POST /v1/billing/apple/verify` | Verifies StoreKit 2 `signedTransactionInfo` JWS against Apple Root CA - G3 and activates `provider='apple'` entitlement |
| `POST /v1/webhooks/apple` | Receives App Store Server Notifications v2 (`signedPayload` JWS verified + idempotent via `billing_events`) |
| `POST /v1/billing/google/verify` | Verifies Google Play Billing `purchaseToken` + `productId` via `purchases.subscriptionsv2.get`, acknowledges pending purchases via v1 `:acknowledge`, and activates `provider='google_play'` entitlement |
| `POST /v1/webhooks/google-rtdn` | Receives Google Play Real-Time Developer Notifications via Pub/Sub push (OIDC JWT verified with pinned `iss`/`aud`/`email_verified`/`email` + idempotent via `billing_events`) |
| `GET /v1/sync/ws` | Upgrades to a Hibernatable WebSocket (`X-Rem-Device-Id` required) on `UserSyncDO` for real-time `{ type: "poke", latestSeq }` notifications to other devices (auto-responds `ping` → `pong` without waking the DO) |
| `GET /v1/bootstrap` | Streams the user's latest gzipped compacted snapshot from R2 (`Content-Encoding: gzip`, `X-Rem-Snapshot-Seq`; returns `404 no_snapshot` if none exists yet) |
| `POST /v1/sync` | Push local outbox ops (supports optional `Content-Encoding: gzip`) and pull remote ops after `sinceSeq` (returns `bootstrapRequired: true` + `snapshotSeq` when `sinceSeq` predates the pruned op tail) |
| `POST /v1/assets/missing` | Check which SHA-256 asset hashes are not yet stored |
| `PUT /v1/assets/:hash` | Upload content-addressed media asset (SHA-256 verified + quota checked) |
| `GET /v1/assets/:hash` | Stream immutable private media asset from R2 |

## Local development & tests

```bash
cd sync-server
npm install
npm test
```

To run locally with a dev bearer token (no OAuth setup required):

```bash
cat <<'EOF' > .dev.vars
DEV_AUTH_TOKEN=local-dev-secret
EOF
npm run dev
```

Send `Authorization: Bearer local-dev-secret` (default user `dev-user`) or `Authorization: Bearer local-dev-secret:<userId>` to isolate multiple test users locally.

## BYO Cloudflare deployment

```bash
cd sync-server
npm install
npx wrangler r2 bucket create rem-sync-assets
npx wrangler d1 create rem-sync-auth
# Update database_id in wrangler.toml, then apply migrations:
npx wrangler d1 migrations apply rem-sync-auth --remote
npx wrangler secret put JWT_SECRET
# Optional: dedicated secrets for trial abuse prevention & Apple refresh token encryption at rest
# (both fall back to JWT_SECRET if omitted, but dedicated keys are recommended for production)
npx wrangler secret put TRIAL_HMAC_SECRET               # HMAC-SHA256 key for non-PII trial_claims hashing
npx wrangler secret put APPLE_TOKEN_ENCRYPTION_KEY      # AES-256-GCM key material for provider_refresh_token at rest (enc:v2: HKDF+AAD)
# Optional: previous APPLE_TOKEN_ENCRYPTION_KEY retained during zero-downtime key rotation
# npx wrangler secret put APPLE_TOKEN_ENCRYPTION_KEY_PREV
# Optional: per-user requests/min limit for /v1/trial/start and /v1/billing/* (default: 30)
# Set in wrangler.toml [vars]: RATE_LIMIT_BILLING_PER_MIN = "30"
# Optional: self-hosted / local personal token auth ONLY (single-tenant).
# Automatically disabled when REQUIRE_SUBSCRIPTION="true" (unless ALLOW_DEV_AUTH_IN_PROD="true"),
# cannot target OAuth `usr_*` accounts, and is rejected on DELETE /v1/account.
npx wrangler secret put DEV_AUTH_TOKEN
# Optional: Google OAuth (register https://<worker>/v1/auth/google/callback)
npx wrangler secret put GOOGLE_CLIENT_ID
npx wrangler secret put GOOGLE_CLIENT_SECRET
# Optional: Sign in with Apple (register https://<worker>/v1/auth/apple/callback)
npx wrangler secret put APPLE_CLIENT_ID
npx wrangler secret put APPLE_TEAM_ID
npx wrangler secret put APPLE_KEY_ID
npx wrangler secret put APPLE_PRIVATE_KEY
# Optional: gate sync/R2 access behind rem Premium / trial (default: open for self-hosting)
npx wrangler secret put REQUIRE_SUBSCRIPTION # set to "true" to enforce entitlements (HTTP 402 otherwise)
npx wrangler secret put ALLOWED_EMAILS       # optional comma-separated owner/VIP emails always allowed to sync
npx wrangler secret put UPGRADE_URL          # optional pricing URL (e.g. https://rem-sync.shettyh.fyi/premium)
# Optional: Polar Merchant-of-Record billing for Desktop & Web ($5/year)
npx wrangler secret put POLAR_ACCESS_TOKEN   # Polar Organization Access Token (checkouts:write, customer_sessions:write, subscriptions:write)
npx wrangler secret put POLAR_PRODUCT_ID     # Polar annual rem Premium product UUID
npx wrangler secret put POLAR_WEBHOOK_SECRET # Polar Standard Webhooks endpoint secret
# Optional: set POLAR_API_BASE=https://sandbox-api.polar.sh for Polar Sandbox testing
# Optional: Apple StoreKit 2 IAP & App Store Server Notifications v2 ($4.99/year on iOS)
# Set in wrangler.toml [vars] or as secrets:
#   APPLE_BUNDLE_ID=com.shettyh.rem
#   APPLE_PRODUCT_ID=com.shettyh.rem.premium.yearly
#   APPLE_APP_ID=6837915213                # Numeric App Store Connect app ID (validated on Production ASN v2 webhooks)
#   APPLE_ENVIRONMENT=Production           # Fail-closed default is "Production". Route TestFlight to a staging Worker
#                                          # with "Sandbox"; during Apple App Review (which tests production binaries
#                                          # against Sandbox), temporarily allow "Production,Sandbox" only as needed
#                                          # rather than leaving Sandbox enabled permanently in production.
# Optional: Google Play Billing Library v7 & RTDN ($4.99/year on Android)
# Set in wrangler.toml [vars] or as secrets:
#   GOOGLE_PLAY_PACKAGE_NAME=com.shettyh.rem
#   GOOGLE_PLAY_PRODUCT_ID=rem_premium_yearly
#   GOOGLE_RTDN_AUDIENCE=https://rem-sync.shettyh.fyi/v1/webhooks/google-rtdn
#   GOOGLE_RTDN_SERVICE_ACCOUNT_EMAIL=play-rtdn-pusher@<gcp-project>.iam.gserviceaccount.com
npx wrangler secret put GOOGLE_PLAY_SERVICE_ACCOUNT_JSON # GCP service account JSON with Android Publisher API access
npm run deploy
```

## Scheduled maintenance, compaction & CI deploys

- **Cloud Sync v1.1 WASM compaction (`rem-sync-reduce`):** `UserSyncDO` bundles the pure-Rust `rem-sync-reduce` crate compiled to WebAssembly in `sync-server/src/wasm/`. Whenever uncompacted ops reach `COMPACT_AFTER_OPS` (default `5000`), `UserSyncDO` schedules a Durable Object `alarm()` that reduces ops in 500-op chunks into a gzipped compacted snapshot written to R2 at `users/<userId>/snapshots/<snapshotSeq>.json.gz` (served via `GET /v1/bootstrap`), then best-effort deletes the superseded snapshot. After changing `src-tauri/crates/rem-sync-reduce/`, regenerate the committed WASM bundle from the repo root with:
  ```bash
  bash tools/build-sync-wasm.sh
  # Verify freshness in CI without overwriting:
  bash tools/build-sync-wasm.sh --check
  ```
- **Op pruning (`ENABLE_OP_PRUNING`):** Controlled by `[vars]` in `wrangler.toml` (`ENABLE_OP_PRUNING = "true"`; unset behaves as `"false"`). When enabled, compaction deletes ops with `seq <= min(snapshotSeq, latestSeq - RETAIN_TAIL_OPS)` that are also older than `RETAIN_TAIL_DAYS` (defaults: `RETAIN_TAIL_OPS = 2000`, `RETAIN_TAIL_DAYS = 30`) and advances `min_retained_seq`. Under DO SQLite storage pressure (>80% of `MAX_DO_STORAGE_BYTES` during compaction, or when an incoming push would exceed `MAX_DO_STORAGE_BYTES`), already-compacted ops (`seq <= snapshotSeq`) are reclaimed oldest-first down to 50% headroom even if newer than `RETAIN_TAIL_DAYS` so accounts never deadlock on `413 storage_quota_exceeded`. Devices whose `sinceSeq < min_retained_seq` receive `bootstrapRequired: true` from `POST /v1/sync` and catch up via `GET /v1/bootstrap`.
- **Grace-period R2 orphan asset GC:** At the end of each compaction run, `UserSyncDO` unions asset hashes referenced by the compacted snapshot with any uncompacted tail ops (`seq > snapshotSeq`). Assets uploaded more than `ASSET_GC_GRACE_DAYS` ago (default `30` days) that are no longer referenced are batch-deleted from R2 and subtracted from `asset_usage`.
- **Daily auth/table cleanup:** `wrangler.toml` registers a daily cron trigger (`0 3 * * *`) invoking `scheduled()`, which purges expired `oauth_codes`, `oauth_states`, `consumed_apple_tokens`, `rate_limits`, old `billing_events` deduplication rows (Polar > 24h, Apple > 9d, Google Play > 9d), expired refresh tokens, and revoked refresh tokens past retention in bounded batches (preserving recent revocations for token-family reuse detection), and retries any incomplete `pending_account_deletions` entries (including Polar and Google Play subscription cancellation) with exponential backoff.
- **Keeping `wrangler.local.toml` in sync:** If you deploy with a gitignored `wrangler.local.toml` override, keep `[triggers]` (`crons = ["0 3 * * *"]`), `[vars]` (`ENABLE_OP_PRUNING`, `COMPACT_AFTER_OPS`, `RETAIN_TAIL_OPS`, `RETAIN_TAIL_DAYS`, `ASSET_GC_GRACE_DAYS`, `MAX_ASSET_BYTES`, `MAX_USER_QUOTA_BYTES`), and `workers_dev = false` / `preview_urls = false` aligned with `wrangler.toml` so scheduled cleanup, op pruning, and custom-domain isolation stay active in production.
- **Automated deploys (`.github/workflows/sync-server-deploy.yml`):** Pushes to `main` touching `sync-server/` (or manual `workflow_dispatch`) run typecheck + `@cloudflare/vitest-plugin`, apply remote D1 migrations, and deploy the Worker when `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID`, and `CLOUDFLARE_D1_DATABASE_ID` secrets are configured (and optionally smoke-check `vars.SYNC_SERVER_HEALTH_URL`). Forks without those secrets skip deploy cleanly.
