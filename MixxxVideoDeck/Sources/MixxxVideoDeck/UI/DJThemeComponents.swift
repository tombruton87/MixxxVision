import AppKit
import SwiftUI

/// Pro DJ / Broadcast Console Design System for MixxxVision.
/// Pure SwiftUI + zero external dependencies + zero `@State` macros (CLT-safe).
public enum DJTheme {
    public static let chassisBg = Color(red: 0.043, green: 0.047, blue: 0.067)       // #0B0C11
    public static let cardBg = Color(red: 0.082, green: 0.090, blue: 0.125)          // #151720
    public static let cardBgElevated = Color(red: 0.105, green: 0.118, blue: 0.160)  // #1B1E29
    public static let wellBg = Color(red: 0.028, green: 0.031, blue: 0.045)          // #07080B

    public static let deck1Cyan = Color(red: 0.00, green: 0.84, blue: 1.00)          // #00D6FF
    public static let deck2Orange = Color(red: 1.00, green: 0.49, blue: 0.12)        // #FF7D1F
    public static let masterPurple = Color(red: 0.58, green: 0.38, blue: 1.00)       // #9461FF
    public static let liveRed = Color(red: 1.00, green: 0.24, blue: 0.36)            // #FF3D5C
    public static let emerald = Color(red: 0.15, green: 0.85, blue: 0.50)            // #26D980
    public static let teal = Color(red: 0.10, green: 0.78, blue: 0.76)               // #1AC7C2
    public static let pink = Color(red: 0.96, green: 0.30, blue: 0.65)               // #F54DA6

    public static let specularBorder = LinearGradient(
        colors: [Color.white.opacity(0.14), Color.white.opacity(0.05), Color.white.opacity(0.03)],
        startPoint: .top,
        endPoint: .bottom
    )
}

/// Anodized hardware rack panel surface with top specular highlight and subtle depth shadow.
public struct DJRackSurface: ViewModifier {
    public let cornerRadius: CGFloat
    public let accentGlow: Color?
    public let glowStrength: Double

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [DJTheme.cardBgElevated.opacity(0.92), DJTheme.cardBg],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        accentGlow != nil && glowStrength > 0.01
                            ? AnyShapeStyle(accentGlow!.opacity(0.35 + glowStrength * 0.45))
                            : AnyShapeStyle(DJTheme.specularBorder),
                        lineWidth: (accentGlow != nil && glowStrength > 0.01) ? 1.25 : 1.0
                    )
            )
            .shadow(color: Color.black.opacity(0.45), radius: 6, x: 0, y: 3)
    }
}

public extension View {
    func djRackSurface(cornerRadius: CGFloat = 10, accentGlow: Color? = nil, glowStrength: Double = 0) -> some View {
        modifier(DJRackSurface(cornerRadius: cornerRadius, accentGlow: accentGlow, glowStrength: glowStrength))
    }
}

/// Sleek recessed hairline vertical separator for grouping toolbar pill clusters.
public struct DJToolbarDivider: View {
    public init() {}
    public var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.10))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 1)
    }
}

/// Custom hardware pill button with subtle dark resting state and crisp glowing active state.
public struct DJPillButton: View {
    public let title: String
    public let systemImage: String?
    public let isActive: Bool
    public let activeColor: Color
    public let compact: Bool
    public let action: () -> Void

