import CoreVideo
import Foundation
import Metal
import MetalKit
import os
import QuartzCore

/// Must match `CompositorUniforms` in `ShaderSource.swift` byte-for-byte (96 bytes).
private struct CompositorUniforms {
    var crossfader: Float = 0.0
    var deck1Gain: Float = 1.0
    var deck2Gain: Float = 1.0
    var transitionType: Int32 = 0

    var transitionParam: Float = 0.5
    var fxMode: Int32 = 0
    var viewMode: Int32 = 0
    var deck1Filter: Float = 0.5

    var deck2Filter: Float = 0.5
    var deck1BeatDecay: Float = 0.0
    var deck2BeatDecay: Float = 0.0
    var timeSeconds: Float = 0.0

    var outputAspect: Float = 16.0 / 9.0
    var deck1Aspect: Float = 16.0 / 9.0
    var deck2Aspect: Float = 16.0 / 9.0
    var deck1HasVideo: Int32 = 0

    var deck2HasVideo: Int32 = 0
    var linkChannelFaders: Int32 = 1
    var fxAmount: Float = 0.65
    var fxParam: Float = 0.5

    var linkFilterToFX: Int32 = 1
    var pad0: Int32 = 0
    var pad1: Int32 = 0
    var pad2: Int32 = 0
}

/// Must match `OverlayUniforms` in `ShaderSource.swift` byte-for-byte (112 bytes).
private struct OverlayUniforms {
    var borderFillEnabled: Int32 = 1
    var logoEnabled: Int32 = 0
    var logoChannel: Int32 = 0
    var logoOpacity: Float = 0.92

    var logoScale: Float = 0.18
    var logoPosX: Float = 0.88
    var logoPosY: Float = 0.12
    var logoAspect: Float = 1.0

    var logoBeatBounce: Int32 = 1
    var textEnabled: Int32 = 0
    var textOpacity: Float = 0.95
    var textScale: Float = 0.085

    var textPosX: Float = 0.50
    var textPosY: Float = 0.90
    var textScrollSpeed: Float = 0.0
    var textAspect: Float = 4.0

    var visualizerMode: Int32 = 1
    var deck1VisActive: Int32 = 0
    var deck2VisActive: Int32 = 0
    var blackoutFactor: Float = 0.0

    var cameraEnabled: Int32 = 0
    var cameraFullScreen: Int32 = 0
    var cameraOpacity: Float = 0.92
    var cameraScale: Float = 0.28

    var cameraPosX: Float = 0.16
    var cameraPosY: Float = 0.80
    var cameraAspect: Float = 16.0 / 9.0
    var pad0: Int32 = 0
}

public enum RenderViewMode: Int32, Sendable {
    case master = 0
    case deck1 = 1
    case deck2 = 2
}

/// Shared Metal GPU resources (`MTLDevice`, pipeline state, zero-copy `CVMetalTextureCache`).
public final class SharedMetalContext {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let pipelineState: MTLRenderPipelineState
    public let blackTexture: MTLTexture
    public let overlayManager: OverlayTextureManager
    public let liveCamera = LiveCameraManager()
    public private(set) var textureCache: CVMetalTextureCache?

    private let startTime = CACurrentMediaTime()
    private let frameCounterLock = OSAllocatedUnfairLock(initialState: UInt64(0))
    private struct BlackoutState {
        var currentLevel: Float = 0.0
        var lastUpdated: CFTimeInterval = 0
    }
    private let blackoutLock = OSAllocatedUnfairLock(initialState: BlackoutState())

    /// Smoothly interpolates blackout envelope (0.45s fade in/out) across all render targets.
    public func steppedBlackoutFactor(targetOn: Bool, now: CFTimeInterval) -> Float {
        blackoutLock.withLockUnchecked { state in
            let dt = state.lastUpdated > 0 ? Float(min(0.1, max(0.0, now - state.lastUpdated))) : 0.0
            state.lastUpdated = now
            let speed: Float = 1.0 / 0.45 // 0.45 second smooth club fade
            if targetOn {
                state.currentLevel = min(1.0, state.currentLevel + dt * speed)
            } else {
                state.currentLevel = max(0.0, state.currentLevel - dt * speed)
            }
            return state.currentLevel
        }
    }

