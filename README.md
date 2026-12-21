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
    <img alt="Download DMG" src="https://img.shields.io/badge/Download-MixxxVision%20v0.4.0%20DMG-00B8D4?style=for-the-badge&logo=apple" />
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

**[Download MixxxVision-0.4.0-arm64.dmg](https://github.com/tombruton87/MixxxVision/releases/download/v0.4.0/MixxxVision-0.4.0-arm64.dmg)** &nbsp;|&nbsp; [All Releases](https://github.com/tombruton87/MixxxVision/releases) &nbsp;|&nbsp; [Full Setup Guide](https://tombruton87.github.io/MixxxVision/setup.html)

### 1. Install `MixxxVision.app`
1. Open **`MixxxVision-0.4.0-arm64.dmg`** and drag **`MixxxVision.app`** into **`Applications`**.
2. **First launch (unsigned open-source build):** Right-click `MixxxVision.app` in Applications → **Open** → **Open** (or run `xattr -cr /Applications/MixxxVision.app` in Terminal once).

### 2. Enable IAC Driver & Install the Mixxx Bridge (1-Click!)
1. Launch **MixxxVision**, click the **MIDI dropdown** in the top bar, and click **`Install Mixxx Bridge Files… (1-Click)`** — MixxxVision automatically installs the bundled `MixxxVideoBridge.midi.xml` and `MixxxVideoBridge.js` straight into Mixxx's `controllers/` folder.
2. In the same menu, click **`Open macOS Audio MIDI Setup…`**, press **`⌘2`** (**Window → Show MIDI Studio**), double-click **IAC Driver**, check **Device is online**, and click **Apply**.
3. Fully quit (`⌘Q`) and relaunch **Mixxx**.
4. In **Mixxx → Preferences → Controllers**, select **IAC Driver Bus 1** on the left, check **Enabled**, choose **MixxxVideoBridge (IAC Driver)** under **Load Mapping**, and click **OK**. *(Your existing hardware DJ controller remains completely untouched.)*

### 3. Auto-Load Your Music Videos
1. Open **MixxxVision** first, then launch **Mixxx**.
2. Click **`Set Video Folder / DB Access`** in MixxxVision's top bar once and select the folder(s) containing your `.mp4` / `.mov` / `.m4v` music videos.
3. Load any video onto Deck 1 or Deck 2 in Mixxx — it auto-loads and tracks live!

---

## Highlights

- **Tiny & Native (<5 MB app / <3 MB DMG, zero external dependencies):** Pure Swift, CoreMIDI, AVFoundation, VideoToolbox, and Metal for macOS 14+ Apple Silicon, with a **built-in 1-click Mixxx Bridge Installer**.
- **Zero-Conflict Mixxx Sync over IAC Driver:** Output-only Mixxx controller script streaming 14-bit playhead positions (16,384 steps), 14-bit crossfader, deck volumes, play states, filter knobs, 3-band EQ knobs, beat pulses, and Track Fingerprint SysEx alongside hardware controllers like Traktor Kontrol Z1/Z2.
- **Hands-Free Automatic Track Loading:** In-memory video duration index (<0.1 ms lookup) + SQLite watcher supporting direct `.mp4`/`.mov`/`.m4v` files and sibling videos next to `.mp3`/`.wav` tracks.
- **Zero-Lag Scratching Engine:** Switch anytime between **ProRes 422 Proxy (4 GB rolling LRU cache)** using Apple Silicon's hardware Media Engine for <5 ms reverse scratching, or **Direct H.264/HEVC/VP9/AV1 + 150-frame unified-RAM cache**.
- **26 Pro GPU Metal Transitions + Random Mode:** Cut, Dissolve, Additive, Fade to Black/White, Difference, Multiply, Maximum/Minimum, Luma Wipe, Horizontal/Vertical/Diagonal Wipes, Iris Circle, Barn Doors, Push Slide, Tile Grid, Venetian Blinds, 3D Cube, 3D Flip, Zoom Punch, Swirl Vortex, RGB Split, Pixelate, Strobe Cut, and Blur Dissolve — all with a live Parameter slider.
- **Per-Deck Live GPU Video FX + Mixxx EQ Reactivity:** 11 live Metal effects (Filter Color, RGB Split, Beat Zoom, Kaleidoscope, Mirror, Strobe, Pixel 8-Bit, VHS Glitch, Neon Edges, Invert/Solarize, Vignette Blur) usable **Linked** or **independently on Deck 1 & Deck 2**, plus **Filter → FX** and **EQ → Video** (Mixxx Low/Mid/High EQ knobs drive bass punch zoom, saturation, and highlight contrast).
- **Ambient VJ Loop 4-Pad Bank:** Drop up to 4 seamless looping `.mp4`/`.mov` VJ clips into persistent pads (`Pad 1–4`), running either as an **Audio Fallback** behind audio-only tracks or **Override Mix** over Master — triggerable via click or MIDI Learn (Ch 5 CC 38–41).
- **Always-On-Top Floating Mini-Overlay (`⇧⌘P`) + HDMI Hot-Plug Recovery:** Floats cleanly over **native macOS Fullscreen Mixxx** with fullscreen-safe drawers and resizable previews, remembers your external projector display, automatically re-locks borderless fullscreen if an HDMI cable reconnects, and includes a toggleable **Soundcheck Telemetry HUD (`⇧⌘H`)** (live FPS, sync drift ms, ProRes cache MB).
- **Graphics Overlays (`⌘5`), Logo Slideshow & Live Camera:** Single transparent PNG logo or **rotating Sponsor Logo Slideshow Folder** (3–60 s smooth fades + Beat Bounce), Text & Scrolling Marquee Ticker, Auto **"Now Playing"** lower-third, **Border Fill**, **Fallback GPU Visualizers** (`Aurora Waves`, `Club Rings`, `Cyber Grid`), **Live Camera / Crowd Cam (`⇧⌘C`)**, **Master Blackout (`⌘B`)**, and **Global A/V Latency Offset (`±250 ms`)**.
- **MIDI Learn & Passthrough:** 1-click MIDI Learn from any plugged-in hardware MIDI controller plus built-in IAC Channel 5 passthrough (CC 20–42).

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
./package-dmg.sh 0.4.0     # Packages build/MixxxVision-0.4.0-arm64.dmg
open build/MixxxVision.app
```

## License

Released under the [MIT License](LICENSE).
