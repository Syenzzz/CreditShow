#!/usr/bin/env bash
set -euo pipefail

export CREDITSHOW_DISABLE_UPDATE_CHECK=1

usage() {
  cat >&2 <<'EOF'
Usage: smoke-test.sh <app_bundle_path> <preview_output_dir> [--expected-version <ver>] [--skip-previews]
EOF
}

APP_PATH=""
PREVIEW_DIR=""
EXPECTED_VERSION=""
SKIP_PREVIEWS=0
POS_COUNT=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --expected-version)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "Missing value for --expected-version" >&2
        usage
        exit 1
      fi
      EXPECTED_VERSION="$2"
      shift 2
      ;;
    --expected-version=*)
      EXPECTED_VERSION="${1#*=}"
      if [[ -z "$EXPECTED_VERSION" ]]; then
        echo "Empty value for --expected-version" >&2
        usage
        exit 1
      fi
      shift
      ;;
    --skip-previews)
      SKIP_PREVIEWS=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
    *)
      POS_COUNT=$((POS_COUNT + 1))
      if [[ "$POS_COUNT" -eq 1 ]]; then
        APP_PATH="$1"
      elif [[ "$POS_COUNT" -eq 2 ]]; then
        PREVIEW_DIR="$1"
      else
        echo "Unexpected positional argument: $1" >&2
        usage
        exit 1
      fi
      shift
      ;;
  esac
done

APP_PATH="${APP_PATH:-dist-mac/CreditShow.app}"
PREVIEW_DIR="${PREVIEW_DIR:-preview-output}"

if [[ ! -d "$APP_PATH" ]]; then
  echo "App bundle directory not found: $APP_PATH (cwd: $(pwd))" >&2
  exit 1
fi

APP_PATH="$(cd "$(dirname "$APP_PATH")" && pwd -P)/$(basename "$APP_PATH")"
mkdir -p "$PREVIEW_DIR"
PREVIEW_DIR="$(cd "$PREVIEW_DIR" && pwd -P)"

APP_BIN="$APP_PATH/Contents/MacOS/CreditShow"
BRIDGE_BIN="$APP_PATH/Contents/MacOS/CreditShowStatusLineBridge"
INFO_PLIST="$APP_PATH/Contents/Info.plist"
ICON_ICNS="$APP_PATH/Contents/Resources/AppIcon.icns"
REPORT_FILE="$PREVIEW_DIR/report.txt"

RAW_SANDBOX="$(mktemp -d /tmp/creditshow-smoke.XXXXXX)"
SANDBOX="$(cd "$RAW_SANDBOX" && pwd -P)"
TRACKED_PIDS=""
READY_PID=""

register_pid() {
  local pid="$1"
  if [[ -n "$pid" ]]; then
    TRACKED_PIDS="${TRACKED_PIDS} ${pid}"
  fi
}

kill_stray_smoke_app_processes() {
  python3 - "$APP_BIN" <<'PY' >/dev/null 2>&1 || true
import os, signal, subprocess, sys
target = sys.argv[1]
out = subprocess.check_output(["ps", "-axo", "pid=,command="], text=True)
for line in out.splitlines():
    parts = line.strip().split(None, 1)
    if len(parts) != 2:
        continue
    pid_str, cmd = parts
    if cmd == target or cmd.startswith(target + " "):
        try:
            os.kill(int(pid_str), signal.SIGTERM)
        except OSError:
            pass
PY
}

cleanup() {
  local pid
  for pid in $TRACKED_PIDS; do
    if kill -0 "$pid" 2>/dev/null; then
      kill -TERM "$pid" 2>/dev/null || true
    fi
  done
  local any_alive=0
  for pid in $TRACKED_PIDS; do
    if kill -0 "$pid" 2>/dev/null; then
      any_alive=1
      break
    fi
  done
  if [[ "$any_alive" -eq 1 ]]; then
    sleep 1
    for pid in $TRACKED_PIDS; do
      if kill -0 "$pid" 2>/dev/null; then
        kill -KILL "$pid" 2>/dev/null || true
      fi
    done
  fi
  kill_stray_smoke_app_processes
  rm -rf "$SANDBOX"
}
trap cleanup EXIT

log() {
  printf '%s\n' "$1" | tee -a "$REPORT_FILE"
}

dump_sanitized_log() {
  local label="$1"
  local file="$2"
  if [[ ! -s "$file" ]]; then
    return 0
  fi
  log "  --- ${label} (sanitized tail) ---"
  python3 - "$file" <<'PY' | tee -a "$REPORT_FILE" >&2
import re, sys
with open(sys.argv[1], "r", encoding="utf-8", errors="replace") as f:
    lines = f.read().splitlines()[-40:]
patterns = [
    (re.compile(r"(?i)(bearer\s+|sk-ant-|sk-)[A-Za-z0-9._-]+"), r"\1[REDACTED]"),
    (re.compile(r"(?i)(token|password|secret|apikey|api_key)([\"']?\s*[:=]\s*[\"']?)[^\s\"',}]+"), r"\1\2[REDACTED]"),
]
for line in lines:
    for pat, repl in patterns:
        line = pat.sub(repl, line)
    print("  " + line)
PY
}

stop_pid_cleanly() {
  local pid="$1"
  local label="$2"
  kill -TERM "$pid" 2>/dev/null || true
  local i
  for i in $(seq 1 20); do
    if ! kill -0 "$pid" 2>/dev/null; then
      wait "$pid" 2>/dev/null || true
      return 0
    fi
    sleep 0.25
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -KILL "$pid" 2>/dev/null || true
    echo "CreditShow (${label}, pid=${pid}) did not terminate cleanly on SIGTERM" >&2
    return 1
  fi
  wait "$pid" 2>/dev/null || true
  return 0
}

