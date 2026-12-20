#!/bin/bash
# Builds LiveCaptions.app with only the Command Line Tools (no Xcode app needed),
# installs it in /Applications and opens it.
# Usage: open Terminal, drag this file in, press Return.
set -euo pipefail
cd "$(dirname "$0")"
SRC="$(pwd)"

# GitHub repository the app checks for updates, as "owner/repo" (leave empty to turn checking off).
GITHUB_REPO="NCCTechTeam/Live-Captions"

# Build outside OneDrive/iCloud: syncing can damage .app bundles mid-build.
WORK="$HOME/Library/Caches/LiveCaptionsBuild"
APP="$WORK/Live Captions.app"
BIN="$APP/Contents/MacOS/LiveCaptions"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
BRIDGE="$SRC/DeckLinkBridge"

echo "→ Cleaning"
rm -rf "$WORK"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$WORK/obj"

# Compiles the DeckLink bridge (Objective-C++) and the Swift app for one CPU type.
build_arch() {
  local arch="$1"
  mkdir -p "$WORK/obj/$arch"
  for f in DLBridge DeckLinkDispatch; do
    xcrun clang++ -c -arch "$arch" -isysroot "$SDK" -mmacosx-version-min=26.0 \
      -std=c++17 -fobjc-arc -O2 -Wno-deprecated-declarations \
      -I "$BRIDGE/include" -I "$BRIDGE/sdk" \
      "$BRIDGE/$f.mm" -o "$WORK/obj/$arch/$f.o"
  done
  xcrun swiftc -parse-as-library -O -sdk "$SDK" -target "$arch-apple-macos26.0" \
    -import-objc-header "$BRIDGE/include/DeckLinkBridge.h" \
    "$SRC"/Sources/*.swift "$WORK/obj/$arch"/*.o \
    -lc++ -framework CoreVideo -framework CoreFoundation \
    -o "$WORK/LiveCaptions-$arch"
}

echo "→ Compiling (Apple silicon)"
build_arch arm64

echo "→ Compiling (Intel)"
if build_arch x86_64 2>/dev/null; then
  lipo -create "$WORK/LiveCaptions-arm64" "$WORK/LiveCaptions-x86_64" -output "$BIN"
else
  echo "  (Intel build skipped; app will run on Apple silicon Macs)"
  cp "$WORK/LiveCaptions-arm64" "$BIN"
fi

if [ -f AppIcon.icns ]; then cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"; fi

# Bundle the newest Companion module package so the app can offer it for download.
MODULE_TGZ="$(ls -t "$SRC"/companion-module/ncc-livecaptions-*.tgz 2>/dev/null | head -1 || true)"
if [ -n "$MODULE_TGZ" ]; then
  cp "$MODULE_TGZ" "$APP/Contents/Resources/"
  echo "  (Included Companion module $(basename "$MODULE_TGZ"))"
else
  echo "  (No Companion module package found; run companion-module/build.sh to include it)"
fi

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
  <key>CFBundleShortVersionString</key><string>1.2</string>
  <key>CFBundleVersion</key><string>1.2</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Live Captions listens to the speaker's audio to create captions.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Live Captions turns speech into captions on this Mac.</string>
</dict>
</plist>
PLIST

/usr/libexec/PlistBuddy -c "Add :LCUpdateRepository string $GITHUB_REPO" "$APP/Contents/Info.plist"

cat > "$WORK/entitlements.plist" <<'ENT'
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
codesign --force --deep --sign - --entitlements "$WORK/entitlements.plist" "$APP"

echo "→ Installing to Applications"
pkill -x LiveCaptions 2>/dev/null || true
rm -rf "/Applications/LiveCaptions.app"    # older builds used this name
rm -rf "/Applications/Live Captions.app"
ditto "$APP" "/Applications/Live Captions.app"
touch "/Applications/Live Captions.app"   # nudge Finder to refresh the icon

# A zip copies cleanly between Macs and is what goes on the GitHub release.
rm -f "$SRC/LiveCaptions.zip" "$SRC/Live Captions.zip"
ditto -c -k --keepParent "/Applications/Live Captions.app" "$SRC/Live Captions.zip"
rm -rf "$WORK"

echo "✓ Installed /Applications/Live Captions.app (shareable copy: Live Captions.zip) — launching it now"
open "/Applications/Live Captions.app"
