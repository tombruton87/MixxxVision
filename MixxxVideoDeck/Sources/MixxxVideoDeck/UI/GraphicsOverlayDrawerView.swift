import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Reusable Graphics Overlay panel (Logo, Text/Ticker, Auto Now Playing,
/// Border Fill, and 1-Click Presets). Renders entirely inline with zero NSMenu popups so
/// it works seamlessly inside the Floating Overlay directly over Fullscreen Mixxx (`⌘5`).
public struct GraphicsOverlayDrawerView: View {
    @ObservedObject public var controller: AppController
    public let compact: Bool
    public let onClose: () -> Void

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Header + Presets + Border Fill
            HStack(spacing: 8) {
                Label("Overlays (⌘5)", systemImage: "photo.on.rectangle.angled")
                    .font(.system(size: compact ? 10 : 12, weight: .bold))
                    .foregroundStyle(.white)

                Button {
                    controller.overlayConfig.borderFillEnabled.toggle()
                } label: {
                    Label(
                        controller.overlayConfig.borderFillEnabled ? "Border Fill: ON" : "Border Fill: OFF",
                        systemImage: "rectangle.inset.filled"
                    )
                    .font(.system(size: compact ? 9 : 10, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.overlayConfig.borderFillEnabled ? .teal : Color.white.opacity(0.14))
                .controlSize(.mini)
                .help("Fill 4:3 / vertical video pillarboxes with a soft blurred background copy")

                Button {
                    controller.overlayConfig.autoNowPlaying.toggle()
                } label: {
                    Label(
                        controller.overlayConfig.autoNowPlaying ? "Auto Now Playing: ON" : "Auto Now Playing: OFF",
                        systemImage: "music.note.tv"
                    )
                    .font(.system(size: compact ? 9 : 10, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.overlayConfig.autoNowPlaying ? .purple : Color.white.opacity(0.14))
                .controlSize(.mini)

                Button("Show Now Playing") {
                    controller.triggerNowPlayingForActiveDeck()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Spacer()

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            // Presets Row
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("PRESETS:")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)

                    ForEach(controller.overlayPresets) { preset in
                        HStack(spacing: 2) {
                            Button(preset.name) {
                                controller.applyOverlayPreset(preset)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                            if controller.overlayPresets.count > 1 {
                                Button {
                                    controller.deleteOverlayPreset(preset)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 7, weight: .bold))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                            }
                        }
                    }

                    TextField("New preset…", text: $controller.newOverlayPresetName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 10))
                        .frame(width: 100)

                    Button("+ Save") {
                        controller.saveCurrentOverlayAsPreset()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .controlSize(.mini)
                }
            }

            // Two-Column Body: Logo Overlay | Text & Ticker Overlay
            HStack(alignment: .top, spacing: 10) {
                logoSection
                    .frame(maxWidth: .infinity)
                textSection
                    .frame(maxWidth: .infinity)
            }

            // Bottom Booth Strip: Live Camera / Crowd Cam | Audio Fallback Visualizer | A/V Sync Offset
            HStack(spacing: 10) {
                cameraSection
                    .frame(maxWidth: .infinity)
                boothToolsSection
                    .frame(maxWidth: .infinity)
            }

            // Ambient VJ Loop 4-Pad Bank (Audio Fallback or Master Override Mix)
            vjLoopSection
        }
        .padding(8)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Live Camera / Crowd Cam Controls

    private var cameraSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button {
                    controller.overlayConfig.cameraEnabled.toggle()
                } label: {
                    Label(
                        controller.overlayConfig.cameraEnabled ? "Camera: ON" : "Camera: OFF",
                        systemImage: "video.fill"
                    )
                    .font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.overlayConfig.cameraEnabled ? .red : Color.white.opacity(0.14))
                .controlSize(.mini)

                Button {
                    controller.overlayConfig.cameraFullScreen.toggle()
                } label: {
                    Text(controller.overlayConfig.cameraFullScreen ? "Full Screen" : "PiP Corner")
                        .font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.mini)

                Button {
                    controller.refreshCameras()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 9))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Refresh cameras & iPhone Continuity Camera")

                Spacer()
            }

            if !controller.cameraDevices.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(controller.cameraDevices) { dev in
                            let selected = (controller.overlayConfig.cameraDeviceID == dev.id) || (controller.overlayConfig.cameraDeviceID == nil && dev.id == controller.cameraDevices.first?.id)
                            Button(dev.name) {
                                controller.overlayConfig.cameraDeviceID = dev.id
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(selected ? .cyan : Color.white.opacity(0.12))
                            .controlSize(.mini)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                labeledSlider("Mix", value: Binding(
                    get: { Double(controller.overlayConfig.cameraOpacity) },
                    set: { controller.overlayConfig.cameraOpacity = Float($0) }
                ), range: 0...1)
                if !controller.overlayConfig.cameraFullScreen {
                    labeledSlider("Size", value: Binding(
                        get: { Double(controller.overlayConfig.cameraScale) },
                        set: { controller.overlayConfig.cameraScale = Float($0) }
                    ), range: 0.14...0.60)
                }
            }

            if let camErr = controller.cameraErrorText, !camErr.isEmpty {
                Text(camErr)
                    .font(.system(size: 9))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
        }
        .padding(7)
        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: Audio-Track Fallback Visualizer & Global A/V Sync Offset

    private var boothToolsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text("AUDIO FALLBACK:")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundStyle(.secondary)
                ForEach(FallbackVisualizerMode.allCases) { vis in
                    Button(vis == .off ? "Off" : vis.label) {
                        controller.fallbackVisualizer = vis
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(controller.fallbackVisualizer == vis ? .purple : Color.white.opacity(0.12))
                    .controlSize(.mini)
                }
            }

            HStack(spacing: 6) {
                Text(String(format: "A/V Sync: %+.0f ms", controller.avLatencyOffsetMs))
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(abs(controller.avLatencyOffsetMs) > 1 ? .cyan : .secondary)
                    .frame(width: 96, alignment: .leading)
                Slider(value: $controller.avLatencyOffsetMs, in: -250.0...250.0, step: 5.0)
                    .controlSize(.mini)
                    .tint(.cyan)
                Button("0ms") {
                    controller.avLatencyOffsetMs = 0.0
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Reset A/V lip-sync / projector latency offset to 0 ms")
            }
        }
        .padding(7)
        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: Logo / Image Overlay Controls

    private var logoSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    controller.overlayConfig.logoEnabled.toggle()
                } label: {
                    Label(
                        controller.overlayConfig.logoEnabled ? "Logo: ON" : "Logo: OFF",
                        systemImage: "photo"
                    )
                    .font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.overlayConfig.logoEnabled ? .cyan : Color.white.opacity(0.14))
                .controlSize(.mini)

                Button("Choose PNG…") {
                    controller.openLogoImagePicker()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button("Slideshow…") {
                    controller.openLogoSlideshowFolderPicker()
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.logoSlideshowCount > 0 ? .purple : Color.white.opacity(0.12))
                .controlSize(.mini)
                .help("Rotate a folder of sponsor/event PNG logos with smooth fades")

                Button {
                    controller.overlayConfig.logoBeatBounce.toggle()
                } label: {
                    Text("Beat Bounce")
                        .font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.overlayConfig.logoBeatBounce ? .orange.opacity(0.8) : Color.white.opacity(0.12))
                .controlSize(.mini)

                Spacer()
            }

            if controller.logoSlideshowCount > 0 {
                HStack(spacing: 6) {
                    Text("Rotate \(controller.logoSlideshowCount) logos / \(Int(controller.overlayConfig.logoSlideshowIntervalSec))s")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.purple)
                    Slider(
                        value: $controller.overlayConfig.logoSlideshowIntervalSec,
                        in: 3.0...60.0,
                        step: 1.0
                    )
                    .controlSize(.mini)
                    .tint(.purple)
                    Button {
                        controller.clearLogoSlideshow()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Stop logo slideshow folder rotation")
                }
            }

            // Drop target / active logo file pill + Channel selector
            HStack(spacing: 6) {
                Text(logoFileName)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(controller.overlayConfig.logoImagePath != nil ? .white : .secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                        guard let first = providers.first else { return false }
                        first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                            var raw: URL?
                            if let data = item as? Data {
                                raw = URL(dataRepresentation: data, relativeTo: nil)
                            } else if let url = item as? URL {
                                raw = url
                            } else if let nsurl = item as? NSURL {
                                raw = nsurl as URL
                            }
                            if let raw {
                                let realURL = ((raw as NSURL).filePathURL ?? raw).standardizedFileURL
                                DispatchQueue.main.async {
                                    controller.setLogoImage(url: realURL)
                                }
                            }
                        }
                        return true
                    }

                ForEach(OverlayChannel.allCases) { ch in
                    Button(ch.label) {
                        controller.overlayConfig.logoChannel = ch
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(controller.overlayConfig.logoChannel == ch ? .purple : Color.white.opacity(0.12))
                    .controlSize(.mini)
                }
            }

            // Sliders: Mix (Opacity), Scale, X, Y + 4 Corner Presets
            HStack(spacing: 8) {
                labeledSlider("Mix", value: Binding(
                    get: { Double(controller.overlayConfig.logoOpacity) },
                    set: { controller.overlayConfig.logoOpacity = Float($0) }
                ), range: 0...1)
                labeledSlider("Scale", value: Binding(
                    get: { Double(controller.overlayConfig.logoScale) },
                    set: { controller.overlayConfig.logoScale = Float($0) }
                ), range: 0.05...0.75)
            }

            HStack(spacing: 6) {
                labeledSlider("X", value: Binding(
                    get: { Double(controller.overlayConfig.logoPosX) },
                    set: { controller.overlayConfig.logoPosX = Float($0) }
                ), range: 0.05...0.95)
                labeledSlider("Y", value: Binding(
                    get: { Double(controller.overlayConfig.logoPosY) },
                    set: { controller.overlayConfig.logoPosY = Float($0) }
                ), range: 0.05...0.95)

                // Quick corner snap buttons
                HStack(spacing: 2) {
                    cornerBtn("TL", x: 0.12, y: 0.12)
                    cornerBtn("TR", x: 0.88, y: 0.12)
                    cornerBtn("BL", x: 0.12, y: 0.88)
                    cornerBtn("BR", x: 0.88, y: 0.88)
                }
            }
        }
        .padding(7)
        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: Text & Scrolling Ticker Controls

    private var textSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    controller.overlayConfig.textEnabled.toggle()
                } label: {
                    Label(
                        controller.overlayConfig.textEnabled ? "Text: ON" : "Text: OFF",
                        systemImage: "textformat"
                    )
                    .font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.overlayConfig.textEnabled ? .cyan : Color.white.opacity(0.14))
                .controlSize(.mini)

                Button {
                    controller.overlayConfig.textBackdrop.toggle()
                } label: {
                    Text(controller.overlayConfig.textBackdrop ? "Box: ON" : "Box: OFF")
                        .font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.overlayConfig.textBackdrop ? .indigo : Color.white.opacity(0.12))
                .controlSize(.mini)

                Spacer()

                // Color swatch pills
                HStack(spacing: 4) {
                    ForEach(OverlayTextColor.allCases) { c in
                        Button {
                            controller.overlayConfig.textColor = c
                        } label: {
                            Circle()
                                .fill(Color(nsColor: c.nsColor))
                                .frame(width: 12, height: 12)
                                .overlay(
                                    Circle().stroke(Color.white, lineWidth: controller.overlayConfig.textColor == c ? 2 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(c.label)
                    }
                }
            }

            TextField("Type shoutout, venue name, or ticker text…", text: $controller.overlayConfig.textContent)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))

            HStack(spacing: 8) {
                labeledSlider("Mix", value: Binding(
                    get: { Double(controller.overlayConfig.textOpacity) },
                    set: { controller.overlayConfig.textOpacity = Float($0) }
                ), range: 0...1)
                labeledSlider("Size", value: Binding(
                    get: { Double(controller.overlayConfig.textScale) },
                    set: { controller.overlayConfig.textScale = Float($0) }
                ), range: 0.04...0.22)
            }

            HStack(spacing: 8) {
                labeledSlider("Y", value: Binding(
                    get: { Double(controller.overlayConfig.textPosY) },
                    set: { controller.overlayConfig.textPosY = Float($0) }
                ), range: 0.06...0.94)
                labeledSlider("Scroll", value: Binding(
                    get: { Double(controller.overlayConfig.textScrollSpeed) },
                    set: { controller.overlayConfig.textScrollSpeed = Float($0) }
                ), range: 0.0...0.45)
            }
        }
        .padding(7)
        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: Ambient VJ Loop 4-Pad Bank

    private var vjLoopSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label("Ambient VJ Loops", systemImage: "repeat.circle.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.teal)

                ForEach(VJLoopMode.allCases) { mode in
                    Button(mode.label) {
                        controller.vjLoopMode = mode
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(controller.vjLoopMode == mode ? .teal : Color.white.opacity(0.12))
                    .controlSize(.mini)
                }

                labeledSlider("Mix", value: Binding(
                    get: { Double(controller.vjLoopOpacity) },
                    set: { controller.vjLoopOpacity = Float($0) }
                ), range: 0...1)
                .frame(width: 110)

                if controller.activeVJLoopPadIndex != nil {
                    Button("Stop") {
                        controller.stopVJLoop()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Spacer()
            }

            HStack(spacing: 6) {
                ForEach(controller.vjLoopPads) { pad in
                    let isActive = (controller.activeVJLoopPadIndex == pad.id)
                    let hasFile = (pad.filePath != nil)
                    HStack(spacing: 4) {
                        Button {
                            controller.triggerVJLoopPad(pad.id)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: isActive ? "stop.fill" : (hasFile ? "play.fill" : "plus"))
                                    .font(.system(size: 9, weight: .bold))
                                Text(pad.label)
                                    .font(.system(size: 9, weight: isActive ? .bold : .medium))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isActive ? .teal : (hasFile ? Color.white.opacity(0.15) : Color.white.opacity(0.08)))
                        .controlSize(.mini)

                        Button {
                            controller.pickVJLoopFile(forPad: pad.id)
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 9))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Assign MP4/MOV loop to Pad \(pad.id + 1)")

                        if hasFile {
                            Button {
                                controller.clearVJLoopPad(pad.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .bold))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Clear Pad \(pad.id + 1)")
                        }
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(isActive ? Color.teal.opacity(0.18) : Color.white.opacity(0.04))
                    )
                    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                        guard let first = providers.first else { return false }
                        first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                            var raw: URL?
                            if let data = item as? Data {
                                raw = URL(dataRepresentation: data, relativeTo: nil)
                            } else if let url = item as? URL {
                                raw = url
                            } else if let nsurl = item as? NSURL {
                                raw = nsurl as URL
                            }
                            if let raw {
                                let realURL = ((raw as NSURL).filePathURL ?? raw).standardizedFileURL
                                DispatchQueue.main.async {
                                    controller.setVJLoopFile(url: realURL, forPad: pad.id)
                                }
                            }
                        }
                        return true
                    }
                }
            }
        }
        .padding(7)
        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
    }

    private var logoFileName: String {
        if let path = controller.overlayConfig.logoImagePath, !path.isEmpty {
            return URL(fileURLWithPath: path).lastPathComponent
        }
        return "Drop PNG / Logo here…"
    }

    private func cornerBtn(_ title: String, x: Float, y: Float) -> some View {
        Button(title) {
            controller.overlayConfig.logoPosX = x
            controller.overlayConfig.logoPosY = y
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .font(.system(size: 8, weight: .bold))
    }

    private func labeledSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(minWidth: 26, alignment: .trailing)
            Slider(value: value, in: range)
                .controlSize(.mini)
                .tint(.cyan)
        }
    }
}