    public init(
        _ title: String,
        systemImage: String? = nil,
        isActive: Bool = false,
        activeColor: Color = DJTheme.deck1Cyan,
        compact: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isActive = isActive
        self.activeColor = activeColor
        self.compact = compact
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 3 : 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: compact ? 9 : 10, weight: .semibold))
                }
                if !title.isEmpty {
                    Text(title)
                        .font(.system(size: compact ? 9.5 : 11, weight: isActive ? .bold : .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .foregroundStyle(isActive ? Color.white : Color.white.opacity(0.80))
            .padding(.horizontal, compact ? 7 : 9)
            .padding(.vertical, compact ? 3.5 : 5)
            .background(
                RoundedRectangle(cornerRadius: compact ? 5 : 6, style: .continuous)
                    .fill(
                        isActive
                            ? LinearGradient(
                                colors: [activeColor.opacity(0.85), activeColor.opacity(0.55)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            : LinearGradient(
                                colors: [Color.white.opacity(0.08), Color.white.opacity(0.04)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 5 : 6, style: .continuous)
                    .stroke(isActive ? activeColor.opacity(0.95) : Color.white.opacity(0.11), lineWidth: 1)
            )
            .shadow(color: isActive ? activeColor.opacity(0.32) : .clear, radius: 5, x: 0, y: 1)
            .contentShape(RoundedRectangle(cornerRadius: compact ? 5 : 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// Custom hardware icon stepper button (`<` / `>`).
public struct DJStepperButton: View {
    public let systemImage: String
    public let compact: Bool
    public let action: () -> Void

    public init(systemImage: String, compact: Bool = false, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.compact = compact
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: compact ? 8.5 : 9.5, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.85))
                .frame(width: compact ? 18 : 22, height: compact ? 18 : 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(Color.white.opacity(0.11), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// Sleek recessed hardware bar slider replacing generic macOS System Settings sliders.
public struct DJCompactSlider: View {
    @Binding public var value: Double
    public let range: ClosedRange<Double>
    public let accent: Color
    public let height: CGFloat

    public init(
        value: Binding<Double>,
        in range: ClosedRange<Double> = 0.0...1.0,
        accent: Color = DJTheme.deck1Cyan,
        height: CGFloat = 14
    ) {
        self._value = value
        self.range = range
        self.accent = accent
        self.height = height
    }

    public var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let span = max(0.0001, range.upperBound - range.lowerBound)
            let norm = min(1.0, max(0.0, (value - range.lowerBound) / span))
            let thumbW: CGFloat = 10
            let thumbX = norm * max(0, width - thumbW)

            ZStack(alignment: .leading) {
                // Recessed track well
                Capsule()
                    .fill(DJTheme.wellBg)
                    .frame(height: 5)
                    .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 0.75))

                // Active glow fill
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [accent.opacity(0.55), accent],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(4, thumbX + thumbW * 0.5), height: 5)

                // Hardware cap thumb
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.95), Color(white: 0.72)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: thumbW, height: height - 2)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .stroke(Color.black.opacity(0.45), lineWidth: 0.75)
                    )
                    .shadow(color: accent.opacity(0.45), radius: 3, x: 0, y: 0)
                    .offset(x: thumbX)
            }
            .frame(height: height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let pct = min(1.0, max(0.0, Double(g.location.x / width)))
                        value = range.lowerBound + pct * span
                    }
            )
        }
        .frame(height: height)
    }
}

/// Neon-accented DJ timeline scrub bar with crisp glowing playhead needle.
public struct DJScrubBar: View {
    public let progress: Double
    public let accent: Color
    public let onScrub: (Double) -> Void

    public init(progress: Double, accent: Color, onScrub: @escaping (Double) -> Void) {
        self.progress = progress
        self.accent = accent
        self.onScrub = onScrub
    }

    public var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let clamped = min(1.0, max(0.0, progress))
            let playheadX = clamped * width

            ZStack(alignment: .leading) {
                // Dark recessed timeline trough with subtle 25% grid ticks
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(DJTheme.wellBg)
                    .frame(height: 10)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .stroke(Color.white.opacity(0.10), lineWidth: 0.75)
                    )

                HStack {
                    Spacer()
                    Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1, height: 6)
                    Spacer()
                    Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 8)
                    Spacer()
                    Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1, height: 6)
                    Spacer()
                }
                .frame(height: 10)

                // Played region gradient
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [accent.opacity(0.30), accent.opacity(0.88)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(0, playheadX), height: 8)
                    .padding(.leading, 1)

                // Crisp glowing playhead needle
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.white)
                    .frame(width: 3, height: 15)
                    .shadow(color: accent, radius: 4, x: 0, y: 0)
                    .offset(x: min(max(0, playheadX - 1.5), width - 3))
            }
            .frame(height: 16)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let pct = min(1.0, max(0.0, Double(g.location.x / width)))
                        onScrub(pct)
                    }
            )
        }
        .frame(height: 16)
    }
}

/// Centerpiece DJ Mixer Hardware Crossfader with tick marks, dual cyan/orange glow,
/// metallic brushed fader cap, and double-click to snap back to center (0.0).
public struct DJHardwareCrossfader: View {
    public let value: Float // -1.0 .. +1.0
    public let onChange: (Float) -> Void

    public init(value: Float, onChange: @escaping (Float) -> Void) {
        self.value = value
        self.onChange = onChange
    }

