#!/bin/bash
# Builds "Monster Dive.app" and installs it in /Applications.
# Signed with the Apple Development identity, so macOS keeps the
# Accessibility, Screen Recording and Microphone permissions across rebuilds.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="0.1.1"
if [ "${UNIVERSAL:-0}" = "1" ]; then
  swift build -c release --arch arm64 --arch x86_64
  BIN=".build/apple/Products/Release/MonsterDive"
else
  swift build -c release
  BIN=".build/release/MonsterDive"
fi
APP="build/Monster Dive.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MonsterDive"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Picture characters (optional): Resources/skins/<name>.png + .json
if [ -d Resources/skins ]; then cp -R Resources/skins "$APP/Contents/Resources/skins"; fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>ai.wakeupmonster.dive</string>
  <key>CFBundleName</key><string>Monster Dive</string>
  <key>CFBundleDisplayName</key><string>Monster Dive</string>
  <key>CFBundleExecutable</key><string>MonsterDive</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSAppleEventsUsageDescription</key><string>Monster Dive finds the browser tab you already have open (your Gmail, your YouTube) and switches to it instead of opening a new one.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Monster Dive finds the files you name in Downloads, to open them, drag them into apps or cut your videos.</string>
  <key>NSDesktopFolderUsageDescription</key><string>Monster Dive finds the files you name in Desktop, to open them, drag them into apps or cut your videos.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Monster Dive finds the files you name in Documents, to open them, drag them into apps or cut your videos.</string>
  <key>NSMicrophoneUsageDescription</key><string>Monster Dive listens while you talk to it, so it can do what you ask.</string>
</dict></plist>
PLIST
IDENTITY="${SIGN_IDENTITY:-Apple Development}"
codesign --force --sign "$IDENTITY" --timestamp=none "$APP"
codesign --verify "$APP"
if [ "${NO_INSTALL:-0}" = "1" ]; then echo "Built $APP ($VERSION)"; exit 0; fi
pkill -x MonsterDive 2>/dev/null || true
sleep 0.5
rm -rf "/Applications/Monster Dive.app"
ditto "$APP" "/Applications/Monster Dive.app"
echo "Installed /Applications/Monster Dive.app ($VERSION)"
