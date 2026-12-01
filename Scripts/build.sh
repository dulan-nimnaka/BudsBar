#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

CONFIG="${1:-release}"
ARCH_MODE="${2:-arm64}"

case "$CONFIG" in
  debug|release) ;;
  *)
    echo "Usage: $0 [debug|release] [arm64|universal]" >&2
    exit 1
    ;;
esac

SPM_ROOT="${BUDSBAR_SPM_TMP:-/tmp/budsbar-spm}"
SPM_FLAGS=(
  --disable-sandbox
  --cache-path "$SPM_ROOT/cache"
  --config-path "$SPM_ROOT/config"
  --security-path "$SPM_ROOT/security"
)

if [[ "$ARCH_MODE" == "universal" ]]; then
  echo "Building BudsBar ($CONFIG, universal arm64 + x86_64)..."
  swift build -c "$CONFIG" --arch arm64 --arch x86_64 "${SPM_FLAGS[@]}"
  BIN_PATH="$(swift build -c "$CONFIG" --arch arm64 --arch x86_64 "${SPM_FLAGS[@]}" --show-bin-path)/BudsBar"
else
  echo "Building BudsBar ($CONFIG, arm64)..."
  swift build -c "$CONFIG" "${SPM_FLAGS[@]}"
  BIN_PATH=".build/$CONFIG/BudsBar"
fi

file "$BIN_PATH"
ls -lh "$BIN_PATH"
echo "Build succeeded: $BIN_PATH"
