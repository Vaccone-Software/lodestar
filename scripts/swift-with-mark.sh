#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
SCRIPT="$1"; shift
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cp "$SCRIPT" "$WORK/main.swift"
swiftc -O -package-name lodestar -o "$WORK/run" "$WORK/main.swift" Sources/LodestarCore/Mark.swift Sources/LodestarShell/AppIconArt.swift
"$WORK/run" "$@"
