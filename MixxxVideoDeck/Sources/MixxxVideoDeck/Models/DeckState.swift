import Foundation
import os

/// Scratch cache strategy: Direct H.264/HEVC + unified-RAM cache vs. rolling 4 GB Apple ProRes 422 Proxy cache.
public enum ScratchCacheMode: Int, CaseIterable, Identifiable, Sendable {
    case proResLRU = 0
    case directRAM = 1

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .proResLRU: return "ProRes Cache (4GB)"
        case .directRAM: return "Direct MP4 + RAM"
        }
    }

    public var shortLabel: String {
        switch self {
        case .proResLRU: return "ProRes"
        case .directRAM: return "Direct"
        }
    }
}

/// 26 real-time GPU transitions rendered in the Metal compositor + Random auto-picker.
public enum TransitionType: Int, CaseIterable, Identifiable, Sendable {
    // Blends (0..8 + 25)
    case cut = 25
    case dissolve = 0
    case additive = 1
    case fadeToBlack = 2
    case fadeToWhite = 3
    case difference = 4
    case multiply = 5
    case maximum = 6
    case minimum = 7
    case lumaWipe = 8

    // Geometric Wipes & Slides (9..16)
    case horizontalWipe = 9
    case verticalWipe = 10
    case diagonalWipe = 11
    case irisCircle = 12
    case barnDoors = 13
    case pushSlide = 14
    case tileGrid = 15
    case blinds = 16

    // 3D & Club FX Transitions (17..24)
    case cube3D = 17
    case flip3D = 18
    case zoomPunch = 19
    case swirl = 20
    case rgbSplit = 21
    case pixelate = 22
    case strobeCut = 23
    case blurDissolve = 24

    // Meta-mode: picks a fresh concrete transition on every track load
    case random = 99

    public var id: Int { rawValue }

    public static var concreteCases: [TransitionType] {
        allCases.filter { $0 != .random }
    }

    public var label: String {
        switch self {
        case .random: return "Random"
        case .cut: return "Cut"
        case .dissolve: return "Dissolve"
        case .additive: return "Additive"
        case .fadeToBlack: return "Fade To Black"
        case .fadeToWhite: return "Fade To White"
        case .difference: return "Difference"
        case .multiply: return "Multiply"
        case .maximum: return "Maximum (Lighten)"
        case .minimum: return "Minimum (Darken)"
        case .lumaWipe: return "Luma Wipe"
        case .horizontalWipe: return "Horizontal Wipe"
        case .verticalWipe: return "Vertical Wipe"
        case .diagonalWipe: return "Diagonal Wipe"
        case .irisCircle: return "Iris Circle"
        case .barnDoors: return "Barn Doors"
        case .pushSlide: return "Push Slide"
        case .tileGrid: return "Tile Grid"
        case .blinds: return "Venetian Blinds"
        case .cube3D: return "3D Cube"
        case .flip3D: return "3D Flip"
        case .zoomPunch: return "Zoom Punch"
        case .swirl: return "Swirl Vortex"
        case .rgbSplit: return "RGB Split"
        case .pixelate: return "Pixelate"
        case .strobeCut: return "Strobe Cut"
        case .blurDissolve: return "Blur Dissolve"
        }
    }

    public var category: String {
        switch self {
        case .random: return "Auto"
        case .cut, .dissolve, .additive, .fadeToBlack, .fadeToWhite, .difference, .multiply, .maximum, .minimum, .lumaWipe:
            return "Blends"
        case .horizontalWipe, .verticalWipe, .diagonalWipe, .irisCircle, .barnDoors, .pushSlide, .tileGrid, .blinds:
            return "Wipes & Slides"
        case .cube3D, .flip3D, .zoomPunch, .swirl, .rgbSplit, .pixelate, .strobeCut, .blurDissolve:
            return "3D & Club FX"
        }
    }

