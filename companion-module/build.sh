#!/bin/bash
# Packages the Live Captions Companion module into a .tgz you can import into Companion
# (Modules › Import module package). Needs Node.js 22 or newer: https://nodejs.org
set -euo pipefail
cd "$(dirname "$0")"
SRC="$(pwd)"

if ! command -v node >/dev/null 2>&1; then
  echo "Node.js isn't installed. Download the LTS installer from https://nodejs.org, run it, then run this again."
  open "https://nodejs.org" 2>/dev/null || true
  exit 1
fi
MAJOR="$(node -p 'process.versions.node.split(".")[0]')"
if [ "$MAJOR" -lt 22 ]; then
  echo "Node.js 22 or newer is needed (this Mac has $(node -v)). Install the LTS version from https://nodejs.org."
  exit 1
fi

# Build outside OneDrive so its thousands of library files don't sync.
WORK="$HOME/Library/Caches/LiveCaptionsCompanionModule"
mkdir -p "$WORK"
rm -rf "$WORK/companion" "$WORK/main.js" "$WORK"/*.tgz "$WORK/pkg"
cp -R companion main.js package.json "$WORK/"
cd "$WORK"

echo "→ Downloading module libraries"
npm install --no-audit --no-fund

echo "→ Packaging"
npx companion-module-build

TGZ="$(ls -t ./*.tgz | head -1)"
cp "$TGZ" "$SRC/"
NAME="$(basename "$TGZ")"
echo "✓ Built $SRC/$NAME"
echo "  In Companion: Modules › Import module package › choose $NAME"
open -R "$SRC/$NAME" 2>/dev/null || true
