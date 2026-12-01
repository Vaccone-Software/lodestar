#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
launchctl unload "$HOME/Library/LaunchAgents/com.vaccone.lodestar.plist" 2>/dev/null || true
swift build
nohup .build/debug/lodestar >/dev/null 2>&1 &
echo "lodestar restarted (pid $!)"