    public var totalFramesDrawn: UInt64 {
        frameCounterLock.withLockUnchecked { $0 }
    }

    public func incrementFramesDrawn() {
        frameCounterLock.withLockUnchecked { $0 &+= 1 }
    }

    public init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            NSLog("MixxxVideoDeck: Metal is unavailable on this Mac.")
            return nil
        }
        self.device = device
        self.commandQueue = queue

        do {
            let library = try device.makeLibrary(source: ShaderSource.msl, options: nil)
            guard let vert = library.makeFunction(name: "fullscreenVertex"),
                  let frag = library.makeFunction(name: "compositorFragment") else {
                NSLog("MixxxVideoDeck: Failed to locate Metal shader entry points.")
                return nil
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vert
            desc.fragmentFunction = frag
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            self.pipelineState = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            NSLog("MixxxVideoDeck: Metal shader compilation failed: %@", error.localizedDescription)
            return nil
        }

        // 1x1 black placeholder texture when a deck has no video loaded
        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        texDesc.usage = .shaderRead
        guard let placeholder = device.makeTexture(descriptor: texDesc) else { return nil }
        var blackPixel: [UInt8] = [0, 0, 0, 255]
        placeholder.replace(
            region: MTLRegionMake2D(0, 0, 1, 1),
            mipmapLevel: 0,
            withBytes: &blackPixel,
            bytesPerRow: 4
        )
        self.blackTexture = placeholder
        guard let overlayMgr = OverlayTextureManager(device: device) else { return nil }
        self.overlayManager = overlayMgr

        var cache: CVMetalTextureCache?
        let cacheStatus = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        self.textureCache = cache
        DiagLog.log("Metal init OK: device=\(device.name), textureCacheStatus=\(cacheStatus)")
    }

    public var elapsedSeconds: Float {
        Float(CACurrentMediaTime() - startTime)
    }

    /// Zero-copy GPU wrap of a `CVPixelBuffer` (`kCVPixelFormatType_32BGRA`) into an `MTLTexture`,
    /// with an automatic CPU-upload fallback if a pixel buffer lacks IOSurface/Metal backing.
    public func makeMetalTexture(from pixelBuffer: CVPixelBuffer) -> (MTLTexture, CVMetalTexture?)? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return nil }

        if let cache = textureCache {
            var cvTexOut: CVMetalTexture?
            let status = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault,
                cache,
                pixelBuffer,
                nil,
                .bgra8Unorm,
                width,
                height,
                0,
                &cvTexOut
            )
            if status == kCVReturnSuccess,
               let cvTex = cvTexOut,
               let mtlTex = CVMetalTextureGetTexture(cvTex) {
                return (mtlTex, cvTex)
            } else {
                DiagLog.log("CVMetalTextureCacheCreateTextureFromImage failed: status=\(status) \(width)x\(height)")
            }
        }

        // Fallback: upload BGRA bytes directly into a managed/shared MTLTexture
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let baseAddr = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)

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
            withBytes: baseAddr,
            bytesPerRow: bytesPerRow
        )
        return (tex, nil)
    }
}

/// `MTKViewDelegate` renderer that composites Deck 1 & Deck 2 at 60/120fps via Metal.
public final class MetalCompositorRenderer: NSObject, MTKViewDelegate {
    private let context: SharedMetalContext
    private let syncStore: LiveSyncStore
    private let deck1: VideoDeckEngine
    private let deck2: VideoDeckEngine
    private let viewMode: RenderViewMode
    private let drivesDeckSync: Bool

