#!/bin/bash
# Builds LiveCaptions.app with only the Command Line Tools (no Xcode app needed).
# Usage: open Terminal, drag this file in, press Return.
set -euo pipefail
cd "$(dirname "$0")"

APP="LiveCaptions.app"
BIN="$APP/Contents/MacOS/LiveCaptions"
SDK="$(xcrun --sdk macosx --show-sdk-path)"

echo "→ Cleaning"
rm -rf "$APP" build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build

echo "→ Compiling (Apple silicon)"
xcrun swiftc -parse-as-library -O -sdk "$SDK" -target arm64-apple-macos26.0 \
  Sources/*.swift -o build/LiveCaptions-arm64

echo "→ Compiling (Intel)"
if xcrun swiftc -parse-as-library -O -sdk "$SDK" -target x86_64-apple-macos26.0 \
     Sources/*.swift -o build/LiveCaptions-x86_64 2>/dev/null; then
  lipo -create build/LiveCaptions-arm64 build/LiveCaptions-x86_64 -output "$BIN"
else
  echo "  (Intel build skipped; app will run on Apple silicon Macs)"
  cp build/LiveCaptions-arm64 "$BIN"
fi

if [ -f AppIcon.icns ]; then cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"; fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Live Captions</string>
  <key>CFBundleDisplayName</key><string>Live Captions</string>
  <key>CFBundleIdentifier</key><string>local.livecaptions.app</string>
  <key>CFBundleExecutable</key><string>LiveCaptions</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Live Captions listens to the speaker's audio to create captions.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Live Captions turns speech into captions on this Mac.</string>
</dict>
</plist>
PLIST

cat > build/entitlements.plist <<'ENT'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.device.audio-input</key><true/>
</dict>
</plist>
ENT

echo "→ Signing"
# Ad-hoc signature. With a Developer ID, replace "-" with "Developer ID Application: Your Name (TEAMID)"
# and add --options runtime, then notarize to open cleanly on other Macs.
codesign --force --deep --sign - --entitlements build/entitlements.plist "$APP"

touch "$APP"   # nudge Finder to refresh the icon
rm -rf build
echo "✓ Built $(pwd)/$APP"

echo "→ Installing to Applications"
pkill -x LiveCaptions 2>/dev/null || true
rm -rf "/Applications/$APP"
ditto "$APP" "/Applications/$APP"
echo "✓ Installed /Applications/$APP — launching it now"
open "/Applications/$APP"