wait_for_ready_file() {
  local ready_file="$1"
  local expected_ver="$2"
  local timeout_secs="$3"
  local expected_pid="$4"
  local stdout_log="$5"
  local stderr_log="$6"
  local max_ticks=$((timeout_secs * 5))
  local tick
  READY_PID=""

  for tick in $(seq 1 "$max_ticks"); do
    if [[ -n "$expected_pid" ]] && ! kill -0 "$expected_pid" 2>/dev/null; then
      echo "CreditShow (pid=${expected_pid}) exited before writing ready signal: ${ready_file}" >&2
      dump_sanitized_log "stdout" "$stdout_log"
      dump_sanitized_log "stderr" "$stderr_log"
      return 1
    fi
    if [[ -s "$ready_file" ]]; then
      set +e
      local parsed_pid
      parsed_pid="$(python3 - "$ready_file" "$expected_ver" "$expected_pid" <<'PY'
import json, sys
ready_path, expected_ver, expected_pid = sys.argv[1], sys.argv[2], sys.argv[3]
with open(ready_path, "r", encoding="utf-8") as f:
    data = json.load(f)
assert data.get("windowReady") is True, f"windowReady != True: {data}"
assert data.get("statusBarReady") is True, f"statusBarReady != True: {data}"
assert data.get("mainLoopReady") is True, f"mainLoopReady != True: {data}"
pid = data.get("pid")
assert isinstance(pid, int) and not isinstance(pid, bool) and pid > 0, f"invalid pid: {data}"
if expected_pid:
    assert pid == int(expected_pid), f"ready pid mismatch: expected={expected_pid} got={pid}"
ver = data.get("version")
assert ver == expected_ver, f"ready version mismatch: expected={expected_ver!r} got={ver!r}"
print(pid)
PY
)"
      local py_rc=$?
      set -e
      if [[ "$py_rc" -eq 0 && -n "$parsed_pid" ]]; then
        READY_PID="$parsed_pid"
        return 0
      fi
      echo "Ready signal validation failed for ${ready_file}" >&2
      dump_sanitized_log "ready.json" "$ready_file"
      dump_sanitized_log "stdout" "$stdout_log"
      dump_sanitized_log "stderr" "$stderr_log"
      return 1
    fi
    sleep 0.2
  done

  echo "Timed out after ${timeout_secs}s waiting for ready signal: ${ready_file}" >&2
  dump_sanitized_log "stdout" "$stdout_log"
  dump_sanitized_log "stderr" "$stderr_log"
  return 1
}

: > "$REPORT_FILE"
log "=== CreditShow macOS Smoke Test & UI Preview Report ==="
log "Timestamp (UTC): $(date -u '+%Y-%m-%d %H:%M:%S')"
log "macOS Version: $(sw_vers -productVersion) ($(uname -m))"
log "App Bundle: $APP_PATH"
if [[ -n "$EXPECTED_VERSION" ]]; then
  log "Expected Version: $EXPECTED_VERSION"
fi
log "Skip Previews: $SKIP_PREVIEWS"
log ""

# ---------------------------------------------------------------------------
# 1. Bundle integrity, Info.plist, AppIcon.icns, Universal archs, minOS, sig
# ---------------------------------------------------------------------------
log "[1/5] Checking bundle structure, plist assertions, icon, architectures, minOS 13.0, and signature..."
[[ -x "$APP_BIN" ]] || { echo "Missing or non-executable binary: $APP_BIN" >&2; exit 1; }
[[ -x "$BRIDGE_BIN" ]] || { echo "Missing or non-executable bridge binary: $BRIDGE_BIN" >&2; exit 1; }
[[ -f "$INFO_PLIST" ]] || { echo "Missing Info.plist: $INFO_PLIST" >&2; exit 1; }
[[ -s "$ICON_ICNS" ]] || { echo "Missing or empty AppIcon.icns: $ICON_ICNS" >&2; exit 1; }

plutil -lint "$INFO_PLIST" | tee -a "$REPORT_FILE"

BUNDLE_CREDITSHOW_VERSION="$(python3 - "$INFO_PLIST" "$EXPECTED_VERSION" <<'PY'
import plistlib, re, sys

plist_path, expected_ver = sys.argv[1], sys.argv[2]
with open(plist_path, "rb") as f:
    plist = plistlib.load(f)

assert plist.get("CFBundleIdentifier") == "com.syenzzz.creditshow", f"CFBundleIdentifier mismatch: {plist.get('CFBundleIdentifier')!r}"
assert plist.get("CFBundleExecutable") == "CreditShow", f"CFBundleExecutable mismatch: {plist.get('CFBundleExecutable')!r}"
assert plist.get("CFBundleIconFile") == "AppIcon", f"CFBundleIconFile mismatch: {plist.get('CFBundleIconFile')!r}"
assert plist.get("LSMinimumSystemVersion") == "13.0", f"LSMinimumSystemVersion mismatch: {plist.get('LSMinimumSystemVersion')!r}"

lsui = plist.get("LSUIElement")
assert type(lsui) is bool and lsui is True, f"LSUIElement must be boolean True, got: {lsui!r}"

short_ver = plist.get("CFBundleShortVersionString")
assert isinstance(short_ver, str) and re.fullmatch(r"\d+\.\d+\.\d+", short_ver), (
    f"CFBundleShortVersionString must match ^\\d+\\.\\d+\\.\\d+$ without prerelease suffix, got: {short_ver!r}"
)

