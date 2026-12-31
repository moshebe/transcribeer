#!/usr/bin/env bash
# Build the tinyasr static library (Rust, zero dependencies) from a pinned
# commit and pack it as gui/Vendor/TinyASR.xcframework for SwiftPM.
#
# The xcframework is not in git. `make` targets and CI run this script first;
# it does nothing when the xcframework already matches the pinned commit.
#
# Needs: cargo (brew install rust), git, xcodebuild.
# To update tinyasr: change TINYASR_COMMIT here and the model revision in
# gui/Sources/TranscribeerCore/TinyASR/TinyASRModelCatalog.swift together,
# then run `make e2e`.
set -euo pipefail

TINYASR_REPO="https://github.com/dkaraush/tinyasr.git"
TINYASR_COMMIT="c2e03f26442ab2e4b9e14c3919a85eede2f86d84"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/gui/Vendor/TinyASR.xcframework"
STAMP="$OUT/.tinyasr-commit"
WORK="${TINYASR_WORK_DIR:-$ROOT/gui/.build/tinyasr}"
SRC="$WORK/src"

if [[ -f "$STAMP" && "$(cat "$STAMP")" == "$TINYASR_COMMIT" ]]; then
    exit 0
fi

if [[ "$(uname -m)" != "arm64" ]]; then
    echo "build-tinyasr: Apple Silicon only (found $(uname -m))" >&2
    exit 1
fi
for tool in cargo git xcodebuild; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "build-tinyasr: '$tool' not found. Install it (cargo: brew install rust)." >&2
        exit 1
    fi
done

echo "build-tinyasr: building tinyasr @ ${TINYASR_COMMIT:0:10}"

# The upstream repository holds every model file (several GB). A blobless,
# sparse checkout fetches only the Rust sources and the C headers.
if [[ ! -d "$SRC/.git" ]]; then
    rm -rf "$SRC"
    mkdir -p "$WORK"
    git clone --quiet --filter=blob:none --no-checkout "$TINYASR_REPO" "$SRC"
    git -C "$SRC" sparse-checkout set --no-cone '/Cargo.toml' '/LICENSE' '/src/' '/include/'
fi
git -C "$SRC" fetch --quiet --filter=blob:none origin "$TINYASR_COMMIT"
git -C "$SRC" checkout --quiet --detach "$TINYASR_COMMIT"

# Match the app's deployment target, or the linker warns on every build.
(
    cd "$SRC"
    MACOSX_DEPLOYMENT_TARGET=15.0 cargo build --release --features c-api --quiet
)
LIB="$SRC/target/release/libtinyasr.a"
if ! lipo -info "$LIB" | grep -q "arm64"; then
    echo "build-tinyasr: $LIB is not arm64" >&2
    exit 1
fi

HEADERS="$WORK/headers"
rm -rf "$HEADERS"
mkdir -p "$HEADERS"
cp "$SRC/include/tinyasr.h" "$SRC/include/tinylid.h" "$HEADERS/"
cat > "$HEADERS/module.modulemap" <<'EOF'
module TinyASR {
    header "tinyasr.h"
    header "tinylid.h"
    export *
}
EOF

rm -rf "$OUT"
mkdir -p "$(dirname "$OUT")"
xcodebuild -create-xcframework -library "$LIB" -headers "$HEADERS" -output "$OUT" >/dev/null
cp "$SRC/LICENSE" "$OUT/LICENSE"
printf '%s' "$TINYASR_COMMIT" > "$STAMP"
echo "build-tinyasr: wrote $OUT"