    public var body: some View {
        GeometryReader { geo in
            let width = max(60, geo.size.width)
            let capW: CGFloat = 26
            let travel = max(1, width - capW)
            let norm = CGFloat(min(1.0, max(0.0, (value + 1.0) * 0.5)))
            let capX = norm * travel
            let centerX = width * 0.5
            let capCenterX = capX + capW * 0.5

            ZStack(alignment: .leading) {
                // Mixer faceplate calibration tick marks
                HStack(spacing: 0) {
                    ForEach(0..<11, id: \.self) { idx in
                        let isMajor = (idx == 0 || idx == 5 || idx == 10)
                        VStack(spacing: 12) {
                            Rectangle()
                                .fill(idx == 5 ? Color.white.opacity(0.45) : Color.white.opacity(isMajor ? 0.28 : 0.12))
                                .frame(width: idx == 5 ? 1.5 : 1, height: isMajor ? 5 : 3)
                            Rectangle()
                                .fill(idx == 5 ? Color.white.opacity(0.45) : Color.white.opacity(isMajor ? 0.28 : 0.12))
                                .frame(width: idx == 5 ? 1.5 : 1, height: isMajor ? 5 : 3)
                        }
                        if idx < 10 { Spacer(minLength: 0) }
                    }
                }
                .padding(.horizontal, capW * 0.5)

                // Deep recessed fader slot
                Capsule()
                    .fill(DJTheme.wellBg)
                    .frame(height: 6)
                    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.8))
                    .padding(.horizontal, capW * 0.4)

                // Active cyan (Deck 1) or orange (Deck 2) energy rail from center to cap
                let fillStart = min(centerX, capCenterX)
                let fillWidth = abs(capCenterX - centerX)
                if fillWidth > 1 {
                    Capsule()
                        .fill(value < 0 ? DJTheme.deck1Cyan : DJTheme.deck2Orange)
                        .frame(width: fillWidth, height: 4)
                        .offset(x: fillStart)
                        .shadow(color: (value < 0 ? DJTheme.deck1Cyan : DJTheme.deck2Orange).opacity(0.65), radius: 4)
                }

                // Brushed hardware fader cap with glowing center hairline
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(white: 0.36),
                                    Color(white: 0.20),
                                    Color(white: 0.14),
                                    Color(white: 0.24)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .stroke(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.45), Color.black.opacity(0.8)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 1
                                )
                        )
                        .shadow(color: Color.black.opacity(0.75), radius: 4, x: 0, y: 2)

                    // Center illuminated DJ fader notch
                    RoundedRectangle(cornerRadius: 1)
                        .fill(abs(value) < 0.04 ? Color.white : (value < 0 ? DJTheme.deck1Cyan : DJTheme.deck2Orange))
                        .frame(width: 2.5, height: 15)
                        .shadow(
                            color: abs(value) < 0.04 ? Color.white.opacity(0.6) : (value < 0 ? DJTheme.deck1Cyan : DJTheme.deck2Orange),
                            radius: 3
                        )
                }
                .frame(width: capW, height: 22)
                .offset(x: capX)
            }
            .frame(height: 26)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let pct = min(1.0, max(0.0, (g.location.x - capW * 0.5) / travel))
                        let mapped = Float(pct * 2.0 - 1.0)
                        // Subtle magnetic center snap within ±0.03
                        onChange(abs(mapped) < 0.03 ? 0.0 : mapped)
                    }
            )
            .onTapGesture(count: 2) {
                onChange(0.0)
            }
        }
        .frame(height: 26)
    }
}

/// Live 3-band EQ vertical micro-bars (`L` `M` `H`) synced to Mixxx's EQ knobs.
public struct DJMiniEQMeter: View {
    public let low: Float
    public let mid: Float
    public let high: Float
    public let accent: Color
    public let eqReactive: Bool

    public init(low: Float, mid: Float, high: Float, accent: Color, eqReactive: Bool) {
        self.low = low
        self.mid = mid
        self.high = high
        self.accent = accent
        self.eqReactive = eqReactive
    }

    public var body: some View {
        HStack(spacing: 3) {
            bandBar(label: "L", val: low, color: eqReactive ? DJTheme.pink : accent)
            bandBar(label: "M", val: mid, color: eqReactive ? DJTheme.masterPurple : accent)
            bandBar(label: "H", val: high, color: eqReactive ? DJTheme.deck1Cyan : accent)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(DJTheme.wellBg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.75))
        .help("Mixxx 3-Band EQ (Low / Mid / High) — toggle EQ → Video to drive deck visuals")
    }

    private func bandBar(label: String, val: Float, color: Color) -> some View {
        let clamped = CGFloat(min(1.0, max(0.05, val)))
        return VStack(spacing: 1) {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 4, height: 14)
                RoundedRectangle(cornerRadius: 1)
                    .fill(color.opacity(val > 0.55 ? 1.0 : 0.7))
                    .frame(width: 4, height: max(2, clamped * 14))
            }
            Text(label)
                .font(.system(size: 6.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }
}

/// Compact center-zero bipolar Filter meter (Amber Low-Pass left / Cyan High-Pass right).
public struct DJBipolarFilterGauge: View {
    public let filter: Float // 0..1 (0.5 = neutral)
    public let linked: Bool

    public init(filter: Float, linked: Bool) {
        self.filter = filter
        self.linked = linked
    }

    public var body: some View {
        let dev = CGFloat(min(1.0, max(-1.0, (filter - 0.5) * 2.0)))
        return HStack(spacing: 4) {
            Text("FLT")
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundStyle(linked && abs(dev) > 0.05 ? DJTheme.teal : .secondary)

            ZStack {
                Capsule()
                    .fill(DJTheme.wellBg)
                    .frame(width: 44, height: 6)
                    .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 0.75))

                Rectangle()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 1, height: 8)

                if abs(dev) > 0.02 {
                    let barW = abs(dev) * 21.0
                    Capsule()
                        .fill(dev < 0 ? DJTheme.deck2Orange : DJTheme.deck1Cyan)
                        .frame(width: barW, height: 4)
                        .offset(x: dev < 0 ? -barW * 0.5 : barW * 0.5)
                }
            }
        }
        .help("Mixxx QuickEffect Filter knob (left = Warm Low-Pass, right = Cool High-Pass)")
    }
}