bundle_ver = plist.get("CFBundleVersion")
assert isinstance(bundle_ver, str) and re.fullmatch(r"\d+", bundle_ver) and int(bundle_ver) > 0, (
    f"CFBundleVersion must be a positive integer string, got: {bundle_ver!r}"
)

cs_ver = plist.get("CreditShowVersion")
assert isinstance(cs_ver, str) and cs_ver.strip() == cs_ver and len(cs_ver) > 0, (
    f"CreditShowVersion missing or invalid: {cs_ver!r}"
)
assert cs_ver.split("-", 1)[0] == short_ver, (
    f"CFBundleShortVersionString ({short_ver!r}) does not match base of CreditShowVersion ({cs_ver!r})"
)
if expected_ver:
    assert cs_ver == expected_ver, f"CreditShowVersion mismatch: expected={expected_ver!r} actual={cs_ver!r}"

print(cs_ver)
PY
)"

PLIST_SUMMARY="$(python3 - "$INFO_PLIST" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    p = plistlib.load(f)
print(f"CFBundleShortVersionString={p['CFBundleShortVersionString']}, CFBundleVersion={p['CFBundleVersion']}, CreditShowVersion={p['CreditShowVersion']}, LSMinimumSystemVersion={p['LSMinimumSystemVersion']}, LSUIElement={p['LSUIElement']}")
PY
)"
log "  Info.plist assertions: OK (${PLIST_SUMMARY})"

ICON_DECODED_PNG="$SANDBOX/app-icon-decoded.png"
ICON_SIPS_OUT="$(sips -g pixelWidth -g pixelHeight "$ICON_ICNS" 2>&1)"
sips -s format png "$ICON_ICNS" --out "$ICON_DECODED_PNG" >/dev/null
ICON_INFO="$(python3 - "$ICON_SIPS_OUT" "$ICON_DECODED_PNG" <<'PY'
import os, re, struct, sys

sips_out, png_path = sys.argv[1], sys.argv[2]
m_w = re.search(r"pixelWidth:\s*(\d+)", sips_out)
m_h = re.search(r"pixelHeight:\s*(\d+)", sips_out)
assert m_w and m_h, f"Unable to parse sips dimensions from AppIcon.icns: {sips_out!r}"
sw, sh = int(m_w.group(1)), int(m_h.group(1))
assert sw >= 16 and sh >= 16 and sw == sh, f"Invalid AppIcon.icns dimensions: {sw}x{sh}"

assert os.path.isfile(png_path) and os.path.getsize(png_path) > 0, "Decoded AppIcon PNG missing or empty"
with open(png_path, "rb") as f:
    sig = f.read(8)
    assert sig == b"\x89PNG\r\n\x1a\n", "Decoded AppIcon is not a valid PNG"
    _, chunk_type = struct.unpack(">I4s", f.read(8))
    assert chunk_type == b"IHDR", "Decoded AppIcon missing IHDR"
    pw, ph = struct.unpack(">II", f.read(8))
    assert pw >= 16 and ph >= 16 and pw == ph, f"Invalid decoded PNG dimensions: {pw}x{ph}"

print(f"{sw}x{sh}px (decoded PNG {pw}x{ph}px)")
PY
)"
log "  AppIcon.icns decode check: OK (${ICON_INFO}, $(stat -f%z "$ICON_ICNS") bytes)"

APP_ARCHS="$(lipo -info "$APP_BIN")"
BRIDGE_ARCHS="$(lipo -info "$BRIDGE_BIN")"
log "  CreditShow archs: $APP_ARCHS"
log "  Bridge archs:     $BRIDGE_ARCHS"

printf '%s\n' "$APP_ARCHS" | grep -q "arm64" || { echo "CreditShow missing arm64 slice" >&2; exit 1; }
printf '%s\n' "$APP_ARCHS" | grep -q "x86_64" || { echo "CreditShow missing x86_64 slice" >&2; exit 1; }
printf '%s\n' "$BRIDGE_ARCHS" | grep -q "arm64" || { echo "Bridge missing arm64 slice" >&2; exit 1; }
printf '%s\n' "$BRIDGE_ARCHS" | grep -q "x86_64" || { echo "Bridge missing x86_64 slice" >&2; exit 1; }

MINOS_REPORT="$(python3 - "$APP_BIN" "$BRIDGE_BIN" <<'PY'
import shutil, subprocess, sys

def extract_minos(output: str):
    in_build = False
    in_legacy = False
    for raw in output.splitlines():
        line = raw.strip()
        if line.startswith("cmd "):
            cmd_name = line.split(None, 1)[1].strip()
            in_build = (cmd_name == "LC_BUILD_VERSION")
            in_legacy = (cmd_name == "LC_VERSION_MIN_MACOSX")
            continue
        if in_build and line.startswith("minos "):
            return line.split(None, 1)[1].strip()
        if in_legacy and line.startswith("version "):
            return line.split(None, 1)[1].strip()
    return None

def inspect_slice(binary: str, arch: str):
    vtool = shutil.which("vtool")
    if vtool:
        proc = subprocess.run([vtool, "-arch", arch, "-show-build", binary], capture_output=True, text=True)
        if proc.returncode == 0:
            minos = extract_minos(proc.stdout)
            if minos is not None:
                return minos, "vtool"
    otool = shutil.which("otool")
    assert otool, "Neither vtool nor otool is available to check minimum macOS version"
    proc = subprocess.run([otool, "-arch", arch, "-l", binary], capture_output=True, text=True)
    assert proc.returncode == 0, f"otool failed for {binary} ({arch}): {proc.stderr}"
    minos = extract_minos(proc.stdout)
    assert minos is not None, f"Could not locate LC_BUILD_VERSION/LC_VERSION_MIN_MACOSX for {binary} ({arch})"
    return minos, "otool"

