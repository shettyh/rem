#!/usr/bin/env bash
# Boot an iOS simulator with a bounded timeout and one clean shutdown+retry if
# a cold headless runner stalls during simulator boot/migration.
set -euo pipefail

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
  echo "Usage: $0 <simulator-udid>" >&2
  exit 2
fi

UDID="$1"

for attempt in 1 2; do
  echo "[$(date -u +%H:%M:%S)] Booting simulator $UDID (attempt $attempt/2)..."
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
