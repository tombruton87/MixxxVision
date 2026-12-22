import AppKit
import SwiftUI

public enum OverlayDrawerMode: Equatable, Sendable {
    case none
    case transitions
    case fx
    case graphics
    case midi
}

/// Always-On-Top Floating Mini-Overlay (`NSPanel`).
/// Configured with `.nonactivatingPanel`, `hidesOnDeactivate = false`, and
/// `[.canJoinAllSpaces, .fullScreenAuxiliary]` so it floats smoothly right on top
/// of native macOS Fullscreen Mixxx without stealing keyboard focus from Mixxx.
///
/// Uses in-panel drawers instead of macOS `NSMenu` dropdowns so Transition, FX,
/// and MIDI Learn controls work 100% reliably over Fullscreen Mixxx Spaces.
@MainActor
public final class FloatingOverlayController: NSWindowController {
    public var onVisibilityChanged: ((Bool) -> Void)?
    private var baseHeightBeforeDrawer: CGFloat?

    public var isOverlayVisible: Bool {
        window?.isVisible ?? false
    }

    public init(controller: AppController) {
        let initialRect = NSRect(x: 40, y: 40, width: 680, height: 196)
        let panel = FloatingHUDPanel(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "MixxxVision Overlay"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        // CRITICAL: Keep false so macOS doesn't hijack clicks on SwiftUI controls/sliders as window drags!
        // The transparent 22px top titlebar strip remains natively draggable.
        panel.isMovableByWindowBackground = false
        panel.backgroundColor = NSColor(calibratedRed: 0.043, green: 0.047, blue: 0.067, alpha: 0.96)
        panel.isOpaque = false
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.floatingWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.minSize = NSSize(width: 520, height: 158)
        panel.maxSize = NSSize(width: 1320, height: 720)
        panel.isReleasedWhenClosed = false

        if let mainFrame = NSScreen.main?.visibleFrame {
            let x = mainFrame.maxX - initialRect.width - 24
            let y = mainFrame.maxY - initialRect.height - 24
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }

        let hostingView = FirstMouseHostingView(rootView: FloatingOverlayView(controller: controller))
        panel.contentView = hostingView

        super.init(window: panel)

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onVisibilityChanged?(false)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func showOverlay() {
        guard let panel = window else { return }
        panel.orderFrontRegardless()
        onVisibilityChanged?(true)
    }

    public func hideOverlay() {
        window?.orderOut(nil)
        onVisibilityChanged?(false)
    }

    public func toggleOverlay() {
        if isOverlayVisible {
            hideOverlay()
        } else {
            showOverlay()
        }
    }

    public enum VideoScratchDockTarget {
        case centerStrip
        case topBay
    }

    /// Snaps and sizes the Floating Mini-Overlay directly into the `Video Scratch` skin's Video Dock slot.
    public func snapToVideoScratchDock(_ target: VideoScratchDockTarget) {
        guard let panel = window, let screen = panel.screen ?? NSScreen.main else { return }
        let full = screen.frame
        let targetWidth: CGFloat
        let targetHeight: CGFloat
        let x: CGFloat
        let y: CGFloat

        switch target {
        case .centerStrip:
            // Matches Center Video Dock Strip (below 34px top bar + ~268px top decks row)
            targetWidth = min(920, max(696, full.width * 0.56))
            targetHeight = 196
            x = full.midX - targetWidth * 0.5
            y = full.maxY - 34 - 268 - targetHeight - 8
        case .topBay:
            // Matches Top-Center Video Bay (directly under 34px top bar, centered between vertical waveforms)
            targetWidth = min(720, max(560, full.width * 0.44))
            targetHeight = 214
            x = full.midX - targetWidth * 0.5
            y = full.maxY - 34 - targetHeight - 10
        }

        baseHeightBeforeDrawer = nil
        panel.setFrame(NSRect(x: round(x), y: round(y), width: round(targetWidth), height: round(targetHeight)), display: true, animate: true)
        showOverlay()
    }

    /// Smoothly expands or restores the floating panel downward when opening in-panel drawers.
    public func adjustHeightForDrawer(_ drawer: OverlayDrawerMode) {
        guard let panel = window else { return }
        let extraHeight: CGFloat
        switch drawer {
        case .none: extraHeight = 0
        case .fx: extraHeight = 166
        case .transitions: extraHeight = 206
        case .graphics: extraHeight = 410
        case .midi: extraHeight = 230
        }

        var frame = panel.frame
        if extraHeight > 0 {
            if baseHeightBeforeDrawer == nil {
                baseHeightBeforeDrawer = frame.height
            }
            let targetHeight = (baseHeightBeforeDrawer ?? frame.height) + extraHeight
            let delta = targetHeight - frame.height
            frame.origin.y -= delta
            frame.size.height = targetHeight
        } else if let savedBase = baseHeightBeforeDrawer {
            let delta = savedBase - frame.height
            frame.origin.y -= delta
            frame.size.height = savedBase
            baseHeightBeforeDrawer = nil
        }
        panel.setFrame(frame, display: true, animate: false)
    }
}

private final class FloatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Ensures every button, slider, and split-divider inside the Floating Mini-Overlay
/// responds immediately on the very first click over Fullscreen Mixxx without hijacking clicks as drags.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

/// Compact floating HUD content showing resizable Deck 1 | Master | Deck 2 previews +
/// fullscreen-safe in-panel Transition, FX, and MIDI Learn drawers.
private struct FloatingOverlayView: View {
    @ObservedObject var controller: AppController

    private var transitionButtonLabel: String {
        if controller.selectedTransition == .random {
            return "Rnd: \(controller.activeTransition.label)"
        }
        return controller.activeTransition.label
    }

    var body: some View {
        VStack(spacing: 6) {
            // Resizable 3-monitor row
            ResizableMonitorsRow(
                controller: controller,
                leftFraction: $controller.overlayLeftDeckFraction,
                rightFraction: $controller.overlayRightDeckFraction,
                compact: true
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Ultra-compact fullscreen-safe control bar (zero NSMenu popups!)
            HStack(spacing: 5) {
                Circle()
                    .fill(controller.midiActivePulse ? DJTheme.emerald : (controller.connectedMIDINames.isEmpty ? DJTheme.liveRed : DJTheme.deck2Orange))
                    .frame(width: 7, height: 7)
                    .shadow(color: controller.midiActivePulse ? DJTheme.emerald.opacity(0.8) : .clear, radius: 4)

                // Transition Prev / Drawer Toggle / Next
                HStack(spacing: 2) {
                    DJStepperButton(systemImage: "chevron.left", compact: true) {
                        controller.cycleTransition(step: -1)
                    }

                    DJPillButton(
                        transitionButtonLabel,
                        systemImage: controller.selectedTransition == .random ? "dice.fill" : "sparkles.rectangle.stack",
                        isActive: controller.overlayDrawer == .transitions,
                        activeColor: DJTheme.masterPurple,
                        compact: true
                    ) {
                        controller.toggleOverlayDrawer(.transitions)
                    }

                    DJStepperButton(systemImage: "chevron.right", compact: true) {
                        controller.cycleTransition(step: 1)
                    }
                }

                // Transition Param Mini Hardware Slider
                DJCompactSlider(
                    value: Binding(
                        get: { Double(controller.transitionParam) },
                        set: { controller.transitionParam = Float($0) }
                    ),
                    in: 0.0...1.0,
                    accent: DJTheme.masterPurple,
                    height: 12
                )
                .frame(width: 48)
                .help("Transition \(controller.activeTransition.paramLabel)")

                // FX Prev / Drawer Toggle / Next
                HStack(spacing: 2) {
                    DJStepperButton(systemImage: "chevron.left", compact: true) {
                        controller.cycleFX(step: -1)
                    }

                    let prefix = controller.linkDeckFX ? "FX" : (controller.selectedFXEditDeck == 2 ? "D2" : "D1")
                    DJPillButton(
                        "\(prefix): \(controller.activeEditFXMode.label)",
                        isActive: controller.fxMode != .off || controller.deck2FXMode != .off || controller.overlayDrawer == .fx,
                        activeColor: controller.isEditingDeck2FX ? DJTheme.deck2Orange : DJTheme.deck1Cyan,
                        compact: true
                    ) {
                        controller.toggleOverlayDrawer(.fx)
                    }

                    DJStepperButton(systemImage: "chevron.right", compact: true) {
                        controller.cycleFX(step: 1)
                    }
                }

                // 1-Click Channel Mixer Faders -> Video Link Toggle
                DJPillButton(
                    controller.respectChannelVolumes ? "Faders" : "XF",
                    systemImage: controller.respectChannelVolumes ? "slider.vertical.3" : "link.badge.plus",
                    isActive: controller.respectChannelVolumes,
                    activeColor: DJTheme.emerald,
                    compact: true
                ) {
                    controller.respectChannelVolumes.toggle()
                }
                .help("Toggle Channel Volume Fader linking to Video (⌘L)")

                // Graphics Overlay Drawer Button
                DJPillButton(
                    "GFX",
                    systemImage: "photo.on.rectangle.angled",
                    isActive: controller.overlayConfig.logoEnabled || controller.overlayConfig.textEnabled || controller.activeVJLoopPadIndex != nil || controller.overlayDrawer == .graphics,
                    activeColor: DJTheme.teal,
                    compact: true
                ) {
                    controller.toggleOverlayDrawer(.graphics)
                }
                .help("Logo, Slideshow, Text/Ticker, Ambient VJ Loops, Camera & Presets (⌘5)")

                // MIDI Learn Drawer Button
                DJPillButton(
                    controller.midiLearningAction != nil ? "Learn…" : "MIDI",
                    systemImage: "pianokeys",
                    isActive: controller.midiLearningAction != nil || controller.overlayDrawer == .midi,
                    activeColor: controller.midiLearningAction != nil ? DJTheme.deck2Orange : DJTheme.masterPurple,
                    compact: true
                ) {
                    controller.toggleOverlayDrawer(.midi)
                }
                .help("MIDI Learn & Controller Passthrough (works over Fullscreen Mixxx)")

                Spacer(minLength: 2)

                // 1-Click Auto Video Crossfade
                DJPillButton(
                    "",
                    systemImage: "arrow.left.arrow.right",
                    isActive: controller.isAutoCrossfading,
                    activeColor: DJTheme.masterPurple,
                    compact: true
                ) {
                    controller.triggerAutoCrossfade()
                }
                .help("1-Click Smooth Auto Video Crossfade (⇧⌘X)")

                // Record 1080p Video Mix
                DJPillButton(
                    "",
                    systemImage: controller.isRecordingMix ? "stop.circle.fill" : "record.circle",
                    isActive: controller.isRecordingMix,
                    activeColor: DJTheme.liveRed,
                    compact: true
                ) {
                    controller.toggleRecordMix()
                }
                .help("Record 1080p 60fps Master Video Mix to ~/Movies (⇧⌘R)")

                // Master Blackout Panic Toggle (Cmd+B)
                DJPillButton(
                    "",
                    systemImage: controller.isBlackoutActive ? "moon.fill" : "moon",
                    isActive: controller.isBlackoutActive,
                    activeColor: DJTheme.liveRed,
                    compact: true
                ) {
                    controller.isBlackoutActive.toggle()
                }
                .help("Smooth Master Blackout Fade (⌘B)")

                // 1-Click Snap into Video Scratch Skin Dock (cycles Center Strip <-> Top Bay)
                DJPillButton(
                    controller.lastDockTargetIsTopBay ? "Dock: Top" : "Dock: Strip",
                    systemImage: "rectangle.inset.filled",
                    isActive: false,
                    activeColor: DJTheme.masterPurple,
                    compact: true
                ) {
                    controller.toggleSnapOverlayToVideoScratchDock()
                }
                .help("Snap Floating Overlay directly into the Video Scratch skin's Video Dock (toggles Center Strip / Top Bay)")

                // External Output Fullscreen Toggle
                DJPillButton(
                    "",
                    systemImage: controller.isOutputFullscreen ? "arrow.down.right.and.arrow.up.left" : "tv",
                    isActive: true,
                    activeColor: controller.isOutputFullscreen ? DJTheme.emerald : DJTheme.deck1Cyan,
                    compact: true
                ) {
                    controller.toggleOutputFullscreen()
                }
                .help("Toggle External Program Output Fullscreen (⌘F)")

                // Bring back full MixxxVision Control Window
                DJPillButton("", systemImage: "macwindow", isActive: false, compact: true) {
                    controller.bringMainWindowForward()
                }
                .help("Show full MixxxVision Control Window")
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .djRackSurface(cornerRadius: 8)

            // Fullscreen-Safe In-Panel Drawers
            if controller.overlayDrawer == .fx {
                fxDrawerView
            } else if controller.overlayDrawer == .transitions {
                transitionsDrawerView
            } else if controller.overlayDrawer == .graphics {
                GraphicsOverlayDrawerView(controller: controller, compact: true) {
                    controller.setOverlayDrawer(.none)
                }
            } else if controller.overlayDrawer == .midi {
                MIDILearnDrawerView(controller: controller, compact: true) {
                    controller.setOverlayDrawer(.none)
                }
            }
        }
        .padding(.top, 22)
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .background(DJTheme.chassisBg.opacity(0.97))
        .preferredColorScheme(.dark)
    }

    private var fxDrawerView: some View {
        let fxAccent = controller.isEditingDeck2FX ? DJTheme.deck2Orange : DJTheme.deck1Cyan
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                // Per-Deck FX Scope: LINK / D1 / D2
                HStack(spacing: 2) {
                    DJPillButton("LINK", isActive: controller.linkDeckFX, activeColor: DJTheme.masterPurple, compact: true) {
                        controller.linkDeckFX = true
                    }
                    DJPillButton("D1", isActive: !controller.linkDeckFX && controller.selectedFXEditDeck == 1, activeColor: DJTheme.deck1Cyan, compact: true) {
                        controller.linkDeckFX = false
                        controller.selectedFXEditDeck = 1
                    }
                    DJPillButton("D2", isActive: !controller.linkDeckFX && controller.selectedFXEditDeck == 2, activeColor: DJTheme.deck2Orange, compact: true) {
                        controller.linkDeckFX = false
                        controller.selectedFXEditDeck = 2
                    }
                }

                // FX Amount (Wet)
                HStack(spacing: 4) {
                    Text("Wet \(Int(controller.activeEditFXAmount * 100))%")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(fxAccent)
                        .frame(width: 50, alignment: .leading)
                    DJCompactSlider(
                        value: Binding(
                            get: { Double(controller.activeEditFXAmount) },
                            set: { controller.activeEditFXAmount = Float($0) }
                        ),
                        in: 0.0...1.0,
                        accent: fxAccent,
                        height: 12
                    )
                    .frame(width: 78)
                }

                // FX Param
                HStack(spacing: 4) {
                    Text("\(controller.activeEditFXMode.paramLabel) \(Int(controller.activeEditFXParam * 100))%")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 62, alignment: .leading)
                    DJCompactSlider(
                        value: Binding(
                            get: { Double(controller.activeEditFXParam) },
                            set: { controller.activeEditFXParam = Float($0) }
                        ),
                        in: 0.0...1.0,
                        accent: fxAccent,
                        height: 12
                    )
                    .frame(width: 78)
                }

                DJPillButton("EQ", isActive: controller.eqReactiveEnabled, activeColor: DJTheme.pink, compact: true) {
                    controller.eqReactiveEnabled.toggle()
                }

                DJPillButton("Filter", isActive: controller.linkFilterToFX, activeColor: DJTheme.teal, compact: true) {
                    controller.linkFilterToFX.toggle()
                }

                Spacer()

                Button {
                    controller.setOverlayDrawer(.none)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            let columns = [GridItem(.adaptive(minimum: 84), spacing: 5)]
            LazyVGrid(columns: columns, spacing: 5) {
                ForEach(VideoFXMode.allCases) { fx in
                    Button {
                        controller.activeEditFXMode = fx
                    } label: {
                        Text(fx.label)
                            .font(.system(size: 10, weight: controller.activeEditFXMode == fx ? .bold : .medium))
                            .foregroundStyle(controller.activeEditFXMode == fx ? .white : .white.opacity(0.78))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(controller.activeEditFXMode == fx ? fxAccent.opacity(0.75) : Color.white.opacity(0.06))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .stroke(controller.activeEditFXMode == fx ? fxAccent : Color.white.opacity(0.09), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(8)
        .djRackSurface(cornerRadius: 8)
    }

    private var transitionsDrawerView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button {
                    controller.selectedTransition = .random
                    controller.setOverlayDrawer(.none)
                } label: {
                    Label("Random (Auto on Load)", systemImage: "dice.fill")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.selectedTransition == .random ? .purple : Color.white.opacity(0.14))
                .controlSize(.mini)

                if controller.selectedTransition == .random {
                    Button("Roll Now") {
                        controller.rollRandomTransition()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Spacer()

                Text("\(controller.activeTransition.paramLabel): \(Int(controller.transitionParam * 100))%")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)

                Button {
                    controller.setOverlayDrawer(.none)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            ScrollView(.vertical, showsIndicators: true) {
                let columns = [GridItem(.adaptive(minimum: 98), spacing: 5)]
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(["Blends", "Wipes & Slides", "3D & Club FX"], id: \.self) { category in
                        Text(category.uppercased())
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: columns, spacing: 5) {
                            ForEach(TransitionType.concreteCases.filter { $0.category == category }) { t in
                                let isSelected = (controller.selectedTransition == t) || (controller.selectedTransition == .random && controller.activeTransition == t)
                                Button {
                                    controller.selectedTransition = t
                                    controller.setOverlayDrawer(.none)
                                } label: {
                                    Text(t.label)
                                        .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(isSelected ? .purple : Color.white.opacity(0.12))
                                .controlSize(.mini)
                            }
                        }
                    }
                }
            }
            .frame(height: 158)
        }
        .padding(8)
        .djRackSurface(cornerRadius: 8)
    }
}

/// Reusable MIDI Learn & Passthrough drawer used in both the Floating Overlay and Main Control Window.
public struct MIDILearnDrawerView: View {
    @ObservedObject public var controller: AppController
    public let compact: Bool
    public let onClose: () -> Void

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Label("MIDI Learn & Passthrough", systemImage: "pianokeys")
                    .font(.system(size: compact ? 10 : 12, weight: .bold))
                    .foregroundStyle(.white)

                Toggle("Hardware MIDI", isOn: $controller.listenToHardwareMIDI)
                    .toggleStyle(.checkbox)
                    .font(.system(size: compact ? 9 : 11))
                    .help("Listen to all connected hardware MIDI controllers alongside IAC Driver")

                Toggle("IAC Ch 5 Passthru", isOn: $controller.enableCh5Passthrough)
                    .toggleStyle(.checkbox)
                    .font(.system(size: compact ? 9 : 11))
                    .help("Accept Channel 5 CC 20–31 passthrough commands from Mixxx")

                Spacer()

                Text(controller.midiLastEventText)
                    .font(.system(size: compact ? 9 : 10, design: .monospaced))
                    .foregroundStyle(.cyan)
                    .lineLimit(1)

                Button("Clear All") {
                    controller.midiMapper.clearAllBindings()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            if !controller.hardwareMIDINames.isEmpty {
                Text("Hardware MIDI active: \(controller.hardwareMIDINames.joined(separator: ", "))")
                    .font(.system(size: 9))
                    .foregroundStyle(.green.opacity(0.9))
                    .lineLimit(1)
            }

            ScrollView(.vertical, showsIndicators: true) {
                let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
                LazyVGrid(columns: cols, spacing: 5) {
                    ForEach(MIDIControlAction.allCases) { action in
                        let isLearning = (controller.midiLearningAction == action)
                        let bound = controller.midiBindings[action]
                        HStack(spacing: 5) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(action.label)
                                    .font(.system(size: compact ? 10 : 11, weight: .medium))
                                    .lineLimit(1)
                                Text(bound?.displayText ?? "Default: Ch 5 CC \(action.defaultPassthroughCC)")
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(bound != nil ? .green : .secondary)
                            }
                            Spacer(minLength: 2)
                            Button {
                                controller.midiMapper.armLearn(for: action)
                            } label: {
                                Text(isLearning ? "Move…" : "Learn")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(isLearning ? .orange : Color.white.opacity(0.16))
                            .controlSize(.mini)

                            if bound != nil {
                                Button {
                                    controller.midiMapper.clearBinding(for: action)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 10))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(isLearning ? Color.orange.opacity(0.18) : Color.white.opacity(0.05))
                        )
                    }
                }
            }
            .frame(height: compact ? 168 : 196)
        }
        .padding(10)
        .djRackSurface(cornerRadius: 10)
    }
}
