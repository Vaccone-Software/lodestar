#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
REPO="${REPO:-Vaccone-Software/lodestar}"

LIFT=0
if [ "${1:-}" = "--lift" ]; then
    LIFT=1
    shift
fi
VERSION="${1:?usage: hotfix.sh [--lift] <version>}"
TAG="v${VERSION#v}"

TITLE=$(gh release view "$TAG" --repo "$REPO" --json name --jq .name)
if [ "$LIFT" = 1 ]; then
    NEW=$(printf '%s' "$TITLE" | sed -E 's/ ?\[[Hh][Oo][Tt][Ff][Ii][Xx]\]//g')
    [ "$NEW" != "$TITLE" ] || { echo "✓ $TAG is not marked a hotfix"; exit 0; }
else
    if printf '%s' "$TITLE" | grep -qi '\[hotfix\]'; then
        echo "✓ $TAG is already a hotfix"
        exit 0
    fi
    NEW="$TITLE [hotfix]"
fi
gh release edit "$TAG" --repo "$REPO" --title "$NEW"
echo "✓ $TAG: \"$NEW\""
./scripts/channel.sh
