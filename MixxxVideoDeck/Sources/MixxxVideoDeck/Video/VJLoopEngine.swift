@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import os
import QuartzCore

public enum VJLoopMode: Int, CaseIterable, Identifiable, Codable, Sendable {
    case off = 0
    case audioFallback = 1
    case fullOverride = 2

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .off: return "Loop Off"
        case .audioFallback: return "Audio Fallback"
        case .fullOverride: return "Override Mix"
        }
    }
}

public struct VJLoopPad: Identifiable, Equatable, Codable, Sendable {
    public let id: Int           // 0..3 (Pad 1..4)
    public var filePath: String?
    public var label: String

    public init(id: Int, filePath: String? = nil, label: String? = nil) {
        self.id = id
        self.filePath = filePath
        self.label = label ?? "Pad \(id + 1)"
    }
}

/// Seamless looping ambient VJ clip engine (`AVQueuePlayer` + `AVPlayerLooper` + `AVPlayerItemVideoOutput`).
/// Feeds a dedicated Metal texture so DJs can fire 4 quick ambient loops or automatically fill audio-only decks.
public final class VJLoopEngine: @unchecked Sendable {
    private let queuePlayer = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private var videoOutput: AVPlayerItemVideoOutput?
    private weak var attachedItem: AVPlayerItem?
    private var statusObserver: NSKeyValueObservation?

    private struct Storage {
        var currentPixelBuffer: CVPixelBuffer? = nil
        var activePadIndex: Int? = nil
        var isReady: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: Storage())

    public init() {
        queuePlayer.isMuted = true
        queuePlayer.volume = 0.0
        queuePlayer.automaticallyWaitsToMinimizeStalling = false
    }

    public func playLoop(url rawURL: URL, padIndex: Int) {
        let url = ProResTranscoder.resolveFileURL(rawURL)
        guard FileManager.default.fileExists(atPath: url.path) else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stopInternal()

            let asset = AVURLAsset(url: url)
            let templateItem = AVPlayerItem(asset: asset)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ])
            output.suppressesPlayerRendering = false

            self.videoOutput = output
            self.looper = AVPlayerLooper(player: self.queuePlayer, templateItem: templateItem)

            // Attach output to the first queued item once ready
            if let firstItem = self.queuePlayer.currentItem {
                self.attachOutput(output, to: firstItem)
            }

            self.lock.withLockUnchecked { state in
                state.activePadIndex = padIndex
                state.isReady = true
            }
            self.queuePlayer.play()
        }
    }

    public func stop() {
        DispatchQueue.main.async { [weak self] in
            self?.stopInternal()
        }
    }

    private func stopInternal() {
        statusObserver?.invalidate()
        statusObserver = nil
        queuePlayer.pause()
        looper?.disableLooping()
        looper = nil
        if let current = attachedItem, let output = videoOutput {
            current.remove(output)
        }
        attachedItem = nil
        queuePlayer.removeAllItems()
        videoOutput = nil
        lock.withLockUnchecked { state in
            state.currentPixelBuffer = nil
            state.activePadIndex = nil
            state.isReady = false
        }
    }

    private func attachOutput(_ output: AVPlayerItemVideoOutput, to item: AVPlayerItem) {
        statusObserver?.invalidate()
        attachedItem = item
        statusObserver = item.observe(\.status, options: [.initial, .new]) { observed, _ in
            if observed.status == .readyToPlay && !observed.outputs.contains(output) {
                observed.add(output)
            }
        }
    }

    /// Called from the 120Hz sync loop to pull fresh BGRA frames from the looping VJ clip.
    public func step(hostTime: CFTimeInterval) {
        guard lock.withLockUnchecked({ $0.isReady }) else { return }

        // Ensure current AVPlayerLooper replica item has a dedicated videoOutput attached
        if let current = queuePlayer.currentItem, current !== attachedItem {
            if let oldItem = attachedItem, let oldOut = videoOutput {
                oldItem.remove(oldOut)
            }
            let freshOut = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ])
            freshOut.suppressesPlayerRendering = false
            self.videoOutput = freshOut
            attachOutput(freshOut, to: current)
        }

        guard let output = videoOutput else { return }

        if queuePlayer.rate == 0 {
            queuePlayer.play()
        }

        var itemTime = output.itemTime(forHostTime: hostTime)
        if !itemTime.isValid {
            itemTime = queuePlayer.currentTime()
        }
        guard itemTime.isValid else { return }

        let existing = lock.withLockUnchecked { $0.currentPixelBuffer }
        if output.hasNewPixelBuffer(forItemTime: itemTime) || existing == nil,
           let pb = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
            let owned = FrameCache.makeIndependentCopy(of: pb) ?? pb
            lock.withLockUnchecked { $0.currentPixelBuffer = owned }
        }
    }

    public func latestPixelBuffer() -> CVPixelBuffer? {
        lock.withLockUnchecked { $0.currentPixelBuffer }
    }
}
