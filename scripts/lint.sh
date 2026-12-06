#!/bin/bash
# scripts/lint.sh
# scripts/lint.sh --write-baseline
set -euo pipefail
cd "$(dirname "$0")/.."

baseline=.stoic-lint-baseline.json
scratch=.build/stoic-lint
checkout=.build/checkouts/stoic

if [[ ! -f "$checkout/Package.swift" ]]; then
    swift package resolve >/dev/null
fi
pinned=$(sed -n '/"identity" : "stoic"/,/}/s/.*"version" : "\(.*\)".*/\1/p' Package.resolved)
revision=$(sed -n '/"identity" : "stoic"/,/}/s/.*"revision" : "\(.*\)".*/\1/p' Package.resolved)
if [[ "$(git -C "$checkout" rev-parse HEAD 2>/dev/null)" != "$revision" ]]; then
    swift package resolve >/dev/null
fi
[[ "$(git -C "$checkout" rev-parse HEAD 2>/dev/null)" == "$revision" ]] \
    || { echo "✕ lint: the Stoic checkout is not the $pinned that Package.resolved pins ($revision)"; exit 2; }

tool="$scratch/release/stoic-lint"
if [[ ! -x "$tool" || "$(cat "$scratch/.version" 2>/dev/null)" != "$pinned" ]]; then
    echo "→ building stoic-lint $pinned (once per Stoic version)"
    swift build --package-path "$checkout" --scratch-path "$scratch" \
        --traits Lint --product stoic-lint -c release >/dev/null
    echo "$pinned" > "$scratch/.version"
fi

if [[ "${1:-}" == "--write-baseline" ]]; then
    exec "$tool" --write-baseline "$baseline" Sources
fi
./scripts/format.sh --lint || { echo "✕ lint: the swiftformat check failed (scripts/format.sh reformats)"; exit 1; }
if [[ -f "$baseline" ]]; then
    exec "$tool" --baseline "$baseline" Sources
fi
exec "$tool" Sources
