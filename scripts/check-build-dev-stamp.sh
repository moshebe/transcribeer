#!/usr/bin/env bash
# check-build-dev-stamp.sh — regression check for `make build-dev`.
#
# A failed signing step must not leave the bundle "up to date". The check:
#   1. builds the bundle,
#   2. changes the MCP server's .unsigned comparison copy so the next run
#      copies the binary again,
#   3. runs build-dev with an identity that doesn't exist, so codesign fails,
#   4. runs build-dev again: it must rebuild and sign, not report up to date.
#
# USAGE: scripts/check-build-dev-stamp.sh   (from the repository root)
set -euo pipefail

cd "$(dirname "$0")/.."
BUNDLE=gui/.build/Transcribeer.app

make --no-print-directory build-dev >/dev/null
printf 'changed' >> gui/.build/transcribeer-mcp.unsigned

if make --no-print-directory build-dev EFFECTIVE_IDENTITY="no such identity $$" >/dev/null 2>&1; then
    echo "FAIL: build-dev passed with an identity that doesn't exist" >&2
    exit 1
fi

output=$(make --no-print-directory build-dev)
if grep -q "up to date" <<<"$output"; then
    echo "FAIL: build-dev reported an unsigned bundle as up to date after a failed signing step" >&2
    exit 1
fi
codesign --verify --deep --strict "$BUNDLE"
echo "OK: after a failed signing step, build-dev rebuilt and signed the bundle"
