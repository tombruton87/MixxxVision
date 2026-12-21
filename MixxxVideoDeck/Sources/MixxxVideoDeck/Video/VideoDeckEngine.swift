@preconcurrency import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import os
import QuartzCore

public struct DeckDisplayMetadata: Sendable {
    public var title: String = "Drop MP4 / MOV here"
    public var sourceURL: URL? = nil
    public var durationSeconds: Double = 0.0
    public var currentSeconds: Double = 0.0
    public var nominalFPS: Double = 30.0
    public var cacheStatus: CacheStatus = .empty
    public var cachedFrameCount: Int = 0
    public var frameDimensions: String = ""
    public var statusNote: String? = nil
    public var syncDriftMs: Double? = nil
}

/// High-performance single-deck video playback & zero-lag scratching engine.
/// Combines:
///  1. Immediate playback of original MP4/MOV on load (+ instant poster frame)
///  2. Background Apple Silicon hardware transcode to all-I-frame ProRes 422 Proxy `.mov`
///  3. Standalone free-run playback when no live Mixxx MIDI clock is arriving, AND smooth PLL rate sync with Mixxx
///  4. Coalesced zero-tolerance seeks + sliding-window `CVPixelBuffer` RAM cache for <10ms scratching
public final class VideoDeckEngine: @unchecked Sendable {
    public let deckNumber: Int
    private let transcoder: ProResTranscoder
    private let syncStore: LiveSyncStore
    private let frameCache = FrameCache(maxFrames: 150)

    private let player: AVPlayer
    private var videoOutput: AVPlayerItemVideoOutput?
    private var itemStatusObserver: NSKeyValueObservation?
    private var currentTranscodeJob: ProResTranscoder.JobToken?

    private struct EngineState {
        var metadata = DeckDisplayMetadata()
        var currentPixelBuffer: CVPixelBuffer?
        var lastTargetSeconds: Double = -1
        var lastSeekDispatchedAt: CFTimeInterval = 0
        var isSeeking: Bool = false
        var pendingSeekTime: CMTime?
        var loadGeneration: UInt64 = 0
        var isUsingProRes: Bool = false
        var lastDeliveredFrameIndex: Int = -1
        var isPlayerItemReady: Bool = false
        var pendingManualScrubSeconds: Double? = nil
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: EngineState())
    private let seekQueue = DispatchQueue(label: "com.mixxxvideodeck.seek", qos: .userInteractive)

    public var onMetadataChanged: ((DeckDisplayMetadata) -> Void)?

    public init(deckNumber: Int, transcoder: ProResTranscoder, syncStore: LiveSyncStore) {
        self.deckNumber = deckNumber
        self.transcoder = transcoder
        self.syncStore = syncStore
        self.player = AVPlayer()
        self.player.isMuted = true
        self.player.volume = 0.0
        self.player.automaticallyWaitsToMinimizeStalling = false
        self.player.actionAtItemEnd = .pause
    }

