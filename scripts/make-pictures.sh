#!/bin/bash
# ./scripts/make-pictures.sh
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cp tools/pictures/pictures.swift "$WORK/main.swift"
swiftc -O -o "$WORK/run" "$WORK/main.swift" Sources/LodestarCore/Mark.swift
"$WORK/run" packaging
