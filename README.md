<p align="center">
  <img src="assets/MixxxVision-icon-1024.png" width="150" alt="MixxxVision App Icon" />
</p>

<h1 align="center">MixxxVision</h1>

<p align="center">
  <strong>Ultra-low-latency native macOS Video DJ companion for <a href="https://mixxx.org">Mixxx</a>.</strong><br/>
  Built with Swift, CoreMIDI, AVFoundation, VideoToolbox, and Metal for Apple Silicon.
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-black?logo=apple" />
  <img alt="Mixxx" src="https://img.shields.io/badge/Mixxx-2.4%20%2F%202.5-FF6B00" />
  <img alt="Metal" src="https://img.shields.io/badge/GPU-Metal%2060%2F120fps-00B8D4" />
  <img alt="License" src="https://img.shields.io/badge/License-MIT-green" />
</p>

---

## Highlights

- **Zero-Patch Mixxx Sync over macOS IAC Driver:** Uses a lightweight output-only Mixxx JavaScript controller script (`MixxxVideoBridge`) streaming 14-bit playhead positions (16,384 steps), 14-bit master crossfader, deck volumes, play states, filter knobs, beat pulses, and Track Fingerprint SysEx — with **zero conflict** alongside hardware DJ controllers like Native Instruments Traktor Kontrol Z1/Z2.
- **Hands-Free Automatic Track Loading:** Indexes your music video folders in memory (<0.1 ms lookup) and watches Mixxx's `mixxxdb.sqlite` so loading a track in Mixxx automatically loads and syncs its matching `.mp4` / `.mov` / `.m4v` (or sibling video file next to an `.mp3`/`.wav`).
- **Zero-Lag Scratching Engine:** Choose between **ProRes 422 Proxy (4 GB rolling LRU cache)** using Apple Silicon's hardware Media Engine for all-I-frame <5 ms reverse scratching, or **Direct H.264/HEVC/VP9/AV1 + 150-frame unified-RAM scratch cache** (zero temp disk writes).
- **26 Pro GPU Metal Transitions + Random Mode:** Cut, Dissolve, Additive, Fade to Black/White, Difference, Multiply, Maximum/Minimum, Luma Wipe, Horizontal/Vertical/Diagonal Wipes, Iris Circle, Barn Doors, Push Slide, Tile Grid, Venetian Blinds, 3D Cube, 3D Flip, Zoom Punch, Swirl Vortex, RGB Split, Pixelate, Strobe Cut, and Blur Dissolve — all with a live Parameter slider.
- **11 Real-Time GPU Video Effects:** Filter Color, RGB Split, Beat Zoom, Kaleidoscope, Mirror (H / 4-Quad), Strobe, Pixel 8-Bit, VHS Glitch, Neon Edges, Invert/Solarize, and Vignette Blur — with Wet/Amount, Param, and optional Mixxx QuickEffect Filter modulation.
- **Always-On-Top Floating Mini-Overlay (`⇧⌘P`):** Floats cleanly right on top of **native macOS Fullscreen Mixxx** with fullscreen-safe in-panel drawers (Transitions, FX, Overlays, MIDI Learn) and resizable Deck 1 / Master / Deck 2 previews, while your audience sees the **borderless fullscreen Program Output (`⌘F`)** on an external display or projector.
- **Graphics Overlays (`⌘5`), Live Camera & Booth Tools:** Transparent PNG Logo Overlay (with Beat Bounce & per-deck/master routing), Text & Scrolling Marquee Ticker, Auto **"Now Playing"** lower-third, **Border Fill** (eliminates black bars on 4:3/vertical videos), **Fallback GPU Visualizers** for audio-only tracks (`Aurora Waves`, `Club Rings`, `Cyber Grid`), **Live Camera / Crowd Cam** (Mac webcam, iPhone Continuity Camera, or USB HDMI capture card in Full Screen or PiP), **Master Blackout (`⌘B`)**, and **Global A/V Latency Offset (`±250 ms`)**.
- **MIDI Learn & Passthrough:** 1-click MIDI Learn from any plugged-in hardware MIDI controller plus built-in IAC Channel 5 passthrough (CC 20–37).