    /// Loads a video file immediately and kicks off background ProRes 422 Proxy caching.
    public func loadVideo(url rawURL: URL, displayTitle: String? = nil) {
        let url = ProResTranscoder.resolveFileURL(rawURL)
        let cleanTitle = displayTitle ?? url.deletingPathExtension().lastPathComponent
        DiagLog.log("Deck\(deckNumber) loadVideo: \(url.path) exists=\(FileManager.default.fileExists(atPath: url.path))")

        let generation: UInt64 = stateLock.withLockUnchecked { state in
            state.loadGeneration &+= 1
            state.isSeeking = false
            state.pendingSeekTime = nil
            state.pendingManualScrubSeconds = nil
            state.lastTargetSeconds = -1
            state.lastDeliveredFrameIndex = -1
            state.isUsingProRes = false
            state.isPlayerItemReady = false
            state.currentPixelBuffer = nil
            state.metadata.title = cleanTitle
            state.metadata.sourceURL = url
            state.metadata.currentSeconds = 0.0
            state.metadata.durationSeconds = 0.0
            state.metadata.cacheStatus = .originalOnly
            state.metadata.statusNote = nil
            return state.loadGeneration
        }

        // Reset normalized position for standalone playback when loading a fresh video
        syncStore.update { state in
            if self.deckNumber == 1 {
                if CACurrentMediaTime() - state.deck1.positionUpdatedAt > 0.5 {
                    state.deck1.normalizedPosition = 0.0
                }
            } else {
                if CACurrentMediaTime() - state.deck2.positionUpdatedAt > 0.5 {
                    state.deck2.normalizedPosition = 0.0
                }
            }
        }

        currentTranscodeJob?.cancel()
        currentTranscodeJob = nil
        frameCache.clear()

        let cacheMode = syncStore.read { $0.scratchCacheMode }

        // Direct MP4 + Unified RAM Cache mode: zero transcode, zero temp disk I/O
        if cacheMode == .directRAM {
            installPlayerItem(url: url, isProRes: false, generation: generation, preservePosition: false)
            updateMetadata { meta in
                meta.cacheStatus = .originalOnly
                meta.statusNote = nil
            }
            return
        }

        // ProRes 422 Proxy LRU Cache mode:
        // 1. Check if ProRes cache already exists on disk for instant zero-transcode load
        let cachedProResURL = ProResTranscoder.cacheURL(for: url)
        let alreadyCached = FileManager.default.fileExists(atPath: cachedProResURL.path)
        let initialPlayURL = alreadyCached ? cachedProResURL : url

        if alreadyCached {
            ProResTranscoder.touchCacheFile(cachedProResURL)
        }

        installPlayerItem(url: initialPlayURL, isProRes: alreadyCached, generation: generation, preservePosition: false)

        if alreadyCached {
            updateMetadata { meta in
                meta.cacheStatus = .proResReady
                meta.statusNote = nil
            }
            return
        }

        // 2. Transcode to ProRes 422 Proxy in background while original MP4 is already playable
        updateMetadata { meta in
            meta.cacheStatus = .transcoding(progress: 0.0)
        }

        currentTranscodeJob = transcoder.transcodeIfNeeded(
            sourceURL: url,
            progress: { [weak self] p in
                guard let self else { return }
                let stillCurrent = self.stateLock.withLockUnchecked { $0.loadGeneration == generation }
                guard stillCurrent else { return }
                self.updateMetadata { meta in
                    meta.cacheStatus = .transcoding(progress: p)
                }
            },
            completion: { [weak self] result in
                guard let self else { return }
                let stillCurrent = self.stateLock.withLockUnchecked { $0.loadGeneration == generation }
                guard stillCurrent else { return }

                switch result {
                case .success(let proResURL):
                    let sameFile = (proResURL.standardizedFileURL == url.standardizedFileURL)
                    self.updateMetadata { meta in
                        meta.cacheStatus = .proResReady
                        meta.statusNote = nil
                    }
                    if !sameFile {
                        self.installPlayerItem(url: proResURL, isProRes: true, generation: generation, preservePosition: true)
                    } else {
                        self.stateLock.withLockUnchecked { $0.isUsingProRes = true }
                    }
                case .failure(let error):
                    let msg = error.localizedDescription
                    NSLog("MixxxVideoDeck [Deck %d]: ProRes transcode failed: %@", self.deckNumber, msg)
                    self.updateMetadata { meta in
                        meta.cacheStatus = .failed(msg)
                        meta.statusNote = "ProRes skipped: \(msg)"
                    }
                }
            }
        )
    }

    /// Triggered by the standalone UI scrub slider.
    public func requestManualScrub(normalized01: Double) {
        let clamped = min(1.0, max(0.0, normalized01))
        stateLock.withLockUnchecked { state in
            let dur = state.metadata.durationSeconds
            if dur > 0.05 {
                state.pendingManualScrubSeconds = clamped * dur
            }
        }
        syncStore.update { state in
            if self.deckNumber == 1 {
                state.deck1.normalizedPosition = clamped
            } else {
                state.deck2.normalizedPosition = clamped
            }
        }
    }

    public func unload() {
        currentTranscodeJob?.cancel()
        currentTranscodeJob = nil
        frameCache.clear()

        stateLock.withLockUnchecked { state in
            state.loadGeneration &+= 1
            state.currentPixelBuffer = nil
            state.isSeeking = false
            state.pendingSeekTime = nil
            state.pendingManualScrubSeconds = nil
            state.isPlayerItemReady = false
            state.metadata = DeckDisplayMetadata()
        }

        DispatchQueue.main.async { [weak self] in
            self?.itemStatusObserver?.invalidate()
            self?.itemStatusObserver = nil
            self?.player.pause()
            self?.player.replaceCurrentItem(with: nil)
            self?.videoOutput = nil
        }
        notifyMetadata()
    }

