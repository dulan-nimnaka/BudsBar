#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

ARCH_MODE="${1:-arm64}"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/BudsBar.app"

if [[ ! -d "$APP_BUNDLE" ]]; then
  "$ROOT_DIR/Scripts/package-app.sh" "$ARCH_MODE"
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || echo '1.0.0')"
DMG_NAME="BudsBar-${VERSION}-${ARCH_MODE}.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"
DMG_ALIAS="$DIST_DIR/BudsBar.dmg"
STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/budsbar-dmg.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

cp -R "$APP_BUNDLE" "$STAGING_DIR/BudsBar.app"
ln -s /Applications "$STAGING_DIR/Applications"

rm -f "$DMG_PATH" "$DMG_ALIAS" "${DMG_PATH}.sha256"

echo "Creating compressed UDZO disk image: $DMG_PATH"
hdiutil create \
  -volname "BudsBar ${VERSION}" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

cp "$DMG_PATH" "$DMG_ALIAS"
hdiutil verify "$DMG_PATH"
shasum -a 256 "$DMG_PATH" | tee "${DMG_PATH}.sha256"
ls -lh "$DMG_PATH" "$DMG_ALIAS"
echo "Packaged DMG: $DMG_PATH"
