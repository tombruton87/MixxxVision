import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Resizable 3-monitor preview strip (`DECK 1 | MASTER | DECK 2`) with 1:1 draggable
/// left/right split handles. Works identically in both the Main Control Window
/// and the Floating Mini-Overlay (double-click any divider to reset proportions).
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

            HStack(spacing: 0) {
                monitorCard(
                    label: compact ? "D1" : "DECK 1",
                    accent: .cyan,
                    isPlaying: controller.uiSnapshot.deck1.isPlaying,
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
                    accent: .purple,
                    isPlaying: controller.uiSnapshot.deck1.isPlaying || controller.uiSnapshot.deck2.isPlaying,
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
                    accent: .orange,
                    isPlaying: controller.uiSnapshot.deck2.isPlaying,
                    viewMode: .deck2,
                    fps: compact ? 30 : 60,
                    deckForDrop: 2
                )
                .frame(width: w2, height: geo.size.height)
            }
            .coordinateSpace(name: "monitorsRowSpace")
        }
    }

    private func splitHandle(
        onLocationX: @escaping (CGFloat) -> Void,
        onReset: @escaping () -> Void
    ) -> some View {
        ZStack {
            Color.clear
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.white.opacity(0.22))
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
        viewMode: RenderViewMode,
        fps: Int,
        deckForDrop: Int?
    ) -> some View {
        ZStack(alignment: .topLeading) {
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
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: compact ? 6 : 8))
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 6 : 8)
                    .stroke(isPlaying ? accent.opacity(0.70) : Color.white.opacity(0.14), lineWidth: compact ? 1 : 1.5)
            )

            HStack(spacing: compact ? 4 : 6) {
                Circle()
                    .fill(isPlaying ? accent : Color.gray.opacity(0.5))
                    .frame(width: compact ? 5 : 6, height: compact ? 5 : 6)
                Text(label)
                    .font(.system(size: compact ? 8 : 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
            }
            .padding(.horizontal, compact ? 5 : 8)
            .padding(.vertical, compact ? 2 : 4)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(compact ? 4 : 8)
        }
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
