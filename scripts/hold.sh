#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
REPO="${REPO:-Vaccone-Software/lodestar}"

LIFT=0
if [ "${1:-}" = "--lift" ]; then
    LIFT=1
    shift
fi
VERSION="${1:?usage: hold.sh [--lift] <version>}"
TAG="v${VERSION#v}"

TITLE=$(gh release view "$TAG" --repo "$REPO" --json name --jq .name)
if [ "$LIFT" = 1 ]; then
    NEW=$(printf '%s' "$TITLE" | sed -E 's/ ?\[[Hh][Ee][Ll][Dd]\]//g')
    [ "$NEW" != "$TITLE" ] || { echo "✓ $TAG is not held"; exit 0; }
else
    if printf '%s' "$TITLE" | grep -qi '\[held\]'; then
        echo "✓ $TAG is already held"
        exit 0
    fi
    NEW="$TITLE [held]"
fi
gh release edit "$TAG" --repo "$REPO" --title "$NEW"
echo "✓ $TAG: \"$NEW\""
./scripts/channel.sh
