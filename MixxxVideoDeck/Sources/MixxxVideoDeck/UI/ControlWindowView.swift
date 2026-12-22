import AppKit
import CoreMIDI
import MetalKit
import SwiftUI
import UniformTypeIdentifiers

/// SwiftUI bridge for an `MTKView` backed by `MetalCompositorRenderer`.
public struct MetalPreviewView: NSViewRepresentable {
    public let metalContext: SharedMetalContext
    public let syncStore: LiveSyncStore
    public let deck1: VideoDeckEngine
    public let deck2: VideoDeckEngine
    public let viewMode: RenderViewMode
    public let drivesDeckSync: Bool
    public let preferredFPS: Int

    public func makeCoordinator() -> MetalCompositorRenderer {
        MetalCompositorRenderer(
            context: metalContext,
            syncStore: syncStore,
            deck1: deck1,
            deck2: deck2,
            viewMode: viewMode,
            drivesDeckSync: drivesDeckSync
        )
    }

    public func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: metalContext.device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1.0)
        view.framebufferOnly = true
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.preferredFramesPerSecond = preferredFPS
        view.delegate = context.coordinator
        return view
    }

    public func updateNSView(_ nsView: MTKView, context: Context) {
        // CRITICAL: Never set preferredFramesPerSecond unconditionally during SwiftUI re-renders;
        // reassigning it resets MTKView's internal CVDisplayLink and prevents draw(in:) from firing!
        if nsView.preferredFramesPerSecond != preferredFPS {
            nsView.preferredFramesPerSecond = preferredFPS
        }
    }
}

/// Main observable coordinator tying together CoreMIDI, Mixxx SQLite Watcher, Video Decks, and Output Window.
@MainActor
public final class AppController: ObservableObject, MIDIReceiverDelegate, MixxxDatabaseWatcherDelegate {
    public let metalContext: SharedMetalContext
    public let syncStore = LiveSyncStore()
    public let transcoder = ProResTranscoder()
    public let deck1: VideoDeckEngine
    public let deck2: VideoDeckEngine
    public let midiMapper = MIDIMapper()
    public let midiReceiver: MIDIReceiver
    public let dbWatcher = MixxxDatabaseWatcher()
    public let videoIndex = VideoLibraryIndex()
    public let trackVideoLinks = TrackVideoLinkStore()
    public let outputWindowController: OutputWindowController
    public private(set) var floatingOverlayController: FloatingOverlayController?
    public weak var mainWindow: NSWindow?

    @Published public var deck1Meta = DeckDisplayMetadata()
    @Published public var deck2Meta = DeckDisplayMetadata()
    @Published public var uiSnapshot = MixerSyncSnapshot()

    @Published public var midiSources: [MIDISourceInfo] = []
    @Published public var connectedMIDINames: [String] = []
    @Published public var hardwareMIDINames: [String] = []
    @Published public var selectedMIDISourceID: MIDIUniqueID? = nil
    @Published public var midiActivePulse = false
    @Published public var midiBindings: [MIDIControlAction: MIDIBinding] = [:]
    @Published public var midiLearningAction: MIDIControlAction? = nil
    @Published public var midiLastEventText: String = "Move any MIDI knob/button…"
    @Published public var showMainMIDIPanel: Bool = false
    @Published public var showMainGraphicsOverlayPanel: Bool = false
    @Published public var overlayConfig: OverlayConfig = OverlayConfig() {
        didSet {
            syncStore.update { $0.overlay = overlayConfig }
            metalContext.overlayManager.updateLogo(path: overlayConfig.logoImagePath)
            if overlayConfig.logoSlideshowFolderPath != oldValue.logoSlideshowFolderPath {
                metalContext.overlayManager.updateLogoSlideshow(folderPath: overlayConfig.logoSlideshowFolderPath)
                logoSlideshowCount = metalContext.overlayManager.slideshowCount()
            }
            if overlayConfig.cameraEnabled != oldValue.cameraEnabled || overlayConfig.cameraDeviceID != oldValue.cameraDeviceID {
                syncLiveCameraState()
            }
            saveOverlayConfig()
        }
    }
    @Published public var logoSlideshowCount: Int = 0
    @Published public var overlayPresets: [OverlayPreset] = OverlayPreset.defaultPresets()
    @Published public var newOverlayPresetName: String = ""
    @Published public var isBlackoutActive: Bool = false {
        didSet { syncStore.update { $0.blackoutTarget = isBlackoutActive } }
    }
    @Published public var fallbackVisualizer: FallbackVisualizerMode = .auroraWaves {
        didSet {
            syncStore.update { $0.fallbackVisualizer = fallbackVisualizer }
            UserDefaults.standard.set(fallbackVisualizer.rawValue, forKey: "MixxxVision.FallbackVisualizer")
        }
    }
    @Published public var avLatencyOffsetMs: Double = 0.0 {
        didSet {
            syncStore.update { $0.avLatencyOffsetMs = avLatencyOffsetMs }
            UserDefaults.standard.set(avLatencyOffsetMs, forKey: "MixxxVision.AVLatencyOffsetMs")
        }
    }
    @Published public var cameraDevices: [CameraDeviceInfo] = []
    @Published public var cameraErrorText: String? = nil
    @Published public var showTelemetryHUD: Bool = false
    @Published public var telemetryFPS: Double = 0.0
    @Published public var telemetryCacheMB: Double = 0.0
    @Published public var statusBannerMessage: String? = nil
    @Published public var vjLoopMode: VJLoopMode = .audioFallback {
        didSet {
            syncStore.update { $0.vjLoopMode = vjLoopMode }
            UserDefaults.standard.set(vjLoopMode.rawValue, forKey: "MixxxVision.VJLoopMode")
        }
    }
    @Published public var vjLoopOpacity: Float = 0.90 {
        didSet { syncStore.update { $0.vjLoopOpacity = vjLoopOpacity } }
    }
    @Published public var vjLoopPads: [VJLoopPad] = (0..<4).map { VJLoopPad(id: $0) }
    @Published public var activeVJLoopPadIndex: Int? = nil
    private var lastAnnouncedNowPlayingKey: String = ""
    @Published public var listenToHardwareMIDI: Bool = true {
        didSet { midiReceiver.listenToHardwareMIDI = listenToHardwareMIDI }
    }
    @Published public var enableCh5Passthrough: Bool = true {
        didSet { midiMapper.enableCh5Passthrough = enableCh5Passthrough }
    }

    @Published public var dbStatusText = "Searching for Mixxx DB..."
    @Published public var dbPath: String? = nil
    @Published public var dbNeedsAuthorization = false
    @Published public var indexedVideoCount = 0
    @Published public var indexedFolderCount = 0
    @Published public var isIndexingVideos = false

    @Published public var selectedTransition: TransitionType = .dissolve {
        didSet {
            if selectedTransition == .random {
                rollRandomTransition()
            } else {
                activeTransition = selectedTransition
            }
            syncStore.update { $0.selectedTransition = selectedTransition }
        }
    }
    @Published public var activeTransition: TransitionType = .dissolve {
        didSet { syncStore.update { $0.activeTransition = activeTransition } }
    }
    @Published public var transitionParam: Float = 0.5 {
        didSet { syncStore.update { $0.transitionParam = transitionParam } }
    }
    @Published public var fxMode: VideoFXMode = .off {
        didSet {
            if fxMode != .off {
                lastActiveFXMode = fxMode
            }
            syncStore.update { $0.fxMode = fxMode }
        }
    }
    @Published public var fxAmount: Float = 0.65 {
        didSet { syncStore.update { $0.fxAmount = fxAmount } }
    }
    @Published public var fxParam: Float = 0.5 {
        didSet { syncStore.update { $0.fxParam = fxParam } }
    }
    @Published public var deck2FXMode: VideoFXMode = .off {
        didSet {
            if deck2FXMode != .off {
                lastActiveDeck2FXMode = deck2FXMode
            }
            syncStore.update { $0.deck2FXMode = deck2FXMode }
        }
    }
    @Published public var deck2FXAmount: Float = 0.65 {
        didSet { syncStore.update { $0.deck2FXAmount = deck2FXAmount } }
    }
    @Published public var deck2FXParam: Float = 0.5 {
        didSet { syncStore.update { $0.deck2FXParam = deck2FXParam } }
    }
    @Published public var linkDeckFX: Bool = true {
        didSet { syncStore.update { $0.linkDeckFX = linkDeckFX } }
    }
    /// Active deck being edited in the FX bar when `linkDeckFX == false` (1 or 2).
    @Published public var selectedFXEditDeck: Int = 1
    @Published public var eqReactiveEnabled: Bool = false {
        didSet {
            syncStore.update { $0.eqReactiveEnabled = eqReactiveEnabled }
            UserDefaults.standard.set(eqReactiveEnabled, forKey: "MixxxVision.EQReactive")
        }
    }
    @Published public var beatSyncFXEnabled: Bool = true {
        didSet {
            syncStore.update { $0.beatSyncFXEnabled = beatSyncFXEnabled }
            UserDefaults.standard.set(beatSyncFXEnabled, forKey: "MixxxVision.BeatSyncFX")
        }
    }
    @Published public var linkFilterToFX: Bool = true {
        didSet { syncStore.update { $0.linkFilterToFX = linkFilterToFX } }
    }
    @Published public var deck1Zoom: Float = 1.0 {
        didSet { syncStore.update { $0.deck1Zoom = deck1Zoom } }
    }
    @Published public var deck2Zoom: Float = 1.0 {
        didSet { syncStore.update { $0.deck2Zoom = deck2Zoom } }
    }
    @Published public var deck1Brightness: Float = 0.0 {
        didSet { syncStore.update { $0.deck1Brightness = deck1Brightness } }
    }
    @Published public var deck2Brightness: Float = 0.0 {
        didSet { syncStore.update { $0.deck2Brightness = deck2Brightness } }
    }
    @Published public var deck1Contrast: Float = 1.0 {
        didSet { syncStore.update { $0.deck1Contrast = deck1Contrast } }
    }
    @Published public var deck2Contrast: Float = 1.0 {
        didSet { syncStore.update { $0.deck2Contrast = deck2Contrast } }
    }
    @Published public var showDeck1Trim: Bool = false
    @Published public var showDeck2Trim: Bool = false
    @Published public var deck1LastFingerprint: TrackFingerprint? = nil
    @Published public var deck2LastFingerprint: TrackFingerprint? = nil
    @Published public var deck1TrackLinked: Bool = false
    @Published public var deck2TrackLinked: Bool = false
    @Published public var isRecordingMix: Bool = false
    @Published public var recordingElapsedSec: Double = 0.0
    @Published public var recordIncludeAudio: Bool = false
    @Published public var autoCrossfadeDurationSec: Double = 3.0
    @Published public var isAutoCrossfading: Bool = false
    @Published public var showSetupChecklist: Bool = false
    @Published public var bridgeInstalled: Bool = false
    @Published public var skinInstalled: Bool = false
    @Published public var updateReleaseURL: URL? = nil