    public var paramLabel: String {
        switch self {
        case .cut: return "Cut Point"
        case .dissolve, .additive: return "Curve"
        case .fadeToBlack, .fadeToWhite: return "Hold"
        case .difference, .multiply, .maximum, .minimum: return "Intensity"
        case .lumaWipe: return "Softness"
        case .horizontalWipe, .verticalWipe, .diagonalWipe, .irisCircle, .barnDoors: return "Feather"
        case .pushSlide: return "Ease"
        case .tileGrid: return "Grid Size"
        case .blinds: return "Slats"
        case .cube3D, .flip3D: return "Perspective"
        case .zoomPunch: return "Zoom"
        case .swirl: return "Twist"
        case .rgbSplit: return "Spread"
        case .pixelate: return "Blocks"
        case .strobeCut: return "Speed"
        case .blurDissolve: return "Blur"
        case .random: return "Param"
        }
    }
}

/// 11 real-time GPU Metal Video Effects with dedicated Amount/Wet & Param controls + optional Mixxx Filter/Beat modulation.
public enum VideoFXMode: Int, CaseIterable, Identifiable, Sendable {
    case off = 0
    case filterGlow = 1
    case rgbGlitch = 2
    case beatPulseZoom = 3
    case kaleidoscope = 4
    case mirror = 5
    case strobeFlash = 6
    case pixelate8Bit = 7
    case vhsGlitch = 8
    case neonEdges = 9
    case colorInvert = 10
    case vignetteBlur = 11

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .off: return "Off"
        case .filterGlow: return "Filter Color"
        case .rgbGlitch: return "RGB Split"
        case .beatPulseZoom: return "Beat Zoom"
        case .kaleidoscope: return "Kaleidoscope"
        case .mirror: return "Mirror"
        case .strobeFlash: return "Strobe"
        case .pixelate8Bit: return "Pixel 8-Bit"
        case .vhsGlitch: return "VHS Glitch"
        case .neonEdges: return "Neon Edges"
        case .colorInvert: return "Invert"
        case .vignetteBlur: return "Vignette Blur"
        }
    }

    public var paramLabel: String {
        switch self {
        case .off: return "Param"
        case .filterGlow: return "Warm/Cool"
        case .rgbGlitch: return "Angle"
        case .beatPulseZoom: return "Bounce"
        case .kaleidoscope: return "Folds"
        case .mirror: return "H / Quad"
        case .strobeFlash: return "Rate"
        case .pixelate8Bit: return "Posterize"
        case .vhsGlitch: return "Jitter"
        case .neonEdges: return "Hue"
        case .colorInvert: return "Solarize"
        case .vignetteBlur: return "Vignette"
        }
    }
}

