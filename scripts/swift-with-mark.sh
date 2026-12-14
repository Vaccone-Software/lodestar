#!/bin/bash
# ./scripts/swift-with-mark.sh <script.swift> [arguments...]
set -euo pipefail
cd "$(dirname "$0")/.."
SCRIPT="$1"; shift
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
# swiftc requires the file with top-level code to be main.swift once there are two files.
cp "$SCRIPT" "$WORK/main.swift"
swiftc -O -package-name lodestar -o "$WORK/run" "$WORK/main.swift" Sources/LodestarCore/Mark.swift Sources/LodestarShell/AppIconArt.swift
"$WORK/run" "$@"
