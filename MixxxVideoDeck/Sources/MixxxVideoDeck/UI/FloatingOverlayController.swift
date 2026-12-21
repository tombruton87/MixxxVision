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
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = NSColor(calibratedWhite: 0.07, alpha: 0.95)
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

        let hostingView = NSHostingView(rootView: FloatingOverlayView(controller: controller))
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
            HStack(spacing: 6) {
                Circle()
                    .fill(controller.midiActivePulse ? Color.green : (controller.connectedMIDINames.isEmpty ? Color.red : Color.orange))
                    .frame(width: 7, height: 7)

                // Transition Prev / Drawer Toggle / Next
                HStack(spacing: 2) {
                    Button {
                        controller.cycleTransition(step: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 15, height: 18)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button {
                        controller.toggleOverlayDrawer(.transitions)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: controller.selectedTransition == .random ? "dice.fill" : "sparkles.rectangle.stack")
                                .font(.system(size: 9))
                            Text(transitionButtonLabel)
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                            Image(systemName: controller.overlayDrawer == .transitions ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .frame(minWidth: 92, maxWidth: 124)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(controller.overlayDrawer == .transitions ? .purple : Color.white.opacity(0.16))
                    .controlSize(.mini)

                    Button {
                        controller.cycleTransition(step: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 15, height: 18)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                // Transition Param Mini Slider
                Slider(value: Binding(
                    get: { Double(controller.transitionParam) },
                    set: { controller.transitionParam = Float($0) }
                ), in: 0.0...1.0)
                .frame(width: 48)
                .controlSize(.mini)
                .tint(.purple)
                .help("Transition \(controller.activeTransition.paramLabel)")

                // FX Prev / Drawer Toggle / Next
                HStack(spacing: 2) {
                    Button {
                        controller.cycleFX(step: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 15, height: 18)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button {
                        controller.toggleOverlayDrawer(.fx)
                    } label: {
                        HStack(spacing: 3) {
                            let prefix = controller.linkDeckFX ? "FX" : (controller.selectedFXEditDeck == 2 ? "D2" : "D1")
                            Text("\(prefix): \(controller.activeEditFXMode.label)")
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                            Image(systemName: controller.overlayDrawer == .fx ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .frame(minWidth: 80, maxWidth: 112)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint((controller.fxMode != .off || controller.deck2FXMode != .off || controller.overlayDrawer == .fx) ? .cyan.opacity(0.75) : Color.white.opacity(0.16))
                    .controlSize(.mini)

                    Button {
                        controller.cycleFX(step: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 15, height: 18)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                // 1-Click Channel Mixer Faders -> Video Link Toggle
                Button {
                    controller.respectChannelVolumes.toggle()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: controller.respectChannelVolumes ? "slider.vertical.3" : "link.badge.plus")
                            .font(.system(size: 9))
                        Text(controller.respectChannelVolumes ? "Faders" : "XF")
                            .font(.system(size: 10, weight: .semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.respectChannelVolumes ? .green.opacity(0.75) : Color.white.opacity(0.14))
                .controlSize(.mini)
                .help("Toggle Channel Volume Fader linking to Video (⌘L)")

                // Graphics Overlay Drawer Button (Logo, Text/Ticker, Now Playing, Border Fill)
                Button {
                    controller.toggleOverlayDrawer(.graphics)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 9))
                        Text("GFX")
                            .font(.system(size: 10, weight: .semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint((controller.overlayConfig.logoEnabled || controller.overlayConfig.textEnabled || controller.overlayDrawer == .graphics) ? .teal : Color.white.opacity(0.14))
                .controlSize(.mini)
                .help("Logo, Text/Ticker, Auto Now Playing & Border Fill (⌘5)")

                // MIDI Learn / Passthrough Drawer Button
                Button {
                    controller.toggleOverlayDrawer(.midi)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "pianokeys")
                            .font(.system(size: 9))
                        Text(controller.midiLearningAction != nil ? "Learn…" : "MIDI")
                            .font(.system(size: 10, weight: .semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.midiLearningAction != nil ? .orange : (controller.overlayDrawer == .midi ? .indigo : Color.white.opacity(0.14)))
                .controlSize(.mini)
                .help("MIDI Learn & Controller Passthrough (works over Fullscreen Mixxx)")

                Spacer(minLength: 2)

                // Master Blackout Panic Toggle (Cmd+B)
                Button {
                    controller.isBlackoutActive.toggle()
                } label: {
                    Image(systemName: controller.isBlackoutActive ? "moon.fill" : "moon")
                        .font(.caption2.weight(.bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.isBlackoutActive ? .red : Color.white.opacity(0.14))
                .controlSize(.mini)
                .help("Smooth Master Blackout Fade (⌘B)")

                // External Output Fullscreen Toggle
                Button {
                    controller.toggleOutputFullscreen()
                } label: {
                    Image(systemName: controller.isOutputFullscreen ? "arrow.down.right.and.arrow.up.left" : "tv")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.isOutputFullscreen ? .green : .blue)
                .controlSize(.mini)
                .help("Toggle External Program Output Fullscreen (⌘F)")

                // Bring back full MixxxVision Control Window
                Button {
                    controller.bringMainWindowForward()
                } label: {
                    Image(systemName: "macwindow")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Show full MixxxVision Control Window")
            }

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
        .background(Color(nsColor: NSColor(calibratedWhite: 0.07, alpha: 0.95)))
        .preferredColorScheme(.dark)
    }

    private var fxDrawerView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                // Per-Deck FX Scope: Link / D1 / D2
                HStack(spacing: 2) {
                    Button("Link") { controller.linkDeckFX = true }
                        .buttonStyle(.borderedProminent)
                        .tint(controller.linkDeckFX ? .purple : Color.white.opacity(0.12))
                        .controlSize(.mini)
                    Button("D1") {
                        controller.linkDeckFX = false
                        controller.selectedFXEditDeck = 1
                    }
                    .buttonStyle(.borderedProminent)
                    .tint((!controller.linkDeckFX && controller.selectedFXEditDeck == 1) ? .cyan : Color.white.opacity(0.12))
                    .controlSize(.mini)
                    Button("D2") {
                        controller.linkDeckFX = false
                        controller.selectedFXEditDeck = 2
                    }
                    .buttonStyle(.borderedProminent)
                    .tint((!controller.linkDeckFX && controller.selectedFXEditDeck == 2) ? .orange : Color.white.opacity(0.12))
                    .controlSize(.mini)
                }

                // FX Amount (Wet)
                HStack(spacing: 4) {
                    Text("Wet \(Int(controller.activeEditFXAmount * 100))%")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(controller.isEditingDeck2FX ? .orange : .cyan)
                        .frame(width: 50, alignment: .leading)
                    Slider(value: Binding(
                        get: { Double(controller.activeEditFXAmount) },
                        set: { controller.activeEditFXAmount = Float($0) }
                    ), in: 0.0...1.0)
                    .frame(width: 78)
                    .controlSize(.mini)
                    .tint(controller.isEditingDeck2FX ? .orange : .cyan)
                }

                // FX Param
                HStack(spacing: 4) {
                    Text("\(controller.activeEditFXMode.paramLabel) \(Int(controller.activeEditFXParam * 100))%")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 62, alignment: .leading)
                    Slider(value: Binding(
                        get: { Double(controller.activeEditFXParam) },
                        set: { controller.activeEditFXParam = Float($0) }
                    ), in: 0.0...1.0)
                    .frame(width: 78)
                    .controlSize(.mini)
                    .tint(controller.isEditingDeck2FX ? .orange : .cyan)
                }

                // EQ -> Video Reactivity toggle
                Button {
                    controller.eqReactiveEnabled.toggle()
                } label: {
                    Text(controller.eqReactiveEnabled ? "EQ: ON" : "EQ: OFF")
                        .font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.eqReactiveEnabled ? .pink : Color.white.opacity(0.14))
                .controlSize(.mini)

                // Mixxx Filter Knob -> FX Link toggle
                Button {
                    controller.linkFilterToFX.toggle()
                } label: {
                    Text(controller.linkFilterToFX ? "Filter: ON" : "Filter: OFF")
                        .font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.linkFilterToFX ? .teal : Color.white.opacity(0.14))
                .controlSize(.mini)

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
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(controller.activeEditFXMode == fx ? (controller.isEditingDeck2FX ? .orange : .cyan) : Color.white.opacity(0.12))
                    .controlSize(.mini)
                }
            }
        }
        .padding(8)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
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
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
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
        .padding(8)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }
}