summary = []
for label, binary in [("CreditShow", sys.argv[1]), ("CreditShowStatusLineBridge", sys.argv[2])]:
    for arch in ("arm64", "x86_64"):
        minos, tool = inspect_slice(binary, arch)
        norm = minos[:-2] if minos.count(".") == 2 and minos.endswith(".0") else minos
        assert norm == "13.0", f"{label} ({arch}) min macOS version mismatch via {tool}: expected 13.0, got {minos!r}"
        summary.append(f"{label}[{arch}]={minos}({tool})")

print(", ".join(summary))
PY
)"
log "  Minimum macOS version: OK (${MINOS_REPORT})"

codesign --verify --deep --strict "$APP_PATH"
log "  Code signature: ad-hoc 签名有效（未经 Apple 公证）"
log ""

# ---------------------------------------------------------------------------
# 2. Claude StatusLine Bridge safety (unstable path reject) & full E2E loop
# ---------------------------------------------------------------------------
log "[2/5] Testing Claude StatusLine bridge unstable-path rejection and full special-path loop..."

# 2A: Verify unstable path is rejected when --allow-unstable-path-for-test is NOT passed
UNSTABLE_APP_BIN="$APP_BIN"
IS_TEMP_PATH="$(python3 - "$APP_PATH" <<'PY'
import os, sys
p = os.path.realpath(sys.argv[1])
prefixes = ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"]
tmpdir = os.environ.get("TMPDIR", "")
if tmpdir:
    td = os.path.realpath(tmpdir)
    if not td.endswith("/"):
        td += "/"
    prefixes.append(td)
print("1" if any(p.startswith(pref) for pref in prefixes) else "0")
PY
)"

if [[ "$IS_TEMP_PATH" != "1" ]]; then
  UNSTABLE_APP_COPY="$SANDBOX/unstable-copy/CreditShow.app"
  mkdir -p "$(dirname "$UNSTABLE_APP_COPY")"
  ditto "$APP_PATH" "$UNSTABLE_APP_COPY"
  UNSTABLE_APP_BIN="$UNSTABLE_APP_COPY/Contents/MacOS/CreditShow"
fi

UNSTABLE_DATA="$SANDBOX/unstable-data"
UNSTABLE_SETTINGS="$SANDBOX/unstable-home/.claude/settings.json"
UNSTABLE_USER_STATE="$SANDBOX/unstable-home/.claude.json"
mkdir -p "$(dirname "$UNSTABLE_SETTINGS")" "$UNSTABLE_DATA"

cat > "$UNSTABLE_SETTINGS" <<'EOF'
{
  "theme": "dark",
  "statusLine": {
    "type": "command",
    "command": "echo DO_NOT_MODIFY_ON_REJECT"
  }
}
EOF

cat > "$UNSTABLE_USER_STATE" <<'EOF'
{
  "oauthAccount": {
    "accountUuid": "smoke-reject-account",
    "emailAddress": "reject@example.com"
  }
}
EOF

UNSTABLE_BEFORE_SHA="$(shasum -a 256 "$UNSTABLE_SETTINGS" | awk '{print $1}')"
set +e
UNSTABLE_REJECT_OUT="$(CREDITSHOW_DATA_DIR="$UNSTABLE_DATA" \
  CREDITSHOW_CLAUDE_SETTINGS="$UNSTABLE_SETTINGS" \
  CREDITSHOW_CLAUDE_USER_STATE="$UNSTABLE_USER_STATE" \
  CREDITSHOW_DISABLE_UPDATE_CHECK=1 \
  "$UNSTABLE_APP_BIN" --install-claude-bridge 2>&1)"
UNSTABLE_REJECT_RC=$?
set -e

if [[ "$UNSTABLE_REJECT_RC" -eq 0 ]]; then
  echo "Expected --install-claude-bridge from temporary/unstable path to fail, but it succeeded! Output: $UNSTABLE_REJECT_OUT" >&2
  exit 1
fi

UNSTABLE_AFTER_SHA="$(shasum -a 256 "$UNSTABLE_SETTINGS" | awk '{print $1}')"
if [[ "$UNSTABLE_BEFORE_SHA" != "$UNSTABLE_AFTER_SHA" ]]; then
  echo "settings.json was modified despite unstable-path rejection!" >&2
  exit 1
fi

python3 - "$UNSTABLE_DATA" <<'PY'
import glob, os, sys
backups = glob.glob(os.path.join(sys.argv[1], "claude-statusline-backup*.json"))
assert len(backups) == 0, f"Unexpected backup created on rejected install: {backups}"
PY
log "  Unstable-path rejection (rc=${UNSTABLE_REJECT_RC}, settings untouched): OK"

# 2B: Full bridge loop under a directory with Chinese, spaces, and single quotes
SPECIAL_DIR="$SANDBOX/测试 目录 'bridge'"
mkdir -p "$SPECIAL_DIR"
SPECIAL_APP="$SPECIAL_DIR/CreditShow.app"
ditto "$APP_PATH" "$SPECIAL_APP"
SPECIAL_APP_BIN="$SPECIAL_APP/Contents/MacOS/CreditShow"

CLAUDE_DATA="$SPECIAL_DIR/claude-data"
CLAUDE_SETTINGS="$SPECIAL_DIR/claude-home/.claude/settings.json"
CLAUDE_USER_STATE="$SPECIAL_DIR/claude-home/.claude.json"
ORIG_SCRIPT="$SPECIAL_DIR/原状态栏 'hook'.sh"
mkdir -p "$(dirname "$CLAUDE_SETTINGS")" "$CLAUDE_DATA"

