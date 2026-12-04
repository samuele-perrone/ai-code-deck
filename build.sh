#!/bin/zsh
# Builds AI Code Deck and installs it as a normal app in ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP="$HOME/Applications/AI Code Deck.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
[[ -f Resources/AppIcon.icns ]] || ./scripts/make-icon.sh
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Copy to a temporary name and rename, so a running copy of the app keeps its
# own file instead of having it rewritten underneath it.
cp .build/release/AICodeDeck "$APP/Contents/MacOS/AICodeDeck.new"
mv -f "$APP/Contents/MacOS/AICodeDeck.new" "$APP/Contents/MacOS/AICodeDeck"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>AI Code Deck</string>
    <key>CFBundleDisplayName</key><string>AI Code Deck</string>
    <key>CFBundleIdentifier</key><string>local.aicodedeck</string>
    <key>CFBundleExecutable</key><string>AICodeDeck</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSDesktopFolderUsageDescription</key><string>A coding agent running in an AI Code Deck tab is reading files in your Desktop folder.</string>
    <key>NSDocumentsFolderUsageDescription</key><string>A coding agent running in an AI Code Deck tab is reading files in your Documents folder.</string>
    <key>NSDownloadsFolderUsageDescription</key><string>A coding agent running in an AI Code Deck tab is reading files in your Downloads folder.</string>
    <key>NSRemovableVolumesUsageDescription</key><string>A coding agent running in an AI Code Deck tab is reading files on a removable volume.</string>
    <key>NSNetworkVolumesUsageDescription</key><string>A coding agent running in an AI Code Deck tab is reading files on a network volume.</string>
    <key>NSAppleEventsUsageDescription</key><string>A command run by a coding agent in an AI Code Deck tab wants to control another app.</string>
</dict>
</plist>
PLIST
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
