#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_DIR="$ROOT_DIR/MixxxVideoDeck"
BUILD_OUT="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_OUT/MixxxVision.app"
ICON_SRC="$ROOT_DIR/assets/AppIcon.icns"

echo "==> Building MixxxVision (Release, Apple Silicon arm64)..."
cd "$PKG_DIR"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/MixxxVideoClangCache}"
swift build -c release --disable-sandbox

BIN_PATH="$(swift build -c release --disable-sandbox --show-bin-path)/MixxxVideoDeck"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: Compiled binary not found at $BIN_PATH"
    exit 1
fi

echo "==> Packaging macOS .app bundle at $APP_BUNDLE..."
rm -rf "$BUILD_OUT/MixxxVideoDeck.app" "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/MixxxVision"
chmod +x "$APP_BUNDLE/Contents/MacOS/MixxxVision"

if [[ -f "$ICON_SRC" ]]; then
    cp "$ICON_SRC" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

if [[ -d "$ROOT_DIR/mixxx-bridge" ]]; then
    cp -R "$ROOT_DIR/mixxx-bridge" "$APP_BUNDLE/Contents/Resources/mixxx-bridge"
fi

if [[ -d "$ROOT_DIR/mixxx-skin" ]]; then
    cp -R "$ROOT_DIR/mixxx-skin" "$APP_BUNDLE/Contents/Resources/mixxx-skin"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>MixxxVision</string>
    <key>CFBundleDisplayName</key>
    <string>MixxxVision</string>
    <key>CFBundleIdentifier</key>
    <string>com.mixxxvision.app</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleShortVersionString</key>
    <string>0.5.0</string>
    <key>CFBundleExecutable</key>
    <string>MixxxVision</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>NSCameraUsageDescription</key>
    <string>MixxxVision uses your camera or capture card when you enable the Live Camera / Crowd Cam overlay.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>MixxxVision uses your selected audio input (e.g., BlackHole or DJ mixer interface) only when you enable Include Audio while recording a video mix.</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <false/>
</dict>
</plist>
PLIST

echo "==> Ad-hoc signing app bundle for stable macOS permissions..."
codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo ""
echo "✅ Build succeeded!"
echo "   App Bundle: $APP_BUNDLE"
echo ""
echo "Run with:"
echo "   open \"$APP_BUNDLE\""
