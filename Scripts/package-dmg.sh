#!/usr/bin/env bash
# Create a drag-to-Applications DMG for WiFi Locator.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
APP="$DIST/WiFiLocator.app"
STAGE="$DIST/dmg-stage"
VOLUME_NAME="WiFi Locator"
DMG_RW="$DIST/WiFiLocator.rw.dmg"
DMG_FINAL="$DIST/WiFiLocator-1.0.0-arm64.dmg"

if [[ ! -d "$APP" ]]; then
  echo "App not found at $APP — run Scripts/build.sh first." >&2
  exit 1
fi

echo "==> Staging DMG contents"
rm -rf "$STAGE" "$DMG_RW" "$DMG_FINAL"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

echo "==> Creating compressed DMG"
hdiutil create \
  -volname "$VOLUME_NAME" \
  -srcfolder "$STAGE" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DMG_FINAL"

rm -rf "$STAGE"
echo "==> DMG ready: $DMG_FINAL"
ls -lh "$DMG_FINAL"
