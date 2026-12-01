#!/bin/sh
set -e
cd "$(dirname "$0")/.."
idle=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1000000000); exit}')
if [ "${idle:-0}" -lt 5 ] && [ -z "$FORCE" ]; then
    echo "The keyboard was used ${idle}s ago; this run takes focus. Hands off, then run again (or FORCE=1)."
    exit 1
fi
LODESTAR_EDITOR_CONFORMANCE=1 swift test --filter EditorConformanceTests 2>&1 \
    | grep -E "error:|skipped|passed|failed|Executed" | grep -v "^Test Suite 'Selected"
