#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

BIN=.build/release/lodestar
if [ "${1:-}" = "--release" ]; then
    swift build -c release --arch arm64
    BIN="$(swift build -c release --arch arm64 --show-bin-path)/lodestar"
else
    swift build -c release
    BIN="$(swift build -c release --show-bin-path)/lodestar"
fi

APP=dist/lodestar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp packaging/Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp packaging/lodestar.icns "$APP/Contents/Resources/lodestar.icns"
ICONWORK=$(mktemp -d)
if [ -d packaging/Lodestar.icon ] && xcrun actool packaging/Lodestar.icon \
        --compile "$ICONWORK" --platform macosx --minimum-deployment-target 27.0 \
        --app-icon Lodestar --output-partial-info-plist "$ICONWORK/partial.plist" \
        --errors >/dev/null 2>&1 && [ -f "$ICONWORK/Assets.car" ]; then
    cp "$ICONWORK/Assets.car" "$APP/Contents/Resources/Assets.car"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string Lodestar" "$APP/Contents/Info.plist" 2>/dev/null \
        || /usr/libexec/PlistBuddy -c "Set :CFBundleIconName Lodestar" "$APP/Contents/Info.plist"
    echo "→ icon: light and dark, from packaging/Lodestar.icon"
else
    echo "  icon: actool could not compile packaging/Lodestar.icon; the .icns alone ships"
fi
rm -rf "$ICONWORK"
cp packaging/Lodestar.aiff "$APP/Contents/Resources/Lodestar.aiff"
cp packaging/Listening.aiff packaging/Landed.aiff "$APP/Contents/Resources/"
cp packaging/cmudict.dict packaging/cmudict-LICENSE "$APP/Contents/Resources/"
cp packaging/Acknowledgements.txt "$APP/Contents/Resources/"
cp packaging/NVIDIA-Open-Model-License.txt "$APP/Contents/Resources/"
cp packaging/common-words.txt "$APP/Contents/Resources/"
cp packaging/doors/door-*.png "$APP/Contents/Resources/"
cp packaging/places/place-*.png "$APP/Contents/Resources/"
for bundle in "$(dirname "$BIN")"/*.bundle; do
    [ -d "$bundle" ] && [ "$(basename "$bundle")" != "mlx-swift_Cmlx.bundle" ] \
        && cp -R "$bundle" "$APP/Contents/Resources/"
done
VERSION=$(grep 'public static let version' Sources/LodestarCore/Version.swift | cut -d'"' -f2)
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
if [ -n "${LODESTAR_DEVELOPMENT:-}" ]; then
    plutil -replace LodestarDevelopment -bool YES "$APP/Contents/Info.plist"
    if git diff --quiet HEAD 2>/dev/null; then
        plutil -replace LodestarCommit -string "$(git rev-parse HEAD)" "$APP/Contents/Info.plist"
    fi
fi
ANNOUNCED=$("$BIN" 2>/dev/null | sed -n 's/^Lodestar \([0-9.]*\):.*/\1/p' | head -1)
if [ "$ANNOUNCED" != "$VERSION" ]; then
    echo "✕ $BIN announces '${ANNOUNCED:-nothing}', not $VERSION: a stale product, refusing to package it" >&2
    exit 1
fi
cp "$BIN" "$APP/Contents/MacOS/lodestar"

XPC="$APP/Contents/XPCServices/LodestarClipboardReader.xpc"
mkdir -p "$XPC/Contents/MacOS"
cp packaging/ClipboardReader-Info.plist "$XPC/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$XPC/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$XPC/Contents/Info.plist"
cp "$(dirname "$BIN")/LodestarClipboardReader" "$XPC/Contents/MacOS/LodestarClipboardReader"

MODELS="$APP/Contents/XPCServices/LodestarModels.xpc"
mkdir -p "$MODELS/Contents/MacOS" "$MODELS/Contents/Resources"
cp packaging/Models-Info.plist "$MODELS/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$MODELS/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$MODELS/Contents/Info.plist"
cp "$(dirname "$BIN")/LodestarModels" "$MODELS/Contents/MacOS/LodestarModels"
for bundle in "$(dirname "$BIN")"/*.bundle; do
    [ -d "$bundle" ] && cp -R "$bundle" "$MODELS/Contents/Resources/"
done
if [ ! -f "$MODELS/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib" ]; then
    echo "✕ the models service carries no MLX kernels (mlx-swift_Cmlx.bundle/…/default.metallib)" >&2
    exit 1
fi

IDENTITY="${LODESTAR_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
    | awk -F'"' '/Apple Development/ {print $2; exit}')}"
if [ -n "${IDENTITY:-}" ]; then
    codesign --force --options runtime --sign "$IDENTITY" "$XPC"
    codesign --force --options runtime --sign "$IDENTITY" "$MODELS"
    codesign --force --options runtime --sign "$IDENTITY" "$APP"
    echo "signed with: $IDENTITY"
else
    codesign --force --sign - "$XPC"
    codesign --force --sign - "$MODELS"
    codesign --force --sign - "$APP"
    echo "signed ad-hoc (Accessibility grant will not survive rebuilds)"
fi
echo "built $APP"
