@preconcurrency import AVFoundation
import CryptoKit
import Foundation

/// Background Apple Silicon hardware transcoder that converts long-GOP H.264/HEVC MP4s
/// into intra-frame Apple ProRes 422 Proxy `.mov` files (video-only) in `/tmp/MixxxVideoCache`.
/// ProRes is all-I-frame, allowing <5ms reverse and forward scratching on Apple Silicon.
public final class ProResTranscoder {
    public static let cacheDirectory = URL(fileURLWithPath: "/tmp/MixxxVideoCache", isDirectory: true)
    /// Rolling LRU disk cap (4 GB) so long live sets never bloat `/tmp`.
    public static let maxCacheBytes: UInt64 = 4 * 1024 * 1024 * 1024

    private let workQueue = DispatchQueue(label: "com.mixxxvideodeck.prores", qos: .utility)

    public init() {
        try? FileManager.default.createDirectory(at: Self.cacheDirectory, withIntermediateDirectories: true)
        Self.enforceCacheBudget(excluding: [])
    }

    /// Touches a cached ProRes `.mov` file's modification date so LRU keeps recently played tracks.
    public static func touchCacheFile(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    /// Evicts oldest ProRes cache files when `/tmp/MixxxVideoCache` exceeds `maxCacheBytes`.
    public static func enforceCacheBudget(excluding protectedPaths: Set<String> = []) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        struct CachedFile {
            let url: URL
            let size: UInt64
            let mtime: Date
        }

        var files: [CachedFile] = []
        var totalBytes: UInt64 = 0

        for url in urls where url.pathExtension.lowercased() == "mov" {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = UInt64(max(0, vals?.fileSize ?? 0))
            let mtime = vals?.contentModificationDate ?? .distantPast
            files.append(CachedFile(url: url, size: size, mtime: mtime))
            totalBytes &+= size
        }

        guard totalBytes > maxCacheBytes else { return }

        // Delete oldest files first while never removing currently loaded decks
        files.sort { $0.mtime < $1.mtime }
        var removedCount = 0
        for file in files {
            if totalBytes <= maxCacheBytes { break }
            if protectedPaths.contains(file.url.standardizedFileURL.path) { continue }
            if (try? fm.removeItem(at: file.url)) != nil {
                totalBytes = totalBytes > file.size ? (totalBytes - file.size) : 0
                removedCount += 1
            }
        }
        if removedCount > 0 {
            DiagLog.log("ProResTranscoder LRU evicted \(removedCount) old cache file(s); remaining ~\(totalBytes / (1024 * 1024)) MB")
        }
    }