    private func installPlayerItem(url: URL, isProRes: Bool, generation: UInt64, preservePosition: Bool) {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }

            let isPlayable = (try? await asset.load(.isPlayable)) ?? false
            let durationCM = (try? await asset.load(.duration)) ?? .zero
            let durationSec = max(0.0, CMTimeGetSeconds(durationCM))
            var fps = 30.0
            var codecTag = ""
            if let videoTrack = try? await asset.loadTracks(withMediaType: .video).first {
                if let nominal = try? await videoTrack.load(.nominalFrameRate), nominal > 1.0 {
                    fps = Double(nominal)
                }
                if let desc = (try? await videoTrack.load(.formatDescriptions))?.first {
                    codecTag = ProResTranscoder.fourCCString(CMFormatDescriptionGetMediaSubType(desc))
                }
            }

            if !isPlayable || durationSec <= 0.0 {
                let codecNote = codecTag.isEmpty ? "" : " [codec: \(codecTag)]"
                self.updateMetadata { meta in
                    meta.statusNote = "AVFoundation cannot decode this file\(codecNote). Convert to H.264/HEVC MP4 or ProRes MOV."
                }
            }

            DiagLog.log("Deck\(self.deckNumber) installPlayerItem(\(isProRes ? "ProRes" : "orig")): playable=\(isPlayable) dur=\(String(format: "%.2f", durationSec)) fps=\(String(format: "%.2f", fps)) codec=\(codecTag)")

            // Generate an immediate frame-0 poster CVPixelBuffer so the monitor displays instantly on load
            if !preservePosition, let posterPB = Self.extractPosterPixelBuffer(from: asset, deck: self.deckNumber) {
                let stillValid = self.stateLock.withLockUnchecked { $0.loadGeneration == generation }
                if stillValid {
                    let w = CVPixelBufferGetWidth(posterPB)
                    let h = CVPixelBufferGetHeight(posterPB)
                    DiagLog.log("Deck\(self.deckNumber) poster OK: \(w)x\(h)")
                    self.frameCache.storeOwned(posterPB, forIndex: 0)
                    let cacheCount = self.frameCache.count
                    self.stateLock.withLockUnchecked { state in
                        if state.currentPixelBuffer == nil {
                            state.currentPixelBuffer = posterPB
                            state.metadata.frameDimensions = "\(w)×\(h)"
                        }
                        state.metadata.cachedFrameCount = cacheCount
                    }
                }
            }

            let stillCurrent = self.stateLock.withLockUnchecked { $0.loadGeneration == generation }
            guard stillCurrent else { return }

