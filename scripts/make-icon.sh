#!/bin/bash
# ./scripts/make-icon.sh [--accent '#RRGGBB' | --preset <name> | --all | --install]
set -euo pipefail
cd "$(dirname "$0")/.."
INSTALL=0
ARGS=()
for arg in "$@"; do
    if [ "$arg" = "--install" ]; then INSTALL=1; else ARGS+=("$arg"); fi
done
./scripts/swift-with-mark.sh scripts/make-icon.swift ${ARGS[@]+"${ARGS[@]}"}
for dir in .build/mark/*/; do
    [ -d "$dir/lodestar.iconset" ] && iconutil -c icns "$dir/lodestar.iconset" -o "$dir/lodestar.icns"
done
if [ "$INSTALL" = 1 ]; then
    OUT=.build/mark/international-orange
    [ -f "$OUT/lodestar.icns" ] || { echo "✕ --install ships International Orange; run without --accent/--preset"; exit 1; }
    cp "$OUT/lodestar.icns" packaging/lodestar.icns
    rm -rf packaging/Lodestar.icon
    cp -R "$OUT/Lodestar.icon" packaging/Lodestar.icon
    echo "→ packaging/lodestar.icns, packaging/Lodestar.icon"
    SITE="${LODESTAR_SITE:-../lodestar-site}"
    if [ -d "$SITE/app" ]; then
        cp "$OUT/icon.svg" "$SITE/app/icon.svg"
        cp "$OUT/mark.json" "$SITE/data/mark.json"
        echo "→ $SITE/app/icon.svg, $SITE/data/mark.json (not committed)"
    else
        echo "  no site checkout at $SITE; set LODESTAR_SITE to update it"
    fi
fi
