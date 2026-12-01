#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

release="${1:-}"
if [[ -z "$release" ]]; then
    echo "usage: scripts/record-compat-fixtures.sh <release>   (for example 0.54.23)" >&2
    exit 64
fi

current=$(sed -n 's/.*public static let version = "\(.*\)".*/\1/p' Sources/LodestarCore/Version.swift | head -1)
if [[ "$release" != "$current" ]]; then
    echo "✕ record: $release is not the version this tree builds ($current); record from the release's own commit" >&2
    exit 65
fi

log=$(mktemp)
if STOIC_RECORD_COMPATIBILITY="$release" swift test --filter LodestarCoreTests.CompatibilityTests >"$log" 2>&1; then
    echo "→ nothing to record: every fixture for $release is already there"
    rm -f "$log"
    exit 0
fi
if grep -q "recorded [0-9]* file" "$log"; then
    grep -E "recorded [0-9]* file|already recorded" "$log" | sed 's/^.*error: //' | sort -u
    if grep -q "a released promise is not rewritten" "$log"; then
        rm -f "$log"
        echo "✕ record: a file already recorded for $release has other bytes, and is left as it was" >&2
        exit 1
    fi
    rm -f "$log"
    echo "→ commit them with the release: git add Tests/LodestarCoreTests/Compatibility && git commit"
    exit 0
fi
cat "$log" >&2
rm -f "$log"
echo "✕ record: the run failed for a reason other than recording; the log is above" >&2
exit 1