    private var autoXFStartTime: CFTimeInterval = 0
    private var autoXFStartVal: Float = -1.0
    private var autoXFEndVal: Float = 1.0
    private var autoXFDuration: Double = 3.0
    private var lastActiveFXMode: VideoFXMode = .rgbGlitch
    private var lastActiveDeck2FXMode: VideoFXMode = .rgbGlitch
    @Published public var scratchCacheMode: ScratchCacheMode = .proResLRU {
        didSet { syncStore.update { $0.scratchCacheMode = scratchCacheMode } }
    }
    @Published public var respectChannelVolumes: Bool = true {
        didSet { syncStore.update { $0.respectChannelVolumes = respectChannelVolumes } }
    }
    @Published public var isOutputFullscreen: Bool = false
    @Published public var isFloatingOverlayVisible: Bool = false
    @Published public var lastDockTargetIsTopBay: Bool = false
    @Published public var overlayDrawer: OverlayDrawerMode = .none
    @Published public var isMainWindowPinned: Bool = false {
        didSet { applyMainWindowPinState() }
    }
    @Published public var mainLeftDeckFraction: CGFloat = 0.28 {
        didSet { UserDefaults.standard.set(Double(mainLeftDeckFraction), forKey: "MixxxVision.MainLeftFrac") }
    }
    @Published public var mainRightDeckFraction: CGFloat = 0.28 {
        didSet { UserDefaults.standard.set(Double(mainRightDeckFraction), forKey: "MixxxVision.MainRightFrac") }
    }
    @Published public var mainMonitorsHeight: CGFloat = 260 {
        didSet { UserDefaults.standard.set(Double(mainMonitorsHeight), forKey: "MixxxVision.MainMonitorsHeight") }
    }
    @Published public var overlayLeftDeckFraction: CGFloat = 0.27 {
        didSet { UserDefaults.standard.set(Double(overlayLeftDeckFraction), forKey: "MixxxVision.OverlayLeftFrac") }
    }
    @Published public var overlayRightDeckFraction: CGFloat = 0.27 {
        didSet { UserDefaults.standard.set(Double(overlayRightDeckFraction), forKey: "MixxxVision.OverlayRightFrac") }
    }
    @Published public var deck1DropTargeted: Bool = false
    @Published public var deck2DropTargeted: Bool = false
    @Published public var metalDrawCount: UInt64 = 0

    private var videoSyncTimer: Timer?
    private var uiRefreshTimer: Timer?
    private var lastLoadedDeckHint: Int = 1

