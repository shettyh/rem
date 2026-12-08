#!/usr/bin/env bash
# Boot an iOS simulator with a bounded timeout and one clean shutdown+retry if
# a cold headless runner stalls during simulator boot/migration.
#
# Disables non-essential background iOS daemons (Spotlight knowledge, Apple
# Intelligence, Siri, Photos/Media analysis, Biome, iCloud, stock consumer
# daemons) via `simctl boot --disabledJob=...` so 3-vCPU CI runners don't spend
# 3-8 minutes thrashing CPU/RAM after data migration completes.
set -euo pipefail

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
  echo "Usage: $0 <simulator-udid>" >&2
  exit 2
fi

UDID="$1"

# Heavy consumer/indexing/ML daemons that are unneeded for XCTest/XCUITest and
# saturate headless 3-vCPU CI runners immediately after first boot.
# Explicitly preserves SpringBoard, CoreSimulator, testmanagerd, securityd,
# accessibility, WidgetKit (chronod), StoreKit (appstored), and networking.
DISABLED_JOBS=(
  com.apple.assistant_cdmd
  com.apple.assistant_service
  com.apple.assistantd
  com.apple.biomed
  com.apple.biomesyncd
  com.apple.bird
  com.apple.calaccessd
  com.apple.cloudd
  com.apple.cloudphotod
  com.apple.contactsd
  com.apple.corespotlightservice
  com.apple.email.maild
  com.apple.gamed
  com.apple.healthappd
  com.apple.healthd
  com.apple.homed
  com.apple.intelligencecontextd
  com.apple.intelligenceflowd
  com.apple.intelligenceplatformd
  com.apple.intelligencetasksd
  com.apple.knowledgeconstructiond
  com.apple.mediaanalysisd
  com.apple.mediaanalysisd.service
  com.apple.mlhostd
  com.apple.mlruntimed
  com.apple.musicd
  com.apple.newsd
  com.apple.parsecd
  com.apple.passd
  com.apple.photoanalysisd
  com.apple.proactiveeventtrackerd
  com.apple.siriactionsd
  com.apple.siriinferenced
  com.apple.siriknowledged
  com.apple.sirittsd
  com.apple.spotlightknowledged
  com.apple.spotlightknowledged.updater
  com.apple.suggestd
  com.apple.tipsd
  com.apple.triald
  com.apple.weatherd
)

DISABLED_JOB_ARGS=()
for job in "${DISABLED_JOBS[@]}"; do
  DISABLED_JOB_ARGS+=(--disabledJob="$job")
done

start_boot() {
  local boot_err=""
  if boot_err=$(xcrun simctl boot "$UDID" "${DISABLED_JOB_ARGS[@]}" 2>&1); then
    return 0
  fi
  # Ignore already-booted state; fall back to plain boot if an older simctl
  # rejects `--disabledJob`.
  if grep -qi "current state: Booted" <<< "$boot_err"; then
    return 0
  fi
  echo "Warning: slim boot with --disabledJob failed ($boot_err); falling back to standard boot..." >&2
  xcrun simctl boot "$UDID" 2>/dev/null || true
}

for attempt in 1 2; do
  echo "[$(date -u +%H:%M:%S)] Booting simulator $UDID (attempt $attempt/2)..."
  start_boot
  if python3 -c 'import subprocess, sys; subprocess.run(sys.argv[1:], timeout=180, check=True)' \
    xcrun simctl bootstatus "$UDID" -b; then
    echo "[$(date -u +%H:%M:%S)] Simulator $UDID ready."
    exit 0
  fi
  echo "[$(date -u +%H:%M:%S)] Simulator $UDID boot timed out on attempt $attempt; shutting down before retry..." >&2
  xcrun simctl shutdown "$UDID" || true
  sleep 5
done

echo "Failed to boot simulator $UDID after 2 attempts." >&2
exit 1