cat > "$ORIG_SCRIPT" <<'EOF'
#!/bin/sh
payload="$(cat)"
case "$payload" in
  *"smoke-session-1"*) printf '%s\n' "STDIN_PAYLOAD_OK" ;;
  *) printf '%s\n' "STDIN_PAYLOAD_MISSING" >&2; exit 9 ;;
esac
printf '%s\n' "ORIGINAL_STATUS_STDOUT"
printf '%s\n' "ORIGINAL_STATUS_STDERR" >&2
exit 7
EOF
chmod 755 "$ORIG_SCRIPT"

ORIGINAL_CMD="$(python3 - "$CLAUDE_SETTINGS" "$ORIG_SCRIPT" <<'PY'
import json, shlex, sys
settings_path, orig_script = sys.argv[1], sys.argv[2]
orig_cmd = shlex.quote(orig_script)
with open(settings_path, "w", encoding="utf-8") as f:
    json.dump(
        {
            "theme": "dark",
            "statusLine": {
                "type": "command",
                "command": orig_cmd,
            },
        },
        f,
        ensure_ascii=False,
        indent=2,
    )
print(orig_cmd)
PY
)"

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
CREDITSHOW_DISABLE_UPDATE_CHECK=1 \
  "$SPECIAL_APP_BIN" --install-claude-bridge --allow-unstable-path-for-test 2>&1 | tee -a "$REPORT_FILE"

BRIDGE_CMD="$(python3 - "$CLAUDE_SETTINGS" "$CLAUDE_DATA" "$ORIGINAL_CMD" <<'PY'
import glob, json, os, sys

settings_path, data_dir, orig_cmd = sys.argv[1], sys.argv[2], sys.argv[3]
with open(settings_path, "r", encoding="utf-8") as f:
    data = json.load(f)
assert data.get("theme") == "dark", f"Unrelated settings key lost: {data}"
cmd = data.get("statusLine", {}).get("command", "")
assert "CreditShowStatusLineBridge" in cmd, f"Unexpected statusLine command: {cmd!r}"

backups = glob.glob(os.path.join(data_dir, "claude-statusline-backup*.json"))
assert len(backups) == 1, f"Expected exactly 1 backup file in {data_dir}, found: {backups}"
with open(backups[0], "r", encoding="utf-8") as f:
    backup = json.load(f)
assert backup.get("hadStatusLine") is True, f"Backup hadStatusLine != True: {backup}"
assert os.path.realpath(backup.get("settingsPath", "")) == os.path.realpath(settings_path), (
    f"Backup settingsPath mismatch: {backup.get('settingsPath')!r} != {settings_path!r}"
)
restored = json.loads(backup.get("originalStatusLineRawJson") or "{}")
assert restored.get("command") == orig_cmd, f"Backup original command mismatch: {restored!r} != {orig_cmd!r}"

print(cmd)
PY
)"
log "  Installed statusLine command (special path): $BRIDGE_CMD"

SAMPLE_PAYLOAD='{
  "session_id": "smoke-session-1",
  "access_token": "secret-tok-12345",
  "api_key": "sk-ant-secret-999",
  "transcript_path": "/secret/path/transcript.jsonl",
  "email": "private-user@example.com",
  "rate_limits": {
    "five_hour": { "used_percentage": 22.5, "resets_at": 1760010000 },
    "seven_day": { "used_percentage": 38.0, "resets_at": 1760300000 }
  }
}'

PASSTHROUGH_STDOUT="$SANDBOX/passthrough.stdout"
PASSTHROUGH_STDERR="$SANDBOX/passthrough.stderr"
set +e
printf '%s' "$SAMPLE_PAYLOAD" | \
  CREDITSHOW_DATA_DIR="$CLAUDE_DATA" \
  CREDITSHOW_CLAUDE_SETTINGS="$CLAUDE_SETTINGS" \
  CREDITSHOW_CLAUDE_USER_STATE="$CLAUDE_USER_STATE" \
  CREDITSHOW_DISABLE_UPDATE_CHECK=1 \
  /bin/sh -c "$BRIDGE_CMD" >"$PASSTHROUGH_STDOUT" 2>"$PASSTHROUGH_STDERR"
PASSTHROUGH_RC=$?
set -e

if [[ "$PASSTHROUGH_RC" -ne 7 ]]; then
  echo "Expected passthrough exit code 7, got: $PASSTHROUGH_RC" >&2
  dump_sanitized_log "passthrough stdout" "$PASSTHROUGH_STDOUT"
  dump_sanitized_log "passthrough stderr" "$PASSTHROUGH_STDERR"
  exit 1
fi
grep -q "STDIN_PAYLOAD_OK" "$PASSTHROUGH_STDOUT" || {
  echo "Passthrough original command did not receive stdin payload" >&2
  dump_sanitized_log "passthrough stdout" "$PASSTHROUGH_STDOUT"
  exit 1
}
grep -q "ORIGINAL_STATUS_STDOUT" "$PASSTHROUGH_STDOUT" || {
  echo "Passthrough output missing original stdout" >&2
  dump_sanitized_log "passthrough stdout" "$PASSTHROUGH_STDOUT"
  exit 1
}
grep -q "ORIGINAL_STATUS_STDERR" "$PASSTHROUGH_STDERR" || {
  echo "Passthrough stderr missing original stderr" >&2
  dump_sanitized_log "passthrough stderr" "$PASSTHROUGH_STDERR"
  exit 1
}

SNAPSHOT_JSON="$CLAUDE_DATA/claude-statusline-snapshot.json"
[[ -f "$SNAPSHOT_JSON" ]] || { echo "Bridge did not write $SNAPSHOT_JSON" >&2; exit 1; }
python3 - "$SNAPSHOT_JSON" <<'PY'
import json, sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    raw = f.read()
snap = json.loads(raw)

