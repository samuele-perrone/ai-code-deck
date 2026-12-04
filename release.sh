#!/bin/zsh
# Builds the version of AI Code Deck that can be handed to other people:
# universal (Apple Silicon + Intel), signed with a Developer ID, notarised by
# Apple, packed in a DMG under dist/.
#
#   ./release.sh            full release
#   ./release.sh --local    same steps, but signed with whatever is available
#                           and not notarised; for checking the script itself
#
# One-time setup for a full release:
#   1. A "Developer ID Application" certificate in the login keychain
#      (developer.apple.com > Certificates; account holder only).
#   2. Notarisation credentials stored under the profile name below:
#        xcrun notarytool store-credentials aicodedeck-notary \
#            --apple-id <apple id> --team-id <team id> --password <app-specific password>
#
# Settings can be overridden from the environment.
set -euo pipefail
cd "$(dirname "$0")"

BUNDLE_ID="${BUNDLE_ID:-com.samueleperrone.aicodedeck}"
NOTARY_PROFILE="${NOTARY_PROFILE:-aicodedeck-notary}"
VERSION="$(cat VERSION)"
LOCAL=0
[[ "${1:-}" == "--local" ]] && LOCAL=1

if (( LOCAL )); then
    IDENTITY=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
    IDENTITY="${IDENTITY:--}"
else
    IDENTITY=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')
    if [[ -z "$IDENTITY" ]]; then
        echo "No Developer ID Application certificate in the keychain." >&2
        echo "Create one at developer.apple.com > Certificates, install it, and run this again." >&2
        echo "(Use ./release.sh --local to try everything except signing for release.)" >&2
        exit 1
    fi
    if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
        echo "No working notarisation credentials under the profile '$NOTARY_PROFILE'." >&2
        echo "Store them with: xcrun notarytool store-credentials $NOTARY_PROFILE" >&2
        exit 1
    fi
fi

echo "==> Tests"
swift test 2>&1 | grep -E "Executed [0-9]+ tests" | tail -1

echo "==> Universal build"
# Built one architecture at a time and merged: the single-command universal
# build goes through a different build system that fails on SwiftTerm's plugin.
# Each architecture gets its own scratch path: newer toolchains put both in the
# same output folder, so the second build would overwrite the first. The bin
# path is asked for rather than assumed, because its layout changes between
# toolchains. The Intel build needs Rosetta (softwareupdate --install-rosetta).
SLICES=()
for ARCH in arm64 x86_64; do
    BUILD_ARGS=(-c release --triple "$ARCH-apple-macosx14.0" --scratch-path ".build/release-$ARCH")
    swift build "${BUILD_ARGS[@]}"
    SLICES+=("$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/AICodeDeck")
done
mkdir -p .build/universal
BINARY=.build/universal/AICodeDeck
lipo -create "${SLICES[@]}" -output "$BINARY"

rm -rf dist
mkdir -p dist/dmg
APP="dist/dmg/AI Code Deck.app"
./scripts/make-bundle.sh "$APP" "$BINARY" "$BUNDLE_ID" "$VERSION"

echo "==> Signing"
if [[ "$IDENTITY" == "-" ]]; then
    codesign --force --sign - "$APP"
else
    # The hardened runtime and a secure timestamp are both required for notarisation.
    codesign --force --options runtime --timestamp \
        --entitlements AICodeDeck.entitlements --sign "$IDENTITY" "$APP"
fi
codesign --verify --strict --deep "$APP"

echo "==> Disk image"
ln -s /Applications dist/dmg/Applications
DMG="dist/AI-Code-Deck-$VERSION.dmg"
hdiutil create -quiet -volname "AI Code Deck" -srcfolder dist/dmg -ov -format UDZO "$DMG"
rm -rf dist/dmg

if (( LOCAL )); then
    echo "Local build only: not notarised, so other Macs will refuse to open it."
    echo "Wrote $DMG"
    exit 0
fi

codesign --force --timestamp --sign "$IDENTITY" "$DMG"

echo "==> Notarising (usually a few minutes)"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature -v "$DMG"

echo "Wrote $DMG"
shasum -a 256 "$DMG"
