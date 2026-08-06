#!/usr/bin/env bash
# Build WiFi Locator as an arm64 macOS .app and optional DMG.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
APP="$DIST/WiFiLocator.app"
MACOS_DIR="$APP/Contents/MacOS"
RES_DIR="$APP/Contents/Resources"
SRC_DIR="$ROOT/Sources/WiFiLocator"

# Prefer full Xcode when available (SwiftUI macros require it).
if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
  export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi

SDK="$(xcrun --sdk macosx --show-sdk-path)"
MIN_OS="14.0"
TARGET="arm64-apple-macos${MIN_OS}"

echo "==> Cleaning previous build"
rm -rf "$APP"
mkdir -p "$MACOS_DIR" "$RES_DIR"

echo "==> Compiling (Apple Silicon / $TARGET)"
# shellcheck disable=SC2046
swiftc -O \
  -target "$TARGET" \
  -sdk "$SDK" \
  -parse-as-library \
  -framework SwiftUI \
  -framework AppKit \
  -framework CoreWLAN \
  -framework CoreLocation \
  -framework MapKit \
  -framework UniformTypeIdentifiers \
  -o "$MACOS_DIR/WiFiLocator" \
  $(find "$SRC_DIR" -name '*.swift' | sort)

echo "==> Assembling app bundle"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
echo -n 'APPL????' > "$APP/Contents/PkgInfo"

if [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
  cp "$ROOT/Resources/AppIcon.icns" "$RES_DIR/AppIcon.icns"
fi

echo "==> Ad-hoc code signing"
codesign --force --deep --sign - \
  --entitlements "$ROOT/Resources/WiFiLocator.entitlements" \
  "$APP"

echo "==> Verifying bundle"
codesign --verify --verbose=2 "$APP"
file "$MACOS_DIR/WiFiLocator"

echo "==> Built: $APP"

if [[ "${1:-}" == "dmg" || "${1:-}" == "--dmg" ]]; then
  "$ROOT/Scripts/package-dmg.sh"
fi