assert snap.get("lastEventHadRateLimits") is True, f"Expected lastEventHadRateLimits=true, got: {snap}"
windows = snap.get("windows", [])
assert len(windows) == 2, f"Expected 2 quota windows, got: {windows}"
by_kind = {w["windowKind"]: w["remainingPercent"] for w in windows}
assert abs(by_kind["fiveHour"] - 77.5) < 0.01, f"Unexpected fiveHour remaining: {by_kind}"
assert abs(by_kind["sevenDay"] - 62.0) < 0.01, f"Unexpected sevenDay remaining: {by_kind}"

forbidden = [
    "secret-tok-12345",
    "sk-ant-secret-999",
    "transcript.jsonl",
    "private-user@example.com",
    "smoke@example.com",
    "smoke-test-account",
    "smoke-session-1",
]
for secret in forbidden:
    assert secret not in raw, f"Private field leaked into claude-statusline-snapshot.json: {secret!r}"
PY
log "  Bridge passthrough (stdin/stdout/stderr/rc=7) + sanitized snapshot write: OK"

CREDITSHOW_DATA_DIR="$CLAUDE_DATA" \
CREDITSHOW_CLAUDE_SETTINGS="$CLAUDE_SETTINGS" \
CREDITSHOW_CLAUDE_USER_STATE="$CLAUDE_USER_STATE" \
CREDITSHOW_DISABLE_UPDATE_CHECK=1 \
  "$SPECIAL_APP_BIN" --uninstall-claude-bridge 2>&1 | tee -a "$REPORT_FILE"

python3 - "$CLAUDE_SETTINGS" "$CLAUDE_DATA" "$ORIGINAL_CMD" <<'PY'
import glob, json, os, sys

settings_path, data_dir, orig_cmd = sys.argv[1], sys.argv[2], sys.argv[3]
with open(settings_path, "r", encoding="utf-8") as f:
    data = json.load(f)
assert data.get("theme") == "dark", f"Unrelated settings key lost after uninstall: {data}"
cmd = data.get("statusLine", {}).get("command", "")
assert cmd == orig_cmd, f"Restore failed: expected={orig_cmd!r}, got={cmd!r}"

backups = glob.glob(os.path.join(data_dir, "claude-statusline-backup*.json"))
assert len(backups) == 0, f"Backup file was not cleaned up after uninstall: {backups}"
PY
log "  Bridge uninstall + original statusLine restore + backup cleanup: OK"
log ""

# ---------------------------------------------------------------------------
# 3. Live launch, ready signal, single instance, restart lock, open -n, error
# ---------------------------------------------------------------------------
log "[3/5] Running live CreditShow.app launch, ready signal, single-instance, LaunchServices, and abnormal-exit tests..."

# Path A: Direct launch + ready signal
LIVE_DATA_DIR="$SANDBOX/live-data"
READY_FILE="$SANDBOX/ready.json"
mkdir -p "$LIVE_DATA_DIR" "$SANDBOX/live-claude-config" "$SANDBOX/live-codex-home"

CREDITSHOW_DATA_DIR="$LIVE_DATA_DIR" \
CREDITSHOW_DISABLE_UPDATE_CHECK=1 \
CREDITSHOW_READY_FILE="$READY_FILE" \
CLAUDE_CONFIG_DIR="$SANDBOX/live-claude-config" \
CODEX_HOME="$SANDBOX/live-codex-home" \
  "$APP_BIN" >"$SANDBOX/app.stdout.log" 2>"$SANDBOX/app.stderr.log" &
APP_PID=$!
register_pid "$APP_PID"

wait_for_ready_file "$READY_FILE" "$BUNDLE_CREDITSHOW_VERSION" 15 "$APP_PID" "$SANDBOX/app.stdout.log" "$SANDBOX/app.stderr.log"

LOCK_FILE="$LIVE_DATA_DIR/.instance.lock"
[[ -f "$LOCK_FILE" ]] || {
  echo "Single-instance lock not created: $LOCK_FILE" >&2
  dump_sanitized_log "stderr" "$SANDBOX/app.stderr.log"
  exit 1
}
log "  Path A direct launch ready (pid=${APP_PID}, version=${BUNDLE_CREDITSHOW_VERSION}, window/statusBar/mainLoop=true)"

# Second instance must exit quickly with code 0 while first instance stays alive
SECOND_READY_FILE="$SANDBOX/ready-second.json"
CREDITSHOW_DATA_DIR="$LIVE_DATA_DIR" \
CREDITSHOW_DISABLE_UPDATE_CHECK=1 \
CREDITSHOW_READY_FILE="$SECOND_READY_FILE" \
CLAUDE_CONFIG_DIR="$SANDBOX/live-claude-config" \
CODEX_HOME="$SANDBOX/live-codex-home" \
  "$APP_BIN" >"$SANDBOX/app2.stdout.log" 2>"$SANDBOX/app2.stderr.log" &
SECOND_PID=$!
register_pid "$SECOND_PID"

SECOND_EXITED=0
for _ in $(seq 1 50); do
  if ! kill -0 "$SECOND_PID" 2>/dev/null; then
    SECOND_EXITED=1
    break
  fi
  sleep 0.2
done
if [[ "$SECOND_EXITED" -ne 1 ]]; then
  kill -TERM "$SECOND_PID" 2>/dev/null || true
  echo "Second CreditShow instance did not exit within 10s under single-instance lock!" >&2
  dump_sanitized_log "second stdout" "$SANDBOX/app2.stdout.log"
  dump_sanitized_log "second stderr" "$SANDBOX/app2.stderr.log"
  exit 1