    public init(
        context: SharedMetalContext,
        syncStore: LiveSyncStore,
        deck1: VideoDeckEngine,
        deck2: VideoDeckEngine,
        viewMode: RenderViewMode,
        drivesDeckSync: Bool
    ) {
        self.context = context
        self.syncStore = syncStore
        self.deck1 = deck1
        self.deck2 = deck2
        self.viewMode = viewMode
        self.drivesDeckSync = drivesDeckSync
        super.init()
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let renderPass = view.currentRenderPassDescriptor,
              let commandBuffer = context.commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass) else {
            return
        }

        let now = CACurrentMediaTime()
        let snapshot = syncStore.snapshot()

        // Step the video engines only from the primary driver renderer so we never double-seek
        let pb1: CVPixelBuffer?
        let pb2: CVPixelBuffer?
        if drivesDeckSync {
            pb1 = deck1.stepAndAcquirePixelBuffer(syncState: snapshot.deck1, hostTime: now)
            pb2 = deck2.stepAndAcquirePixelBuffer(syncState: snapshot.deck2, hostTime: now)
        } else {
            pb1 = deck1.latestPixelBuffer()
            pb2 = deck2.latestPixelBuffer()
        }

        // Retain CVMetalTexture references until command buffer completes
        var retainedCVTex1: CVMetalTexture?
        var retainedCVTex2: CVMetalTexture?

        var tex1: MTLTexture = context.blackTexture
        var tex2: MTLTexture = context.blackTexture
        var aspect1: Float = 16.0 / 9.0
        var aspect2: Float = 16.0 / 9.0
        var has1: Int32 = 0
        var has2: Int32 = 0

        if let pb1, let (mtl1, cv1) = context.makeMetalTexture(from: pb1) {
            tex1 = mtl1
            retainedCVTex1 = cv1
            aspect1 = Float(mtl1.width) / max(1.0, Float(mtl1.height))
            has1 = 1
        }

        if let pb2, let (mtl2, cv2) = context.makeMetalTexture(from: pb2) {
            tex2 = mtl2
            retainedCVTex2 = cv2
            aspect2 = Float(mtl2.width) / max(1.0, Float(mtl2.height))
            has2 = 1
        }

        let drawableW = max(1.0, Float(view.drawableSize.width))
        let drawableH = max(1.0, Float(view.drawableSize.height))

        let beatDecay1 = max(0.0, Float(1.0 - (now - snapshot.deck1.lastBeatTime) / 0.22))
        let beatDecay2 = max(0.0, Float(1.0 - (now - snapshot.deck2.lastBeatTime) / 0.22))

        var uniforms = CompositorUniforms(
            crossfader: snapshot.crossfader,
            deck1Gain: snapshot.deck1.volume,
            deck2Gain: snapshot.deck2.volume,
            transitionType: Int32(snapshot.activeTransition.rawValue),
            transitionParam: snapshot.transitionParam,
            fxMode: Int32(snapshot.fxMode.rawValue),
            viewMode: viewMode.rawValue,
            deck1Filter: snapshot.deck1.filterKnob,
            deck2Filter: snapshot.deck2.filterKnob,
            deck1BeatDecay: snapshot.deck1.lastBeatTime > 0 ? beatDecay1 : 0.0,
            deck2BeatDecay: snapshot.deck2.lastBeatTime > 0 ? beatDecay2 : 0.0,
            timeSeconds: context.elapsedSeconds,
            outputAspect: drawableW / drawableH,
            deck1Aspect: aspect1,
            deck2Aspect: aspect2,
            deck1HasVideo: has1,
            deck2HasVideo: has2,
            linkChannelFaders: snapshot.respectChannelVolumes ? 1 : 0,
            fxAmount: snapshot.fxAmount,
            fxParam: snapshot.fxParam,
            linkFilterToFX: snapshot.linkFilterToFX ? 1 : 0,
            pad0: 0,
            pad1: 0,
            pad2: 0
        )

