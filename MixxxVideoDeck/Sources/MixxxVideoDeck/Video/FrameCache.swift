import CoreVideo
import Foundation
import os

/// Thread-safe sliding-window `CVPixelBuffer` RAM cache leveraging Apple Silicon unified memory.
/// Copies incoming `AVPlayerItemVideoOutput` buffers into dedicated IOSurface-backed buffers
/// so `AVPlayerItemVideoOutput`'s small internal buffer pool is NEVER starved.
public final class FrameCache: @unchecked Sendable {
    private struct Storage {
        var frames: [Int: CVPixelBuffer] = [:]
        var accessOrder: [Int] = []
        var hits: UInt64 = 0
        var misses: UInt64 = 0
    }

    private let maxFrames: Int
    private let lock = OSAllocatedUnfairLock(initialState: Storage())

    /// Default 120 frames (~4 seconds of 30fps 1080p BGRA frames ≈ ~950MB max per deck).
    public init(maxFrames: Int = 120) {
        self.maxFrames = max(16, maxFrames)
    }

    /// Looks up exact frame index or nearest frame within `tolerance` frames.
    public func frame(forIndex index: Int, tolerance: Int = 1) -> CVPixelBuffer? {
        lock.withLockUnchecked { storage in
            if let exact = storage.frames[index] {
                storage.hits &+= 1
                touch(index, in: &storage)
                return exact
            }
            if tolerance > 0 {
                for delta in 1...tolerance {
                    if let nearby = storage.frames[index - delta] {
                        storage.hits &+= 1
                        touch(index - delta, in: &storage)
                        return nearby
                    }
                    if let nearby = storage.frames[index + delta] {
                        storage.hits &+= 1
                        touch(index + delta, in: &storage)
                        return nearby
                    }
                }
            }
            storage.misses &+= 1
            return nil
        }
    }

    /// Stores an independent IOSurface-backed copy of `sourceBuffer` so the caller's
    /// `AVPlayerItemVideoOutput` pooled buffer can be immediately returned to AVFoundation.
    public func storeCopy(of sourceBuffer: CVPixelBuffer, forIndex index: Int) {
        // Avoid duplicating work if we already cached this exact frame index
        let alreadyExists = lock.withLockUnchecked { $0.frames[index] != nil }
        if alreadyExists {
            lock.withLockUnchecked { touch(index, in: &$0) }
            return
        }

        guard let ownedCopy = Self.makeIndependentCopy(of: sourceBuffer) else { return }

        lock.withLockUnchecked { storage in
            storage.frames[index] = ownedCopy
            touch(index, in: &storage)

            while storage.accessOrder.count > maxFrames {
                let oldest = storage.accessOrder.removeFirst()
                storage.frames.removeValue(forKey: oldest)
            }
        }
    }

    /// Stores an already-owned buffer (e.g. poster frame we allocated ourselves).
    public func storeOwned(_ pixelBuffer: CVPixelBuffer, forIndex index: Int) {
        lock.withLockUnchecked { storage in
            storage.frames[index] = pixelBuffer
            touch(index, in: &storage)

            while storage.accessOrder.count > maxFrames {
                let oldest = storage.accessOrder.removeFirst()
                storage.frames.removeValue(forKey: oldest)
            }
        }
    }

    public func clear() {
        lock.withLockUnchecked { storage in
            storage.frames.removeAll(keepingCapacity: false)
            storage.accessOrder.removeAll(keepingCapacity: false)
        }
    }

    public var count: Int {
        lock.withLockUnchecked { $0.frames.count }
    }

    private func touch(_ index: Int, in storage: inout Storage) {
        if let pos = storage.accessOrder.lastIndex(of: index) {
            storage.accessOrder.remove(at: pos)
        }
        storage.accessOrder.append(index)
    }

    /// Allocates a Metal-compatible IOSurface BGRA pixel buffer and copies rows via `memcpy`.
    public static func makeIndependentCopy(of src: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(src)
        let height = CVPixelBufferGetHeight(src)
        let format = CVPixelBufferGetPixelFormatType(src)
        guard width > 0, height > 0 else { return nil }

        let attrs: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var dstOut: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            format,
            attrs as CFDictionary,
            &dstOut
        )
        guard status == kCVReturnSuccess, let dst = dstOut else { return nil }

        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }

        guard let srcBase = CVPixelBufferGetBaseAddress(src),
              let dstBase = CVPixelBufferGetBaseAddress(dst) else {
            return nil
        }

        let srcBPR = CVPixelBufferGetBytesPerRow(src)
        let dstBPR = CVPixelBufferGetBytesPerRow(dst)
        if srcBPR == dstBPR {
            memcpy(dstBase, srcBase, srcBPR * height)
        } else {
            let copyBytes = min(srcBPR, dstBPR)
            for row in 0..<height {
                memcpy(dstBase.advanced(by: row * dstBPR), srcBase.advanced(by: row * srcBPR), copyBytes)
            }
        }
        return dst
    }
}
