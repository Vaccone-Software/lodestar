#!/bin/bash
# release.sh build | publish    (no argument: both, back to back)
set -euo pipefail
cd "$(dirname "$0")/.."
PHASE="${1:-all}"

VERSION=$(grep 'public static let version' Sources/LodestarCore/Version.swift | cut -d'"' -f2)
APP=dist/lodestar.app
ARTIFACT="dist/lodestar-$VERSION.zip"
PROFILE=lodestar-notary

IDENTITY=$(security find-identity -v -p codesigning | grep "Developer ID Application" | head -1 | sed 's/.*"\(.*\)"/\1/' || true)
if [ -z "$IDENTITY" ]; then
    echo "✕ no 'Developer ID Application' certificate in the keychain."
    echo "  Xcode → Settings → Accounts → Manage Certificates → + → Developer ID Application"
    echo "  (requires the paid Apple Developer Program; Account Holder role creates it)"
    exit 1
fi

if [ "$PHASE" = "build" ] || [ "$PHASE" = "all" ]; then
    rm -f dist/.built-from
    for format in config feedback-entry release-record state; do
        [ -d "Tests/LodestarCoreTests/Compatibility/$format/$VERSION" ] || {
            echo "✕ no compatibility fixtures for $format $VERSION (run: scripts/record-compat-fixtures.sh $VERSION, then commit them)"
            exit 1
        }
    done

    echo "→ linting"
    ./scripts/lint.sh >/dev/null || { echo "✕ lint failed — no release with an unrecorded finding (run: scripts/lint.sh)"; exit 1; }

    echo "→ testing"
    ./scripts/test.sh || { echo "✕ tests failed — no release from a red suite (run: scripts/test.sh)"; exit 1; }

    echo "→ building v$VERSION"
    ./scripts/make-app.sh --release >/dev/null

    echo "→ signing with: $IDENTITY"
    codesign --force --options runtime --timestamp \
        --sign "$IDENTITY" "$APP/Contents/XPCServices/LodestarClipboardReader.xpc"
    codesign --force --options runtime --timestamp \
        --sign "$IDENTITY" "$APP/Contents/XPCServices/LodestarModels.xpc"
    codesign --force --options runtime --timestamp \
        --entitlements packaging/lodestar.entitlements --sign "$IDENTITY" "$APP"
    codesign --verify --strict "$APP"

    echo "→ self-test on the signed build"
    "$APP/Contents/MacOS/lodestar" --self-test || { echo "✕ self-test failed — refusing to release"; exit 1; }

    echo "→ the update feed, read by this build's client"
    swift build -c release --arch arm64 --product probe >/dev/null
    "$(swift build -c release --arch arm64 --show-bin-path)/probe" update-feed \
        || { echo "✕ the update feed could not be read — refusing to release"; exit 1; }

    ./scripts/site-sync.sh "$APP"
    if git diff --quiet && git diff --cached --quiet; then
        git rev-parse HEAD > dist/.built-from
    fi
fi
if [ "$PHASE" = "build" ]; then
    echo "✓ built and signed: $APP — smoke it (scripts/smoke.sh auto), then release.sh publish"
    exit 0
fi

echo "→ submitting for notarization"
ditto -c -k --keepParent "$APP" "$ARTIFACT"
if ! NOTARY_CHECK=$(xcrun notarytool history --keychain-profile "$PROFILE" 2>&1); then
    echo "✕ the notary service refused: $(echo "$NOTARY_CHECK" | head -1)"
    if echo "$NOTARY_CHECK" | grep -q "agreement"; then
        echo "  Accept the pending agreement at developer.apple.com/account (the account holder), then run again."
    else
        echo "  If the keychain profile '$PROFILE' is missing:"
        echo "  xcrun notarytool store-credentials $PROFILE \\"
        echo "    --apple-id <your-apple-id> --team-id <TEAMID> --password <app-specific-password>"
    fi
    exit 1
fi
xcrun notarytool submit "$ARTIFACT" --keychain-profile "$PROFILE" --wait

echo "→ stapling"
xcrun stapler staple "$APP"
rm "$ARTIFACT"
ditto -c -k --keepParent "$APP" "$ARTIFACT"

DMG="dist/lodestar-$VERSION.dmg"
./scripts/make-dmg.sh
echo "→ signing the disk image"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
echo "→ notarizing the disk image"
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$DMG"

echo "✓ notarized release artifacts:"
shasum -a 256 "$ARTIFACT" "$DMG"