/// Bindable MixxxVision overlay & live-mixing actions controllable via MIDI Learn or Mixxx IAC Ch 5 passthrough.
public enum MIDIControlAction: String, CaseIterable, Identifiable, Codable, Sendable {
    case nextTransition
    case prevTransition
    case randomTransition
    case transitionParam
    case nextFX
    case prevFX
    case toggleFX
    case fxAmount
    case fxParam
    case toggleChannelFaders
    case toggleFloatingOverlay
    case toggleOutputFullscreen
    case toggleLogoOverlay
    case toggleTextOverlay
    case triggerNowPlaying
    case toggleBorderFill
    case toggleBlackout
    case toggleLiveCamera
    case vjLoopPad1
    case vjLoopPad2
    case vjLoopPad3
    case vjLoopPad4
    case toggleEQReactive
    case autoCrossfade
    case toggleRecordMix

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .nextTransition: return "Next Transition"
        case .prevTransition: return "Previous Transition"
        case .randomTransition: return "Random / Roll Transition"
        case .transitionParam: return "Transition Parameter"
        case .nextFX: return "Next Video FX"
        case .prevFX: return "Previous Video FX"
        case .toggleFX: return "Video FX On / Off"
        case .fxAmount: return "FX Amount (Wet)"
        case .fxParam: return "FX Parameter"
        case .toggleChannelFaders: return "Channel Faders Link"
        case .toggleFloatingOverlay: return "Toggle Floating Overlay"
        case .toggleOutputFullscreen: return "Toggle Output Fullscreen"
        case .toggleLogoOverlay: return "Toggle Logo Overlay"
        case .toggleTextOverlay: return "Toggle Text / Ticker"
        case .triggerNowPlaying: return "Show Now Playing Banner"
        case .toggleBorderFill: return "Toggle Border Fill"
        case .toggleBlackout: return "Master Blackout (Fade)"
        case .toggleLiveCamera: return "Toggle Live Camera / Cam"
        case .vjLoopPad1: return "VJ Loop Pad 1"
        case .vjLoopPad2: return "VJ Loop Pad 2"
        case .vjLoopPad3: return "VJ Loop Pad 3"
        case .vjLoopPad4: return "VJ Loop Pad 4"
        case .toggleEQReactive: return "Toggle EQ → Video FX"
        case .autoCrossfade: return "Auto Video Crossfade"
        case .toggleRecordMix: return "Record Video Mix (REC)"
        }
    }

    public var isContinuous: Bool {
        switch self {
        case .transitionParam, .fxAmount, .fxParam:
            return true
        default:
            return false
        }
    }

    /// Default IAC Channel 5 (0-indexed ch 4, status 0xB4) CC number for Mixxx bridge passthrough.
    public var defaultPassthroughCC: UInt8 {
        switch self {
        case .nextTransition: return 20
        case .prevTransition: return 21
        case .randomTransition: return 22
        case .transitionParam: return 23
        case .nextFX: return 24
        case .prevFX: return 25
        case .toggleFX: return 26
        case .fxAmount: return 27
        case .fxParam: return 28
        case .toggleChannelFaders: return 29
        case .toggleFloatingOverlay: return 30
        case .toggleOutputFullscreen: return 31
        case .toggleLogoOverlay: return 32
        case .toggleTextOverlay: return 33
        case .triggerNowPlaying: return 34
        case .toggleBorderFill: return 35
        case .toggleBlackout: return 36
        case .toggleLiveCamera: return 37
        case .vjLoopPad1: return 38
        case .vjLoopPad2: return 39
        case .vjLoopPad3: return 40
        case .vjLoopPad4: return 41
        case .toggleEQReactive: return 42
        case .autoCrossfade: return 43
        case .toggleRecordMix: return 44
        }
    }
}

/// A single learned MIDI binding (Note On or Control Change on any channel).
public struct MIDIBinding: Equatable, Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case cc
        case note
    }

    public let kind: Kind
    public let channel: UInt8   // 0..15 (displayed as 1..16)
    public let number: UInt8    // CC number or MIDI note number (0..127)

    public var displayText: String {
        let ch = Int(channel) + 1
        switch kind {
        case .cc: return "Ch \(ch) CC \(number)"
        case .note: return "Ch \(ch) Note \(number)"
        }
    }
}

/// ProRes background transcode status for a loaded deck video.
public enum CacheStatus: Equatable, Sendable {
    case empty
    case originalOnly
    case transcoding(progress: Double)
    case proResReady
    case failed(String)

    public var badgeText: String {
        switch self {
        case .empty: return "No Video"
        case .originalOnly: return "MP4 Direct"
        case .transcoding(let p): return "ProRes \(Int(p * 100))%"
        case .proResReady: return "ProRes Ready"
        case .failed: return "MP4 Fallback"
        }
    }
}

/// Track fingerprint transmitted over SysEx by MixxxVideoBridge.js on track_loaded.
public struct TrackFingerprint: Equatable, Sendable {
    public let deck: Int           // 1 or 2
    public let durationMs: UInt32
    public let sampleRate: UInt32
    public let trackSamples: UInt64

    public var durationSeconds: Double {
        Double(durationMs) / 1000.0
    }
}

/// Real-time numeric state for a single deck (read by video engine & Metal shader at 60/120Hz).
public struct SingleDeckSyncState: Sendable {
    public var normalizedPosition: Double = 0.0   // 0.0 .. 1.0 (from 14-bit Pitch Bend)
    public var positionUpdatedAt: CFTimeInterval = 0
    public var isPlaying: Bool = false
    public var isTrackLoaded: Bool = false
    public var volume: Float = 1.0                // 0.0 .. 1.0
    public var rateRatio: Double = 1.0            // ~0.5 .. 1.5
    public var filterKnob: Float = 0.5            // 0.0 = LP, 0.5 = neutral, 1.0 = HP
    public var eqLow: Float = 0.5                 // 0.0 = kill, 0.5 = neutral, 1.0 = boost
    public var eqMid: Float = 0.5
    public var eqHigh: Float = 0.5
    public var beatActive: Bool = false
    public var lastBeatTime: CFTimeInterval = 0
    public var beatIntervalSec: Double = 0.5      // Measured live beat period (default 120 BPM)
    public var beatCount: Int = 0
}

