#!/usr/bin/env bash
set -euo pipefail

APP_PATH="${1:-dist-mac/CreditShow.app}"
PREVIEW_DIR="${2:-preview-output}"

if [[ ! -d "$APP_PATH" ]]; then
  echo "App bundle directory not found: $APP_PATH (cwd: $(pwd))" >&2
  exit 1
fi

APP_PATH="$(cd "$(dirname "$APP_PATH")" && pwd)/$(basename "$APP_PATH")"
mkdir -p "$PREVIEW_DIR"
PREVIEW_DIR="$(cd "$PREVIEW_DIR" && pwd)"

APP_BIN="$APP_PATH/Contents/MacOS/CreditShow"
BRIDGE_BIN="$APP_PATH/Contents/MacOS/CreditShowStatusLineBridge"
INFO_PLIST="$APP_PATH/Contents/Info.plist"
REPORT_FILE="$PREVIEW_DIR/report.txt"

SANDBOX="$(mktemp -d /tmp/creditshow-smoke.XXXXXX)"
APP_PID=""

cleanup() {
  if [[ -n "$APP_PID" ]] && kill -0 "$APP_PID" 2>/dev/null; then
    kill -TERM "$APP_PID" 2>/dev/null || true
    sleep 1
    kill -KILL "$APP_PID" 2>/dev/null || true
  fi
  rm -rf "$SANDBOX"
}
trap cleanup EXIT

log() {
  echo "$1" | tee -a "$REPORT_FILE"
}

: > "$REPORT_FILE"
log "=== CreditShow macOS Smoke Test & UI Preview Report ==="
log "Timestamp (UTC): $(date -u '+%Y-%m-%d %H:%M:%S')"
log "macOS Version: $(sw_vers -productVersion) ($(uname -m))"
log "App Bundle: $APP_PATH"
log ""

# ---------------------------------------------------------------------------
# 1. Bundle integrity, Universal architecture, Info.plist & code signature
# ---------------------------------------------------------------------------
log "[1/5] Checking bundle structure, Universal architectures, and signature..."
[[ -x "$APP_BIN" ]] || { echo "Missing executable: $APP_BIN" >&2; exit 1; }
[[ -x "$BRIDGE_BIN" ]] || { echo "Missing bridge executable: $BRIDGE_BIN" >&2; exit 1; }
[[ -f "$INFO_PLIST" ]] || { echo "Missing Info.plist: $INFO_PLIST" >&2; exit 1; }

plutil -lint "$INFO_PLIST"
APP_ARCHS="$(lipo -info "$APP_BIN")"
BRIDGE_ARCHS="$(lipo -info "$BRIDGE_BIN")"
log "  CreditShow archs: $APP_ARCHS"
log "  Bridge archs:     $BRIDGE_ARCHS"

echo "$APP_ARCHS" | grep -q "arm64" || { echo "CreditShow missing arm64 slice" >&2; exit 1; }
echo "$APP_ARCHS" | grep -q "x86_64" || { echo "CreditShow missing x86_64 slice" >&2; exit 1; }
echo "$BRIDGE_ARCHS" | grep -q "arm64" || { echo "Bridge missing arm64 slice" >&2; exit 1; }
echo "$BRIDGE_ARCHS" | grep -q "x86_64" || { echo "Bridge missing x86_64 slice" >&2; exit 1; }

codesign --verify --deep --strict "$APP_PATH"
log "  Code signature: valid (ad-hoc)"
log ""

# ---------------------------------------------------------------------------
# 2. Claude StatusLine Bridge install -> passthrough & snapshot -> uninstall
# ---------------------------------------------------------------------------
log "[2/5] Testing Claude StatusLine bridge install, passthrough, and uninstall..."
CLAUDE_DATA="$SANDBOX/claude-data"
CLAUDE_SETTINGS="$SANDBOX/claude-home/.claude/settings.json"
CLAUDE_USER_STATE="$SANDBOX/claude-home/.claude.json"
mkdir -p "$(dirname "$CLAUDE_SETTINGS")" "$CLAUDE_DATA"

cat > "$CLAUDE_SETTINGS" <<'EOF'
{
  "theme": "dark",
  "statusLine": {
    "type": "command",
    "command": "echo ORIGINAL_STATUS_PASSTHROUGH"
  }
}
EOF

cat > "$CLAUDE_USER_STATE" <<'EOF'
{
  "oauthAccount": {
    "accountUuid": "smoke-test-account",
    "emailAddress": "smoke@example.com"
  }
}
EOF