            // Use the exact documented BGRA attribute dictionary for AVPlayerItemVideoOutput.
            // Do NOT set suppressesPlayerRendering=true or add before readyToPlay, which can stall frame vending on macOS.
            let pixelBufferAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ]
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: pixelBufferAttrs)
            output.suppressesPlayerRendering = false

            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 1.0

            let resolvedFPS = fps

            await MainActor.run {
                let stillValid = self.stateLock.withLockUnchecked { $0.loadGeneration == generation }
                guard stillValid else { return }

                let previousTime = preservePosition ? self.player.currentTime() : .zero
                let previousRate = preservePosition ? self.player.rate : 0.0

                self.itemStatusObserver?.invalidate()
                self.videoOutput = output
                self.player.replaceCurrentItem(with: item)

                self.stateLock.withLockUnchecked { state in
                    state.isUsingProRes = isProRes
                    state.isSeeking = false
                    state.pendingSeekTime = nil
                    state.isPlayerItemReady = (item.status == .readyToPlay)
                    state.metadata.durationSeconds = durationSec
                    state.metadata.nominalFPS = resolvedFPS
                }

                self.itemStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
                    guard let self else { return }
                    switch observedItem.status {
                    case .readyToPlay:
                        if !observedItem.outputs.contains(output) {
                            observedItem.add(output)
                        }
                        DiagLog.log("Deck\(self.deckNumber) AVPlayerItem readyToPlay (outputs=\(observedItem.outputs.count))")
                        self.stateLock.withLockUnchecked { $0.isPlayerItemReady = true }
                        if preservePosition && previousTime.isValid && CMTimeGetSeconds(previousTime) > 0 {
                            self.player.seek(to: previousTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                                if previousRate != 0 {
                                    self?.player.rate = previousRate
                                }
                            }
                        } else {
                            self.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                        }
                    case .failed:
                        let errMsg = observedItem.error?.localizedDescription ?? "Unknown playback error"
                        DiagLog.log("Deck\(self.deckNumber) AVPlayerItem FAILED: \(errMsg)")
                        NSLog("MixxxVideoDeck [Deck %d]: AVPlayerItem failed: %@", self.deckNumber, errMsg)
                        self.updateMetadata { meta in
                            meta.statusNote = "Playback failed: \(errMsg)"
                        }
                    default:
                        break
                    }
                }

                self.notifyMetadata()
            }
        }
    }

    // MARK: - Real-Time Sync & Frame Acquisition (called from 60/120fps Metal Render Loop)

    public func stepAndAcquirePixelBuffer(syncState: SingleDeckSyncState, hostTime: CFTimeInterval) -> CVPixelBuffer? {
        let (duration, fps, prevTarget, existingBuffer, isProRes, isReady, manualScrubSec) = stateLock.withLockUnchecked { state in
            let scrub = state.pendingManualScrubSeconds
            state.pendingManualScrubSeconds = nil
            return (
                state.metadata.durationSeconds,
                state.metadata.nominalFPS,
                state.lastTargetSeconds,
                state.currentPixelBuffer,
                state.isUsingProRes,
                state.isPlayerItemReady,
                scrub
            )
        }

        guard duration > 0.05, isReady, let output = videoOutput else {
            return existingBuffer
        }

        // Determine whether Mixxx is actively driving this deck over IAC MIDI
        let hasLiveMIDIClock = syncState.positionUpdatedAt > 0 && (hostTime - syncState.positionUpdatedAt) < 0.35

        // --- PATH A: Standalone Free-Run Playback (no Mixxx MIDI clock arriving) ---
        if !hasLiveMIDIClock {
            // Handle user dragging the standalone scrub slider
            if let scrubSec = manualScrubSec {
                let clampedScrub = min(max(0.0, scrubSec), max(0.0, duration - 0.001))
                let frameIdx = Int(round(clampedScrub * fps))
                stateLock.withLockUnchecked { state in
                    state.lastTargetSeconds = clampedScrub
                    state.metadata.currentSeconds = clampedScrub
                    state.metadata.cachedFrameCount = frameCache.count
                }
                if let cached = frameCache.frame(forIndex: frameIdx, tolerance: 0) {
                    stateLock.withLockUnchecked { $0.currentPixelBuffer = cached }
                    requestCoalescedSeek(toSeconds: clampedScrub, isProRes: isProRes, now: hostTime)
                    return cached
                }
                requestCoalescedSeek(toSeconds: clampedScrub, isProRes: isProRes, now: hostTime)
                return existingBuffer
            }

            if syncState.isPlaying {
                let desiredRate = Float(max(0.25, min(2.0, syncState.rateRatio)))
                let currentSec = CMTimeGetSeconds(player.currentTime())

                // Loop back to start if standalone test video reached the end
                if currentSec.isFinite && currentSec >= duration - 0.04 {
                    player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                }

                if abs(player.rate - desiredRate) > 0.015 {
                    player.rate = desiredRate
                }

                // Read decoded frame from AVPlayerItemVideoOutput
                var itemTime = output.itemTime(forHostTime: hostTime)
                if !itemTime.isValid {
                    itemTime = player.currentTime()
                }

                var freshPB: CVPixelBuffer? = nil
                if itemTime.isValid && (output.hasNewPixelBuffer(forItemTime: itemTime) || existingBuffer == nil) {
                    freshPB = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil)
                }
                if freshPB == nil {
                    let pt = player.currentTime()
                    if pt.isValid && output.hasNewPixelBuffer(forItemTime: pt) {
                        freshPB = output.copyPixelBuffer(forItemTime: pt, itemTimeForDisplay: nil)
                    }
                }

                let liveSec = currentSec.isFinite ? min(duration, max(0.0, currentSec)) : 0.0
                let liveNorm = liveSec / duration

                // Mirror standalone playback position back to UI slider
                syncStore.update { state in
                    if self.deckNumber == 1 {
                        state.deck1.normalizedPosition = liveNorm
                    } else {
                        state.deck2.normalizedPosition = liveNorm
                    }
                }

                stateLock.withLockUnchecked { state in
                    state.lastTargetSeconds = liveSec
                    state.metadata.currentSeconds = liveSec
                    state.metadata.cachedFrameCount = frameCache.count
                    state.metadata.syncDriftMs = nil
                }

                if let pb = freshPB {
                    let frameIdx = Int(round(liveSec * fps))
                    let owned = FrameCache.makeIndependentCopy(of: pb) ?? pb
                    frameCache.storeOwned(owned, forIndex: frameIdx)
                    let w = CVPixelBufferGetWidth(owned)
                    let h = CVPixelBufferGetHeight(owned)
                    stateLock.withLockUnchecked { state in
                        state.currentPixelBuffer = owned
                        state.lastDeliveredFrameIndex = frameIdx
                        state.metadata.frameDimensions = "\(w)×\(h)"
                    }
                    return owned
                }
                return existingBuffer
            } else {
                // Standalone paused: keep player paused and pull any newly seeked frame
                if player.rate != 0.0 {
                    player.rate = 0.0
                }
                let pt = player.currentTime()
                if pt.isValid, (output.hasNewPixelBuffer(forItemTime: pt) || existingBuffer == nil),
                   let pb = output.copyPixelBuffer(forItemTime: pt, itemTimeForDisplay: nil) {
                    let sec = CMTimeGetSeconds(pt)
                    let frameIdx = sec.isFinite ? Int(round(sec * fps)) : 0
                    let owned = FrameCache.makeIndependentCopy(of: pb) ?? pb
                    frameCache.storeOwned(owned, forIndex: frameIdx)
                    let w = CVPixelBufferGetWidth(owned)
                    let h = CVPixelBufferGetHeight(owned)
                    stateLock.withLockUnchecked { state in
                        state.currentPixelBuffer = owned
                        state.lastDeliveredFrameIndex = frameIdx
                        if sec.isFinite { state.metadata.currentSeconds = sec }
                        state.metadata.cachedFrameCount = frameCache.count
                        state.metadata.frameDimensions = "\(w)×\(h)"
                    }
                    return owned
                }
                return existingBuffer
            }
        }

        // --- PATH B: Live Mixxx IAC MIDI Sync Mode (50Hz 14-bit Pitch Bend) ---
        let latencyOffsetSec = syncStore.read { $0.avLatencyOffsetMs / 1000.0 }
        var targetSeconds = syncState.normalizedPosition * duration + latencyOffsetSec
        if syncState.isPlaying {
            let elapsedSinceMIDI = min(0.08, max(0.0, hostTime - syncState.positionUpdatedAt))
            targetSeconds = min(duration - 0.001, max(0.0, targetSeconds + elapsedSinceMIDI * syncState.rateRatio))
        }
        targetSeconds = min(max(0.0, targetSeconds), max(0.0, duration - 0.001))

        let targetFrameIndex = Int(round(targetSeconds * fps))
        let playerTimeSec = CMTimeGetSeconds(player.currentTime())
        let drift = playerTimeSec.isFinite ? (targetSeconds - playerTimeSec) : 999.0

        let deltaFromPrev = prevTarget >= 0 ? (targetSeconds - prevTarget) : 0.0
        let isReversing = deltaFromPrev < -0.002
        let isLargeJump = abs(drift) > 0.14
        let isScrubbing = !syncState.isPlaying || isReversing || isLargeJump

        let clampedTargetSeconds = targetSeconds
        let measuredDriftMs: Double? = playerTimeSec.isFinite ? (drift * 1000.0) : nil
        stateLock.withLockUnchecked { state in
            state.lastTargetSeconds = clampedTargetSeconds
            state.metadata.currentSeconds = clampedTargetSeconds
            state.metadata.cachedFrameCount = frameCache.count
            state.metadata.syncDriftMs = measuredDriftMs
        }

        // 1. Steady forward MIDI playback -> smooth PLL rate lock
        if !isScrubbing {
            let baseRate = Float(max(0.25, min(2.0, syncState.rateRatio)))
            let pllCorrection: Float = abs(drift) > 0.025 ? Float(max(-0.12, min(0.12, drift * 1.2))) : 0.0
            let desiredRate = max(0.1, baseRate + pllCorrection)
            if abs(player.rate - desiredRate) > 0.015 {
                player.rate = desiredRate
            }

            let itemTime = output.itemTime(forHostTime: hostTime)
            if itemTime.isValid, (output.hasNewPixelBuffer(forItemTime: itemTime) || existingBuffer == nil),
               let pb = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
                let actualSec = CMTimeGetSeconds(itemTime)
                let frameIdx = actualSec.isFinite ? Int(round(actualSec * fps)) : targetFrameIndex
                let owned = FrameCache.makeIndependentCopy(of: pb) ?? pb
                frameCache.storeOwned(owned, forIndex: frameIdx)
                let w = CVPixelBufferGetWidth(owned)
                let h = CVPixelBufferGetHeight(owned)
                stateLock.withLockUnchecked { state in
                    state.currentPixelBuffer = owned
                    state.lastDeliveredFrameIndex = frameIdx
                    state.metadata.frameDimensions = "\(w)×\(h)"
                }
                return owned
            }
            return existingBuffer
        }

        // 2. MIDI Scratching / Backspin / Paused Scrub -> RAM FrameCache + coalesced zero-tolerance seek
        if player.rate != 0.0 {
            player.rate = 0.0
        }

        let currentItemTime = player.currentTime()
        if currentItemTime.isValid,
           (output.hasNewPixelBuffer(forItemTime: currentItemTime) || existingBuffer == nil),
           let pb = output.copyPixelBuffer(forItemTime: currentItemTime, itemTimeForDisplay: nil) {
            let actualSec = CMTimeGetSeconds(currentItemTime)
            let frameIdx = actualSec.isFinite ? Int(round(actualSec * fps)) : targetFrameIndex
            let owned = FrameCache.makeIndependentCopy(of: pb) ?? pb
            frameCache.storeOwned(owned, forIndex: frameIdx)
            let w = CVPixelBufferGetWidth(owned)
            let h = CVPixelBufferGetHeight(owned)
            stateLock.withLockUnchecked { state in
                state.currentPixelBuffer = owned
                state.lastDeliveredFrameIndex = frameIdx
                state.metadata.frameDimensions = "\(w)×\(h)"
            }
        }

        if let cachedPB = frameCache.frame(forIndex: targetFrameIndex, tolerance: 0) {
            stateLock.withLockUnchecked { state in
                state.currentPixelBuffer = cachedPB
                state.lastDeliveredFrameIndex = targetFrameIndex
            }
            if abs(drift) > 0.05 {
                requestCoalescedSeek(toSeconds: clampedTargetSeconds, isProRes: isProRes, now: hostTime)
            }
            return cachedPB
        }

        if abs(drift) > (0.5 / fps) {
            requestCoalescedSeek(toSeconds: clampedTargetSeconds, isProRes: isProRes, now: hostTime)
        }

        if let nearPB = frameCache.frame(forIndex: targetFrameIndex, tolerance: 2) {
            return nearPB
        }

        return stateLock.withLockUnchecked { $0.currentPixelBuffer }
    }

    public func latestPixelBuffer() -> CVPixelBuffer? {
        stateLock.withLockUnchecked { $0.currentPixelBuffer }
    }

    public func currentMetadata() -> DeckDisplayMetadata {
        stateLock.withLockUnchecked { $0.metadata }
    }

    private func requestCoalescedSeek(toSeconds seconds: Double, isProRes: Bool, now: CFTimeInterval) {
        let cmTime = CMTime(seconds: seconds, preferredTimescale: 60000)

        let shouldDispatchNow: Bool = stateLock.withLockUnchecked { state in
            let minInterval: CFTimeInterval = isProRes ? 0.004 : 0.025
            if state.isSeeking {
                state.pendingSeekTime = cmTime
                return false
            }
            if now - state.lastSeekDispatchedAt < minInterval {
                state.pendingSeekTime = cmTime
                return false
            }
            state.isSeeking = true
            state.pendingSeekTime = nil
            state.lastSeekDispatchedAt = now
            return true
        }

        if shouldDispatchNow {
            executeSeek(cmTime)
        }
    }

    private func executeSeek(_ targetTime: CMTime) {
        seekQueue.async { [weak self] in
            guard let self else { return }
            self.player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                guard let self else { return }

                if let output = self.videoOutput {
                    let t = self.player.currentTime()
                    if t.isValid, let pb = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
                        let fps = self.stateLock.withLockUnchecked { $0.metadata.nominalFPS }
                        let sec = CMTimeGetSeconds(t)
                        let idx = sec.isFinite ? Int(round(sec * fps)) : 0
                        let owned = FrameCache.makeIndependentCopy(of: pb) ?? pb
                        self.frameCache.storeOwned(owned, forIndex: idx)
                        let w = CVPixelBufferGetWidth(owned)
                        let h = CVPixelBufferGetHeight(owned)
                        self.stateLock.withLockUnchecked { state in
                            state.currentPixelBuffer = owned
                            state.lastDeliveredFrameIndex = idx
                            state.metadata.frameDimensions = "\(w)×\(h)"
                        }
                    }
                }

                let nextPending: CMTime? = self.stateLock.withLockUnchecked { state in
                    if let pending = state.pendingSeekTime {
                        state.pendingSeekTime = nil
                        state.lastSeekDispatchedAt = CACurrentMediaTime()
                        return pending
                    } else {
                        state.isSeeking = false
                        return nil
                    }
                }

                if let next = nextPending {
                    self.executeSeek(next)
                }
            }
        }
    }

    public func debugSummary(syncState: SingleDeckSyncState) -> String {
        let (isReady, dur, hasPB, dims, isProRes) = stateLock.withLockUnchecked { s in
            (s.isPlayerItemReady, s.metadata.durationSeconds, s.currentPixelBuffer != nil, s.metadata.frameDimensions, s.isUsingProRes)
        }
        let pt = CMTimeGetSeconds(player.currentTime())
        let hasNew = videoOutput?.hasNewPixelBuffer(forItemTime: player.currentTime()) ?? false
        let itemStatus = player.currentItem?.status.rawValue ?? -1
        let outCount = player.currentItem?.outputs.count ?? 0
        return "D\(deckNumber)[ready=\(isReady) itemSt=\(itemStatus) outs=\(outCount) prores=\(isProRes) dur=\(String(format: "%.1f", dur)) pt=\(String(format: "%.2f", pt.isFinite ? pt : -1)) rate=\(String(format: "%.2f", player.rate)) play=\(syncState.isPlaying) norm=\(String(format: "%.3f", syncState.normalizedPosition)) hasNew=\(hasNew) hasPB=\(hasPB) dims=\(dims) ram=\(frameCache.count)]"
    }

    /// Extracts an instant frame-0 BGRA `CVPixelBuffer` via `AVAssetImageGenerator` so the monitor displays immediately on load.
    private static func extractPosterPixelBuffer(from asset: AVAsset, deck: Int) -> CVPixelBuffer? {
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 1920, height: 1080)
        let cgImage: CGImage
        do {
            cgImage = try gen.copyCGImage(at: CMTime(seconds: 0.1, preferredTimescale: 600), actualTime: nil)
        } catch {
            DiagLog.log("Deck\(deck) extractPoster FAILED: \(error)")
            return nil
        }

        let width = cgImage.width
        let height = cgImage.height
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var pbOut: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pbOut) == kCVReturnSuccess,
              let pb = pbOut else {
            return nil
        }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        guard let baseAddr = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        if let ctx = CGContext(
            data: baseAddr,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) {
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return pb
        }
        return nil
    }

    private func updateMetadata(_ mutate: (inout DeckDisplayMetadata) -> Void) {
        let updated: DeckDisplayMetadata = stateLock.withLockUnchecked { state in
            mutate(&state.metadata)
            return state.metadata
        }
        DispatchQueue.main.async { [weak self] in
            self?.onMetadataChanged?(updated)
        }
    }

    private func notifyMetadata() {
        let snap = stateLock.withLockUnchecked { $0.metadata }
        DispatchQueue.main.async { [weak self] in
            self?.onMetadataChanged?(snap)
        }
    }
}
