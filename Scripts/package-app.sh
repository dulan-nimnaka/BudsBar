#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

ARCH_MODE="${1:-arm64}"
SIGN_IDENTITY="${BUDSBAR_SIGN_IDENTITY:--}"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/BudsBar.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
INFO_PLIST_SRC="$ROOT_DIR/Sources/BudsBar/Resources/Info.plist"
APP_ICON_ICNS_SRC="$ROOT_DIR/Sources/BudsBar/Resources/AppIcon.icns"
APP_ICON_PNG_SRC="$ROOT_DIR/Sources/BudsBar/Resources/AppIcon.png"

"$ROOT_DIR/Scripts/build.sh" release "$ARCH_MODE"

if [[ "$ARCH_MODE" == "universal" ]]; then
  SPM_ROOT="${BUDSBAR_SPM_TMP:-/tmp/budsbar-spm}"
  BIN_SRC="$(swift build -c release --arch arm64 --arch x86_64 --disable-sandbox --cache-path "$SPM_ROOT/cache" --config-path "$SPM_ROOT/config" --security-path "$SPM_ROOT/security" --show-bin-path)/BudsBar"
else
  BIN_SRC="$ROOT_DIR/.build/release/BudsBar"
fi

if [[ ! -x "$BIN_SRC" ]]; then
  echo "Error: compiled binary not found at $BIN_SRC" >&2
  exit 1
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_SRC" "$MACOS_DIR/BudsBar"
cp "$INFO_PLIST_SRC" "$CONTENTS_DIR/Info.plist"
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"
chmod +x "$MACOS_DIR/BudsBar"

if [[ -f "$APP_ICON_ICNS_SRC" ]]; then
  cp "$APP_ICON_ICNS_SRC" "$RESOURCES_DIR/AppIcon.icns"
elif [[ -f "$APP_ICON_PNG_SRC" ]]; then
  ICONSET_TMP="$(mktemp -d "${TMPDIR:-/tmp}/budsbar-icon.XXXXXX")/AppIcon.iconset"
  mkdir -p "$ICONSET_TMP"
  for size in 16 32 128 256 512; do
    double=$((size * 2))
    sips -z "$size" "$size" "$APP_ICON_PNG_SRC" --out "$ICONSET_TMP/icon_${size}x${size}.png" >/dev/null
    sips -z "$double" "$double" "$APP_ICON_PNG_SRC" --out "$ICONSET_TMP/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET_TMP" -o "$RESOURCES_DIR/AppIcon.icns"
  rm -rf "$(dirname "$ICONSET_TMP")"
fi

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "Applying ad-hoc code signature (local unsigned/ad-hoc build; NOT Developer ID notarised)..."
  codesign --force --deep --sign - "$APP_BUNDLE"
else
  echo "Signing BudsBar.app with identity: $SIGN_IDENTITY"
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
fi

codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
file "$MACOS_DIR/BudsBar"
echo "Packaged app bundle: $APP_BUNDLE"
