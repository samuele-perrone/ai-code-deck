#!/bin/zsh
# Assembles an .app bundle around a built binary.
# Usage: make-bundle.sh <app path> <binary> <bundle id> <version>
set -euo pipefail
APP="$1"; BINARY="$2"; BUNDLE_ID="$3"; VERSION="$4"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
[[ -f "$ROOT/Resources/AppIcon.icns" ]] || "$ROOT/scripts/make-icon.sh"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# Copy to a temporary name and rename, so a running copy of the app keeps its
# own file instead of having it rewritten underneath it.
cp "$BINARY" "$APP/Contents/MacOS/AICodeDeck.new"
mv -f "$APP/Contents/MacOS/AICodeDeck.new" "$APP/Contents/MacOS/AICodeDeck"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>AI Code Deck</string>
    <key>CFBundleDisplayName</key><string>AI Code Deck</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key><string>AICodeDeck</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSDesktopFolderUsageDescription</key><string>A coding agent running in an AI Code Deck tab is reading files in your Desktop folder.</string>
    <key>NSDocumentsFolderUsageDescription</key><string>A coding agent running in an AI Code Deck tab is reading files in your Documents folder.</string>
    <key>NSDownloadsFolderUsageDescription</key><string>A coding agent running in an AI Code Deck tab is reading files in your Downloads folder.</string>
    <key>NSRemovableVolumesUsageDescription</key><string>A coding agent running in an AI Code Deck tab is reading files on a removable volume.</string>
    <key>NSNetworkVolumesUsageDescription</key><string>A coding agent running in an AI Code Deck tab is reading files on a network volume.</string>
    <key>NSAppleEventsUsageDescription</key><string>A command run by a coding agent in an AI Code Deck tab wants to control another app.</string>
    <key>NSLocalNetworkUsageDescription</key><string>AI Code Deck lets your linked iPhone find this Mac and connect to it directly when Remote Access is on.</string>
    <key>NSBonjourServices</key><array><string>_aicodedeck._tcp</string></array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>local.aicodedeck.tab</string>
            <key>UTTypeDescription</key><string>AI Code Deck tab</string>
            <key>UTTypeConformsTo</key><array><string>public.data</string></array>
        </dict>
    </array>
</dict>
</plist>
PLIST
