#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$MACOS_DIR/.." && pwd)"

VERSION=""
OUTPUT_DIR="$REPO_ROOT/dist"
ARCH_MODE="universal"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="$2"
      shift 2
      ;;
    --output)
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --arch)
      ARCH_MODE="$2"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

if [[ -z "$VERSION" ]]; then
  VERSION="$(sed -n 's:.*<Version>\(.*\)</Version>.*:\1:p' "$REPO_ROOT/Directory.Build.props" | head -n 1 | tr -d '[:space:]')"
  VERSION="${VERSION:-1.0.3}"
fi

PARSED_ENV="$(python3 "$REPO_ROOT/scripts/parse-release-tag.py" --allow-bare --format shell "$VERSION")"
eval "$PARSED_ENV"

case "$OUTPUT_DIR" in
  /*) ;;
  *) OUTPUT_DIR="$(pwd)/$OUTPUT_DIR" ;;
esac

cd "$MACOS_DIR"

BUILD_FLAGS=(-c release)
case "$ARCH_MODE" in
  universal)
    BUILD_FLAGS+=(--arch arm64 --arch x86_64)
    SUFFIX="macos-universal"
    ;;
  arm64)
    BUILD_FLAGS+=(--arch arm64)
    SUFFIX="macos-arm64"
    ;;
  x86_64)
    BUILD_FLAGS+=(--arch x86_64)
    SUFFIX="macos-x64"
    ;;
  *)
    echo "Unsupported --arch: $ARCH_MODE (expected universal|arm64|x86_64)" >&2
    exit 1
    ;;
esac

echo "Building CreditShow $TAG (short=$SHORT_VERSION, build=$BUNDLE_VERSION, $SUFFIX)..."
swift build "${BUILD_FLAGS[@]}"
BIN_DIR="$(swift build "${BUILD_FLAGS[@]}" --show-bin-path)"

APP_BIN="$BIN_DIR/CreditShow"
BRIDGE_BIN="$BIN_DIR/CreditShowStatusLineBridge"

if [[ ! -x "$APP_BIN" ]] || [[ ! -x "$BRIDGE_BIN" ]]; then
  echo "Expected built binaries missing in $BIN_DIR" >&2
  exit 1
fi

mkdir -p "$OUTPUT_DIR"
APP_DIR="$OUTPUT_DIR/CreditShow.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$APP_BIN" "$APP_DIR/Contents/MacOS/CreditShow"
cp "$BRIDGE_BIN" "$APP_DIR/Contents/MacOS/CreditShowStatusLineBridge"
chmod 755 "$APP_DIR/Contents/MacOS/CreditShow" "$APP_DIR/Contents/MacOS/CreditShowStatusLineBridge"

# Generate AppIcon.icns from project concentric-ring vector renderer before signing
ICON_TMP="$(mktemp -d)"
trap 'rm -rf "$ICON_TMP"' EXIT
ICONSET_DIR="$ICON_TMP/AppIcon.iconset"
"$APP_DIR/Contents/MacOS/CreditShow" --render-app-icon "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
[[ -s "$APP_DIR/Contents/Resources/AppIcon.icns" ]] || { echo "Failed to generate AppIcon.icns" >&2; exit 1; }

cat > "$APP_DIR/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>CreditShow</string>
  <key>CFBundleExecutable</key>
  <string>CreditShow</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.syenzzz.creditshow</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>CreditShow</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$SHORT_VERSION</string>
  <key>CFBundleVersion</key>
  <string>$BUNDLE_VERSION</string>
  <key>CreditShowVersion</key>
  <string>$VERSION</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
EOF

plutil -lint "$APP_DIR/Contents/Info.plist"
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

ZIP_NAME="CreditShow-$TAG-$SUFFIX.zip"
ZIP_PATH="$OUTPUT_DIR/$ZIP_NAME"
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"

SHA256="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
SIZE="$(stat -f%z "$ZIP_PATH")"
echo "Packaged: $ZIP_PATH ($SIZE bytes, sha256:$SHA256)"