/// Procedural GPU fallback visualizer displayed when an audio-only track (no video file) is playing.
public enum FallbackVisualizerMode: Int, CaseIterable, Identifiable, Codable, Sendable {
    case off = 0
    case auroraWaves = 1
    case clubRings = 2
    case cyberGrid = 3

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .off: return "Off (Black)"
        case .auroraWaves: return "Aurora Waves"
        case .clubRings: return "Club Rings"
        case .cyberGrid: return "Cyber Grid"
        }
    }
}

/// Snapshot of real-time mixer state shared lock-free/low-latency between CoreMIDI, VideoEngine, and Metal.
public struct MixerSyncSnapshot: Sendable {
    public var deck1 = SingleDeckSyncState()
    public var deck2 = SingleDeckSyncState()
    public var crossfader: Float = 0.0            // -1.0 (Deck 1) .. +1.0 (Deck 2)
    public var selectedTransition: TransitionType = .dissolve
    public var activeTransition: TransitionType = .dissolve  // Concrete transition rendered by Metal
    public var transitionParam: Float = 0.5                  // 0.0 .. 1.0
    public var fxMode: VideoFXMode = .off
    public var fxAmount: Float = 0.65                        // 0.0 .. 1.0 Wet / Intensity (Deck 1 / Linked)
    public var fxParam: Float = 0.5                          // 0.0 .. 1.0 Secondary FX Parameter (Deck 1 / Linked)
    public var deck2FXMode: VideoFXMode = .off               // Independent Deck 2 FX when linkDeckFX == false
    public var deck2FXAmount: Float = 0.65
    public var deck2FXParam: Float = 0.5
    public var linkDeckFX: Bool = true                       // true = both decks share Deck 1 FX; false = independent
    public var linkFilterToFX: Bool = true                   // Mixxx QuickEffect Filter modulates FX amount
    public var eqReactiveEnabled: Bool = false               // Mixxx Low/Mid/High EQ knobs drive per-deck visuals
    public var beatSyncFXEnabled: Bool = true                // Lock Strobe/Zoom/Kaleidoscope/StrobeCut to Mixxx BPM
    public var deck1Zoom: Float = 1.0                        // 1.0 .. 1.6 (kills baked-in black bars)
    public var deck2Zoom: Float = 1.0
    public var deck1Brightness: Float = 0.0                  // -0.4 .. +0.4
    public var deck2Brightness: Float = 0.0
    public var deck1Contrast: Float = 1.0                    // 0.6 .. 1.6
    public var deck2Contrast: Float = 1.0
    public var respectChannelVolumes: Bool = true
    public var scratchCacheMode: ScratchCacheMode = .proResLRU
    public var avLatencyOffsetMs: Double = 0.0               // -250 .. +250 ms projector/video sync offset
    public var blackoutTarget: Bool = false                  // Smooth master blackout toggle
    public var fallbackVisualizer: FallbackVisualizerMode = .auroraWaves
    public var vjLoopMode: VJLoopMode = .audioFallback
    public var vjLoopOpacity: Float = 0.90
    public var overlay = OverlayConfig()
    public var lastMIDIEventTime: CFTimeInterval = 0
    public var midiMessageCount: UInt64 = 0
}

/// Thread-safe low-latency store using `OSAllocatedUnfairLock` (nanosecond overhead, zero allocations).
public final class LiveSyncStore: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: MixerSyncSnapshot())

    public init() {}

    @inline(__always)
    public func read<T>(_ body: (MixerSyncSnapshot) -> T) -> T {
        lock.withLockUnchecked { body($0) }
    }

    @inline(__always)
    public func update(_ body: (inout MixerSyncSnapshot) -> Void) {
        lock.withLockUnchecked { body(&$0) }
    }

    @inline(__always)
    public func snapshot() -> MixerSyncSnapshot {
        lock.withLockUnchecked { $0 }
    }
}
