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
INFO_PLIST_SRC="$ROOT_DIR/Sources/BudsBar/Resources/Info.plist"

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
mkdir -p "$MACOS_DIR"

cp "$BIN_SRC" "$MACOS_DIR/BudsBar"
cp "$INFO_PLIST_SRC" "$CONTENTS_DIR/Info.plist"
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"
chmod +x "$MACOS_DIR/BudsBar"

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
