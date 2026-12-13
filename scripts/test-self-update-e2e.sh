#!/usr/bin/env bash
# Real-process isolated self-update E2E regression test.
# Verifies: old PaxConnect.app -> pre-shutdown -> .terminateNow -> atomic swap -> relaunch new app -> stage cleanup.
# Never touches /Applications/PaxConnect.app or ~/Library/Application Support/Pax Connect/.
set -euo pipefail
cd "$(dirname "$0")/.."

APP_SRC="${1:-build/DerivedData/Build/Products/Debug/PaxConnect.app}"
if [ ! -d "$APP_SRC" ]; then
  echo "error: built app not found at $APP_SRC (run ./scripts/build-app.sh first)" >&2
  exit 1
fi

TMP_ROOT="$(mktemp -d /tmp/pax-update-e2e.XXXXXX)"
cleanup() { rm -rf "$TMP_ROOT"; }
trap cleanup EXIT

OLD_APP="$TMP_ROOT/PaxConnect.app"
STAGE_DIR="$TMP_ROOT/stage"
STAGED_APP="$STAGE_DIR/PaxConnect.app"
MARKER="$TMP_ROOT/e2e-marker.txt"
LOG="$TMP_ROOT/updater.log"
DATA_DIR="$TMP_ROOT/data"
mkdir -p "$STAGE_DIR" "$DATA_DIR"

cp -cR "$APP_SRC" "$OLD_APP" 2>/dev/null || ditto "$APP_SRC" "$OLD_APP"
cp -cR "$APP_SRC" "$STAGED_APP" 2>/dev/null || ditto "$APP_SRC" "$STAGED_APP"
printf '%s\n' "$MARKER" > "$STAGED_APP/Contents/Resources/e2e-updated.txt"

echo "--- 启动隔离旧版 App 并触发真实自升级链路 ---"
PAX_DATA_DIR="$DATA_DIR" \
PAX_SELF_UPDATE_E2E_STAGED_APP="$STAGED_APP" \
PAX_SELF_UPDATE_E2E_MARKER="$MARKER" \
PAX_SELF_UPDATE_E2E_LOG="$LOG" \
"$OLD_APP/Contents/MacOS/PaxConnect" &
OLD_PID=$!

# Wait up to 10s for old PID to exit, atomic swap to complete, and new app to write marker.
deadline=$((SECONDS + 10))
while [ "$SECONDS" -lt "$deadline" ]; do
  if ! kill -0 "$OLD_PID" 2>/dev/null \
     && [ -f "$OLD_APP/Contents/Resources/e2e-updated.txt" ] \
     && [ -f "$MARKER" ] \
     && [ ! -d "$STAGE_DIR" ]; then
    break
  fi
  sleep 0.2
done

if kill -0 "$OLD_PID" 2>/dev/null; then
  kill -9 "$OLD_PID" 2>/dev/null || true
  echo "FAIL: old PaxConnect (PID $OLD_PID) did not exit within 10s" >&2
  [ -f "$LOG" ] && cat "$LOG" >&2
  exit 1
fi
if [ ! -f "$OLD_APP/Contents/Resources/e2e-updated.txt" ]; then
  echo "FAIL: atomic swap did not replace target app" >&2
  [ -f "$LOG" ] && cat "$LOG" >&2
  exit 1
fi
if [ ! -f "$MARKER" ]; then
  echo "FAIL: relaunched updated app did not write marker" >&2
  [ -f "$LOG" ] && cat "$LOG" >&2
  exit 1
fi
if [ -d "$STAGE_DIR" ]; then
  echo "FAIL: stage directory was not cleaned up after swap" >&2
  [ -f "$LOG" ] && cat "$LOG" >&2
  exit 1
fi

echo "PASS: self-update E2E succeeded ($(cat "$MARKER" | tr '\n' ' '))"
cat "$LOG"