CREDITSHOW_DATA_DIR="$CLAUDE_DATA" \
CREDITSHOW_CLAUDE_SETTINGS="$CLAUDE_SETTINGS" \
CREDITSHOW_CLAUDE_USER_STATE="$CLAUDE_USER_STATE" \
  "$APP_BIN" --install-claude-bridge | tee -a "$REPORT_FILE"

BRIDGE_CMD="$(python3 - "$CLAUDE_SETTINGS" <<'PY'
import json, sys
with open(sys.argv[1], 'r', encoding='utf-8') as f:
    data = json.load(f)
cmd = data.get('statusLine', {}).get('command', '')
assert 'CreditShowStatusLineBridge' in cmd, f'Unexpected statusLine command: {cmd}'
print(cmd)
PY
)"
log "  Installed statusLine command: $BRIDGE_CMD"

SAMPLE_PAYLOAD='{
  "session_id": "smoke-session-1",
  "rate_limits": {
    "five_hour": { "used_percentage": 22.5, "resets_at": 1760010000 },
    "seven_day": { "used_percentage": 38.0, "resets_at": 1760300000 }
  }
}'

PASSTHROUGH_OUT="$(printf '%s' "$SAMPLE_PAYLOAD" | \
  CREDITSHOW_DATA_DIR="$CLAUDE_DATA" \
  CREDITSHOW_CLAUDE_SETTINGS="$CLAUDE_SETTINGS" \
  CREDITSHOW_CLAUDE_USER_STATE="$CLAUDE_USER_STATE" \
  /bin/sh -c "$BRIDGE_CMD")"

echo "$PASSTHROUGH_OUT" | grep -q "ORIGINAL_STATUS_PASSTHROUGH" || {
  echo "Passthrough output missing original statusLine output: $PASSTHROUGH_OUT" >&2
  exit 1
}

SNAPSHOT_JSON="$CLAUDE_DATA/claude-statusline-snapshot.json"
[[ -f "$SNAPSHOT_JSON" ]] || { echo "Bridge did not write $SNAPSHOT_JSON" >&2; exit 1; }
python3 - "$SNAPSHOT_JSON" <<'PY'
import json, sys
with open(sys.argv[1], 'r', encoding='utf-8') as f:
    snap = json.load(f)
assert snap.get('lastEventHadRateLimits') is True, f'Expected lastEventHadRateLimits=true, got: {snap}'
windows = snap.get('windows', [])
assert len(windows) == 2, f'Expected 2 quota windows, got: {windows}'
by_kind = {w['windowKind']: w['remainingPercent'] for w in windows}
assert abs(by_kind['fiveHour'] - 77.5) < 0.01, f'Unexpected fiveHour remaining: {by_kind}'
assert abs(by_kind['sevenDay'] - 62.0) < 0.01, f'Unexpected sevenDay remaining: {by_kind}'
PY
log "  Bridge passthrough + snapshot write: OK"

CREDITSHOW_DATA_DIR="$CLAUDE_DATA" \
CREDITSHOW_CLAUDE_SETTINGS="$CLAUDE_SETTINGS" \
CREDITSHOW_CLAUDE_USER_STATE="$CLAUDE_USER_STATE" \
  "$APP_BIN" --uninstall-claude-bridge | tee -a "$REPORT_FILE"

python3 - "$CLAUDE_SETTINGS" <<'PY'
import json, sys
with open(sys.argv[1], 'r', encoding='utf-8') as f:
    data = json.load(f)
cmd = data.get('statusLine', {}).get('command', '')
assert cmd == 'echo ORIGINAL_STATUS_PASSTHROUGH', f'Restore failed, got: {cmd}'
PY
log "  Bridge uninstall + original statusLine restore: OK"
log ""

# ---------------------------------------------------------------------------
# 3. Live app launch smoke test (isolated HOME, LaunchAgent plist, single-instance lock)
# ---------------------------------------------------------------------------
log "[3/5] Running live CreditShow.app launch smoke test..."
FAKE_HOME="$SANDBOX/fake-home"
mkdir -p "$FAKE_HOME/Library/Application Support" "$FAKE_HOME/Library/LaunchAgents" "$FAKE_HOME/Library/Preferences" "$FAKE_HOME/Library/Caches"

HOME="$FAKE_HOME" \
CREDITSHOW_DISABLE_UPDATE_CHECK=1 \
  "$APP_BIN" >"$SANDBOX/app.stdout.log" 2>"$SANDBOX/app.stderr.log" &
