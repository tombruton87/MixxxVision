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
    @Published public var linkFilterToFX: Bool = true {
        didSet { syncStore.update { $0.linkFilterToFX = linkFilterToFX } }
    }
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
                let snap = self.syncStore.snapshot()
                _ = self.deck1.stepAndAcquirePixelBuffer(syncState: snap.deck1, hostTime: now)
                _ = self.deck2.stepAndAcquirePixelBuffer(syncState: snap.deck2, hostTime: now)
                self.metalContext.vjLoop.step(hostTime: now)
            }
        }
        RunLoop.main.add(syncTimer, forMode: .common)
        self.videoSyncTimer = syncTimer

        // 30Hz lightweight UI polling for timecodes, sliders, telemetry, and MIDI activity LED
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
        showStatusBanner(result.message, autoDismissAfter: 9.0)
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
                        .foregroundStyle(.cyan)
                    Text(banner)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Spacer()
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
                .background(Color.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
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
        .padding(12)
        .background(Color(nsColor: NSColor(calibratedWhite: 0.08, alpha: 1.0)))
        .preferredColorScheme(.dark)
        .frame(minWidth: 960, minHeight: 520)
    }

    // MARK: Top Bar

    private var topToolbar: some View {
        HStack(spacing: 12) {
            // App Badge & Live MIDI Pulse
            HStack(spacing: 8) {
                if let iconImage = NSApp.applicationIconImage {
                    Image(nsImage: iconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 24, height: 24)
                }

                Circle()
                    .fill(controller.midiActivePulse ? Color.green : (controller.connectedMIDINames.isEmpty ? Color.red : Color.orange))
                    .frame(width: 9, height: 9)
                    .shadow(color: controller.midiActivePulse ? .green.opacity(0.8) : .clear, radius: 4)

                Text("MixxxVision")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }

            // MIDI Source Selector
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
                Button("Open macOS Audio MIDI Setup…") {
                    controller.openAudioMIDISetup()
                }
            } label: {
                Label(
                    controller.connectedMIDINames.isEmpty ? "IAC Disconnected" : controller.connectedMIDINames.joined(separator: ", "),
                    systemImage: "cable.connector"
                )
                .font(.caption)
                .lineLimit(1)
            }
            .menuStyle(.borderedButton)
            .frame(maxWidth: 210)

            // Auto-Load Library / Mixxx DB Menu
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
                HStack(spacing: 5) {
                    Image(systemName: (controller.indexedVideoCount > 0 || (controller.dbPath != nil && !controller.dbNeedsAuthorization)) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle((controller.indexedVideoCount > 0 || (controller.dbPath != nil && !controller.dbNeedsAuthorization)) ? .green : .orange)
                        .font(.caption2)
                    Text(autoLoadPillTitle)
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                }
            } primaryAction: {
                if controller.indexedVideoCount == 0 {
                    controller.videoIndex.promptAndAddFolder()
                } else if controller.dbNeedsAuthorization {
                    controller.dbWatcher.requestDatabaseFolderAccess()
                } else {
                    controller.videoIndex.rescanAll()
                }
            }
            .menuStyle(.borderedButton)
            .tint((controller.indexedVideoCount > 0 || !controller.dbNeedsAuthorization) ? .secondary : .orange)

            Spacer()

            // Scratch Cache Strategy Menu (ProRes 4GB LRU vs Direct MP4 + RAM)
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
                Label(controller.scratchCacheMode.shortLabel, systemImage: controller.scratchCacheMode == .proResLRU ? "bolt.fill" : "memorychip")
                    .font(.caption2.weight(.medium))
            }
            .menuStyle(.borderedButton)
            .help("Choose ProRes 422 Proxy (4GB auto-cleaned) or Direct H.264/HEVC + RAM cache")

            // Soundcheck Telemetry HUD Toggle (⇧⌘H)
            Button {
                controller.showTelemetryHUD.toggle()
                if controller.showTelemetryHUD {
                    controller.telemetryCacheMB = ProResTranscoder.currentCacheSizeMB()
                }
            } label: {
                Label("HUD", systemImage: "gauge.with.dots.needle.67percent")
                    .font(.caption2.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(controller.showTelemetryHUD ? .green.opacity(0.75) : Color.white.opacity(0.14))
            .help("Toggle live Soundcheck Telemetry HUD: FPS, MIDI Sync Drift, ProRes Cache & Projector Status (⇧⌘H)")

            // Graphics Overlays Drawer Button (Logo, Text/Ticker, Now Playing, Border Fill, Presets)
            Button {
                controller.showMainGraphicsOverlayPanel.toggle()
            } label: {
                Label("Overlays", systemImage: "photo.on.rectangle.angled")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderedProminent)
            .tint((controller.overlayConfig.logoEnabled || controller.overlayConfig.textEnabled || controller.showMainGraphicsOverlayPanel) ? .teal : Color.white.opacity(0.14))
            .help("Logo, Text/Ticker, Auto Now Playing, Border Fill & Presets (⌘5)")

            // MIDI Learn / Passthrough Drawer Button
            Button {
                controller.showMainMIDIPanel.toggle()
            } label: {
                Label(controller.midiLearningAction != nil ? "MIDI Learn…" : "MIDI Map", systemImage: "pianokeys")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderedProminent)
            .tint(controller.midiLearningAction != nil ? .orange : (controller.showMainMIDIPanel ? .indigo : Color.white.opacity(0.14)))
            .help("Configure MIDI Learn & hardware controller passthrough for overlay controls")

            // Floating Mini-Overlay (sits on top of Fullscreen Mixxx without stealing focus)
            Menu {
                Button("Toggle Floating Mini-Overlay  ⇧⌘P") {
                    controller.toggleFloatingOverlay()
                }
                Button("Float Mini-Overlay & Hide Full Window") {
                    controller.enterCompactOverlayMode()
                }
                Divider()
                Toggle("Pin Main Window Always On Top", isOn: $controller.isMainWindowPinned)
            } label: {
                Label(
                    controller.isFloatingOverlayVisible ? "Overlay On" : "Float Overlay",
                    systemImage: (controller.isFloatingOverlayVisible || controller.isMainWindowPinned) ? "pin.fill" : "pip.enter"
                )
                .font(.caption.weight(.medium))
            } primaryAction: {
                controller.toggleFloatingOverlay()
            }
            .menuStyle(.borderedButton)
            .tint((controller.isFloatingOverlayVisible || controller.isMainWindowPinned) ? .purple : .secondary)

            // Master Blackout Panic Button (smooth 0.45s fade to/from black)
            Button {
                controller.isBlackoutActive.toggle()
            } label: {
                Label(controller.isBlackoutActive ? "BLACKOUT" : "Blackout", systemImage: controller.isBlackoutActive ? "moon.fill" : "moon")
                    .font(.caption.weight(.bold))
            }
            .buttonStyle(.borderedProminent)
            .tint(controller.isBlackoutActive ? .red : Color.white.opacity(0.14))
            .help("Smoothly fade entire audience output to/from black (⌘B)")

            // Output Window + External Monitor Picker
            Button {
                controller.openOutputWindow()
            } label: {
                Label("Output", systemImage: "rectangle.on.rectangle")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)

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
                Label(controller.isOutputFullscreen ? "Exit Fullscreen" : "Fullscreen ⌘F", systemImage: controller.isOutputFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.caption.weight(.semibold))
            } primaryAction: {
                controller.toggleOutputFullscreen()
            }
            .menuStyle(.borderedButton)
            .tint(.blue)
        }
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
            return "Indexing videos…"
        }
        if controller.indexedVideoCount > 0 && !controller.dbNeedsAuthorization {
            return "Auto-Load: \(controller.indexedVideoCount) videos + DB"
        }
        if controller.indexedVideoCount > 0 {
            return "Auto-Load: \(controller.indexedVideoCount) videos"
        }
        if controller.dbNeedsAuthorization {
            return "Set Video Folder / DB Access"
        }
        return controller.dbStatusText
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
                accent: .cyan,
                metadata: controller.deck1Meta,
                syncState: controller.uiSnapshot.deck1,
                isDropTargeted: $controller.deck1DropTargeted,
                onDropURL: { url in controller.loadVideo(url: url, onDeck: 1) },
                onPickFile: { controller.openFilePicker(forDeck: 1) },
                onScrub: { pos in controller.manualScrub(deck: 1, normalized01: pos) },
                onTogglePlay: { controller.manualTogglePlay(deck: 1) },
                onVolumeChange: { v in controller.manualSetVolume(deck: 1, volume: v) }
            )

            DeckStripView(
                deckNumber: 2,
                accent: .orange,
                metadata: controller.deck2Meta,
                syncState: controller.uiSnapshot.deck2,
                isDropTargeted: $controller.deck2DropTargeted,
                onDropURL: { url in controller.loadVideo(url: url, onDeck: 2) },
                onPickFile: { controller.openFilePicker(forDeck: 2) },
                onScrub: { pos in controller.manualScrub(deck: 2, normalized01: pos) },
                onTogglePlay: { controller.manualTogglePlay(deck: 2) },
                onVolumeChange: { v in controller.manualSetVolume(deck: 2, volume: v) }
            )
        }
    }

    // MARK: Master Crossfader, Transitions & FX Bar

    private var crossfaderBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                // Prev / Grouped 25-transition picker / Next
                HStack(spacing: 3) {
                    Button {
                        controller.cycleTransition(step: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption2.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Previous Transition (⌘[)")

                    TransitionPickerMenu(controller: controller, compact: false)

                    Button {
                        controller.cycleTransition(step: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Next Transition (⌘])")
                }

                if controller.selectedTransition == .random {
                    Button {
                        controller.rollRandomTransition()
                    } label: {
                        Label("Roll", systemImage: "dice.fill")
                            .font(.caption2.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                // Transition Parameter slider
                HStack(spacing: 6) {
                    Text(controller.activeTransition.paramLabel)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 52, alignment: .trailing)
                    Slider(
                        value: Binding(
                            get: { Double(controller.transitionParam) },
                            set: { controller.transitionParam = Float($0) }
                        ),
                        in: 0.0...1.0
                    )
                    .frame(width: 100)
                    .tint(.purple)
                }

                Spacer()

                // Prominent 1-Click Channel Mixer Faders -> Video Link Toggle
                Button {
                    controller.respectChannelVolumes.toggle()
                } label: {
                    Label(
                        controller.respectChannelVolumes ? "Channel Faders: Linked" : "Channel Faders: Off",
                        systemImage: controller.respectChannelVolumes ? "slider.vertical.3" : "link.badge.plus"
                    )
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.respectChannelVolumes ? .green.opacity(0.8) : Color.white.opacity(0.14))
                .controlSize(.small)
                .help("Link Mixxx Deck 1 & Deck 2 volume faders to video fade & upfader transitions (⌘L)")

                Text(String(format: "XF: %+.2f", controller.uiSnapshot.crossfader))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .trailing)
            }

            // Dedicated Video FX Row (Per-Deck D1/D2 or Linked + 11 FX + Wet + Param + Filter & EQ Reactivity)
            HStack(spacing: 8) {
                // Per-Deck FX Scope: Link (Both) / D1 / D2
                HStack(spacing: 2) {
                    Button("Link") {
                        controller.linkDeckFX = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(controller.linkDeckFX ? .purple : Color.white.opacity(0.12))
                    .controlSize(.small)

                    Button("D1") {
                        controller.linkDeckFX = false
                        controller.selectedFXEditDeck = 1
                    }
                    .buttonStyle(.borderedProminent)
                    .tint((!controller.linkDeckFX && controller.selectedFXEditDeck == 1) ? .cyan : Color.white.opacity(0.12))
                    .controlSize(.small)

                    Button("D2") {
                        controller.linkDeckFX = false
                        controller.selectedFXEditDeck = 2
                    }
                    .buttonStyle(.borderedProminent)
                    .tint((!controller.linkDeckFX && controller.selectedFXEditDeck == 2) ? .orange : Color.white.opacity(0.12))
                    .controlSize(.small)
                }
                .help("Apply one linked FX to both decks, or run independent FX on Deck 1 and Deck 2")

                HStack(spacing: 3) {
                    Button {
                        controller.cycleFX(step: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption2.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Picker("FX", selection: Binding(
                        get: { controller.activeEditFXMode },
                        set: { controller.activeEditFXMode = $0 }
                    )) {
                        ForEach(VideoFXMode.allCases) { fx in
                            Text("FX: \(fx.label)").tag(fx)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(width: 138)

                    Button {
                        controller.cycleFX(step: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button {
                    controller.toggleFXEnabled()
                } label: {
                    Text(controller.activeEditFXMode == .off ? "FX Off" : "FX On")
                        .font(.caption2.weight(.bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.activeEditFXMode == .off ? Color.white.opacity(0.14) : (controller.isEditingDeck2FX ? .orange : .cyan))
                .controlSize(.small)

                // FX Amount (Wet) Slider
                HStack(spacing: 5) {
                    Text("Wet \(Int(controller.activeEditFXAmount * 100))%")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(controller.isEditingDeck2FX ? .orange : .cyan)
                        .frame(width: 54, alignment: .trailing)
                    Slider(
                        value: Binding(
                            get: { Double(controller.activeEditFXAmount) },
                            set: { controller.activeEditFXAmount = Float($0) }
                        ),
                        in: 0.0...1.0
                    )
                    .frame(width: 94)
                    .tint(controller.isEditingDeck2FX ? .orange : .cyan)
                }

                // FX Secondary Param Slider
                HStack(spacing: 5) {
                    Text(controller.activeEditFXMode.paramLabel)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 52, alignment: .trailing)
                    Slider(
                        value: Binding(
                            get: { Double(controller.activeEditFXParam) },
                            set: { controller.activeEditFXParam = Float($0) }
                        ),
                        in: 0.0...1.0
                    )
                    .frame(width: 94)
                    .tint(controller.isEditingDeck2FX ? .orange : .cyan)
                }

                Spacer()

                Button {
                    controller.eqReactiveEnabled.toggle()
                } label: {
                    Label(
                        controller.eqReactiveEnabled ? "EQ → Video: ON" : "EQ → Video: OFF",
                        systemImage: "slider.horizontal.below.square.filled.and.square"
                    )
                    .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.eqReactiveEnabled ? .pink : Color.white.opacity(0.14))
                .controlSize(.small)
                .help("Drive Bass punch zoom, Mid saturation, and High contrast directly from Mixxx's 3-band EQ knobs")

                Button {
                    controller.linkFilterToFX.toggle()
                } label: {
                    Label(
                        controller.linkFilterToFX ? "Filter → FX: ON" : "Filter → FX: OFF",
                        systemImage: "dial.medium.fill"
                    )
                    .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.linkFilterToFX ? .teal : Color.white.opacity(0.14))
                .controlSize(.small)
                .help("When ON, Mixxx QuickEffect Filter knobs dynamically drive FX Wet intensity")
            }

            HStack(spacing: 12) {
                Text("DECK 1")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.cyan)

                Slider(
                    value: Binding(
                        get: { Double(controller.uiSnapshot.crossfader) },
                        set: { controller.manualSetCrossfader(Float($0)) }
                    ),
                    in: -1.0...1.0
                )
                .tint(.purple)

                Text("DECK 2")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .background(WindowAccessor { win in
            controller.registerMainWindow(win)
        })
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
            Label(buttonLabel, systemImage: controller.selectedTransition == .random ? "dice.fill" : "sparkles.rectangle.stack")
                .font(compact ? .caption2.weight(.medium) : .caption.weight(.medium))
                .lineLimit(1)
        }
        .menuStyle(.borderedButton)
        .controlSize(compact ? .mini : .regular)
        .frame(minWidth: compact ? 118 : 170, maxWidth: compact ? 150 : 220)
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
    @Binding var isDropTargeted: Bool
    let onDropURL: (URL) -> Void
    let onPickFile: () -> Void
    let onScrub: (Double) -> Void
    let onTogglePlay: () -> Void
    let onVolumeChange: (Float) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onTogglePlay) {
                    Image(systemName: syncState.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderedProminent)
                .tint(syncState.isPlaying ? accent : Color.white.opacity(0.18))

                VStack(alignment: .leading, spacing: 2) {
                    Text(metadata.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(.white)
                    HStack(spacing: 8) {
                        Text("\(formatTime(metadata.currentSeconds)) / \(formatTime(metadata.durationSeconds))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text("RAM: \(metadata.cachedFrameCount)f")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                        if !metadata.frameDimensions.isEmpty {
                            Text(metadata.frameDimensions)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.green.opacity(0.85))
                        }
                    }
                }

                Spacer()

                cacheBadge

                Button("Load…", action: onPickFile)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            // Interactive scrub bar (mirrors 14-bit Mixxx playposition; also draggable standalone)
            Slider(
                value: Binding(
                    get: { syncState.normalizedPosition },
                    set: { onScrub($0) }
                ),
                in: 0.0...1.0
            )
            .tint(accent)

            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { Double(syncState.volume) },
                        set: { onVolumeChange(Float($0)) }
                    ),
                    in: 0.0...1.0
                )
                .frame(width: 90)
                .tint(accent.opacity(0.75))

                Spacer()

                Text(String(format: "Rate %.2fx", syncState.rateRatio))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)

                Text(String(format: "Filter %.0f%%", (syncState.filterKnob - 0.5) * 200.0))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            if let note = metadata.statusNote, !note.isEmpty {
                Text(note)
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isDropTargeted ? accent.opacity(0.16) : Color.white.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isDropTargeted ? accent : Color.white.opacity(0.10), lineWidth: isDropTargeted ? 2 : 1)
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