        // Resolve Logo, Text/Ticker/Now-Playing, and Live Camera GPU textures
        let ovCfg = snapshot.overlay
        let (logoTex, logoAspect, hasLogoTex) = context.overlayManager.currentLogoTexture()
        let textState = context.overlayManager.resolveTextRenderState(config: ovCfg, now: now)

        var retainedCVCam: CVMetalTexture?
        var camTex: MTLTexture = context.blackTexture
        var camAspect: Float = 16.0 / 9.0
        var hasCamTex: Bool = false
        if ovCfg.cameraEnabled, let camPB = context.liveCamera.latestPixelBuffer(),
           let (mtlCam, cvCam) = context.makeMetalTexture(from: camPB) {
            camTex = mtlCam
            retainedCVCam = cvCam
            camAspect = Float(mtlCam.width) / max(1.0, Float(mtlCam.height))
            hasCamTex = true
        }

        let blackout = context.steppedBlackoutFactor(targetOn: snapshot.blackoutTarget, now: now)
        let d1VisActive: Int32 = (has1 == 0 && (snapshot.deck1.isTrackLoaded || snapshot.deck1.isPlaying)) ? 1 : 0
        let d2VisActive: Int32 = (has2 == 0 && (snapshot.deck2.isTrackLoaded || snapshot.deck2.isPlaying)) ? 1 : 0

        var overlayUniforms = OverlayUniforms(
            borderFillEnabled: ovCfg.borderFillEnabled ? 1 : 0,
            logoEnabled: (ovCfg.logoEnabled && hasLogoTex) ? 1 : 0,
            logoChannel: Int32(ovCfg.logoChannel.rawValue),
            logoOpacity: ovCfg.logoOpacity,
            logoScale: ovCfg.logoScale,
            logoPosX: ovCfg.logoPosX,
            logoPosY: ovCfg.logoPosY,
            logoAspect: logoAspect,
            logoBeatBounce: ovCfg.logoBeatBounce ? 1 : 0,
            textEnabled: textState.enabled ? 1 : 0,
            textOpacity: textState.opacity,
            textScale: textState.scale,
            textPosX: textState.posX,
            textPosY: textState.posY,
            textScrollSpeed: textState.scrollSpeed,
            textAspect: textState.aspect,
            visualizerMode: Int32(snapshot.fallbackVisualizer.rawValue),
            deck1VisActive: d1VisActive,
            deck2VisActive: d2VisActive,
            blackoutFactor: blackout,
            cameraEnabled: (ovCfg.cameraEnabled && hasCamTex) ? 1 : 0,
            cameraFullScreen: ovCfg.cameraFullScreen ? 1 : 0,
            cameraOpacity: ovCfg.cameraOpacity,
            cameraScale: ovCfg.cameraScale,
            cameraPosX: ovCfg.cameraPosX,
            cameraPosY: ovCfg.cameraPosY,
            cameraAspect: camAspect,
            pad0: 0
        )

        encoder.setRenderPipelineState(context.pipelineState)
        encoder.setFragmentTexture(tex1, index: 0)
        encoder.setFragmentTexture(tex2, index: 1)
        encoder.setFragmentTexture(logoTex, index: 2)
        encoder.setFragmentTexture(textState.texture, index: 3)
        encoder.setFragmentTexture(camTex, index: 4)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CompositorUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&overlayUniforms, length: MemoryLayout<OverlayUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        // Keep CVMetalTexture objects alive until GPU finishes sampling
        let keepAlive1 = retainedCVTex1
        let keepAlive2 = retainedCVTex2
        let keepAliveCam = retainedCVCam
        commandBuffer.addCompletedHandler { _ in
            _ = keepAlive1
            _ = keepAlive2
            _ = keepAliveCam
        }

        commandBuffer.present(drawable)
        commandBuffer.commit()
        context.incrementFramesDrawn()

        if let cache = context.textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
    }
}