APP_PID=$!

sleep 3
if ! kill -0 "$APP_PID" 2>/dev/null; then
  echo "CreditShow exited prematurely during startup!" >&2
  cat "$SANDBOX/app.stdout.log" >&2 || true
  cat "$SANDBOX/app.stderr.log" >&2 || true
  exit 1
fi

DEFAULT_DATA_DIR="$FAKE_HOME/Library/Application Support/CreditShow"
LOCK_FILE="$DEFAULT_DATA_DIR/.instance.lock"
PLIST_FILE="$FAKE_HOME/Library/LaunchAgents/com.syenzzz.creditshow.plist"

[[ -f "$LOCK_FILE" ]] || { echo "Single-instance lock not created: $LOCK_FILE" >&2; exit 1; }
[[ -f "$PLIST_FILE" ]] || { echo "LaunchAgent plist not created: $PLIST_FILE" >&2; exit 1; }
plutil -lint "$PLIST_FILE"
log "  App process alive (pid=$APP_PID), lock created, LaunchAgent plist valid"

# Verify second instance exits quickly due to single-instance lock
HOME="$FAKE_HOME" \
CREDITSHOW_DISABLE_UPDATE_CHECK=1 \
  "$APP_BIN" >"$SANDBOX/app2.stdout.log" 2>"$SANDBOX/app2.stderr.log" &
SECOND_PID=$!
sleep 2
if kill -0 "$SECOND_PID" 2>/dev/null; then
  kill -TERM "$SECOND_PID" 2>/dev/null || true
  echo "Second CreditShow instance did not exit under single-instance lock!" >&2
  exit 1
fi
log "  Single-instance lock guard: OK"

kill -TERM "$APP_PID"
for _ in $(seq 1 20); do
  if ! kill -0 "$APP_PID" 2>/dev/null; then
    break
  fi
  sleep 0.25
done
if kill -0 "$APP_PID" 2>/dev/null; then
  echo "CreditShow did not terminate cleanly on SIGTERM" >&2
  exit 1
fi
APP_PID=""
log "  Clean SIGTERM shutdown: OK"
log ""

# ---------------------------------------------------------------------------
# 4. Render UI visual preview screenshots (2x Retina PNGs)
# ---------------------------------------------------------------------------
log "[4/5] Rendering macOS UI preview screenshots..."
"$APP_BIN" --render-previews "$PREVIEW_DIR" | tee -a "$REPORT_FILE"
log ""

# ---------------------------------------------------------------------------
# 5. Verify all preview PNGs exist, have valid dimensions and non-empty pixels
# ---------------------------------------------------------------------------
log "[5/5] Verifying rendered PNG dimensions and integrity..."
EXPECTED_FILES=(
  "00-overview-sheet.png"
  "01-dock-right-vertical.png"
  "02-dock-top-horizontal.png"
  "03-dock-drag-and-edge-states.png"
  "04-detail-codex.png"
  "05-detail-claude-unconfigured.png"
  "06-detail-antigravity-missing.png"
  "07-order-popover.png"
  "08-update-dialog.png"
  "09-menubar-icons.png"
)

for name in "${EXPECTED_FILES[@]}"; do
  file="$PREVIEW_DIR/$name"
  [[ -f "$file" ]] || { echo "Missing preview image: $file" >&2; exit 1; }
  size="$(stat -f%z "$file")"
  [[ "$size" -gt 4096 ]] || { echo "Preview image unexpectedly small ($size bytes): $file" >&2; exit 1; }
  dims="$(python3 - "$file" <<'PY'
import struct, sys
with open(sys.argv[1], 'rb') as f:
    sig = f.read(8)
    assert sig == b'\x89PNG\r\n\x1a\n', f'Not a valid PNG: {sys.argv[1]}'
    chunk_len, chunk_type = struct.unpack('>I4s', f.read(8))
    assert chunk_type == b'IHDR', f'Missing IHDR: {sys.argv[1]}'
    w, h = struct.unpack('>II', f.read(8))
    assert w >= 200 and h >= 150, f'Unexpected dimensions {w}x{h}: {sys.argv[1]}'
    print(f'{w}x{h}')
PY
)"
  log "  Verified $name: ${dims}px (${size} bytes)"
done

log ""
log "ALL MACOS SMOKE TESTS & UI PREVIEW CHECKS PASSED."
