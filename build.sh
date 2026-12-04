#!/bin/zsh
# Builds AI Code Deck and installs it as a normal app in ~/Applications.
# This is the development build; release.sh makes the one to hand out.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP="$HOME/Applications/AI Code Deck.app"
./scripts/make-bundle.sh "$APP" .build/release/AICodeDeck local.aicodedeck "$(cat VERSION)"

# Sign with a stable identity when there is one: macOS ties privacy
# permissions to the signature, and an ad-hoc signature changes on every
# build, which would bring all the permission prompts back each time.
IDENTITY=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
if [[ -n "$IDENTITY" ]] && codesign --force --sign "$IDENTITY" "$APP" 2>/dev/null; then
    echo "Signed with Apple Development identity"
else
    codesign --force --sign - "$APP"
    echo "Signed ad hoc (permission prompts will return after each rebuild)"
fi
touch "$APP"   # makes Finder and the Dock pick up a changed icon
echo "Installed $APP"
# No `grep -q`: it exits early, and with pipefail that makes the check fail.
if ps -axo command | grep "[A]I Code Deck.app/Contents/MacOS/AICodeDeck" >/dev/null; then
    echo "AI Code Deck is running: quit and reopen it to use this build."
fi
