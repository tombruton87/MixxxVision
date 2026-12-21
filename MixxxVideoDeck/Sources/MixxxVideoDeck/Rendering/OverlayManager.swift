import AppKit
import CoreGraphics
import Foundation
import Metal
import os

public enum OverlayChannel: Int, CaseIterable, Identifiable, Codable, Sendable {
    case master = 0
    case deck1 = 1
    case deck2 = 2

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .master: return "Master"
        case .deck1: return "Deck 1"
        case .deck2: return "Deck 2"
        }
    }
}

public enum OverlayTextColor: String, CaseIterable, Identifiable, Codable, Sendable {
    case white
    case cyan
    case orange
    case gold
    case magenta
    case lime

    public var id: String { rawValue }

    public var label: String {
        rawValue.capitalized
    }

    public var nsColor: NSColor {
        switch self {
        case .white: return .white
        case .cyan: return NSColor(red: 0.0, green: 0.90, blue: 1.0, alpha: 1.0)
        case .orange: return NSColor(red: 1.0, green: 0.45, blue: 0.05, alpha: 1.0)
        case .gold: return NSColor(red: 1.0, green: 0.84, blue: 0.15, alpha: 1.0)
        case .magenta: return NSColor(red: 1.0, green: 0.22, blue: 0.78, alpha: 1.0)
        case .lime: return NSColor(red: 0.45, green: 1.0, blue: 0.25, alpha: 1.0)
        }
    }
}

public struct OverlayConfig: Equatable, Codable, Sendable {
    // Border Fill (blurred aspect-fill behind 4:3 / vertical videos)
    public var borderFillEnabled: Bool = true

    // Image / Logo Overlay (+ optional Sponsor/Logo Slideshow Folder Rotation)
    public var logoEnabled: Bool = false
    public var logoImagePath: String? = nil
    public var logoSlideshowFolderPath: String? = nil
    public var logoSlideshowIntervalSec: Double = 10.0
    public var logoChannel: OverlayChannel = .master
    public var logoOpacity: Float = 0.92
    public var logoScale: Float = 0.18         // fraction of output height
    public var logoPosX: Float = 0.88          // 0..1 (default top-right corner)
    public var logoPosY: Float = 0.12          // 0..1 (0 = top, 1 = bottom)
    public var logoBeatBounce: Bool = true

    // Text & Scrolling Ticker Overlay
    public var textEnabled: Bool = false
    public var textContent: String = "MIXXXVISION LIVE"
    public var textColor: OverlayTextColor = .white
    public var textOpacity: Float = 0.95
    public var textScale: Float = 0.085        // fraction of output height
    public var textPosX: Float = 0.50
    public var textPosY: Float = 0.90          // default lower-third / bottom ticker
    public var textScrollSpeed: Float = 0.0    // 0.0 = static, >0 = marquee scroll speed
    public var textBackdrop: Bool = true

    // Auto "Now Playing" Lower-Third
    public var autoNowPlaying: Bool = false

    // Live Camera / Crowd Cam Input
    public var cameraEnabled: Bool = false
    public var cameraDeviceID: String? = nil
    public var cameraFullScreen: Bool = false   // false = PiP corner, true = full screen
    public var cameraOpacity: Float = 0.92
    public var cameraScale: Float = 0.28        // PiP height fraction
    public var cameraPosX: Float = 0.16         // PiP default bottom-left
    public var cameraPosY: Float = 0.80

    public init() {}
}

