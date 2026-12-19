#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMG_DIR="$ROOT_DIR/docs/images"
mkdir -p "$IMG_DIR"

echo "============================================================"
echo "  MixxxVision Screenshot Helper (for GitHub Pages & README)"
echo "============================================================"
echo ""
echo "This helper lets you capture crisp screenshots straight into"
echo "docs/images/ so they automatically appear on the website."
echo ""
echo "Pick a shot to capture (uses macOS interactive window capture:"
echo "hover over the window you want and click, or press Space to toggle):"
echo ""
echo "  1) main-window.png      — Full MixxxVision Control Window"
echo "  2) floating-overlay.png — Floating Mini-Overlay over Fullscreen Mixxx"
echo "  3) transitions-fx.png   — Transitions / FX Drawer open"
echo "  4) overlays-panel.png   — Graphics Overlays (Logo, Ticker, Border Fill)"
echo "  5) midi-learn.png       — MIDI Learn & Passthrough Drawer"
echo "  6) Capture ALL 5 one by one"
echo ""
read -rp "Enter choice [1-6]: " choice

capture_one() {
    local filename="$1"
    local desc="$2"
    echo ""
    echo "==> Ready to capture: $filename ($desc)"
    echo "    Click the target window (or drag a region) when the crosshair appears..."
    screencapture -i -o "$IMG_DIR/$filename"
    if [[ -f "$IMG_DIR/$filename" ]]; then
        echo "    Saved: docs/images/$filename"
    else
        echo "    Skipped $filename"
    fi
}

case "$choice" in
    1) capture_one "main-window.png" "Full MixxxVision Control Window" ;;
    2) capture_one "floating-overlay.png" "Floating Mini-Overlay over Fullscreen Mixxx" ;;
    3) capture_one "transitions-fx.png" "Transitions / FX Drawer open" ;;
    4) capture_one "overlays-panel.png" "Graphics Overlays (Logo, Ticker, Border Fill)" ;;
    5) capture_one "midi-learn.png" "MIDI Learn & Passthrough Drawer" ;;
    6)
        capture_one "main-window.png" "Full MixxxVision Control Window"
        capture_one "floating-overlay.png" "Floating Mini-Overlay over Fullscreen Mixxx"
        capture_one "transitions-fx.png" "Transitions / FX Drawer open"
        capture_one "overlays-panel.png" "Graphics Overlays (Logo, Ticker, Border Fill)"
        capture_one "midi-learn.png" "MIDI Learn & Passthrough Drawer"
        ;;
    *) echo "Invalid choice." ; exit 1 ;;
esac

echo ""
echo "Done! Commit and push to update your GitHub Pages site:"
echo "  git add docs/images/*.png && git commit -m \"Add MixxxVision screenshots\" && git push"
