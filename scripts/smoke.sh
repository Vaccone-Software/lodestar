#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
APP="dist/lodestar.app"
VERSION=$(grep 'public static let version' Sources/LodestarCore/Version.swift | cut -d'"' -f2)
AGENT="$HOME/Library/LaunchAgents/com.vaccone.lodestar.plist"
MODE="${1:-interactive}"

STASH="dist/.smoke-stash"
LINKS="/opt/homebrew/bin/lodestar /usr/local/bin/lodestar"
stash() {
    mkdir -p "$STASH"
    [ -f "$AGENT" ] && cp "$AGENT" "$STASH/agent.plist"
    for link in $LINKS; do
        [ -L "$link" ] && readlink "$link" > "$STASH/$(echo "$link" | tr / _)"
    done
    return 0
}
unstash() {
    [ -f "$STASH/agent.plist" ] && cp "$STASH/agent.plist" "$AGENT"
    for link in $LINKS; do
        saved="$STASH/$(echo "$link" | tr / _)"
        [ -f "$saved" ] && ln -sfn "$(cat "$saved")" "$link"
    done
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
        -u "$PWD/$APP" 2>/dev/null || true
    rm -rf "$STASH"
}

start() {
    [ -d "$APP" ] || { echo "✕ no $APP — run ./scripts/release.sh build first"; exit 1; }
    stash
    # launchd's KeepAlive would restart the installed app and take the pid file from the build under test.
    launchctl bootout "gui/$(id -u)/com.vaccone.lodestar" 2>/dev/null || true
    for _ in $(seq 1 60); do
        pgrep -f "/Applications/lodestar.app/Contents/MacOS/lodestar" >/dev/null || break
        sleep 0.5
    done
    open -g -n "$APP"
    echo "→ v$VERSION is running from $APP"
    [ "$MODE" = auto ] || echo "  do: one click · one scroll · one keystroke · a lode gesture"
}

restore() {
    # launchd keeps the job definition it last loaded until the job is booted out and loaded afresh.
    local domain="gui/$(id -u)"
    pkill -f "$PWD/$APP/Contents/MacOS/lodestar" 2>/dev/null || true
    for _ in $(seq 1 60); do
        pgrep -f "$PWD/$APP/Contents/MacOS/lodestar" >/dev/null || break
        sleep 0.5
    done
    launchctl bootout "$domain/com.vaccone.lodestar" 2>/dev/null || true
    unstash
    launchctl bootstrap "$domain" "$AGENT" 2>/dev/null || launchctl kickstart "$domain/com.vaccone.lodestar" 2>/dev/null || true
    echo "→ installed app restored (it takes the pid file back)"
}

mark() {
    printf '%s' "$VERSION" > dist/.smoked
    echo "✓ smoked v$VERSION — ship.sh will accept it"
}

auto() {
    LOG="$HOME/.local/share/lodestar/lodestar.log"
    swift build --product probe >/dev/null
    PROBE="$(swift build --product probe --show-bin-path)/probe"
    BEFORE=$(wc -l < "$LOG" 2>/dev/null || echo 0)
    start
    trap restore EXIT
    local up="" pid=""
    for _ in $(seq 1 120); do
        pid=$(tail -n +"$((BEFORE + 1))" "$LOG" | sed -n "s/.*Lodestar $VERSION starting (pid \([0-9]*\)).*/\1/p" | tail -1)
        if [ -n "$pid" ] && tail -n +"$((BEFORE + 1))" "$LOG" | grep -q "hotkeys: tap active"; then up=1; break; fi
        sleep 0.5
    done
    [ -n "$up" ] || { echo "✕ v$VERSION never said its taps were up"; exit 1; }
    echo "→ v$VERSION up (pid $pid); posting through its taps"
    "$PROBE" smoke --seconds 6 || { echo "✕ the taps dropped or held events"; exit 1; }
    sleep 1
    kill -0 "$pid" 2>/dev/null || { echo "✕ v$VERSION died during the smoke"; exit 1; }
    if tail -n +"$((BEFORE + 1))" "$LOG" | grep -E "main thread stalled|tap had stopped|uncaught-exception|during=run"; then
        echo "✕ v$VERSION's log above says something went wrong"; exit 1
    fi
    mark
}

case "$MODE" in
    auto) auto;;
    start) start; echo "  then: ./scripts/smoke.sh done   (or abort)";;
    done)  mark; restore;;
    abort) restore;;
    interactive)
        if [ ! -t 0 ]; then
            echo "✕ no terminal to wait on — use: smoke.sh start, do the acts, smoke.sh done"
            exit 64
        fi
        start
        echo "  then press enter here (or ^C to abort and restore the installed app)"
        trap restore EXIT
        if read -r; then mark; fi
        ;;
    *) echo "usage: smoke.sh [auto|start|done|abort]"; exit 64;;
esac
