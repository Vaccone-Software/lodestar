#!/bin/bash
# scripts/format.sh
# scripts/format.sh --lint
set -euo pipefail
cd "$(dirname "$0")/.."

command -v swiftformat >/dev/null \
    || { echo "✕ format: swiftformat is not installed (brew install swiftformat)"; exit 2; }

if [[ "${1:-}" == "--lint" ]]; then
    exec swiftformat --lint .
fi
exec swiftformat --quiet .