public struct OverlayPreset: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var config: OverlayConfig

    public init(id: UUID = UUID(), name: String, config: OverlayConfig) {
        self.id = id
        self.name = name
        self.config = config
    }

    public static func defaultPresets() -> [OverlayPreset] {
        var clean = OverlayConfig()
        clean.borderFillEnabled = true
        clean.logoEnabled = false
        clean.textEnabled = false
        clean.autoNowPlaying = false

        var cornerBrand = OverlayConfig()
        cornerBrand.borderFillEnabled = true
        cornerBrand.logoEnabled = true
        cornerBrand.logoScale = 0.16
        cornerBrand.logoPosX = 0.88
        cornerBrand.logoPosY = 0.12
        cornerBrand.logoBeatBounce = true
        cornerBrand.autoNowPlaying = true
        cornerBrand.textEnabled = false

        var ticker = OverlayConfig()
        ticker.borderFillEnabled = true
        ticker.textEnabled = true
        ticker.textContent = "LIVE VIDEO MIX  •  REQUESTS AT THE BOOTH  •  MIXXXVISION"
        ticker.textColor = .cyan
        ticker.textScale = 0.075
        ticker.textPosY = 0.92
        ticker.textScrollSpeed = 0.18
        ticker.textBackdrop = true

        return [
            OverlayPreset(name: "Clean Output", config: clean),
            OverlayPreset(name: "Corner Logo + Now Playing", config: cornerBrand),
            OverlayPreset(name: "Bottom Ticker", config: ticker)
        ]
    }
}

/// Manages GPU `MTLTexture` resources for the Logo/Image Overlay and Text/Ticker/Now-Playing Overlay.
/// Textures are rasterized only when the image or text actually changes (zero per-frame CPU overhead!).
public final class OverlayTextureManager: @unchecked Sendable {
    private let device: MTLDevice
    public let transparentTexture: MTLTexture

    private struct SlideTexture {
        let texture: MTLTexture
        let aspect: Float
    }

    private struct Storage {
        var logoTexture: MTLTexture?
        var logoAspect: Float = 1.0
        var loadedLogoPath: String?

        var slideshowFolderPath: String?
        var slideshowSlides: [SlideTexture] = []

        var textTexture: MTLTexture?
        var textAspect: Float = 4.0
        var lastTextKey: String = ""

        // Active transient "Now Playing" lower-third state
        var nowPlayingText: String? = nil
        var nowPlayingStartedAt: CFTimeInterval = 0
        var nowPlayingDuration: CFTimeInterval = 7.5
    }

    private let lock = OSAllocatedUnfairLock(initialState: Storage())

