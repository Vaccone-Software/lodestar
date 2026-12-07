#!/bin/bash
# scripts/lint.sh
# scripts/lint.sh --write-baseline
set -euo pipefail
cd "$(dirname "$0")/.."

baseline=.stoic-lint-baseline.json
scratch=.build/stoic-lint
checkout=.build/checkouts/stoic

pinned=$(sed -n '/"identity" : "stoic"/,/}/s/.*"version" : "\(.*\)".*/\1/p' Package.resolved)
revision=$(sed -n '/"identity" : "stoic"/,/}/s/.*"revision" : "\(.*\)".*/\1/p' Package.resolved)
[[ -n "$revision" ]] || { echo "✕ lint: Package.resolved pins no Stoic revision"; exit 2; }
cache="$HOME/Library/Caches/stoic-lint/$revision"
tool="$cache/stoic-lint"

if [[ ! -x "$tool" ]]; then
    if [[ "$(git -C "$checkout" rev-parse HEAD 2>/dev/null)" != "$revision" ]]; then
        swift package resolve >/dev/null
    fi
    [[ "$(git -C "$checkout" rev-parse HEAD 2>/dev/null)" == "$revision" ]] \
        || { echo "✕ lint: the Stoic checkout is not the $pinned that Package.resolved pins ($revision)"; exit 2; }
    echo "→ building stoic-lint $pinned (once per Stoic revision on this Mac)"
    swift build --package-path "$checkout" --scratch-path "$scratch" \
        --traits Lint --product stoic-lint -c release >/dev/null
    mkdir -p "$cache"
    staged=$(mktemp "$cache/stoic-lint.XXXXXX")
    cp "$scratch/release/stoic-lint" "$staged"
    chmod 755 "$staged"
    mv -f "$staged" "$tool"
fi

if [[ "${1:-}" == "--write-baseline" ]]; then
    exec "$tool" --write-baseline "$baseline" Sources
fi
./scripts/format.sh --lint || { echo "✕ lint: the swiftformat check failed (scripts/format.sh reformats)"; exit 1; }
if [[ -f "$baseline" ]]; then
    exec "$tool" --baseline "$baseline" Sources
fi
exec "$tool" Sources
