import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Resizable 3-monitor broadcast preview strip (`DECK 1 | MASTER PROGRAM | DECK 2`)
/// featuring empty-state drop zones, beat-reactive tally borders, live mix contribution bars,
/// and 1:1 draggable left/right split handles (double-click any divider to reset).
public struct ResizableMonitorsRow: View {
    @ObservedObject public var controller: AppController
    @Binding public var leftFraction: CGFloat
    @Binding public var rightFraction: CGFloat
    public let compact: Bool

    private let dividerWidth: CGFloat = 10
    private let minSideFraction: CGFloat = 0.12
    private let maxSideFraction: CGFloat = 0.42
    private let minMasterFraction: CGFloat = 0.20

    public var body: some View {
        let mixWeights = computeMixWeights()

        GeometryReader { geo in
            let fullWidth = max(140, geo.size.width)
            let totalWidth = max(120, fullWidth - dividerWidth * 2)
            let clampedLeft = min(maxSideFraction, max(minSideFraction, leftFraction))
            let clampedRight = min(maxSideFraction, max(minSideFraction, rightFraction))
            let masterFrac = max(minMasterFraction, 1.0 - clampedLeft - clampedRight)
            let norm = clampedLeft + masterFrac + clampedRight

            let w1 = totalWidth * (clampedLeft / norm)
            let wM = totalWidth * (masterFrac / norm)
            let w2 = totalWidth * (clampedRight / norm)

            let d1Beat = beatDecay(for: controller.uiSnapshot.deck1)
            let d2Beat = beatDecay(for: controller.uiSnapshot.deck2)
            let d1Empty = (controller.deck1Meta.sourceURL == nil && !controller.uiSnapshot.deck1.isPlaying)
            let d2Empty = (controller.deck2Meta.sourceURL == nil && !controller.uiSnapshot.deck2.isPlaying)
            let masterLive = !controller.isBlackoutActive && (controller.uiSnapshot.deck1.isPlaying || controller.uiSnapshot.deck2.isPlaying || controller.activeVJLoopPadIndex != nil || controller.overlayConfig.cameraEnabled)

            HStack(spacing: 0) {
                monitorCard(
                    label: compact ? "D1" : "DECK 1",
                    accent: DJTheme.deck1Cyan,
                    isPlaying: controller.uiSnapshot.deck1.isPlaying,
                    beatLevel: d1Beat,
                    mixWeight: mixWeights.deck1,
                    isEmptyIdle: d1Empty,
                    isBlackout: false,
                    isMaster: false,
                    viewMode: .deck1,
                    fps: compact ? 30 : 60,
                    deckForDrop: 1
                )
                .frame(width: w1, height: geo.size.height)

                splitHandle(
                    onLocationX: { x in
                        let proposed = (x - dividerWidth * 0.5) / totalWidth
                        let maxAllowed = min(maxSideFraction, 1.0 - rightFraction - minMasterFraction)
                        leftFraction = min(maxAllowed, max(minSideFraction, proposed))
                    },
                    onReset: {
                        leftFraction = compact ? 0.27 : 0.28
                        rightFraction = compact ? 0.27 : 0.28
                    }
                )
                .frame(width: dividerWidth, height: geo.size.height)

                monitorCard(
                    label: compact ? "MASTER" : "MASTER PROGRAM",
                    accent: controller.isBlackoutActive ? DJTheme.liveRed : DJTheme.masterPurple,
                    isPlaying: masterLive,
                    beatLevel: max(d1Beat, d2Beat),
                    mixWeight: controller.isBlackoutActive ? 0.0 : max(mixWeights.deck1, mixWeights.deck2),
                    isEmptyIdle: false,
                    isBlackout: controller.isBlackoutActive,
                    isMaster: true,
                    viewMode: .master,
                    fps: compact ? 60 : 120,
                    deckForDrop: nil
                )
                .frame(width: wM, height: geo.size.height)

                splitHandle(
                    onLocationX: { x in
                        let proposed = (fullWidth - x - dividerWidth * 0.5) / totalWidth
                        let maxAllowed = min(maxSideFraction, 1.0 - leftFraction - minMasterFraction)
                        rightFraction = min(maxAllowed, max(minSideFraction, proposed))
                    },
                    onReset: {
                        leftFraction = compact ? 0.27 : 0.28
                        rightFraction = compact ? 0.27 : 0.28
                    }
                )
                .frame(width: dividerWidth, height: geo.size.height)

                monitorCard(
                    label: compact ? "D2" : "DECK 2",
                    accent: DJTheme.deck2Orange,
                    isPlaying: controller.uiSnapshot.deck2.isPlaying,
                    beatLevel: d2Beat,
                    mixWeight: mixWeights.deck2,
                    isEmptyIdle: d2Empty,
                    isBlackout: false,
                    isMaster: false,
                    viewMode: .deck2,
                    fps: compact ? 30 : 60,
                    deckForDrop: 2
                )
                .frame(width: w2, height: geo.size.height)
            }
            .coordinateSpace(name: "monitorsRowSpace")
        }
    }

    private func computeMixWeights() -> (deck1: CGFloat, deck2: CGFloat) {
        let snap = controller.uiSnapshot
        let xfT = Double(min(1.0, max(0.0, (snap.crossfader + 1.0) * 0.5)))
        if !controller.respectChannelVolumes {
            return (CGFloat(1.0 - xfT), CGFloat(xfT))
        }
        let v1 = Double(min(1.0, max(0.0, snap.deck1.volume)))
        let v2 = Double(min(1.0, max(0.0, snap.deck2.volume)))
        let eff1 = v1 * min(1.0, max(0.0, 2.0 * (1.0 - xfT)))
        let eff2 = v2 * min(1.0, max(0.0, 2.0 * xfT))
        return (CGFloat(eff1), CGFloat(eff2))
    }

