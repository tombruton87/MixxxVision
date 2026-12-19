import AppKit
import MetalKit

/// Dedicated pure-video Output Window designed for external monitors, club projectors,
/// and OBS Window Capture. Supports zero-animation borderless fullscreen (`Cmd+F`)
/// so macOS Mission Control Spaces never interfere with live performance.
public final class OutputWindowController: NSWindowController {
    private let mtkView: MTKView
    private let renderer: MetalCompositorRenderer

    public private(set) var isBorderlessFullscreen = false
    private var savedWindowedFrame: NSRect = NSRect(x: 160, y: 160, width: 1280, height: 720)
    private var savedStyleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]

    public var onFullscreenChanged: ((Bool) -> Void)?

    public init(
        metalContext: SharedMetalContext,
        syncStore: LiveSyncStore,
        deck1: VideoDeckEngine,
        deck2: VideoDeckEngine
    ) {
        let initialRect = NSRect(x: 160, y: 160, width: 1280, height: 720)
        let window = OutputWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "MixxxVision — Program Output"
        window.backgroundColor = .black
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.managed, .fullScreenNone]

        let view = MTKView(frame: initialRect, device: metalContext.device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.framebufferOnly = true
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.preferredFramesPerSecond = 120 // Automatically matches 60Hz or 120Hz ProMotion displays
        view.autoresizingMask = [.width, .height]

        let renderer = MetalCompositorRenderer(
            context: metalContext,
            syncStore: syncStore,
            deck1: deck1,
            deck2: deck2,
            viewMode: .master,
            drivesDeckSync: false
        )
        view.delegate = renderer

        self.mtkView = view
        self.renderer = renderer

        window.contentView = view
        super.init(window: window)

        window.onToggleFullscreenKey = { [weak self] in
            self?.toggleBorderlessFullscreen()
        }
        window.onEscapeKey = { [weak self] in
            if self?.isBorderlessFullscreen == true {
                self?.exitBorderlessFullscreen()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func showOutputWindow() {
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
    }

    public func toggleBorderlessFullscreen(onScreen preferredScreen: NSScreen? = nil) {
        if isBorderlessFullscreen {
            exitBorderlessFullscreen()
        } else {
            enterBorderlessFullscreen(onScreen: preferredScreen)
        }
    }

    public func enterBorderlessFullscreen(onScreen preferredScreen: NSScreen? = nil) {
        guard let window else { return }
        if !window.isVisible {
            window.makeKeyAndOrderFront(nil)
        }

        let targetScreen = preferredScreen ?? window.screen ?? NSScreen.main
        guard let screen = targetScreen else { return }

        if !isBorderlessFullscreen {
            savedWindowedFrame = window.frame
            savedStyleMask = window.styleMask
        }

        isBorderlessFullscreen = true
        window.styleMask = [.borderless]
        // Sit above the menu bar and Dock on the target projector/display without switching Spaces
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 1)
        window.setFrame(screen.frame, display: true, animate: false)
        window.makeKeyAndOrderFront(nil)
        updatePreferredFPS(for: screen)
        onFullscreenChanged?(true)
    }

    public func exitBorderlessFullscreen() {
        guard let window, isBorderlessFullscreen else { return }
        isBorderlessFullscreen = false
        window.level = .normal
        window.styleMask = savedStyleMask
        window.title = "MixxxVision — Program Output"
        window.setFrame(savedWindowedFrame, display: true, animate: false)
        window.makeKeyAndOrderFront(nil)
        onFullscreenChanged?(false)
    }

    private func updatePreferredFPS(for screen: NSScreen) {
        let maxFPS = screen.maximumFramesPerSecond
        mtkView.preferredFramesPerSecond = max(60, min(120, maxFPS))
    }
}

/// Custom NSWindow subclass that accepts key focus even in borderless mode and handles `Cmd+F` / `Esc`.
private final class OutputWindow: NSWindow {
    var onToggleFullscreenKey: (() -> Void)?
    var onEscapeKey: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "f" {
            onToggleFullscreenKey?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onEscapeKey?()
            return
        }
        super.keyDown(with: event)
    }
}
