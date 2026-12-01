#!/bin/bash
# tools/draft-functional.sh [recording.aiff]
set -euo pipefail
L=${LODESTAR:-$HOME/Applications/lodestar.app/Contents/MacOS/lodestar}
FILE="${1:-}"
if [ -z "$FILE" ]; then
    FILE=$(mktemp -t draft).aiff
    say -o "$FILE" "Run the migration for user sessions and tail the log."
fi
"$L" draft state >/dev/null || { echo "✕ lodestar is not running or the verb is unknown"; exit 1; }
"$L" draft speak >/dev/null
sleep 1.5
"$L" draft audio "$FILE" >/dev/null
sleep 11
TEXT=$("$L" draft state | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"].get("text",""))')
"$L" draft close >/dev/null
echo "heard: $TEXT"
ok=0
for word in migration sessions log; do
    if echo "$TEXT" | grep -qi "$word"; then echo "  ✓ $word"; else echo "  ✕ $word"; ok=1; fi
done
BOARD=$(pbpaste)
[ "$BOARD" = "$TEXT" ] && echo "  ✓ pasteboard holds the draft" || { echo "  ✕ pasteboard differs"; ok=1; }
exit $ok
