#!/bin/bash
# scripts/render-gallery.sh [outdir]
# LODESTAR_RENDER_ONLY=launcher,keep-source scripts/render-gallery.sh
set -uo pipefail
cd "$(dirname "$0")/.."

OUT=${1:-.build/gallery}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)

if ! build=$(swift build --build-tests 2>&1); then
    echo "$build" | grep -E "error" | head -20
    echo "✕ the tests do not build"
    exit 1
fi
BIN=$(swift build --show-bin-path)
BUNDLE="$BIN/LodestarAppTests.xctest"
[ -d "$BUNDLE" ] || BUNDLE=$(ls -d "$BIN"/*PackageTests.xctest 2>/dev/null | head -1)

LODESTAR_RENDER="$OUT" xcrun xctest -XCTest LodestarAppTests.RenderGalleryTests "$BUNDLE" 2>&1 \
    | grep -E "gallery:|error|Executed|✕|not rendered" | grep -v "^Test Suite"
count=$(ls "$OUT"/*.png 2>/dev/null | wc -l | tr -d ' ')
echo "→ $count pictures in $OUT; open $OUT/gallery/index.html"