    /// Clears all cached ProRes files not currently protected.
    public static func clearCache(excluding protectedPaths: Set<String> = []) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) else { return }
        for url in urls where !protectedPaths.contains(url.standardizedFileURL.path) {
            try? fm.removeItem(at: url)
        }
    }

    /// Returns total disk footprint of `/tmp/MixxxVideoCache` in megabytes.
    public static func currentCacheSizeMB() -> Double {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0.0 }
        var totalBytes: UInt64 = 0
        for url in urls where url.pathExtension.lowercased() == "mov" {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            totalBytes &+= UInt64(max(0, size))
        }
        return Double(totalBytes) / (1024.0 * 1024.0)
    }

    public final class JobToken: @unchecked Sendable {
        private let lock = NSLock()
        private var _isCancelled = false

        public var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _isCancelled
        }

        public func cancel() {
            lock.lock()
            _isCancelled = true
            lock.unlock()
        }
    }

    /// Resolves Finder file-reference URLs (`file:///.file/id=...`) and symlinks to a real file path URL.
    public static func resolveFileURL(_ url: URL) -> URL {
        let pathURL = (url as NSURL).filePathURL ?? url
        return pathURL.standardizedFileURL
    }

    /// Computes a deterministic cache URL based on file path + size + modification date.
    public static func cacheURL(for sourceURL: URL) -> URL {
        let resolved = resolveFileURL(sourceURL)
        let attrs = (try? FileManager.default.attributesOfItem(atPath: resolved.path)) ?? [:]
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let fingerprint = "\(resolved.path)|\(size)|\(Int64(mtime))"
        let digest = SHA256.hash(data: Data(fingerprint.utf8))
        let hex = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        let stem = resolved.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "/", with: "_")
            .prefix(32)
        return cacheDirectory.appendingPathComponent("\(stem)_\(hex)_prores.mov")
    }

    /// Starts (or reuses cached) ProRes 422 Proxy transcode in the background.
    @discardableResult
    public func transcodeIfNeeded(
        sourceURL: URL,
        progress: @escaping @Sendable (Double) -> Void,
        completion: @escaping @Sendable (Result<URL, Error>) -> Void
    ) -> JobToken {
        let token = JobToken()
        let resolvedSource = Self.resolveFileURL(sourceURL)

        Task.detached(priority: .utility) {
            do {
                try FileManager.default.createDirectory(at: Self.cacheDirectory, withIntermediateDirectories: true)

                guard FileManager.default.fileExists(atPath: resolvedSource.path) else {
                    throw TranscodeError.fileNotFound(resolvedSource.path)
                }

                let asset = AVURLAsset(url: resolvedSource)
                let isReadable = try await asset.load(.isReadable)
                guard isReadable else {
                    throw TranscodeError.unreadableMedia
                }

                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                guard let videoTrack = videoTracks.first else {
                    throw TranscodeError.noVideoTrack
                }

                // If source is already ProRes, no transcode needed!
                let descriptions = try await videoTrack.load(.formatDescriptions)
                let codecFourCC = descriptions.first.map { Self.fourCCString(CMFormatDescriptionGetMediaSubType($0)) } ?? "unknown"
                if let firstDesc = descriptions.first, Self.isProRes(formatDescription: firstDesc) {
                    completion(.success(resolvedSource))
                    return
                }

                let outputURL = Self.cacheURL(for: resolvedSource)
                if FileManager.default.fileExists(atPath: outputURL.path) {
                    Self.touchCacheFile(outputURL)
                    completion(.success(outputURL))
                    return
                }

                let tempURL = outputURL.deletingPathExtension().appendingPathExtension("tmp.mov")
                try? FileManager.default.removeItem(at: tempURL)

                let naturalSize = try await videoTrack.load(.naturalSize)
                let preferredTransform = try await videoTrack.load(.preferredTransform)
                let duration = try await asset.load(.duration)
                let durationSec = max(0.001, CMTimeGetSeconds(duration))

                // Cap transcode resolution to 1920x1080 max (even dimensions) for ultra-fast ProRes Proxy scrub latency
                let targetSize = Self.cappedSize(naturalSize, maxWidth: 1920, maxHeight: 1080)

                let reader = try AVAssetReader(asset: asset)
                // Decode at native track dimensions into 32BGRA; AVAssetWriter handles scaling to targetSize cleanly.
                let readerOutputSettings: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ]
                let readerOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: readerOutputSettings)
                readerOutput.alwaysCopiesSampleData = false
                guard reader.canAdd(readerOutput) else {
                    throw TranscodeError.readerSetupFailed(codecFourCC)
                }
                reader.add(readerOutput)

                let writer = try AVAssetWriter(outputURL: tempURL, fileType: .mov)
                let writerSettings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.proRes422Proxy,
                    AVVideoWidthKey: Int(targetSize.width),
                    AVVideoHeightKey: Int(targetSize.height),
                    AVVideoScalingModeKey: AVVideoScalingModeResizeAspect
                ]
                let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: writerSettings)
                writerInput.expectsMediaDataInRealTime = false
                writerInput.transform = preferredTransform

                guard writer.canAdd(writerInput) else {
                    throw TranscodeError.writerSetupFailed
                }
                writer.add(writerInput)

                guard reader.startReading() else {
                    throw reader.error ?? TranscodeError.readerSetupFailed(codecFourCC)
                }
                guard writer.startWriting() else {
                    throw writer.error ?? TranscodeError.writerSetupFailed
                }
                writer.startSession(atSourceTime: .zero)

                final class PipelineBox: @unchecked Sendable {
                    let reader: AVAssetReader
                    let readerOutput: AVAssetReaderTrackOutput
                    let writer: AVAssetWriter
                    let writerInput: AVAssetWriterInput
                    var lastReportedProgress = -1.0
                    var finished = false

                    init(
                        reader: AVAssetReader,
                        readerOutput: AVAssetReaderTrackOutput,
                        writer: AVAssetWriter,
                        writerInput: AVAssetWriterInput
                    ) {
                        self.reader = reader
                        self.readerOutput = readerOutput
                        self.writer = writer
                        self.writerInput = writerInput
                    }
                }

                let box = PipelineBox(reader: reader, readerOutput: readerOutput, writer: writer, writerInput: writerInput)

                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    box.writerInput.requestMediaDataWhenReady(on: self.workQueue) {
                        guard !box.finished else { return }

                        while box.writerInput.isReadyForMoreMediaData {
                            if token.isCancelled {
                                box.finished = true
                                box.reader.cancelReading()
                                box.writerInput.markAsFinished()
                                box.writer.cancelWriting()
                                try? FileManager.default.removeItem(at: tempURL)
                                cont.resume(throwing: CancellationError())
                                return
                            }

                            if let sampleBuffer = box.readerOutput.copyNextSampleBuffer() {
                                let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
                                if pts.isFinite && pts >= 0 {
                                    let p = min(0.99, max(0.0, pts / durationSec))
                                    if p - box.lastReportedProgress >= 0.02 {
                                        box.lastReportedProgress = p
                                        progress(p)
                                    }
                                }
                                if !box.writerInput.append(sampleBuffer) {
                                    box.finished = true
                                    box.reader.cancelReading()
                                    box.writer.cancelWriting()
                                    try? FileManager.default.removeItem(at: tempURL)
                                    cont.resume(throwing: box.writer.error ?? TranscodeError.appendFailed)
                                    return
                                }
                            } else {
                                box.finished = true
                                box.writerInput.markAsFinished()
                                if box.reader.status == .failed {
                                    box.writer.cancelWriting()
                                    try? FileManager.default.removeItem(at: tempURL)
                                    let detail = box.reader.error?.localizedDescription ?? "decode failed"
                                    cont.resume(throwing: TranscodeError.readerFailed("\(detail) [codec: \(codecFourCC)]"))
                                } else {
                                    box.writer.finishWriting {
                                        if box.writer.status == .completed {
                                            cont.resume(returning: ())
                                        } else {
                                            try? FileManager.default.removeItem(at: tempURL)
                                            cont.resume(throwing: box.writer.error ?? TranscodeError.writerFailed)
                                        }
                                    }
                                }
                                return
                            }
                        }
                    }
                }

                // Atomically promote temp file to final cache path and enforce 4 GB LRU cap
                try? FileManager.default.removeItem(at: outputURL)
                try FileManager.default.moveItem(at: tempURL, to: outputURL)
                Self.enforceCacheBudget(excluding: [outputURL.standardizedFileURL.path])
                progress(1.0)
                completion(.success(outputURL))
            } catch is CancellationError {
                // Silently ignore cancelled jobs when DJ loads a new video
            } catch {
                completion(.failure(error))
            }
        }

        return token
    }

    private static func isProRes(formatDescription: CMFormatDescription) -> Bool {
        let subType = CMFormatDescriptionGetMediaSubType(formatDescription)
        let proResCodes: [FourCharCode] = [
            0x6170636F, // 'apco' ProRes 422 Proxy
            0x61706373, // 'apcs' ProRes 422 LT
            0x6170636E, // 'apcn' ProRes 422
            0x61706368, // 'apch' ProRes 422 HQ
            0x61703468, // 'ap4h' ProRes 4444
            0x61703478  // 'ap4x' ProRes 4444 XQ
        ]
        return proResCodes.contains(subType)
    }

    private static func cappedSize(_ size: CGSize, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
        let w = abs(size.width)
        let h = abs(size.height)
        guard w > 0, h > 0 else { return CGSize(width: 1280, height: 720) }
        let scale = min(1.0, min(maxWidth / w, maxHeight / h))
        let outW = max(2, Int((w * scale) / 2.0) * 2)
        let outH = max(2, Int((h * scale) / 2.0) * 2)
        return CGSize(width: outW, height: outH)
    }

    public static func fourCCString(_ code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? String(format: "0x%08x", code)
    }

    public enum TranscodeError: LocalizedError {
        case fileNotFound(String)
        case unreadableMedia
        case noVideoTrack
        case readerSetupFailed(String)
        case writerSetupFailed
        case appendFailed
        case readerFailed(String)
        case writerFailed

        public var errorDescription: String? {
            switch self {
            case .fileNotFound(let p): return "File not found: \(p)"
            case .unreadableMedia: return "Unsupported codec/container (AVFoundation requires H.264, HEVC, VP9, AV1, or ProRes)."
            case .noVideoTrack: return "No video track found in media file."
            case .readerSetupFailed(let c): return "Could not configure AVAssetReader [codec: \(c)]."
            case .writerSetupFailed: return "Could not configure ProRes AVAssetWriter."
            case .appendFailed: return "Failed appending video frame to ProRes writer."
            case .readerFailed(let msg): return "AVAssetReader failed: \(msg)"
            case .writerFailed: return "AVAssetWriter failed finalizing ProRes cache."
            }
        }
    }
}