    public init() {
        guard let ctx = SharedMetalContext() else {
            fatalError("MixxxVideoDeck requires a Metal-capable macOS device.")
        }
        self.metalContext = ctx
        self.deck1 = VideoDeckEngine(deckNumber: 1, transcoder: transcoder, syncStore: syncStore)
        self.deck2 = VideoDeckEngine(deckNumber: 2, transcoder: transcoder, syncStore: syncStore)
        self.midiReceiver = MIDIReceiver(syncStore: syncStore, midiMapper: midiMapper)
        self.outputWindowController = OutputWindowController(
            metalContext: ctx,
            syncStore: syncStore,
            deck1: deck1,
            deck2: deck2
        )

        self.deck1.onMetadataChanged = { [weak self] meta in
            Task { @MainActor in self?.deck1Meta = meta }
        }
        self.deck2.onMetadataChanged = { [weak self] meta in
            Task { @MainActor in self?.deck2Meta = meta }
        }
        self.outputWindowController.onFullscreenChanged = { [weak self] isFS in
            Task { @MainActor in self?.isOutputFullscreen = isFS }
        }
        self.outputWindowController.onDisplayHotPlugEvent = { [weak self] msg in
            Task { @MainActor in self?.showStatusBanner(msg) }
        }

        // Restore saved monitor layout proportions
        let ud = UserDefaults.standard
        if ud.object(forKey: "MixxxVision.MainLeftFrac") != nil {
            self.mainLeftDeckFraction = CGFloat(ud.double(forKey: "MixxxVision.MainLeftFrac"))
        }
        if ud.object(forKey: "MixxxVision.MainRightFrac") != nil {
            self.mainRightDeckFraction = CGFloat(ud.double(forKey: "MixxxVision.MainRightFrac"))
        }
        if ud.object(forKey: "MixxxVision.MainMonitorsHeight") != nil {
            self.mainMonitorsHeight = max(140, min(520, CGFloat(ud.double(forKey: "MixxxVision.MainMonitorsHeight"))))
        }
        if ud.object(forKey: "MixxxVision.OverlayLeftFrac") != nil {
            self.overlayLeftDeckFraction = CGFloat(ud.double(forKey: "MixxxVision.OverlayLeftFrac"))
        }
        if ud.object(forKey: "MixxxVision.OverlayRightFrac") != nil {
            self.overlayRightDeckFraction = CGFloat(ud.double(forKey: "MixxxVision.OverlayRightFrac"))
        }

        // Restore saved overlay config, presets, visualizer & A/V sync offset
        loadSavedOverlayState()
        if ud.object(forKey: "MixxxVision.FallbackVisualizer") != nil,
           let savedVis = FallbackVisualizerMode(rawValue: ud.integer(forKey: "MixxxVision.FallbackVisualizer")) {
            self.fallbackVisualizer = savedVis
        }
        if ud.object(forKey: "MixxxVision.AVLatencyOffsetMs") != nil {
            self.avLatencyOffsetMs = max(-250, min(250, ud.double(forKey: "MixxxVision.AVLatencyOffsetMs")))
        }
        if ud.object(forKey: "MixxxVision.EQReactive") != nil {
            self.eqReactiveEnabled = ud.bool(forKey: "MixxxVision.EQReactive")
        }
        if ud.object(forKey: "MixxxVision.BeatSyncFX") != nil {
            self.beatSyncFXEnabled = ud.bool(forKey: "MixxxVision.BeatSyncFX")
        }
        refreshSetupChecklistStatus()
        if !ud.bool(forKey: "MixxxVision.SetupChecklistDismissed") && (!bridgeInstalled || !skinInstalled) {
            self.showSetupChecklist = true
        }
        if ud.object(forKey: "MixxxVision.VJLoopMode") != nil,
           let savedMode = VJLoopMode(rawValue: ud.integer(forKey: "MixxxVision.VJLoopMode")) {
            self.vjLoopMode = savedMode
        }
        if let padData = ud.data(forKey: "MixxxVision.VJLoopPads.v1"),
           let decodedPads = try? JSONDecoder().decode([VJLoopPad].self, from: padData),
           decodedPads.count == 4 {
            self.vjLoopPads = decodedPads
        }
        self.telemetryCacheMB = ProResTranscoder.currentCacheSizeMB()
        self.cameraDevices = self.metalContext.liveCamera.discoverDevices()
        self.metalContext.liveCamera.onStatusChanged = { [weak self] devices, _, error in
            Task { @MainActor in
                self?.cameraDevices = devices
                self?.cameraErrorText = error
            }
        }
        // Always start with camera off on launch so LED stays off until user explicitly toggles it on
        if self.overlayConfig.cameraEnabled {
            self.overlayConfig.cameraEnabled = false
        }

        let overlay = FloatingOverlayController(controller: self)
        overlay.onVisibilityChanged = { [weak self] visible in
            Task { @MainActor in self?.isFloatingOverlayVisible = visible }
        }
        self.floatingOverlayController = overlay

        self.midiReceiver.delegate = self
        self.dbWatcher.delegate = self

        self.midiBindings = self.midiMapper.allBindings
        self.midiMapper.onBindingsChanged = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.midiBindings = self.midiMapper.allBindings
                self.midiLearningAction = self.midiMapper.learningAction
                self.midiLastEventText = self.midiMapper.lastEventDescription
            }
        }
        self.midiMapper.onActionTriggered = { [weak self] action, value in
            Task { @MainActor in
                self?.handleMIDIControlAction(action, value: value)
            }
        }
        self.videoIndex.onIndexUpdated = { [weak self] folders, videos, scanning in
            Task { @MainActor in
                self?.indexedFolderCount = folders
                self?.indexedVideoCount = videos
                self?.isIndexingVideos = scanning
            }
        }

        self.midiReceiver.start()
        self.dbWatcher.start()
        self.videoIndex.loadSavedFoldersAndScan()

        // Dedicated 120Hz deck sync clock (runs in .common RunLoop mode so dragging sliders/menus never stalls video)
        let syncTimer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = CACurrentMediaTime()
                if self.isAutoCrossfading {
                    let t = min(1.0, max(0.0, (now - self.autoXFStartTime) / max(0.2, self.autoXFDuration)))
                    let eased = Float(0.5 - 0.5 * cos(t * Double.pi))
                    let val = self.autoXFStartVal + (self.autoXFEndVal - self.autoXFStartVal) * eased
                    self.syncStore.update { $0.crossfader = val }
                    if t >= 1.0 {
                        self.isAutoCrossfading = false
                    }
                }
                let snap = self.syncStore.snapshot()
                _ = self.deck1.stepAndAcquirePixelBuffer(syncState: snap.deck1, hostTime: now)
                _ = self.deck2.stepAndAcquirePixelBuffer(syncState: snap.deck2, hostTime: now)
                self.metalContext.vjLoop.step(hostTime: now)
            }
        }
        RunLoop.main.add(syncTimer, forMode: .common)
        self.videoSyncTimer = syncTimer

        // 30Hz lightweight UI polling for timecodes, sliders, telemetry, recording clock, and MIDI activity LED
        var heartbeatTick = 0
        let refreshTimer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let snap = self.syncStore.snapshot()
                self.uiSnapshot = snap
                self.deck1Meta = self.deck1.currentMetadata()
                self.deck2Meta = self.deck2.currentMetadata()
                self.midiActivePulse = (CACurrentMediaTime() - snap.lastMIDIEventTime) < 0.35
                self.metalDrawCount = self.metalContext.totalFramesDrawn
                self.telemetryFPS = self.metalContext.measuredMasterFPS
                if self.isRecordingMix {
                    self.recordingElapsedSec = self.metalContext.recorder.currentStatus().elapsedSeconds
                }
                self.checkAutoNowPlaying(snapshot: snap)
                heartbeatTick += 1
                if heartbeatTick % 60 == 0 {
                    if self.showTelemetryHUD {
                        self.telemetryCacheMB = ProResTranscoder.currentCacheSizeMB()
                    }
                    DiagLog.log("HEARTBEAT draws=\(self.metalContext.totalFramesDrawn) midiMsgs=\(snap.midiMessageCount) xf=\(String(format: "%.2f", snap.crossfader)) \(self.deck1.debugSummary(syncState: snap.deck1)) \(self.deck2.debugSummary(syncState: snap.deck2))")
                }
            }
        }
        RunLoop.main.add(refreshTimer, forMode: .common)
        self.uiRefreshTimer = refreshTimer
    }

    public func selectMIDISource(_ sourceID: MIDIUniqueID?) {
        selectedMIDISourceID = sourceID
        midiReceiver.selectedSourceID = sourceID
    }

    public func loadVideo(url: URL, onDeck deck: Int, title: String? = nil) {
        if deck == 1 {
            deck1.loadVideo(url: url, displayTitle: title)
        } else {
            deck2.loadVideo(url: url, displayTitle: title)
        }
        // Random Transition mode: pick a fresh transition whenever a new video loads
        if selectedTransition == .random {
            rollRandomTransition()
        }
    }

    public func rollRandomTransition() {
        let pool = TransitionType.concreteCases.filter { $0 != activeTransition }
        if let picked = pool.randomElement() {
            activeTransition = picked
        }
    }

    public func cycleTransition(step: Int) {
        let list = TransitionType.concreteCases
        guard let idx = list.firstIndex(of: activeTransition) else {
            selectedTransition = .dissolve
            return
        }
        let nextIdx = (idx + step + list.count) % list.count
        selectedTransition = list[nextIdx]
    }

    public var isEditingDeck2FX: Bool {
        !linkDeckFX && selectedFXEditDeck == 2
    }

    public var activeEditFXMode: VideoFXMode {
        get { isEditingDeck2FX ? deck2FXMode : fxMode }
        set {
            if isEditingDeck2FX {
                deck2FXMode = newValue
            } else {
                fxMode = newValue
            }
        }
    }

    public var activeEditFXAmount: Float {
        get { isEditingDeck2FX ? deck2FXAmount : fxAmount }
        set {
            if isEditingDeck2FX {
                deck2FXAmount = newValue
            } else {
                fxAmount = newValue
            }
        }
    }

    public var activeEditFXParam: Float {
        get { isEditingDeck2FX ? deck2FXParam : fxParam }
        set {
            if isEditingDeck2FX {
                deck2FXParam = newValue
            } else {
                fxParam = newValue
            }
        }
    }

    public func cycleFX(step: Int) {
        let list = VideoFXMode.allCases
        let current = activeEditFXMode
        guard let idx = list.firstIndex(of: current) else {
            activeEditFXMode = .off
            return
        }
        let nextIdx = (idx + step + list.count) % list.count
        activeEditFXMode = list[nextIdx]
    }

    public func toggleFXEnabled() {
        if isEditingDeck2FX {
            if deck2FXMode == .off {
                deck2FXMode = lastActiveDeck2FXMode
            } else {
                deck2FXMode = .off
            }
        } else {
            if fxMode == .off {
                fxMode = lastActiveFXMode
            } else {
                fxMode = .off
            }
        }
    }

    public func handleMIDIControlAction(_ action: MIDIControlAction, value: Float) {
        switch action {
        case .nextTransition:
            cycleTransition(step: 1)
        case .prevTransition:
            cycleTransition(step: -1)
        case .randomTransition:
            if selectedTransition == .random {
                rollRandomTransition()
            } else {
                selectedTransition = .random
            }
        case .transitionParam:
            transitionParam = min(1.0, max(0.0, value))
        case .nextFX:
            cycleFX(step: 1)
        case .prevFX:
            cycleFX(step: -1)
        case .toggleFX:
            toggleFXEnabled()
        case .fxAmount:
            activeEditFXAmount = min(1.0, max(0.0, value))
        case .fxParam:
            activeEditFXParam = min(1.0, max(0.0, value))
        case .toggleChannelFaders:
            respectChannelVolumes.toggle()
        case .toggleFloatingOverlay:
            toggleFloatingOverlay()
        case .toggleOutputFullscreen:
            toggleOutputFullscreen()
        case .toggleLogoOverlay:
            overlayConfig.logoEnabled.toggle()
        case .toggleTextOverlay:
            overlayConfig.textEnabled.toggle()
        case .triggerNowPlaying:
            triggerNowPlayingForActiveDeck()
        case .toggleBorderFill:
            overlayConfig.borderFillEnabled.toggle()
        case .toggleBlackout:
            isBlackoutActive.toggle()
        case .toggleLiveCamera:
            overlayConfig.cameraEnabled.toggle()
        case .vjLoopPad1:
            triggerVJLoopPad(0)
        case .vjLoopPad2:
            triggerVJLoopPad(1)
        case .vjLoopPad3:
            triggerVJLoopPad(2)
        case .vjLoopPad4:
            triggerVJLoopPad(3)
        case .toggleEQReactive:
            eqReactiveEnabled.toggle()
        case .autoCrossfade:
            triggerAutoCrossfade()
        case .toggleRecordMix:
            toggleRecordMix()
        }
    }

    // MARK: - Master Video Mix Recorder (AVAssetWriter + Metal)

    public func toggleRecordMix() {
        if isRecordingMix {
            metalContext.recorder.stopRecording { [weak self] savedURL in
                Task { @MainActor in
                    guard let self else { return }
                    self.isRecordingMix = false
                    self.recordingElapsedSec = 0
                    if let savedURL {
                        self.showStatusBanner("Saved 1080p video mix → ~/Movies/\(savedURL.lastPathComponent)", autoDismissAfter: 10.0)
                    } else {
                        self.showStatusBanner("Recording stopped.")
                    }
                }
            }
        } else {
            metalContext.recorder.startRecording(
                width: 1920,
                height: 1080,
                fps: 60.0,
                includeAudio: recordIncludeAudio
            ) { [weak self] result in
                Task { @MainActor in
                    guard let self else { return }
                    switch result {
                    case .success(let url):
                        self.isRecordingMix = true
                        self.recordingElapsedSec = 0
                        self.showStatusBanner("Recording 1080p 60fps mix → ~/Movies/\(url.lastPathComponent)")
                    case .failure(let err):
                        self.isRecordingMix = false
                        self.showStatusBanner("Recording failed: \(err.localizedDescription)", autoDismissAfter: 9.0)
                    }
                }
            }
        }
    }

    // MARK: - 1-Click Smooth Auto Video Crossfade

    public func triggerAutoCrossfade(durationSec: Double? = nil) {
        if isAutoCrossfading {
            isAutoCrossfading = false
            return
        }
        let current = syncStore.read { $0.crossfader }
        autoXFStartVal = current
        autoXFEndVal = current <= 0.0 ? 1.0 : -1.0
        autoXFDuration = durationSec ?? autoCrossfadeDurationSec
        autoXFStartTime = CACurrentMediaTime()
        isAutoCrossfading = true
    }

    // MARK: - Per-Deck Trim & Remember Track-to-Video Pairing

    public func resetDeckTrim(_ deck: Int) {
        if deck == 1 {
            deck1Zoom = 1.0
            deck1Brightness = 0.0
            deck1Contrast = 1.0
        } else {
            deck2Zoom = 1.0
            deck2Brightness = 0.0
            deck2Contrast = 1.0
        }
    }

    public func toggleLinkCurrentTrackVideo(deck: Int) {
        let fp = (deck == 1) ? deck1LastFingerprint : deck2LastFingerprint
        let meta = (deck == 1) ? deck1.currentMetadata() : deck2.currentMetadata()
        guard let fp else {
            showStatusBanner("Load an audio track in Mixxx Deck \(deck) first, then click Link to pair its video.")
            return
        }
        if trackVideoLinks.isLinked(fingerprint: fp) {
            trackVideoLinks.unlink(fingerprint: fp)
            if deck == 1 { deck1TrackLinked = false } else { deck2TrackLinked = false }
            showStatusBanner("Unlinked custom video pairing for Deck \(deck) track.")
        } else if let url = meta.sourceURL {
            trackVideoLinks.link(fingerprint: fp, videoURL: url, displayTitle: meta.title)
            if deck == 1 { deck1TrackLinked = true } else { deck2TrackLinked = true }
            showStatusBanner("Remembered '\(meta.title)' for this Mixxx track! It will auto-load every future time.")
        } else {
            showStatusBanner("Drop or load a video onto Deck \(deck) first, then click Link to remember it.")
        }
    }

    // MARK: - Setup Checklist, Booth Profile Export/Import & Update Check

    public func refreshSetupChecklistStatus() {
        bridgeInstalled = MixxxBridgeInstaller.isBridgeInstalled()
        skinInstalled = MixxxBridgeInstaller.isVideoScratchSkinInstalled()
    }

    public func dismissSetupChecklist() {
        showSetupChecklist = false
        UserDefaults.standard.set(true, forKey: "MixxxVision.SetupChecklistDismissed")
    }

    public func exportBoothProfile() {
        let stringBindings = Dictionary(uniqueKeysWithValues: midiMapper.allBindings.map { ($0.key.rawValue, $0.value) })
        let profile = BoothProfile(
            overlayConfig: overlayConfig,
            overlayPresets: overlayPresets,
            vjLoopPads: vjLoopPads,
            vjLoopModeRaw: vjLoopMode.rawValue,
            fallbackVisualizerRaw: fallbackVisualizer.rawValue,
            avLatencyOffsetMs: avLatencyOffsetMs,
            eqReactiveEnabled: eqReactiveEnabled,
            beatSyncFXEnabled: beatSyncFXEnabled,
            linkChannelFaders: respectChannelVolumes,
            deck1Zoom: deck1Zoom,
            deck2Zoom: deck2Zoom,
            deck1Brightness: deck1Brightness,
            deck2Brightness: deck2Brightness,
            deck1Contrast: deck1Contrast,
            deck2Contrast: deck2Contrast,
            midiBindings: stringBindings,
            trackVideoLinks: trackVideoLinks.allEntries()
        )
        let res = BoothProfileManager.exportProfile(profile)
        showStatusBanner(res.message)
    }

    public func importBoothProfile() {
        guard let result = BoothProfileManager.importProfile() else { return }
        switch result {
        case .success(let p):
            overlayConfig = p.overlayConfig
            if !p.overlayPresets.isEmpty {
                overlayPresets = p.overlayPresets
                saveOverlayPresets()
            }
            if p.vjLoopPads.count == 4 {
                vjLoopPads = p.vjLoopPads
                saveVJLoopPads()
            }
            if let mode = VJLoopMode(rawValue: p.vjLoopModeRaw) { vjLoopMode = mode }
            if let vis = FallbackVisualizerMode(rawValue: p.fallbackVisualizerRaw) { fallbackVisualizer = vis }
            avLatencyOffsetMs = p.avLatencyOffsetMs
            eqReactiveEnabled = p.eqReactiveEnabled
            beatSyncFXEnabled = p.beatSyncFXEnabled
            respectChannelVolumes = p.linkChannelFaders
            deck1Zoom = p.deck1Zoom
            deck2Zoom = p.deck2Zoom
            deck1Brightness = p.deck1Brightness
            deck2Brightness = p.deck2Brightness
            deck1Contrast = p.deck1Contrast
            deck2Contrast = p.deck2Contrast
            var restoredMIDI: [MIDIControlAction: MIDIBinding] = [:]
            for (k, v) in p.midiBindings {
                if let action = MIDIControlAction(rawValue: k) {
                    restoredMIDI[action] = v
                }
            }
            midiMapper.replaceBindings(restoredMIDI)
            trackVideoLinks.replaceAll(with: p.trackVideoLinks)
            showStatusBanner("Imported Booth Profile (\(p.overlayPresets.count) presets, \(restoredMIDI.count) MIDI binds, \(p.trackVideoLinks.count) track links).")
        case .failure(let err):
            showStatusBanner("Import failed: \(err.localizedDescription)", autoDismissAfter: 8.0)
        }
    }

    public func checkForUpdates() {
        showStatusBanner("Checking GitHub Releases for MixxxVision updates…", autoDismissAfter: 4.0)
        Task {
            let result = await BoothProfileManager.checkForUpdates()
            switch result {
            case .success(let info):
                if info.isUpdateAvailable {
                    self.updateReleaseURL = info.releaseURL
                    self.showStatusBanner("Update available: MixxxVision v\(info.latestVersion) (current: v\(info.currentVersion)) — click Open Release!", autoDismissAfter: 15.0)
                } else {
                    self.updateReleaseURL = nil
                    self.showStatusBanner("MixxxVision v\(info.currentVersion) is up to date!")
                }
            case .failure(let err):
                self.showStatusBanner("Update check failed: \(err.localizedDescription)")
            }
        }
    }

    public func showStatusBanner(_ message: String, autoDismissAfter seconds: Double = 6.0) {
        statusBannerMessage = message
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.statusBannerMessage == message {
                self?.statusBannerMessage = nil
            }
        }
    }

    public func installMixxxBridge() {
        let result = MixxxBridgeInstaller.installInteractive()
        refreshSetupChecklistStatus()
        showStatusBanner(result.message, autoDismissAfter: 9.0)
    }

    public func installMixxxVideoScratchSkin() {
        let result = MixxxBridgeInstaller.installVideoScratchSkinInteractive()
        refreshSetupChecklistStatus()
        showStatusBanner(result.message, autoDismissAfter: 10.0)
    }

    public func toggleSnapOverlayToVideoScratchDock() {
        lastDockTargetIsTopBay.toggle()
        floatingOverlayController?.snapToVideoScratchDock(lastDockTargetIsTopBay ? .topBay : .centerStrip)
    }

    public func snapOverlayToVideoScratchDock(_ target: FloatingOverlayController.VideoScratchDockTarget) {
        lastDockTargetIsTopBay = (target == .topBay)
        floatingOverlayController?.snapToVideoScratchDock(target)
    }

    public func openAudioMIDISetup() {
        MixxxBridgeInstaller.openAudioMIDISetup()
    }

    // MARK: - Ambient VJ Loop Pads (4 Persistent Seamless Loop Clips)

    public func triggerVJLoopPad(_ index: Int) {
        guard index >= 0 && index < vjLoopPads.count else { return }
        if activeVJLoopPadIndex == index {
            stopVJLoop()
            return
        }
        guard let path = vjLoopPads[index].filePath, FileManager.default.fileExists(atPath: path) else {
            pickVJLoopFile(forPad: index)
            return
        }
        if vjLoopMode == .off {
            vjLoopMode = .audioFallback
        }
        activeVJLoopPadIndex = index
        metalContext.vjLoop.playLoop(url: URL(fileURLWithPath: path), padIndex: index)
    }

    public func stopVJLoop() {
        activeVJLoopPadIndex = nil
        metalContext.vjLoop.stop()
    }

    public func pickVJLoopFile(forPad index: Int) {
        let panel = NSOpenPanel()
        panel.title = "Choose Ambient VJ Loop Video for Pad \(index + 1)"
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, .movie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            setVJLoopFile(url: url, forPad: index)
        }
    }

    public func setVJLoopFile(url: URL, forPad index: Int) {
        guard index >= 0 && index < vjLoopPads.count else { return }
        let resolved = ProResTranscoder.resolveFileURL(url)
        vjLoopPads[index].filePath = resolved.path
        vjLoopPads[index].label = resolved.deletingPathExtension().lastPathComponent
        saveVJLoopPads()
        if vjLoopMode == .off {
            vjLoopMode = .audioFallback
        }
        activeVJLoopPadIndex = index
        metalContext.vjLoop.playLoop(url: resolved, padIndex: index)
    }

    public func clearVJLoopPad(_ index: Int) {
        guard index >= 0 && index < vjLoopPads.count else { return }
        if activeVJLoopPadIndex == index {
            stopVJLoop()
        }
        vjLoopPads[index] = VJLoopPad(id: index)
        saveVJLoopPads()
    }

    private func saveVJLoopPads() {
        if let data = try? JSONEncoder().encode(vjLoopPads) {
            UserDefaults.standard.set(data, forKey: "MixxxVision.VJLoopPads.v1")
        }
    }

    // MARK: - Sponsor / Logo Slideshow Folder

    public func openLogoSlideshowFolderPicker() {
        let panel = NSOpenPanel()
        panel.title = "Select Sponsor / Logo Slideshow Folder (PNG / JPG / HEIC)"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            let resolved = ProResTranscoder.resolveFileURL(url)
            overlayConfig.logoSlideshowFolderPath = resolved.path
            overlayConfig.logoEnabled = true
            metalContext.overlayManager.updateLogoSlideshow(folderPath: resolved.path)
            logoSlideshowCount = metalContext.overlayManager.slideshowCount()
            if logoSlideshowCount == 0 {
                showStatusBanner("No PNG/JPG/HEIC images found in \(resolved.lastPathComponent).")
            } else {
                showStatusBanner("Logo slideshow active: \(logoSlideshowCount) logos rotating every \(Int(overlayConfig.logoSlideshowIntervalSec))s.")
            }
        }
    }

    public func clearLogoSlideshow() {
        overlayConfig.logoSlideshowFolderPath = nil
        metalContext.overlayManager.updateLogoSlideshow(folderPath: nil)
        logoSlideshowCount = 0
    }

    public func refreshCameras() {
        cameraDevices = metalContext.liveCamera.discoverDevices()
    }

    private func syncLiveCameraState() {
        if overlayConfig.cameraEnabled {
            metalContext.liveCamera.start(preferredDeviceID: overlayConfig.cameraDeviceID)
        } else {
            metalContext.liveCamera.stop()
            cameraErrorText = nil
        }
    }

    // MARK: - Graphics Overlay (Logo, Text/Ticker, Auto Now Playing, Presets)

    public func openLogoImagePicker() {
        let panel = NSOpenPanel()
        panel.title = "Select Logo / Overlay Image (PNG with transparency recommended)"
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            setLogoImage(url: url)
        }
    }

    public func setLogoImage(url: URL) {
        let resolved = ProResTranscoder.resolveFileURL(url)
        overlayConfig.logoImagePath = resolved.path
        overlayConfig.logoEnabled = true
        metalContext.overlayManager.updateLogo(path: resolved.path)
    }

    public func triggerNowPlayingForActiveDeck() {
        let snap = syncStore.snapshot()
        let activeDeck: Int
        if snap.crossfader < -0.15 {
            activeDeck = 1
        } else if snap.crossfader > 0.15 {
            activeDeck = 2
        } else if snap.deck2.isPlaying && !snap.deck1.isPlaying {
            activeDeck = 2
        } else {
            activeDeck = 1
        }
        let meta = activeDeck == 1 ? deck1.currentMetadata() : deck2.currentMetadata()
        guard meta.sourceURL != nil else { return }
        overlayConfig.autoNowPlaying = true
        metalContext.overlayManager.triggerNowPlaying(title: meta.title, now: CACurrentMediaTime())
    }

    private func checkAutoNowPlaying(snapshot: MixerSyncSnapshot) {
        guard overlayConfig.autoNowPlaying else { return }
        let dominantDeck: Int?
        if snapshot.crossfader <= -0.35 && snapshot.deck1.isPlaying && deck1Meta.sourceURL != nil {
            dominantDeck = 1
        } else if snapshot.crossfader >= 0.35 && snapshot.deck2.isPlaying && deck2Meta.sourceURL != nil {
            dominantDeck = 2
        } else if snapshot.deck1.isPlaying && !snapshot.deck2.isPlaying && deck1Meta.sourceURL != nil {
            dominantDeck = 1
        } else if snapshot.deck2.isPlaying && !snapshot.deck1.isPlaying && deck2Meta.sourceURL != nil {
            dominantDeck = 2
        } else {
            dominantDeck = nil
        }

        guard let deck = dominantDeck else { return }
        let meta = (deck == 1) ? deck1Meta : deck2Meta
        guard let url = meta.sourceURL else { return }
        let key = "\(deck):\(url.path)"
        if key != lastAnnouncedNowPlayingKey {
            lastAnnouncedNowPlayingKey = key
            metalContext.overlayManager.triggerNowPlaying(title: meta.title, now: CACurrentMediaTime())
        }
    }

    public func applyOverlayPreset(_ preset: OverlayPreset) {
        var next = preset.config
        // Keep user's currently loaded logo image path if the preset didn't save one
        if next.logoImagePath == nil, let existingPath = overlayConfig.logoImagePath {
            next.logoImagePath = existingPath
        }
        overlayConfig = next
    }

    public func saveCurrentOverlayAsPreset() {
        let name = newOverlayPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = name.isEmpty ? "Preset \(overlayPresets.count + 1)" : name
        overlayPresets.append(OverlayPreset(name: finalName, config: overlayConfig))
        newOverlayPresetName = ""
        saveOverlayPresets()
    }

    public func deleteOverlayPreset(_ preset: OverlayPreset) {
        overlayPresets.removeAll { $0.id == preset.id }
        saveOverlayPresets()
    }

    private func loadSavedOverlayState() {
        let ud = UserDefaults.standard
        if let data = ud.data(forKey: "MixxxVision.OverlayConfig.v1"),
           let decoded = try? JSONDecoder().decode(OverlayConfig.self, from: data) {
            self.overlayConfig = decoded
        } else {
            // Seed default overlay into syncStore
            syncStore.update { $0.overlay = self.overlayConfig }
        }
        if let data = ud.data(forKey: "MixxxVision.OverlayPresets.v1"),
           let decoded = try? JSONDecoder().decode([OverlayPreset].self, from: data),
           !decoded.isEmpty {
            self.overlayPresets = decoded
        }
        metalContext.overlayManager.updateLogo(path: overlayConfig.logoImagePath)
        metalContext.overlayManager.updateLogoSlideshow(folderPath: overlayConfig.logoSlideshowFolderPath)
        logoSlideshowCount = metalContext.overlayManager.slideshowCount()
    }

    private func saveOverlayConfig() {
        if let data = try? JSONEncoder().encode(overlayConfig) {
            UserDefaults.standard.set(data, forKey: "MixxxVision.OverlayConfig.v1")
        }
    }

    private func saveOverlayPresets() {
        if let data = try? JSONEncoder().encode(overlayPresets) {
            UserDefaults.standard.set(data, forKey: "MixxxVision.OverlayPresets.v1")
        }
    }

    public func toggleFloatingOverlay() {
        floatingOverlayController?.toggleOverlay()
    }

    public func toggleOverlayDrawer(_ mode: OverlayDrawerMode) {
        let next: OverlayDrawerMode = (overlayDrawer == mode) ? .none : mode
        setOverlayDrawer(next)
    }

    public func setOverlayDrawer(_ mode: OverlayDrawerMode) {
        overlayDrawer = mode
        floatingOverlayController?.adjustHeightForDrawer(mode)
    }

    public func enterCompactOverlayMode() {
        floatingOverlayController?.showOverlay()
        mainWindow?.orderOut(nil)
    }

    public func bringMainWindowForward() {
        if let mainWindow {
            mainWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    public func registerMainWindow(_ window: NSWindow) {
        guard mainWindow !== window else { return }
        mainWindow = window
        // Seamless dark obsidian titlebar matching the hardware console chassis
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(calibratedRed: 0.043, green: 0.047, blue: 0.067, alpha: 1.0)
        applyMainWindowPinState()
    }

    private func applyMainWindowPinState() {
        guard let window = mainWindow else { return }
        if isMainWindowPinned {
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            window.level = .normal
            window.collectionBehavior = [.managed]
        }
    }

    public func clearProResCache() {
        var protected: Set<String> = []
        if let u1 = deck1.currentMetadata().sourceURL {
            protected.insert(ProResTranscoder.cacheURL(for: u1).standardizedFileURL.path)
        }
        if let u2 = deck2.currentMetadata().sourceURL {
            protected.insert(ProResTranscoder.cacheURL(for: u2).standardizedFileURL.path)
        }
        ProResTranscoder.clearCache(excluding: protected)
        telemetryCacheMB = ProResTranscoder.currentCacheSizeMB()
    }

    public func openFilePicker(forDeck deck: Int) {
        let panel = NSOpenPanel()
        panel.title = "Select Video for Deck \(deck)"
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, .movie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            loadVideo(url: url, onDeck: deck)
        }
    }

    public func manualScrub(deck: Int, normalized01: Double) {
        if deck == 1 {
            deck1.requestManualScrub(normalized01: normalized01)
        } else {
            deck2.requestManualScrub(normalized01: normalized01)
        }
    }

    public func manualTogglePlay(deck: Int) {
        syncStore.update { state in
            if deck == 1 {
                state.deck1.isPlaying.toggle()
            } else {
                state.deck2.isPlaying.toggle()
            }
        }
    }

    public func manualSetCrossfader(_ value: Float) {
        syncStore.update { state in
            state.crossfader = value
        }
    }

    public func manualSetVolume(deck: Int, volume: Float) {
        syncStore.update { state in
            if deck == 1 {
                state.deck1.volume = volume
            } else {
                state.deck2.volume = volume
            }
        }
    }

    public func toggleOutputFullscreen(onScreen screen: NSScreen? = nil) {
        outputWindowController.toggleBorderlessFullscreen(onScreen: screen)
    }

    public func openOutputWindow() {
        outputWindowController.showOutputWindow()
    }

    // MARK: - MIDIReceiverDelegate (may be called from CoreMIDI real-time thread)

    nonisolated public func midiReceiver(_ receiver: MIDIReceiver, didUpdatePlayPosition deck: Int, normalizedPosition: Double) {}
    nonisolated public func midiReceiver(_ receiver: MIDIReceiver, didUpdatePlayState deck: Int, isPlaying: Bool) {}

    nonisolated public func midiReceiver(_ receiver: MIDIReceiver, didUpdateTrackLoaded deck: Int, isLoaded: Bool) {
        Task { @MainActor in
            if isLoaded {
                self.lastLoadedDeckHint = deck
            }
        }
    }

    nonisolated public func midiReceiver(_ receiver: MIDIReceiver, didReceiveTrackFingerprint fingerprint: TrackFingerprint) {
        Task { @MainActor in
            self.lastLoadedDeckHint = fingerprint.deck
            self.resolveAndLoadFingerprint(fingerprint, retryIfMissing: true)
        }
    }

    private func resolveAndLoadFingerprint(_ fingerprint: TrackFingerprint, retryIfMissing: Bool) {
        if fingerprint.deck == 1 {
            deck1LastFingerprint = fingerprint
            deck1TrackLinked = trackVideoLinks.isLinked(fingerprint: fingerprint)
        } else {
            deck2LastFingerprint = fingerprint
            deck2TrackLinked = trackVideoLinks.isLinked(fingerprint: fingerprint)
        }

        // 0. Priority 0: User's explicitly remembered Track-to-Video link!
        if let customMatch = trackVideoLinks.match(fingerprint: fingerprint) {
            let targetDeck = fingerprint.deck == 1 ? self.deck1 : self.deck2
            if targetDeck.currentMetadata().sourceURL?.standardizedFileURL != customMatch.videoURL.standardizedFileURL {
                self.loadVideo(url: customMatch.videoURL, onDeck: fingerprint.deck, title: customMatch.displayTitle)
            }
            return
        }

        // 1. Instant <0.1ms check against indexed local video folders (zero TCC/SQLite overhead!)
        if let localMatch = videoIndex.match(fingerprint: fingerprint) {
            let targetDeck = fingerprint.deck == 1 ? self.deck1 : self.deck2
            if targetDeck.currentMetadata().sourceURL?.standardizedFileURL != localMatch.videoURL.standardizedFileURL {
                self.loadVideo(url: localMatch.videoURL, onDeck: fingerprint.deck, title: localMatch.displayTitle)
            }
            return
        }

        // 2. Fallback to Mixxx SQLite database query
        dbWatcher.resolveTrack(for: fingerprint) { [weak self] matched in
            guard let self else { return }
            if let matched {
                Task { @MainActor in
                    let targetDeck = fingerprint.deck == 1 ? self.deck1 : self.deck2
                    if targetDeck.currentMetadata().sourceURL?.standardizedFileURL != matched.videoURL.standardizedFileURL {
                        self.loadVideo(url: matched.videoURL, onDeck: fingerprint.deck, title: matched.displayTitle)
                    }
                }
            } else if retryIfMissing {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    Task { @MainActor in
                        self?.resolveAndLoadFingerprint(fingerprint, retryIfMissing: false)
                    }
                }
            }
        }
    }

    nonisolated public func midiReceiver(_ receiver: MIDIReceiver, didUpdateSources sources: [MIDISourceInfo], connectedNames: [String]) {
        let hwNames = receiver.hardwareSourceNames
        Task { @MainActor in
            self.midiSources = sources
            self.connectedMIDINames = connectedNames
            self.hardwareMIDINames = hwNames
        }
    }

    // MARK: - MixxxDatabaseWatcherDelegate

    nonisolated public func databaseWatcher(_ watcher: MixxxDatabaseWatcher, didChangeStatus status: String, dbPath: String?, needsAuthorization: Bool) {
        Task { @MainActor in
            self.dbStatusText = status
            self.dbPath = dbPath
            self.dbNeedsAuthorization = needsAuthorization
        }
    }

    public func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    nonisolated public func databaseWatcher(_ watcher: MixxxDatabaseWatcher, didDetectLatestHistoryTrack track: MatchedVideoTrack) {
        Task { @MainActor in
            // Fallback auto-load from Mixxx History playlist if the target deck doesn't already have this video
            let targetDeck = self.lastLoadedDeckHint
            let otherDeck = targetDeck == 1 ? 2 : 1
            let currentTargetURL = (targetDeck == 1 ? self.deck1 : self.deck2).currentMetadata().sourceURL?.standardizedFileURL
            let otherURL = (otherDeck == 1 ? self.deck1 : self.deck2).currentMetadata().sourceURL?.standardizedFileURL

            if currentTargetURL != track.videoURL.standardizedFileURL && otherURL != track.videoURL.standardizedFileURL {
                self.loadVideo(url: track.videoURL, onDeck: targetDeck, title: track.displayTitle)
            }
        }
    }
}