    private func beatDecay(for deck: SingleDeckSyncState) -> Double {
        guard deck.isPlaying, deck.lastBeatTime > 0 else { return 0 }
        let dt = CACurrentMediaTime() - deck.lastBeatTime
        return max(0.0, 1.0 - dt / 0.22)
    }

    private func splitHandle(
        onLocationX: @escaping (CGFloat) -> Void,
        onReset: @escaping () -> Void
    ) -> some View {
        ZStack {
            Color.clear
            Capsule()
                .fill(Color.white.opacity(0.18))
                .frame(width: 3, height: compact ? 28 : 48)
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named("monitorsRowSpace"))
                .onChanged { value in
                    onLocationX(value.location.x)
                }
        )
        .onTapGesture(count: 2) {
            onReset()
        }
        .help("Drag left/right to resize deck preview (double-click to reset)")
    }

    private func monitorCard(
        label: String,
        accent: Color,
        isPlaying: Bool,
        beatLevel: Double,
        mixWeight: CGFloat,
        isEmptyIdle: Bool,
        isBlackout: Bool,
        isMaster: Bool,
        viewMode: RenderViewMode,
        fps: Int,
        deckForDrop: Int?
    ) -> some View {
        let radius: CGFloat = compact ? 7 : 10
        let activeRim = isBlackout
            ? DJTheme.liveRed.opacity(0.90)
            : (isPlaying ? accent.opacity(0.50 + beatLevel * 0.45) : (mixWeight > 0.05 && !isMaster ? accent.opacity(0.28) : Color.white.opacity(0.12)))

        return ZStack {
            MetalPreviewView(
                metalContext: controller.metalContext,
                syncStore: controller.syncStore,
                deck1: controller.deck1,
                deck2: controller.deck2,
                viewMode: viewMode,
                drivesDeckSync: false,
                preferredFPS: fps
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DJTheme.wellBg)

            // Clean empty-state drop hint on idle side decks (vanishes instantly when video or audio plays)
            if isEmptyIdle && !compact {
                VStack(spacing: 6) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(accent.opacity(0.38))
                    Text("Drop MP4 / MOV")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.42))
                    Text("or load track in Mixxx")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color.white.opacity(0.24))
                }
                .allowsHitTesting(false)
            }

            // Top Tally & Status Pills
            VStack {
                HStack(spacing: 6) {
                    HStack(spacing: compact ? 4 : 6) {
                        Circle()
                            .fill(isBlackout ? DJTheme.liveRed : (isPlaying ? accent : Color.gray.opacity(0.45)))
                            .frame(width: compact ? 5 : 6.5, height: compact ? 5 : 6.5)
                            .shadow(color: (isPlaying || isBlackout) ? accent : .clear, radius: 4)
                        Text(label)
                            .font(.system(size: compact ? 8 : 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.94))
                    }
                    .padding(.horizontal, compact ? 6 : 8)
                    .padding(.vertical, compact ? 2.5 : 4)
                    .background(Color.black.opacity(0.62), in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.75))

                    Spacer()

                    if isMaster {
                        if isBlackout {
                            Text("BLACKOUT")
                                .font(.system(size: compact ? 7.5 : 8.5, weight: .black, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(DJTheme.liveRed.opacity(0.88), in: Capsule())
                        } else if controller.isOutputFullscreen {
                            HStack(spacing: 4) {
                                Circle().fill(DJTheme.liveRed).frame(width: 5, height: 5)
                                Text("ON AIR")
                                    .font(.system(size: compact ? 7.5 : 8.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.65), in: Capsule())
                            .overlay(Capsule().stroke(DJTheme.liveRed.opacity(0.65), lineWidth: 0.8))
                        }
                    } else if mixWeight > 0.02 && !compact {
                        Text("\(Int(round(mixWeight * 100)))%")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(Color.black.opacity(0.60), in: Capsule())
                    }
                }
                .padding(compact ? 5 : 8)

                Spacer()

                // Live visual mix contribution bar along the bottom edge of each deck monitor
                if !isMaster {
                    GeometryReader { barGeo in
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(Color.black.opacity(0.45))
                            Rectangle()
                                .fill(
                                    LinearGradient(
                                        colors: [accent.opacity(0.55), accent],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(0, barGeo.size.width * min(1.0, max(0.0, mixWeight))))
                                .shadow(color: accent.opacity(0.75), radius: 3)
                        }
                    }
                    .frame(height: compact ? 2.5 : 3)
                }
            }
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(activeRim, lineWidth: (isPlaying || isBlackout) ? (compact ? 1.25 : 1.75) : 1.0)
        )
        .shadow(
            color: isBlackout
                ? DJTheme.liveRed.opacity(0.35)
                : (isPlaying ? accent.opacity(0.14 + beatLevel * 0.22) : Color.black.opacity(0.55)),
            radius: isPlaying ? 8 : 5,
            x: 0,
            y: 2
        )
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let deck = deckForDrop, let first = providers.first else { return false }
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
                        controller.loadVideo(url: realURL, onDeck: deck)
                    }
                }
            }
            return true
        }
    }
}
