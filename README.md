<p align="center">
  <img src="assets/MixxxVision-icon-1024.png" width="150" alt="MixxxVision App Icon" />
</p>

<h1 align="center">MixxxVision</h1>

<p align="center">
  <strong>Ultra-low-latency native macOS Video DJ companion for <a href="https://mixxx.org">Mixxx</a>.</strong><br/>
  Built with Swift, CoreMIDI, AVFoundation, VideoToolbox, and Metal for Apple Silicon.
</p>

<p align="center">
  <a href="https://github.com/tombruton87/MixxxVision/releases/latest">
    <img alt="Download DMG" src="https://img.shields.io/badge/Download-MixxxVision%20v0.3.0%20DMG%20(2.7%20MB)-00B8D4?style=for-the-badge&logo=apple" />
  </a>
  <a href="https://tombruton87.github.io/MixxxVision/">
    <img alt="Documentation" src="https://img.shields.io/badge/Docs%20%26%20Tutorials-GitHub%20Pages-6c47ff?style=for-the-badge" />
  </a>
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-black?logo=apple" />
  <img alt="Mixxx" src="https://img.shields.io/badge/Mixxx-2.4%20%2F%202.5-FF6B00" />
  <img alt="Metal" src="https://img.shields.io/badge/GPU-Metal%2060%2F120fps-00B8D4" />
  <img alt="License" src="https://img.shields.io/badge/License-MIT-green" />
</p>

<p align="center">
  <img src="docs/images/main-window.png" width="880" alt="MixxxVision Control Window" />
</p>

---

## Quick Install (Recommended — DMG, No Coding Tools Needed)