// MARK: - Main Compact Control View

public struct ControlWindowView: View {
    @ObservedObject public var controller: AppController

    public var body: some View {
        VStack(spacing: 10) {
            topToolbar
            if let banner = controller.statusBannerMessage {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(DJTheme.deck1Cyan)
                    Text(banner)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Spacer()
                    if let url = controller.updateReleaseURL {
                        DJPillButton("Open Release ↗", isActive: true, activeColor: DJTheme.emerald, compact: true) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Button {
                        controller.statusBannerMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(DJTheme.deck1Cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
            }
            if controller.showSetupChecklist {
                setupChecklistCard
            }
            if controller.showTelemetryHUD {
                telemetryHUDStrip
            }
            if controller.showMainGraphicsOverlayPanel {
                GraphicsOverlayDrawerView(controller: controller, compact: false) {
                    controller.showMainGraphicsOverlayPanel = false
                }
            }
            if controller.showMainMIDIPanel {
                MIDILearnDrawerView(controller: controller, compact: false) {
                    controller.showMainMIDIPanel = false
                }
            }
            monitorsRow
            decksRow
            crossfaderBar
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            LinearGradient(
                colors: [DJTheme.chassisBg, Color(red: 0.025, green: 0.028, blue: 0.042)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .preferredColorScheme(.dark)
        .frame(minWidth: 1020, minHeight: 540)
    }

    // MARK: Top Console Header Bar

    private var topToolbar: some View {
        HStack(spacing: 8) {
            // Left Cluster: Brand Identity + Live MIDI Pulse + Compact Connection Pills
            HStack(spacing: 7) {
                if let iconImage = NSApp.applicationIconImage {
                    Image(nsImage: iconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 24, height: 24)
                        .shadow(color: DJTheme.deck1Cyan.opacity(0.25), radius: 4)
                }

                Circle()
                    .fill(controller.midiActivePulse ? DJTheme.emerald : (controller.connectedMIDINames.isEmpty ? DJTheme.liveRed : DJTheme.deck2Orange))
                    .frame(width: 8, height: 8)
                    .shadow(color: controller.midiActivePulse ? DJTheme.emerald.opacity(0.85) : .clear, radius: 5)

                Text("MixxxVision")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.white, Color.white.opacity(0.82)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            // Compact MIDI / Bridge Menu
            Menu {
                Button {
                    controller.selectMIDISource(nil)
                } label: {
                    HStack {
                        Text("Auto (All IAC Driver Buses)")
                        if controller.selectedMIDISourceID == nil { Image(systemName: "checkmark") }
                    }
                }
                Divider()
                if controller.midiSources.isEmpty {
                    Text("No MIDI sources found — enable IAC Driver in Audio MIDI Setup")
                } else {
                    ForEach(controller.midiSources) { src in
                        Button {
                            controller.selectMIDISource(src.id)
                        } label: {
                            HStack {
                                Text(src.isIAC ? "\(src.name) (IAC)" : src.name)
                                if controller.selectedMIDISourceID == src.id { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
                Divider()
                Button("Install Mixxx Bridge Files… (1-Click)") {
                    controller.installMixxxBridge()
                }
                Button("Install Video Scratch Skin… (Vertical Waveforms)") {
                    controller.installMixxxVideoScratchSkin()
                }
                Button("Open macOS Audio MIDI Setup…") {
                    controller.openAudioMIDISetup()
                }
                Divider()
                Button(controller.showSetupChecklist ? "Hide 4-Step Setup Checklist" : "Show 4-Step Setup Checklist") {
                    controller.refreshSetupChecklistStatus()
                    controller.showSetupChecklist.toggle()
                }
                Divider()
                Button("Export Booth Profile (.json)…") {
                    controller.exportBoothProfile()
                }
                Button("Import Booth Profile (.json)…") {
                    controller.importBoothProfile()
                }
                Button("Check for Updates…") {
                    controller.checkForUpdates()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "cable.connector")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(controller.connectedMIDINames.isEmpty ? DJTheme.liveRed : DJTheme.deck1Cyan)
                    Text(controller.connectedMIDINames.isEmpty ? "IAC Off" : "IAC")
                        .font(.system(size: 10.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(.white.opacity(0.90))
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.11), lineWidth: 1))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(controller.connectedMIDINames.isEmpty ? "IAC Disconnected — click to install Mixxx Bridge or open Audio MIDI Setup" : "Connected MIDI: \(controller.connectedMIDINames.joined(separator: ", "))")

            // Compact Auto-Load Video Library Menu
            let libReady = (controller.indexedVideoCount > 0 || (controller.dbPath != nil && !controller.dbNeedsAuthorization))
            Menu {
                Button("Add Music Video Folder… (Instant Auto-Load)") {
                    controller.videoIndex.promptAndAddFolder()
                }
                if controller.indexedFolderCount > 0 {
                    Button("Rescan Video Folders (\(controller.indexedVideoCount) videos)") {
                        controller.videoIndex.rescanAll()
                    }
                }
                Divider()
                Button("Grant Mixxx DB Folder Access…") {
                    controller.dbWatcher.requestDatabaseFolderAccess()
                }
                Button("Open macOS Full Disk Access Settings…") {
                    controller.openFullDiskAccessSettings()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: libReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(libReady ? DJTheme.emerald : DJTheme.deck2Orange)
                        .font(.system(size: 10))
                    Text(autoLoadPillTitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(
                    (libReady ? Color.white.opacity(0.06) : DJTheme.deck2Orange.opacity(0.16)),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(libReady ? Color.white.opacity(0.11) : DJTheme.deck2Orange.opacity(0.45), lineWidth: 1)
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Configure Music Video Folders & Mixxx DB Auto-Load")

            // Scratch Cache Strategy Menu
            Menu {
                ForEach(ScratchCacheMode.allCases) { mode in
                    Button {
                        controller.scratchCacheMode = mode
                    } label: {
                        HStack {
                            Text(mode.label)
                            if controller.scratchCacheMode == mode { Image(systemName: "checkmark") }
                        }
                    }
                }
                Divider()
                Button("Clear ProRes Disk Cache (/tmp/MixxxVideoCache)") {
                    controller.clearProResCache()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: controller.scratchCacheMode == .proResLRU ? "bolt.fill" : "memorychip")
                        .font(.system(size: 9.5))
                        .foregroundStyle(controller.scratchCacheMode == .proResLRU ? DJTheme.deck1Cyan : DJTheme.masterPurple)
                    Text(controller.scratchCacheMode.shortLabel)
                        .font(.system(size: 10.5, weight: .medium))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(.white.opacity(0.84))
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.10), lineWidth: 1))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose ProRes 422 Proxy (4GB auto-cleaned) or Direct H.264/HEVC + RAM cache")

            Spacer(minLength: 4)

            // Center Cluster: Studio Drawers (Overlays, MIDI Learn, Telemetry HUD)
            HStack(spacing: 5) {
                DJPillButton(
                    "Overlays",
                    systemImage: "photo.on.rectangle.angled",
                    isActive: controller.overlayConfig.logoEnabled || controller.overlayConfig.textEnabled || controller.showMainGraphicsOverlayPanel || controller.activeVJLoopPadIndex != nil,
                    activeColor: DJTheme.teal
                ) {
                    controller.showMainGraphicsOverlayPanel.toggle()
                }
                .help("Logo, Slideshow, Text/Ticker, Ambient VJ Loops, Camera & Presets (⌘5)")

                DJPillButton(
                    controller.midiLearningAction != nil ? "Learn…" : "MIDI",
                    systemImage: "pianokeys",
                    isActive: controller.midiLearningAction != nil || controller.showMainMIDIPanel,
                    activeColor: controller.midiLearningAction != nil ? DJTheme.deck2Orange : DJTheme.masterPurple
                ) {
                    controller.showMainMIDIPanel.toggle()
                }
                .help("MIDI Learn & Hardware Controller Passthrough")

                DJPillButton(
                    "HUD",
                    systemImage: "gauge.with.dots.needle.67percent",
                    isActive: controller.showTelemetryHUD,
                    activeColor: DJTheme.emerald
                ) {
                    controller.showTelemetryHUD.toggle()
                    if controller.showTelemetryHUD {
                        controller.telemetryCacheMB = ProResTranscoder.currentCacheSizeMB()
                    }
                }
                .help("Soundcheck Telemetry HUD: FPS, MIDI Drift, Cache & Projector (⇧⌘H)")
            }

            DJToolbarDivider()

            // Right Cluster: Live Stage Output Controls (Float, Blackout, Output, Fullscreen)
            HStack(spacing: 5) {
                Menu {
                    Button("Toggle Floating Mini-Overlay  ⇧⌘P") {
                        controller.toggleFloatingOverlay()
                    }
                    Button("Float Mini-Overlay & Hide Full Window") {
                        controller.enterCompactOverlayMode()
                    }
                    Divider()
                    Button("Snap Overlay → Video Scratch (Center Strip)") {
                        controller.snapOverlayToVideoScratchDock(.centerStrip)
                    }
                    Button("Snap Overlay → Video Scratch (Top Video Bay)") {
                        controller.snapOverlayToVideoScratchDock(.topBay)
                    }
                    Divider()
                    Toggle("Pin Main Window Always On Top", isOn: $controller.isMainWindowPinned)
                } label: {
                    let floatOn = controller.isFloatingOverlayVisible || controller.isMainWindowPinned
                    HStack(spacing: 4) {
                        Image(systemName: floatOn ? "pin.fill" : "pip.enter")
                            .font(.system(size: 10, weight: .semibold))
                        Text(controller.isFloatingOverlayVisible ? "Float On" : "Float")
                            .font(.system(size: 10.5, weight: floatOn ? .bold : .medium))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(floatOn ? DJTheme.masterPurple.opacity(0.75) : Color.white.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(floatOn ? DJTheme.masterPurple : Color.white.opacity(0.11), lineWidth: 1)
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Floating Mini-Overlay over Fullscreen Mixxx (⇧⌘P)")

                // Master Video Mix Recorder (1080p 60fps MP4 -> ~/Movies)
                Menu {
                    Button(controller.isRecordingMix ? "Stop Recording Video Mix  ⇧⌘R" : "Start Recording 1080p Video Mix  ⇧⌘R") {
                        controller.toggleRecordMix()
                    }
                    Divider()
                    Toggle("Include Audio Input (Mic / BlackHole)", isOn: $controller.recordIncludeAudio)
                        .disabled(controller.isRecordingMix)
                } label: {
                    let recSecs = Int(controller.recordingElapsedSec)
                    let recLabel = controller.isRecordingMix
                        ? String(format: "REC %02d:%02d", recSecs / 60, recSecs % 60)
                        : "REC"
                    HStack(spacing: 4) {
                        Image(systemName: controller.isRecordingMix ? "stop.circle.fill" : "record.circle")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(controller.isRecordingMix ? .white : DJTheme.liveRed)
                        Text(recLabel)
                            .font(.system(size: 10.5, weight: .bold, design: controller.isRecordingMix ? .monospaced : .default))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(controller.isRecordingMix ? DJTheme.liveRed.opacity(0.88) : Color.white.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(controller.isRecordingMix ? DJTheme.liveRed : Color.white.opacity(0.11), lineWidth: 1)
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Record Master 1080p 60fps Video Mix directly to ~/Movies (⇧⌘R)")

                DJPillButton(
                    controller.isBlackoutActive ? "BLACKOUT" : "Blackout",
                    systemImage: controller.isBlackoutActive ? "moon.fill" : "moon",
                    isActive: controller.isBlackoutActive,
                    activeColor: DJTheme.liveRed
                ) {
                    controller.isBlackoutActive.toggle()
                }
                .help("Smooth 0.45s Master Blackout Fade (⌘B)")

                DJPillButton("Output", systemImage: "rectangle.on.rectangle", isActive: false) {
                    controller.openOutputWindow()
                }
                .help("Open dedicated Program Output window (⇧⌘O)")

                Menu {
                    Button("Toggle Fullscreen (Current Screen)  ⌘F") {
                        controller.toggleOutputFullscreen()
                    }
                    Divider()
                    ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { idx, screen in
                        Button("Fullscreen on Display \(idx + 1): \(screen.localizedName)") {
                            controller.outputWindowController.enterBorderlessFullscreen(onScreen: screen)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: controller.isOutputFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 10, weight: .bold))
                        Text(controller.isOutputFullscreen ? "Exit FS" : "Fullscreen ⌘F")
                            .font(.system(size: 10.5, weight: .bold))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: controller.isOutputFullscreen
                                        ? [DJTheme.emerald, DJTheme.teal]
                                        : [DJTheme.deck1Cyan.opacity(0.85), DJTheme.masterPurple.opacity(0.90)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                    )
                    .shadow(
                        color: (controller.isOutputFullscreen ? DJTheme.emerald : DJTheme.deck1Cyan).opacity(0.35),
                        radius: 6,
                        x: 0,
                        y: 1
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Send borderless Program Output to an external monitor or projector (⌘F)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .djRackSurface(cornerRadius: 10)
    }

    private var setupChecklistCard: some View {
        let step1OK = !controller.connectedMIDINames.isEmpty
        let step2OK = controller.bridgeInstalled
        let step3OK = controller.skinInstalled
        let step4OK = controller.indexedVideoCount > 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Quick Booth Setup Checklist", systemImage: "checklist")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Button("Refresh") {
                    controller.refreshSetupChecklistStatus()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(DJTheme.deck1Cyan)
                Button("Dismiss") {
                    controller.dismissSetupChecklist()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                checklistStepPill(num: "1", title: "IAC Driver Online", done: step1OK, actionTitle: "Audio MIDI Setup") {
                    controller.openAudioMIDISetup()
                }
                checklistStepPill(num: "2", title: "Mixxx Bridge", done: step2OK, actionTitle: "Install Bridge") {
                    controller.installMixxxBridge()
                }
                checklistStepPill(num: "3", title: "Video Scratch Skin", done: step3OK, actionTitle: "Install Skin") {
                    controller.installMixxxVideoScratchSkin()
                }
                checklistStepPill(num: "4", title: "Music Video Folder", done: step4OK, actionTitle: "Add Folder") {
                    controller.videoIndex.promptAndAddFolder()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .djRackSurface(cornerRadius: 8)
    }

    private func checklistStepPill(num: String, title: String, done: Bool, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(num).circle")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(done ? DJTheme.emerald : DJTheme.deck2Orange)
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(done ? Color.white.opacity(0.75) : .white)
                .lineLimit(1)
            Spacer(minLength: 2)
            if !done {
                DJPillButton(actionTitle, isActive: true, activeColor: DJTheme.deck1Cyan, compact: true, action: action)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(DJTheme.wellBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(done ? DJTheme.emerald.opacity(0.35) : Color.white.opacity(0.10), lineWidth: 1)
        )
    }

    private var telemetryHUDStrip: some View {
        let d1Drift = controller.deck1Meta.syncDriftMs.map { String(format: "%+.0fms", $0) } ?? "Free"
        let d2Drift = controller.deck2Meta.syncDriftMs.map { String(format: "%+.0fms", $0) } ?? "Free"
        let savedProj = controller.outputWindowController.preferredDisplayName ?? "Auto"
        return HStack(spacing: 14) {
            Label(String(format: "%.0f FPS", controller.telemetryFPS), systemImage: "waveform.path.ecg")
                .foregroundStyle(controller.telemetryFPS >= 55 ? .green : .orange)
            Text("D1 Drift: \(d1Drift)")
                .foregroundStyle(.cyan)
            Text("D2 Drift: \(d2Drift)")
                .foregroundStyle(.orange)
            Text(String(format: "ProRes Cache: %.0f MB / 4096 MB", controller.telemetryCacheMB))
                .foregroundStyle(.secondary)
            Text("Projector: \(savedProj)")
                .foregroundStyle(.purple)
                .lineLimit(1)
            if let padIdx = controller.activeVJLoopPadIndex, padIdx < controller.vjLoopPads.count {
                Text("VJ Loop: \(controller.vjLoopPads[padIdx].label)")
                    .foregroundStyle(.teal)
                    .lineLimit(1)
            }
            Spacer()
        }
        .font(.system(size: 10, weight: .semibold, design: .monospaced))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.10), lineWidth: 1))
    }

    private var autoLoadPillTitle: String {
        if controller.isIndexingVideos {
            return "Scanning…"
        }
        if controller.indexedVideoCount > 0 {
            return "\(controller.indexedVideoCount) vids"
        }
        if controller.dbNeedsAuthorization {
            return "Add Videos"
        }
        return controller.dbPath != nil ? "Mixxx DB" : "Add Videos"
    }

    // MARK: Resizable 3-Monitor Preview Row (Deck 1 | Master Program | Deck 2)

    private var monitorsRow: some View {
        VStack(spacing: 0) {
            ResizableMonitorsRow(
                controller: controller,
                leftFraction: $controller.mainLeftDeckFraction,
                rightFraction: $controller.mainRightDeckFraction,
                compact: false
            )
            .frame(height: controller.mainMonitorsHeight)

            // Vertical drag bar to adjust preview height
            ZStack {
                Color.clear
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.white.opacity(0.18))
                    .frame(width: 56, height: 3)
            }
            .frame(height: 10)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside {
                    NSCursor.resizeUpDown.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let next = controller.mainMonitorsHeight + value.translation.height * 0.35
                        controller.mainMonitorsHeight = min(520, max(140, next))
                    }
            )
            .onTapGesture(count: 2) {
                controller.mainMonitorsHeight = 260
                controller.mainLeftDeckFraction = 0.28
                controller.mainRightDeckFraction = 0.28
            }
            .help("Drag up/down to resize preview height (double-click to reset all monitor sizes)")
        }
    }

    // MARK: Compact Deck Control Strips (Drag & Drop + Scrub + ProRes Status)

    private var decksRow: some View {
        HStack(spacing: 12) {
            DeckStripView(
                deckNumber: 1,
                accent: DJTheme.deck1Cyan,
                metadata: controller.deck1Meta,
                syncState: controller.uiSnapshot.deck1,
                eqReactive: controller.eqReactiveEnabled,
                filterLinked: controller.linkFilterToFX,
                isTrackLinked: controller.deck1TrackLinked,
                hasTrackFingerprint: controller.deck1LastFingerprint != nil,
                showTrim: $controller.showDeck1Trim,
                zoom: $controller.deck1Zoom,
                brightness: $controller.deck1Brightness,
                contrast: $controller.deck1Contrast,
                isDropTargeted: $controller.deck1DropTargeted,
                onDropURL: { url in controller.loadVideo(url: url, onDeck: 1) },
                onPickFile: { controller.openFilePicker(forDeck: 1) },
                onToggleLinkTrack: { controller.toggleLinkCurrentTrackVideo(deck: 1) },
                onResetTrim: { controller.resetDeckTrim(1) },
                onScrub: { pos in controller.manualScrub(deck: 1, normalized01: pos) },
                onTogglePlay: { controller.manualTogglePlay(deck: 1) },
                onVolumeChange: { v in controller.manualSetVolume(deck: 1, volume: v) }
            )

            DeckStripView(
                deckNumber: 2,
                accent: DJTheme.deck2Orange,
                metadata: controller.deck2Meta,
                syncState: controller.uiSnapshot.deck2,
                eqReactive: controller.eqReactiveEnabled,
                filterLinked: controller.linkFilterToFX,
                isTrackLinked: controller.deck2TrackLinked,
                hasTrackFingerprint: controller.deck2LastFingerprint != nil,
                showTrim: $controller.showDeck2Trim,
                zoom: $controller.deck2Zoom,
                brightness: $controller.deck2Brightness,
                contrast: $controller.deck2Contrast,
                isDropTargeted: $controller.deck2DropTargeted,
                onDropURL: { url in controller.loadVideo(url: url, onDeck: 2) },
                onPickFile: { controller.openFilePicker(forDeck: 2) },
                onToggleLinkTrack: { controller.toggleLinkCurrentTrackVideo(deck: 2) },
                onResetTrim: { controller.resetDeckTrim(2) },
                onScrub: { pos in controller.manualScrub(deck: 2, normalized01: pos) },
                onTogglePlay: { controller.manualTogglePlay(deck: 2) },
                onVolumeChange: { v in controller.manualSetVolume(deck: 2, volume: v) }
            )
        }
    }

    // MARK: Master Crossfader, Transitions & FX Console Rack

    private var crossfaderBar: some View {
        let fxAccent = controller.isEditingDeck2FX ? DJTheme.deck2Orange : DJTheme.deck1Cyan
        return VStack(spacing: 9) {
            // Row 1: TRANSITION Rack Module
            HStack(spacing: 10) {
                Text("TRANSITION")
                    .font(.system(size: 8.5, weight: .black, design: .monospaced))
                    .foregroundStyle(DJTheme.masterPurple.opacity(0.95))
                    .frame(width: 68, alignment: .leading)

                HStack(spacing: 4) {
                    DJStepperButton(systemImage: "chevron.left") {
                        controller.cycleTransition(step: -1)
                    }
                    .help("Previous Transition (⌘[)")

                    TransitionPickerMenu(controller: controller, compact: false)

                    DJStepperButton(systemImage: "chevron.right") {
                        controller.cycleTransition(step: 1)
                    }
                    .help("Next Transition (⌘])")
                }

                if controller.selectedTransition == .random {
                    DJPillButton("Roll", systemImage: "dice.fill", isActive: true, activeColor: DJTheme.masterPurple, compact: true) {
                        controller.rollRandomTransition()
                    }
                }

                // Transition Parameter hardware slider
                HStack(spacing: 6) {
                    Text(controller.activeTransition.paramLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 50, alignment: .trailing)
                    DJCompactSlider(
                        value: Binding(
                            get: { Double(controller.transitionParam) },
                            set: { controller.transitionParam = Float($0) }
                        ),
                        in: 0.0...1.0,
                        accent: DJTheme.masterPurple
                    )
                    .frame(width: 108)
                }

                Spacer()

                // 1-Click Auto-Video Crossfade (2s / 3s / 4s smooth glide)
                HStack(spacing: 3) {
                    DJPillButton(
                        controller.isAutoCrossfading ? "Gliding…" : "Auto XF \(Int(controller.autoCrossfadeDurationSec))s",
                        systemImage: "arrow.left.arrow.right",
                        isActive: controller.isAutoCrossfading,
                        activeColor: DJTheme.masterPurple,
                        compact: true
                    ) {
                        controller.triggerAutoCrossfade()
                    }
                    .help("Smoothly glide video crossfader to the opposite deck (⇧⌘X)")

                    DJPillButton(
                        controller.autoCrossfadeDurationSec == 2 ? "2s" : (controller.autoCrossfadeDurationSec == 4 ? "4s" : "3s"),
                        isActive: false,
                        compact: true
                    ) {
                        controller.autoCrossfadeDurationSec = (controller.autoCrossfadeDurationSec == 2 ? 3 : (controller.autoCrossfadeDurationSec == 3 ? 4 : 2))
                    }
                    .help("Cycle Auto-Crossfade duration (2s / 3s / 4s)")
                }

                // Prominent 1-Click Channel Mixer Faders -> Video Link Toggle
                DJPillButton(
                    controller.respectChannelVolumes ? "Channel Faders: Linked" : "Crossfader Only",
                    systemImage: controller.respectChannelVolumes ? "slider.vertical.3" : "link.badge.plus",
                    isActive: controller.respectChannelVolumes,
                    activeColor: DJTheme.emerald
                ) {
                    controller.respectChannelVolumes.toggle()
                }
                .help("Link Mixxx Deck 1 & Deck 2 volume faders to video fade & upfader transitions (⌘L)")

                Text(String(format: "XF %+.2f", controller.uiSnapshot.crossfader))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(abs(controller.uiSnapshot.crossfader) < 0.03 ? .secondary : (controller.uiSnapshot.crossfader < 0 ? DJTheme.deck1Cyan : DJTheme.deck2Orange))
                    .frame(width: 64, alignment: .trailing)
            }

            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 1)

            // Row 2: VIDEO FX Rack Module (Link / D1 / D2 + 11 FX + Wet + Param + EQ & Filter Reactivity)
            HStack(spacing: 8) {
                Text("VIDEO FX")
                    .font(.system(size: 8.5, weight: .black, design: .monospaced))
                    .foregroundStyle(fxAccent.opacity(0.95))
                    .frame(width: 68, alignment: .leading)

                // Segmented Link / D1 / D2 hardware housing
                HStack(spacing: 2) {
                    segButton("LINK", active: controller.linkDeckFX, color: DJTheme.masterPurple) {
                        controller.linkDeckFX = true
                    }
                    segButton("D1", active: !controller.linkDeckFX && controller.selectedFXEditDeck == 1, color: DJTheme.deck1Cyan) {
                        controller.linkDeckFX = false
                        controller.selectedFXEditDeck = 1
                    }
                    segButton("D2", active: !controller.linkDeckFX && controller.selectedFXEditDeck == 2, color: DJTheme.deck2Orange) {
                        controller.linkDeckFX = false
                        controller.selectedFXEditDeck = 2
                    }
                }
                .padding(2)
                .background(DJTheme.wellBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.10), lineWidth: 0.75))
                .help("Apply one linked FX to both decks, or run independent FX on Deck 1 and Deck 2")

                HStack(spacing: 4) {
                    DJStepperButton(systemImage: "chevron.left") {
                        controller.cycleFX(step: -1)
                    }

                    Menu {
                        ForEach(VideoFXMode.allCases) { fx in
                            Button {
                                controller.activeEditFXMode = fx
                            } label: {
                                HStack {
                                    Text(fx.label)
                                    if controller.activeEditFXMode == fx { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 9.5))
                                .foregroundStyle(controller.activeEditFXMode == .off ? .secondary : fxAccent)
                            Text(controller.activeEditFXMode.label)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .frame(width: 128)
                        .background(DJTheme.wellBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(controller.activeEditFXMode == .off ? Color.white.opacity(0.12) : fxAccent.opacity(0.65), lineWidth: 1)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    DJStepperButton(systemImage: "chevron.right") {
                        controller.cycleFX(step: 1)
                    }
                }

                DJPillButton(
                    controller.activeEditFXMode == .off ? "OFF" : "ON",
                    isActive: controller.activeEditFXMode != .off,
                    activeColor: fxAccent,
                    compact: true
                ) {
                    controller.toggleFXEnabled()
                }

                // FX Wet Slider
                HStack(spacing: 5) {
                    Text("Wet \(Int(controller.activeEditFXAmount * 100))%")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(fxAccent)
                        .frame(width: 52, alignment: .trailing)
                    DJCompactSlider(
                        value: Binding(
                            get: { Double(controller.activeEditFXAmount) },
                            set: { controller.activeEditFXAmount = Float($0) }
                        ),
                        in: 0.0...1.0,
                        accent: fxAccent
                    )
                    .frame(width: 88)
                }

                // FX Param Slider
                HStack(spacing: 5) {
                    Text(controller.activeEditFXMode.paramLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 46, alignment: .trailing)
                    DJCompactSlider(
                        value: Binding(
                            get: { Double(controller.activeEditFXParam) },
                            set: { controller.activeEditFXParam = Float($0) }
                        ),
                        in: 0.0...1.0,
                        accent: fxAccent
                    )
                    .frame(width: 88)
                }

                Spacer()

                DJPillButton(
                    "BPM Sync",
                    systemImage: "metronome.fill",
                    isActive: controller.beatSyncFXEnabled,
                    activeColor: DJTheme.masterPurple,
                    compact: true
                ) {
                    controller.beatSyncFXEnabled.toggle()
                }
                .help("Lock Strobe, Strobe Cut, Beat Zoom, and Kaleidoscope directly to Mixxx's live beat clock")

                DJPillButton(
                    "EQ → Video",
                    systemImage: "slider.horizontal.below.square.filled.and.square",
                    isActive: controller.eqReactiveEnabled,
                    activeColor: DJTheme.pink,
                    compact: true
                ) {
                    controller.eqReactiveEnabled.toggle()
                }
                .help("Drive Bass punch zoom, Mid saturation, and High contrast directly from Mixxx's 3-band EQ knobs")

                DJPillButton(
                    "Filter → FX",
                    systemImage: "dial.medium.fill",
                    isActive: controller.linkFilterToFX,
                    activeColor: DJTheme.teal,
                    compact: true
                ) {
                    controller.linkFilterToFX.toggle()
                }
                .help("When ON, Mixxx QuickEffect Filter knobs dynamically drive FX Wet intensity")
            }

            // Row 3: Hardware DJ Crossfader
            HStack(spacing: 12) {
                Text("DECK 1")
                    .font(.system(size: 10, weight: .black, design: .monospaced))
                    .foregroundStyle(DJTheme.deck1Cyan)
                    .frame(width: 48, alignment: .leading)

                DJHardwareCrossfader(value: controller.uiSnapshot.crossfader) { newVal in
                    controller.manualSetCrossfader(newVal)
                }
                .help("Drag to mix between Deck 1 & Deck 2 (double-click to center)")

                Text("DECK 2")
                    .font(.system(size: 10, weight: .black, design: .monospaced))
                    .foregroundStyle(DJTheme.deck2Orange)
                    .frame(width: 48, alignment: .trailing)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .djRackSurface(cornerRadius: 10)
        .background(WindowAccessor { win in
            controller.registerMainWindow(win)
        })
    }

    private func segButton(_ title: String, active: Bool, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(active ? .white : .secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(active ? color.opacity(0.85) : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }
}

/// Reusable grouped Transition Picker Menu shared by the main Control Window and Floating Mini-Overlay.
public struct TransitionPickerMenu: View {
    @ObservedObject public var controller: AppController
    public let compact: Bool

    private var buttonLabel: String {
        if controller.selectedTransition == .random {
            return compact ? "Rnd: \(controller.activeTransition.label)" : "Random (\(controller.activeTransition.label))"
        }
        return controller.activeTransition.label
    }

    public var body: some View {
        Menu {
            Button {
                controller.selectedTransition = .random
            } label: {
                HStack {
                    Text("Random (Auto on Track Load)")
                    if controller.selectedTransition == .random { Image(systemName: "checkmark") }
                }
            }

            Divider()

            Section("Blends") {
                ForEach(TransitionType.concreteCases.filter { $0.category == "Blends" }) { t in
                    transitionRow(t)
                }
            }

            Section("Wipes & Slides") {
                ForEach(TransitionType.concreteCases.filter { $0.category == "Wipes & Slides" }) { t in
                    transitionRow(t)
                }
            }

            Section("3D & Club FX") {
                ForEach(TransitionType.concreteCases.filter { $0.category == "3D & Club FX" }) { t in
                    transitionRow(t)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: controller.selectedTransition == .random ? "dice.fill" : "sparkles.rectangle.stack")
                    .font(.system(size: compact ? 9.5 : 10.5))
                    .foregroundStyle(DJTheme.masterPurple)
                Text(buttonLabel)
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .frame(minWidth: compact ? 118 : 176, maxWidth: compact ? 150 : 210)
            .background(DJTheme.wellBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(DJTheme.masterPurple.opacity(0.45), lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func transitionRow(_ t: TransitionType) -> some View {
        Button {
            controller.selectedTransition = t
        } label: {
            HStack {
                Text(t.label)
                if controller.selectedTransition == t || (controller.selectedTransition == .random && controller.activeTransition == t) {
                    Image(systemName: "checkmark")
                }
            }
        }
    }
}

/// Captures the hosting `NSWindow` of SwiftUI's WindowGroup so Pin Always-On-Top works cleanly.
private struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            if let w = v.window {
                onWindow(w)
            }
        }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let w = nsView.window {
            onWindow(w)
        }
    }
}

// MARK: - Single Deck Control Card with Drag-and-Drop

private struct DeckStripView: View {
    let deckNumber: Int
    let accent: Color
    let metadata: DeckDisplayMetadata
    let syncState: SingleDeckSyncState
    let eqReactive: Bool
    let filterLinked: Bool
    let isTrackLinked: Bool
    let hasTrackFingerprint: Bool
    @Binding var showTrim: Bool
    @Binding var zoom: Float
    @Binding var brightness: Float
    @Binding var contrast: Float
    @Binding var isDropTargeted: Bool
    let onDropURL: (URL) -> Void
    let onPickFile: () -> Void
    let onToggleLinkTrack: () -> Void
    let onResetTrim: () -> Void
    let onScrub: (Double) -> Void
    let onTogglePlay: () -> Void
    let onVolumeChange: (Float) -> Void

    private var beatPulse: Double {
        guard syncState.isPlaying, syncState.lastBeatTime > 0 else { return 0 }
        return max(0.0, 1.0 - (CACurrentMediaTime() - syncState.lastBeatTime) / 0.22)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                // Hardware Play/Pause Transport Button with glowing active state
                Button(action: onTogglePlay) {
                    Image(systemName: syncState.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(syncState.isPlaying ? .black : .white.opacity(0.85))
                        .frame(width: 30, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(
                                    syncState.isPlaying
                                        ? LinearGradient(colors: [accent, accent.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                                        : LinearGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0.05)], startPoint: .top, endPoint: .bottom)
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(syncState.isPlaying ? Color.white.opacity(0.45) : Color.white.opacity(0.12), lineWidth: 1)
                        )
                        .shadow(color: syncState.isPlaying ? accent.opacity(0.45) : .clear, radius: 6)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(metadata.title)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .foregroundStyle(.white)

                        // Live Beat Pulse LED
                        Circle()
                            .fill(beatPulse > 0.1 ? accent : Color.white.opacity(0.12))
                            .frame(width: 6, height: 6)
                            .shadow(color: beatPulse > 0.1 ? accent : .clear, radius: 4)
                    }
                    HStack(spacing: 8) {
                        Text("\(formatTime(metadata.currentSeconds)) / \(formatTime(metadata.durationSeconds))")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.62))
                        Text("RAM \(metadata.cachedFrameCount)f")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                        if !metadata.frameDimensions.isEmpty {
                            Text(metadata.frameDimensions)
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(DJTheme.emerald.opacity(0.9))
                        }
                    }
                }

                Spacer(minLength: 4)

                cacheBadge

                // Remember Video for Current Mixxx Audio Track
                DJPillButton(
                    isTrackLinked ? "Linked" : "",
                    systemImage: isTrackLinked ? "link" : "link.badge.plus",
                    isActive: isTrackLinked,
                    activeColor: DJTheme.emerald,
                    compact: true,
                    action: onToggleLinkTrack
                )
                .help(hasTrackFingerprint ? "Remember this video permanently for the active Mixxx audio track" : "Load a track in Mixxx Deck \(deckNumber) to pair a custom video")

                // Per-Deck Crop/Zoom & Brightness/Contrast Trim Toggle
                let trimModified = (zoom > 1.01 || abs(brightness) > 0.01 || abs(contrast - 1.0) > 0.01)
                DJPillButton(
                    "",
                    systemImage: "crop",
                    isActive: showTrim || trimModified,
                    activeColor: accent,
                    compact: true
                ) {
                    showTrim.toggle()
                }
                .help("Per-deck Crop/Zoom (kill black bars) & Brightness/Contrast trim")

                DJPillButton("Load…", isActive: false, compact: true, action: onPickFile)
            }

            if showTrim {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Text(String(format: "Zoom %.2fx", zoom))
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(zoom > 1.01 ? accent : .secondary)
                            .frame(width: 60, alignment: .leading)
                        DJCompactSlider(
                            value: Binding(get: { Double(zoom) }, set: { zoom = Float($0) }),
                            in: 1.0...1.60,
                            accent: accent,
                            height: 11
                        )
                        .frame(width: 72)
                        DJPillButton("1.34x", isActive: abs(zoom - 1.34) < 0.03, activeColor: accent, compact: true) {
                            zoom = abs(zoom - 1.34) < 0.03 ? 1.0 : 1.34
                        }
                        .help("1-click crop to remove baked-in cinema / 4:3 letterbox bars")
                    }

                    HStack(spacing: 4) {
                        Text("Bri")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                        DJCompactSlider(
                            value: Binding(get: { Double(brightness) }, set: { brightness = Float($0) }),
                            in: -0.35...0.35,
                            accent: accent,
                            height: 11
                        )
                        .frame(width: 58)
                    }

                    HStack(spacing: 4) {
                        Text("Con")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                        DJCompactSlider(
                            value: Binding(get: { Double(contrast) }, set: { contrast = Float($0) }),
                            in: 0.65...1.50,
                            accent: accent,
                            height: 11
                        )
                        .frame(width: 58)
                    }

                    Spacer(minLength: 2)

                    DJPillButton("Reset", isActive: false, compact: true, action: onResetTrim)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(DJTheme.wellBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            // Sleek neon DJ timeline scrub bar
            DJScrubBar(progress: syncState.normalizedPosition, accent: accent, onScrub: onScrub)

            // Bottom Deck Telemetry Row: Channel Fader | Mini 3-Band EQ Bars | Bipolar Filter Gauge | Rate
            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(accent.opacity(0.85))
                DJCompactSlider(
                    value: Binding(
                        get: { Double(syncState.volume) },
                        set: { onVolumeChange(Float($0)) }
                    ),
                    in: 0.0...1.0,
                    accent: accent,
                    height: 12
                )
                .frame(width: 84)

                Spacer()

                DJMiniEQMeter(
                    low: syncState.eqLow,
                    mid: syncState.eqMid,
                    high: syncState.eqHigh,
                    accent: accent,
                    eqReactive: eqReactive
                )

                DJBipolarFilterGauge(filter: syncState.filterKnob, linked: filterLinked)

                Text(String(format: "%.2fx", syncState.rateRatio))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(abs(syncState.rateRatio - 1.0) > 0.005 ? accent : .secondary)
                    .frame(width: 36, alignment: .trailing)
            }

            if let note = metadata.statusNote, !note.isEmpty {
                Text(note)
                    .font(.system(size: 10))
                    .foregroundStyle(DJTheme.deck2Orange)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .djRackSurface(
            cornerRadius: 10,
            accentGlow: isDropTargeted ? accent : (syncState.isPlaying ? accent : nil),
            glowStrength: isDropTargeted ? 1.0 : (syncState.isPlaying ? (0.15 + beatPulse * 0.45) : 0.0)
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let first = providers.first else { return false }
            first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var resolvedURL: URL?
                if let data = item as? Data {
                    resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    resolvedURL = url
                } else if let nsurl = item as? NSURL {
                    resolvedURL = nsurl as URL
                } else if let str = item as? String {
                    resolvedURL = URL(string: str)
                }
                if let raw = resolvedURL {
                    // Convert macOS Finder file-reference URLs (`file:///.file/id=...`) to real file paths
                    let realURL = ((raw as NSURL).filePathURL ?? raw).standardizedFileURL
                    DispatchQueue.main.async {
                        onDropURL(realURL)
                    }
                }
            }
            return true
        }
    }

    private var cacheBadge: some View {
        let color: Color
        switch metadata.cacheStatus {
        case .empty: color = .gray
        case .originalOnly: color = .yellow
        case .transcoding: color = .orange
        case .proResReady: color = .green
        case .failed: color = .red
        }
        return Text(metadata.cacheStatus.badgeText)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.2), in: Capsule())
            .foregroundStyle(color)
    }

    private func formatTime(_ sec: Double) -> String {
        guard sec.isFinite && sec >= 0 else { return "00:00.0" }
        let totalTenths = Int(sec * 10.0)
        let mins = totalTenths / 600
        let secs = (totalTenths % 600) / 10
        let tenths = totalTenths % 10
        return String(format: "%02d:%02d.%d", mins, secs, tenths)
    }
}