fi
set +e
wait "$SECOND_PID"
SECOND_RC=$?
set -e
if [[ "$SECOND_RC" -ne 0 ]]; then
  echo "Second CreditShow instance exited with non-zero code ${SECOND_RC} (expected 0)" >&2
  dump_sanitized_log "second stderr" "$SANDBOX/app2.stderr.log"
  exit 1
fi
if [[ -e "$SECOND_READY_FILE" ]]; then
  echo "Second CreditShow instance unexpectedly wrote ready signal: $SECOND_READY_FILE" >&2
  exit 1
fi
if ! kill -0 "$APP_PID" 2>/dev/null; then
  echo "First CreditShow instance died after second-instance wake attempt!" >&2
  dump_sanitized_log "first stderr" "$SANDBOX/app.stderr.log"
  exit 1
fi
FIRST_STATE="$(ps -p "$APP_PID" -o state= 2>/dev/null | tr -d '[:space:]')"
case "$FIRST_STATE" in
  Z*|"")
    echo "First CreditShow instance is not healthy (ps state=${FIRST_STATE:-missing})" >&2
    exit 1
    ;;
esac
log "  Second instance guard (rc=0, first pid=${APP_PID} alive state=${FIRST_STATE}): OK"

# Graceful SIGTERM and immediate restart to verify lock release
stop_pid_cleanly "$APP_PID" "first instance"
log "  Clean SIGTERM shutdown (first instance): OK"

RESTART_READY_FILE="$SANDBOX/ready-restart.json"
CREDITSHOW_DATA_DIR="$LIVE_DATA_DIR" \
CREDITSHOW_DISABLE_UPDATE_CHECK=1 \
CREDITSHOW_READY_FILE="$RESTART_READY_FILE" \
CLAUDE_CONFIG_DIR="$SANDBOX/live-claude-config" \
CODEX_HOME="$SANDBOX/live-codex-home" \
  "$APP_BIN" >"$SANDBOX/restart.stdout.log" 2>"$SANDBOX/restart.stderr.log" &
RESTART_PID=$!
register_pid "$RESTART_PID"

wait_for_ready_file "$RESTART_READY_FILE" "$BUNDLE_CREDITSHOW_VERSION" 15 "$RESTART_PID" "$SANDBOX/restart.stdout.log" "$SANDBOX/restart.stderr.log"
stop_pid_cleanly "$RESTART_PID" "restarted instance"
log "  Restart lock release & ready signal (pid=${RESTART_PID}): OK"

# Path B: LaunchServices `open -n` launch path
LS_DATA_DIR="$SANDBOX/ls-data"
LS_READY_FILE="$SANDBOX/ls-ready.json"
LS_STDOUT="$SANDBOX/ls-app.stdout.log"
LS_STDERR="$SANDBOX/ls-app.stderr.log"
mkdir -p "$LS_DATA_DIR" "$SANDBOX/ls-claude-config" "$SANDBOX/ls-codex-home"
: > "$LS_STDOUT"
: > "$LS_STDERR"

set +e
LS_OPEN_OUT="$(open -n \
  --env "CREDITSHOW_DATA_DIR=$LS_DATA_DIR" \
  --env "CREDITSHOW_DISABLE_UPDATE_CHECK=1" \
  --env "CREDITSHOW_READY_FILE=$LS_READY_FILE" \
  --env "CLAUDE_CONFIG_DIR=$SANDBOX/ls-claude-config" \
  --env "CODEX_HOME=$SANDBOX/ls-codex-home" \
  --stdout "$LS_STDOUT" \
  --stderr "$LS_STDERR" \
  "$APP_PATH" 2>&1)"
LS_OPEN_RC=$?
set -e

if [[ "$LS_OPEN_RC" -ne 0 ]]; then
  log "  LaunchServices open -n failed (rc=${LS_OPEN_RC}): ${LS_OPEN_OUT}"
  dump_sanitized_log "LaunchServices stdout" "$LS_STDOUT"
  dump_sanitized_log "LaunchServices stderr" "$LS_STDERR"
  echo "LaunchServices open -n launch failed (rc=${LS_OPEN_RC}): ${LS_OPEN_OUT}" >&2
  exit 1
fi

wait_for_ready_file "$LS_READY_FILE" "$BUNDLE_CREDITSHOW_VERSION" 15 "" "$LS_STDOUT" "$LS_STDERR"
LS_PID="$READY_PID"
register_pid "$LS_PID"

if ! kill -0 "$LS_PID" 2>/dev/null; then
  echo "LaunchServices instance (pid=${LS_PID}) exited right after ready signal!" >&2
  dump_sanitized_log "LaunchServices stderr" "$LS_STDERR"
  exit 1
fi
[[ -f "$LS_DATA_DIR/.instance.lock" ]] || {
  echo "LaunchServices instance did not create lock file: $LS_DATA_DIR/.instance.lock" >&2
  exit 1
}
stop_pid_cleanly "$LS_PID" "LaunchServices instance"
log "  Path B LaunchServices open -n launch & clean shutdown (pid=${LS_PID}): OK"

# Abnormal exit test: CREDITSHOW_DATA_DIR points beneath a regular file (triggers ENOTDIR for root & non-root)
BLOCKED_FILE="$SANDBOX/blocked-data-file"
printf 'not-a-directory\n' > "$BLOCKED_FILE"
BLOCKED_DATA_DIR="$BLOCKED_FILE/nested"
BLOCKED_READY_FILE="$SANDBOX/blocked-ready.json"