---

## Quick Start

### 1. Enable the macOS IAC Driver
1. Open **Audio MIDI Setup** (`/Applications/Utilities/Audio MIDI Setup.app`).
2. Press **`⌘2`** (**Window → Show MIDI Studio**) and double-click **IAC Driver**.
3. Check **Device is online**, ensure at least one port (e.g., `Bus 1`) exists, and click **Apply**.

### 2. Install the Mixxx Bridge Script
1. In **Mixxx**, open **Preferences → Controllers** (`⌘,`) and click **Open User Mapping Folder**.
2. Copy both files directly into that folder:
   - `mixxx-bridge/MixxxVideoBridge.midi.xml`
   - `mixxx-bridge/MixxxVideoBridge.js`
3. Fully quit (`⌘Q`) and reopen **Mixxx**.
4. In **Preferences → Controllers**, select **IAC Driver Bus 1** on the left, check **Enabled**, choose **MixxxVideoBridge (IAC Driver)** under **Load Mapping**, and click **OK**. *(Your existing hardware DJ controller remains untouched.)*

### 3. Build & Launch `MixxxVision.app`
```bash
chmod +x build.sh
./build.sh
open build/MixxxVision.app
```
> **Note:** Metal shaders compile at runtime via `MTLDevice.makeLibrary(source:options:)`, so only Apple Command Line Tools are required — full Xcode is not needed.

### 4. Point MixxxVision to Your Music Videos Folder
1. Open **MixxxVision** first, then launch **Mixxx**.
2. Click **`Set Video Folder / DB Access`** in the top bar once and select the folder(s) containing your music videos.
3. Load any video onto Deck 1 or Deck 2 in Mixxx — it auto-loads and tracks live!

---

## Project Structure

```text
MixxxVision/
├── mixxx-bridge/          # Mixxx 2.4 / 2.5 output-only IAC MIDI bridge (.midi.xml + .js)
├── MixxxVideoDeck/        # Native Swift 5.9+ / macOS 14+ Metal companion package
│   ├── Package.swift
│   └── Sources/MixxxVideoDeck/
│       ├── Models/        # Thread-safe OSAllocatedUnfairLock sync store & diagnostics
│       ├── MIDI/          # CoreMIDI IAC receiver, hardware passthrough & MIDI Learn
│       ├── Database/      # SQLite watcher + in-memory VideoLibraryIndex
│       ├── Video/         # ProRes 422 Proxy 4GB LRU transcoder, RAM FrameCache, DeckEngine
│       ├── Rendering/     # 26 Metal transitions, 11 GPU FX, Logo/Text/Border Fill overlays
│       └── UI/            # Main Control Window, Floating Mini-Overlay, Fullscreen Output
├── assets/                # Official MixxxVision logo & multi-res macOS AppIcon.icns
├── docs/                  # GitHub Pages documentation, tutorials & troubleshooting site
├── build.sh               # Release build & .app packager
└── capture-screenshots.sh # Interactive helper to capture screenshots into docs/images/
```

---

## Documentation & Troubleshooting

- **Live Documentation Site:** https://tombruton87.github.io/MixxxVision/
- **Installation & IAC Setup:** [`docs/setup.html`](docs/setup.html)
- **Step-by-Step DJ Tutorials:** [`docs/tutorials.html`](docs/tutorials.html)
- **Features, Transitions, FX, Overlays & MIDI Reference:** [`docs/guide.html`](docs/guide.html)
- **Troubleshooting & Diagnostics FAQ:** [`docs/troubleshooting.html`](docs/troubleshooting.html)

## License

Released under the [MIT License](LICENSE).