**[Download MixxxVision-0.3.0-arm64.dmg (2.7 MB)](https://github.com/tombruton87/MixxxVision/releases/download/v0.3.0/MixxxVision-0.3.0-arm64.dmg)** &nbsp;|&nbsp; [All Releases](https://github.com/tombruton87/MixxxVision/releases) &nbsp;|&nbsp; [Full Setup Guide](https://tombruton87.github.io/MixxxVision/setup.html)

### 1. Install `MixxxVision.app`
1. Open **`MixxxVision-0.3.0-arm64.dmg`** and drag **`MixxxVision.app`** into **`Applications`**.
2. **First launch (unsigned open-source build):** Right-click `MixxxVision.app` in Applications → **Open** → **Open** (or run `xattr -cr /Applications/MixxxVision.app` in Terminal once).

### 2. Enable the macOS IAC Driver
1. Open **Audio MIDI Setup** (`/Applications/Utilities/Audio MIDI Setup.app`).
2. Press **`⌘2`** (**Window → Show MIDI Studio**) and double-click **IAC Driver**.
3. Check **Device is online**, ensure at least one port (`Bus 1`) exists, and click **Apply**.

### 3. Install the Mixxx Controller Bridge (Included in the DMG)
1. Open **Mixxx → Preferences → Controllers** (`⌘,`) and click **Open User Mapping Folder**.
2. Open the **`Mixxx-Controller-Bridge`** folder inside the DMG and copy both files directly into Mixxx's `controllers/` folder:
   - `MixxxVideoBridge.midi.xml`
   - `MixxxVideoBridge.js`
3. Fully quit (`⌘Q`) and relaunch **Mixxx**.
4. In **Preferences → Controllers**, select **IAC Driver Bus 1** on the left, check **Enabled**, choose **MixxxVideoBridge (IAC Driver)** under **Load Mapping**, and click **OK**. *(Your existing hardware DJ controller remains completely untouched.)*

### 4. Auto-Load Your Music Videos
1. Open **MixxxVision** first, then launch **Mixxx**.
2. Click **`Set Video Folder / DB Access`** in MixxxVision's top bar once and select the folder(s) containing your `.mp4` / `.mov` / `.m4v` music videos.
3. Load any video onto Deck 1 or Deck 2 in Mixxx — it auto-loads and tracks live!

---

## Highlights

- **Tiny & Native (`4.5 MB` app / `2.7 MB` DMG, zero external dependencies):** Pure Swift, CoreMIDI, AVFoundation, VideoToolbox, and Metal for macOS 14+ Apple Silicon.
- **Zero-Conflict Mixxx Sync over IAC Driver:** Output-only Mixxx controller script streaming 14-bit playhead positions (16,384 steps), 14-bit crossfader, deck volumes, play states, filter knobs, beat pulses, and Track Fingerprint SysEx alongside hardware controllers like Traktor Kontrol Z1/Z2.
- **Hands-Free Automatic Track Loading:** In-memory video duration index (<0.1 ms lookup) + SQLite watcher supporting direct `.mp4`/`.mov`/`.m4v` files and sibling videos next to `.mp3`/`.wav` tracks.
- **Zero-Lag Scratching Engine:** Switch anytime between **ProRes 422 Proxy (4 GB rolling LRU cache)** using Apple Silicon's hardware Media Engine for <5 ms reverse scratching, or **Direct H.264/HEVC/VP9/AV1 + 150-frame unified-RAM cache**.
- **26 Pro GPU Metal Transitions + Random Mode:** Cut, Dissolve, Additive, Fade to Black/White, Difference, Multiply, Maximum/Minimum, Luma Wipe, Horizontal/Vertical/Diagonal Wipes, Iris Circle, Barn Doors, Push Slide, Tile Grid, Venetian Blinds, 3D Cube, 3D Flip, Zoom Punch, Swirl Vortex, RGB Split, Pixelate, Strobe Cut, and Blur Dissolve — all with a live Parameter slider.
- **11 Real-Time GPU Video Effects:** Filter Color, RGB Split, Beat Zoom, Kaleidoscope, Mirror (H / 4-Quad), Strobe, Pixel 8-Bit, VHS Glitch, Neon Edges, Invert/Solarize, and Vignette Blur — with Wet/Amount, Param, and optional Mixxx QuickEffect Filter modulation.
- **Always-On-Top Floating Mini-Overlay (`⇧⌘P`):** Floats cleanly right on top of **native macOS Fullscreen Mixxx** with fullscreen-safe in-panel drawers (Transitions, FX, Overlays, MIDI Learn) and resizable Deck 1 / Master / Deck 2 previews, while your audience sees the **borderless fullscreen Program Output (`⌘F`)** on an external display or projector.
- **Graphics Overlays (`⌘5`), Live Camera & Booth Tools:** Transparent PNG Logo Overlay (with Beat Bounce & per-deck/master routing), Text & Scrolling Marquee Ticker, Auto **"Now Playing"** lower-third, **Border Fill** (eliminates black bars on 4:3/vertical videos), **Fallback GPU Visualizers** for audio-only tracks (`Aurora Waves`, `Club Rings`, `Cyber Grid`), **Live Camera / Crowd Cam** (Mac webcam, iPhone Continuity Camera, or USB HDMI capture card in Full Screen or PiP), **Master Blackout (`⌘B`)**, and **Global A/V Latency Offset (`±250 ms`)**.
- **MIDI Learn & Passthrough:** 1-click MIDI Learn from any plugged-in hardware MIDI controller plus built-in IAC Channel 5 passthrough (CC 20–37).

---

## Documentation & Tutorials

- **Live Documentation Site:** https://tombruton87.github.io/MixxxVision/
- **Download & Setup Guide:** https://tombruton87.github.io/MixxxVision/setup.html
- **Step-by-Step DJ Tutorials:** https://tombruton87.github.io/MixxxVision/tutorials.html
- **Transitions, FX, Overlays & MIDI Reference:** https://tombruton87.github.io/MixxxVision/guide.html
- **Troubleshooting & Diagnostics FAQ:** https://tombruton87.github.io/MixxxVision/troubleshooting.html

---

## Building from Source (Developers)

Requires macOS 14+ and Apple Command Line Tools (`xcode-select --install`; full Xcode is not required):

```bash
git clone https://github.com/tombruton87/MixxxVision.git
cd MixxxVision
./build.sh                 # Builds build/MixxxVision.app
./package-dmg.sh 0.3.0     # Packages build/MixxxVision-0.3.0-arm64.dmg
open build/MixxxVision.app
```

## License

Released under the [MIT License](LICENSE).