CREDITSHOW_DATA_DIR="$BLOCKED_DATA_DIR" \
CREDITSHOW_DISABLE_UPDATE_CHECK=1 \
CREDITSHOW_READY_FILE="$BLOCKED_READY_FILE" \
CLAUDE_CONFIG_DIR="$SANDBOX/live-claude-config" \
CODEX_HOME="$SANDBOX/live-codex-home" \
  "$APP_BIN" >"$SANDBOX/abnormal.stdout.log" 2>"$SANDBOX/abnormal.stderr.log" &
ABNORMAL_PID=$!
register_pid "$ABNORMAL_PID"

ABNORMAL_EXITED=0
for _ in $(seq 1 50); do
  if ! kill -0 "$ABNORMAL_PID" 2>/dev/null; then
    ABNORMAL_EXITED=1
    break
  fi
  sleep 0.2
done
if [[ "$ABNORMAL_EXITED" -ne 1 ]]; then
  kill -TERM "$ABNORMAL_PID" 2>/dev/null || true
  echo "CreditShow unexpectedly stayed running when CREDITSHOW_DATA_DIR was not writable/creatable!" >&2
  dump_sanitized_log "abnormal stdout" "$SANDBOX/abnormal.stdout.log"
  dump_sanitized_log "abnormal stderr" "$SANDBOX/abnormal.stderr.log"
  exit 1
fi
set +e
wait "$ABNORMAL_PID"
ABNORMAL_RC=$?
set -e
if [[ "$ABNORMAL_RC" -eq 0 ]]; then
  echo "Expected non-zero exit code when CREDITSHOW_DATA_DIR cannot be locked, got 0!" >&2
  dump_sanitized_log "abnormal stdout" "$SANDBOX/abnormal.stdout.log"
  dump_sanitized_log "abnormal stderr" "$SANDBOX/abnormal.stderr.log"
  exit 1
fi
if [[ -e "$BLOCKED_READY_FILE" ]]; then
  echo "Abnormal-exit instance unexpectedly wrote ready signal!" >&2
  exit 1
fi
if [[ ! -s "$SANDBOX/abnormal.stderr.log" ]]; then
  echo "Expected diagnostic stderr output on abnormal startup failure, but stderr was empty!" >&2
  exit 1
fi
log "  Abnormal startup exit (unwritable/blocked data dir -> rc=${ABNORMAL_RC}): OK"
log ""

# ---------------------------------------------------------------------------
# 4 & 5. Render and verify UI visual preview screenshots (unless skipped)
# ---------------------------------------------------------------------------
if [[ "$SKIP_PREVIEWS" -eq 1 ]]; then
  log "[4/5] Skipped UI preview rendering (--skip-previews)."
  log "[5/5] Skipped UI preview verification (--skip-previews)."
  log ""
  log "ALL MACOS SMOKE TESTS PASSED (--skip-previews)."
  exit 0
fi

log "[4/5] Rendering macOS UI preview screenshots..."
mkdir -p "$SANDBOX/preview-data" "$SANDBOX/preview-claude-config" "$SANDBOX/preview-codex-home"
CREDITSHOW_DATA_DIR="$SANDBOX/preview-data" \
CREDITSHOW_DISABLE_UPDATE_CHECK=1 \
CLAUDE_CONFIG_DIR="$SANDBOX/preview-claude-config" \
CODEX_HOME="$SANDBOX/preview-codex-home" \
  "$APP_BIN" --render-previews "$PREVIEW_DIR" 2>&1 | tee -a "$REPORT_FILE"
log ""

log "[5/5] Verifying rendered PNG dimensions, headers, and sips full decode..."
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

DECODE_TMP="$SANDBOX/preview-decode-check.bmp"
for name in "${EXPECTED_FILES[@]}"; do
  file="$PREVIEW_DIR/$name"
  [[ -f "$file" ]] || { echo "Missing preview image: $file" >&2; exit 1; }
  size="$(stat -f%z "$file")"
  [[ "$size" -gt 4096 ]] || { echo "Preview image unexpectedly small ($size bytes): $file" >&2; exit 1; }

  sips_out="$(sips -g pixelWidth -g pixelHeight "$file" 2>&1)"
  rm -f "$DECODE_TMP"
  sips -s format bmp "$file" --out "$DECODE_TMP" >/dev/null
  [[ -s "$DECODE_TMP" ]] || { echo "sips failed to decode preview PNG: $file" >&2; exit 1; }

  dims="$(python3 - "$file" "$sips_out" <<'PY'
import re, struct, sys

png_path, sips_out = sys.argv[1], sys.argv[2]
with open(png_path, "rb") as f:
    sig = f.read(8)
    assert sig == b"\x89PNG\r\n\x1a\n", f"Not a valid PNG: {png_path}"
    _, chunk_type = struct.unpack(">I4s", f.read(8))
    assert chunk_type == b"IHDR", f"Missing IHDR: {png_path}"
    w, h = struct.unpack(">II", f.read(8))
    assert w >= 200 and h >= 150, f"Unexpected dimensions {w}x{h}: {png_path}"

m_w = re.search(r"pixelWidth:\s*(\d+)", sips_out)
m_h = re.search(r"pixelHeight:\s*(\d+)", sips_out)
assert m_w and m_h, f"Unable to parse sips dimensions for {png_path}: {sips_out!r}"
sw, sh = int(m_w.group(1)), int(m_h.group(1))
assert sw == w and sh == h, f"sips dimensions {sw}x{sh} != PNG IHDR {w}x{h} for {png_path}"
print(f"{w}x{h}")
PY
)"
  log "  Verified $name: ${dims}px (${size} bytes, sips decoded)"
done

log ""
log "ALL MACOS SMOKE TESTS & UI PREVIEW CHECKS PASSED."