    public init?(device: MTLDevice) {
        self.device = device
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        desc.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        var clearPixel: [UInt8] = [0, 0, 0, 0]
        tex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &clearPixel, bytesPerRow: 4)
        self.transparentTexture = tex
    }

    /// Loads any PNG/JPEG/HEIC/TIFF logo image (preserving alpha channel) into an `MTLTexture`.
    public func updateLogo(path: String?) {
        let alreadyLoaded = lock.withLockUnchecked { $0.loadedLogoPath == path }
        if alreadyLoaded { return }

        guard let path, !path.isEmpty,
              let nsImage = NSImage(contentsOfFile: path),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            lock.withLockUnchecked { state in
                state.logoTexture = nil
                state.logoAspect = 1.0
                state.loadedLogoPath = path
            }
            return
        }

        let maxDim = 1024
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0 else { return }

        let scale = min(1.0, Double(maxDim) / Double(max(srcW, srcH)))
        let dstW = max(1, Int(Double(srcW) * scale))
        let dstH = max(1, Int(Double(srcH) * scale))

        if let tex = Self.makePremultipliedBGRATexture(device: device, width: dstW, height: dstH, draw: { ctx in
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
        }) {
            lock.withLockUnchecked { state in
                state.logoTexture = tex
                state.logoAspect = Float(dstW) / Float(dstH)
                state.loadedLogoPath = path
            }
        }
    }

    /// Triggers an animated 7.5s "Now Playing" lower-third banner.
    public func triggerNowPlaying(title: String, now: CFTimeInterval) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        lock.withLockUnchecked { state in
            state.nowPlayingText = "NOW PLAYING  •  \(clean)"
            state.nowPlayingStartedAt = now
        }
    }

    /// Returns the active text texture, aspect ratio, effective opacity (including Now Playing fade), and scroll speed.
    public func resolveTextRenderState(
        config: OverlayConfig,
        now: CFTimeInterval
    ) -> (texture: MTLTexture, aspect: Float, enabled: Bool, opacity: Float, scrollSpeed: Float, posX: Float, posY: Float, scale: Float) {
        // Check if manual text is on, or if Auto Now Playing is currently showing
        if config.textEnabled && !config.textContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = config.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
            let isTicker = config.textScrollSpeed > 0.005
            let displayString = isTicker ? "   \(trimmed)   •   " : trimmed
            ensureTextTexture(
                text: displayString,
                color: config.textColor,
                backdrop: config.textBackdrop,
                isNowPlaying: false
            )
            let (tex, aspect) = lock.withLockUnchecked { ($0.textTexture, $0.textAspect) }
            return (
                tex ?? transparentTexture,
                aspect,
                tex != nil,
                config.textOpacity,
                config.textScrollSpeed,
                config.textPosX,
                config.textPosY,
                config.textScale
            )
        }

        if config.autoNowPlaying {
            let (npText, started, duration) = lock.withLockUnchecked { ($0.nowPlayingText, $0.nowPlayingStartedAt, $0.nowPlayingDuration) }
            if let npText, started > 0 {
                let elapsed = now - started
                if elapsed >= 0 && elapsed <= duration {
                    // Smooth 0.45s fade-in and 0.8s fade-out envelope
                    let fadeIn = Float(min(1.0, elapsed / 0.45))
                    let fadeOut = Float(min(1.0, max(0.0, (duration - elapsed) / 0.80)))
                    let env = fadeIn * fadeOut
                    ensureTextTexture(
                        text: npText,
                        color: config.textColor,
                        backdrop: true,
                        isNowPlaying: true
                    )
                    let (tex, aspect) = lock.withLockUnchecked { ($0.textTexture, $0.textAspect) }
                    return (
                        tex ?? transparentTexture,
                        aspect,
                        tex != nil,
                        config.textOpacity * env,
                        0.0,
                        0.50,
                        0.90,
                        0.068
                    )
                }
            }
        }

        return (transparentTexture, 4.0, false, 0.0, 0.0, 0.5, 0.9, 0.08)
    }

    /// Loads all images in a folder (PNG/JPG/HEIC/TIFF) for smooth Sponsor / Logo Slideshow rotation.
    public func updateLogoSlideshow(folderPath: String?) {
        let alreadyLoaded = lock.withLockUnchecked { $0.slideshowFolderPath == folderPath }
        if alreadyLoaded { return }

        guard let folderPath, !folderPath.isEmpty else {
            lock.withLockUnchecked { state in
                state.slideshowFolderPath = nil
                state.slideshowSlides.removeAll()
            }
            return
        }

        let fm = FileManager.default
        let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "webp"]
        guard let urls = try? fm.contentsOfDirectory(
            at: URL(fileURLWithPath: folderPath),
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }

        let imageURLs = urls
            .filter { imageExts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .prefix(24) // Keep GPU memory bounded cleanly

        var slides: [SlideTexture] = []
        for url in imageURLs {
            guard let nsImg = NSImage(contentsOf: url),
                  let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            let srcW = cgImg.width
            let srcH = cgImg.height
            guard srcW > 0, srcH > 0 else { continue }
            let scale = min(1.0, 1024.0 / Double(max(srcW, srcH)))
            let dstW = max(1, Int(Double(srcW) * scale))
            let dstH = max(1, Int(Double(srcH) * scale))
            if let tex = Self.makePremultipliedBGRATexture(device: device, width: dstW, height: dstH, draw: { ctx in
                ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
            }) {
                slides.append(SlideTexture(texture: tex, aspect: Float(dstW) / Float(dstH)))
            }
        }

        lock.withLockUnchecked { state in
            state.slideshowFolderPath = folderPath
            state.slideshowSlides = slides
        }
        DiagLog.log("Logo Slideshow loaded \(slides.count) image(s) from \(folderPath)")
    }

    public func slideshowCount() -> Int {
        lock.withLockUnchecked { $0.slideshowSlides.count }
    }

    /// Resolves either the rotating Sponsor Slideshow frame (with smooth fade envelope) or single Logo texture.
    public func resolveLogoRenderState(config: OverlayConfig, now: CFTimeInterval) -> (texture: MTLTexture, aspect: Float, hasLogo: Bool, opacityMultiplier: Float) {
        let slides = lock.withLockUnchecked { $0.slideshowSlides }
        if slides.count >= 2 {
            let interval = max(3.0, config.logoSlideshowIntervalSec)
            let cyclePos = now.truncatingRemainder(dividingBy: interval * Double(slides.count))
            let idx = Int(cyclePos / interval) % slides.count
            let withinSlide = cyclePos - Double(idx) * interval
            let fadeDur = min(0.75, interval * 0.18)
            let fadeIn = Float(min(1.0, withinSlide / fadeDur))
            let fadeOut = Float(min(1.0, max(0.0, (interval - withinSlide) / fadeDur)))
            let slide = slides[idx]
            return (slide.texture, slide.aspect, true, fadeIn * fadeOut)
        } else if let onlySlide = slides.first {
            return (onlySlide.texture, onlySlide.aspect, true, 1.0)
        }

        return lock.withLockUnchecked { state in
            if let tex = state.logoTexture {
                return (tex, state.logoAspect, true, 1.0)
            }
            return (transparentTexture, 1.0, false, 0.0)
        }
    }

    public func currentLogoTexture() -> (MTLTexture, Float, Bool) {
        lock.withLockUnchecked { state in
            if let tex = state.logoTexture {
                return (tex, state.logoAspect, true)
            }
            return (transparentTexture, 1.0, false)
        }
    }

    private func ensureTextTexture(text: String, color: OverlayTextColor, backdrop: Bool, isNowPlaying: Bool) {
        let key = "\(text)|\(color.rawValue)|\(backdrop)|\(isNowPlaying)"
        let matches = lock.withLockUnchecked { $0.lastTextKey == key && $0.textTexture != nil }
        if matches { return }

        let fontSize: CGFloat = isNowPlaying ? 52 : 68
        let font = NSFont.systemFont(ofSize: fontSize, weight: isNowPlaying ? .bold : .heavy)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.85)
        shadow.shadowBlurRadius = 10
        shadow.shadowOffset = NSSize(width: 0, height: -3)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color.nsColor,
            .shadow: shadow
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let measured = attrStr.size()

        let padX: CGFloat = backdrop ? 44 : 24
        let padY: CGFloat = backdrop ? 22 : 16
        let width = min(4096, max(64, Int(ceil(measured.width + padX * 2))))
        let height = min(512, max(48, Int(ceil(measured.height + padY * 2))))

        if let tex = Self.makePremultipliedBGRATexture(device: device, width: width, height: height, draw: { ctx in
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            if backdrop {
                let pillRect = rect.insetBy(dx: 4, dy: 4)
                let radius = min(22, pillRect.height * 0.35)
                let path = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
                ctx.addPath(path)
                ctx.setFillColor(CGColor(red: 0.04, green: 0.04, blue: 0.07, alpha: 0.72))
                ctx.fillPath()

                ctx.addPath(path)
                ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
                ctx.setLineWidth(2.5)
                ctx.strokePath()
            }

            // Draw NSAttributedString in AppKit coordinates onto our CGContext
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            let drawOrigin = NSPoint(
                x: (CGFloat(width) - measured.width) * 0.5,
                y: (CGFloat(height) - measured.height) * 0.5
            )
            attrStr.draw(at: drawOrigin)
            NSGraphicsContext.restoreGraphicsState()
        }) {
            lock.withLockUnchecked { state in
                state.textTexture = tex
                state.textAspect = Float(width) / Float(height)
                state.lastTextKey = key
            }
        }
    }

    /// Creates a premultiplied BGRA8Unorm `MTLTexture` from CoreGraphics drawing.
    private static func makePremultipliedBGRATexture(
        device: MTLDevice,
        width: Int,
        height: Int,
        draw: (CGContext) -> Void
    ) -> MTLTexture? {
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let ctx = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        draw(ctx)

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.replace(
            region: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0,
            withBytes: buffer,
            bytesPerRow: bytesPerRow
        )
        return tex
    }
}
