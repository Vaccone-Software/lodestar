#!/bin/bash
# ./scripts/site-sync.sh [path/to/lodestar.app]
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-dist/lodestar.app}"
VERSION=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
SCHEMA=dist/lodestar-schema.json

"$APP/Contents/MacOS/lodestar" schema > "$SCHEMA.tmp"
python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$SCHEMA.tmp"
mv "$SCHEMA.tmp" "$SCHEMA"
echo "→ schema: $SCHEMA"

SITE="${LODESTAR_SITE:-../lodestar-site}"
if [ ! -d "$SITE/data" ]; then
    echo "  no site checkout at $SITE; set LODESTAR_SITE to update it"
    exit 0
fi
cp "$SCHEMA" "$SITE/data/schema.json"
CHANGED=$(git -C "$SITE" status --short -- data/schema.json | wc -l | tr -d ' ')
echo "→ site: schema (v$VERSION) written to $SITE, $CHANGED file(s) changed, not committed"
