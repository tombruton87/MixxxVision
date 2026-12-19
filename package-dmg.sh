#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSION="${1:-0.2.0}"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/MixxxVision.app"
DMG_STAGE="/tmp/MixxxVision-DMG-Stage"
DMG_OUT="$BUILD_DIR/MixxxVision-${VERSION}-arm64.dmg"

echo "==> Building fresh MixxxVision.app..."
"$ROOT_DIR/build.sh"

echo "==> Preparing DMG staging folder..."
rm -rf "$DMG_STAGE" "$DMG_OUT"
mkdir -p "$DMG_STAGE"
cp -R "$APP_BUNDLE" "$DMG_STAGE/MixxxVision.app"
cp -R "$ROOT_DIR/mixxx-bridge" "$DMG_STAGE/Mixxx-Controller-Bridge"
ln -s /Applications "$DMG_STAGE/Applications"

cat > "$DMG_STAGE/INSTALL.txt" <<'TXT'
MixxxVision — Quick Install
===========================

1. Drag MixxxVision.app into the Applications folder.
2. Open Mixxx -> Preferences -> Controllers -> "Open User Mapping Folder",
   and copy the two files inside "Mixxx-Controller-Bridge" directly into that folder.
3. Enable the macOS IAC Driver in Audio MIDI Setup (Cmd+2 -> IAC Driver -> Device is online).
4. Restart Mixxx, enable IAC Driver Bus 1, and load "MixxxVideoBridge (IAC Driver)".

First launch note (unsigned open-source build):
If macOS says the developer cannot be verified, Right-Click MixxxVision.app -> Open,
or run in Terminal:  xattr -cr /Applications/MixxxVision.app
TXT

echo "==> Creating compressed DMG at $DMG_OUT..."
hdiutil create \
    -volname "MixxxVision ${VERSION}" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    "$DMG_OUT"

rm -rf "$DMG_STAGE"
echo ""
echo "✅ DMG ready for GitHub Releases:"
echo "   $DMG_OUT"
