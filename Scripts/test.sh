#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

SPM_ROOT="${BUDSBAR_SPM_TMP:-/tmp/budsbar-spm}"
SPM_FLAGS=(
  --disable-sandbox
  --cache-path "$SPM_ROOT/cache"
  --config-path "$SPM_ROOT/config"
  --security-path "$SPM_ROOT/security"
)

CLT_TESTING_PLUGIN="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
DEV_DIR="$(xcode-select -p 2>/dev/null || true)"

echo "Running BudsBar Swift 6 automated test suite..."
if [[ "$DEV_DIR" == *"CommandLineTools"* ]] && [[ -d "$CLT_TESTING_PLUGIN" ]]; then
  swift test \
    --disable-xctest \
    --enable-swift-testing \
    "${SPM_FLAGS[@]}" \
    -Xswiftc -plugin-path \
    -Xswiftc "$CLT_TESTING_PLUGIN"
else
  swift test --disable-xctest --enable-swift-testing "${SPM_FLAGS[@]}"
fi
