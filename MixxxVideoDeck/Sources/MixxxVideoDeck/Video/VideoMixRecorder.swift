@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Metal
import os
import QuartzCore

/// Zero-dependency hardware-accelerated Master Video Mix Recorder (`AVAssetWriter` + `VideoToolbox` H.264).
/// Captures directly from MixxxVision's Metal compositor at 1080p/60fps (or 30fps) into `~/Movies/`,
/// optionally muxing live macOS audio input (e.g. BlackHole loopback or booth interface).
public final class VideoMixRecorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    public struct RecordingStatus: Sendable {
        public var isRecording: Bool = false
        public var elapsedSeconds: Double = 0.0
        public var outputURL: URL? = nil
        public var includeAudio: Bool = false
        public var errorMessage: String? = nil
    }

    private struct State {
        var isRecording = false
        var startedAtHostTime: CFTimeInterval = 0
        var lastCapturedHostTime: CFTimeInterval = 0
        var frameCount: Int64 = 0
        var targetFPS: Double = 60.0
        var width: Int = 1920
        var height: Int = 1080
        var includeAudio: Bool = false
        var outputURL: URL? = nil
        var errorMessage: String? = nil
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let writerQueue = DispatchQueue(label: "com.mixxxvision.recorder.writer", qos: .utility)
    private let audioQueue = DispatchQueue(label: "com.mixxxvision.recorder.audio", qos: .userInitiated)

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?
    private var audioSession: AVCaptureSession?
    private var sessionStarted = false
    private var firstVideoHostTime: CFTimeInterval = 0

    public var isRecording: Bool {
        lock.withLock { $0.isRecording }
    }

    public func currentStatus() -> RecordingStatus {
        lock.withLock { s in
            let elapsed = s.isRecording ? max(0.0, CACurrentMediaTime() - s.startedAtHostTime) : 0.0
            return RecordingStatus(
                isRecording: s.isRecording,
                elapsedSeconds: elapsed,
                outputURL: s.outputURL,
                includeAudio: s.includeAudio,
                errorMessage: s.errorMessage
            )
        }
    }

    /// Starts recording the Metal master output to `~/Movies/MixxxVision-YYYY-MM-DD-HHmmss.mp4`.
    public func startRecording(
        width: Int = 1920,
        height: Int = 1080,
        fps: Double = 60.0,
        includeAudio: Bool = false,
        completion: @escaping @Sendable (Result<URL, Error>) -> Void
    ) {
        writerQueue.async { [weak self] in
            guard let self else { return }
            if self.lock.withLock({ $0.isRecording }) { return }

            let moviesDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true)
            try? FileManager.default.createDirectory(at: moviesDir, withIntermediateDirectories: true)

            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd-HHmmss"
            let fileName = "MixxxVision-\(df.string(from: Date())).mp4"
            let url = moviesDir.appendingPathComponent(fileName)
            try? FileManager.default.removeItem(at: url)

            do {
                let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
                let videoSettings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: width,
                    AVVideoHeightKey: height,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: 12_000_000,
                        AVVideoExpectedSourceFrameRateKey: Int(fps),
                        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                    ]
                ]
                let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
                vInput.expectsMediaDataInRealTime = true

                let pbAttrs: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                    kCVPixelBufferWidthKey as String: width,
                    kCVPixelBufferHeightKey as String: height,
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:]
                ]
                let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                    assetWriterInput: vInput,
                    sourcePixelBufferAttributes: pbAttrs
                )

                guard writer.canAdd(vInput) else {
                    throw NSError(domain: "MixxxVision.Recorder", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not add H.264 video input."])
                }
                writer.add(vInput)

                var aInput: AVAssetWriterInput? = nil
                if includeAudio {
                    let audioSettings: [String: Any] = [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVNumberOfChannelsKey: 2,
                        AVSampleRateKey: 48_000,
                        AVEncoderBitRateKey: 192_000
                    ]
                    let candidate = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                    candidate.expectsMediaDataInRealTime = true
                    if writer.canAdd(candidate) {
                        writer.add(candidate)
                        aInput = candidate
                    }
                }

                guard writer.startWriting() else {
                    throw writer.error ?? NSError(domain: "MixxxVision.Recorder", code: 2, userInfo: [NSLocalizedDescriptionKey: "AVAssetWriter failed to start."])
                }

                self.assetWriter = writer
                self.videoInput = vInput
                self.pixelBufferAdaptor = adaptor
                self.audioInput = aInput
                self.sessionStarted = false
                self.firstVideoHostTime = 0

                let hasAudio = (aInput != nil)
                let now = CACurrentMediaTime()
                self.lock.withLock { s in
                    s.isRecording = true
                    s.startedAtHostTime = now
                    s.lastCapturedHostTime = 0
                    s.frameCount = 0
                    s.targetFPS = fps
                    s.width = width
                    s.height = height
                    s.includeAudio = hasAudio
                    s.outputURL = url
                    s.errorMessage = nil
                }

                if aInput != nil {
                    self.startAudioCaptureIfAuthorized()
                }

                DiagLog.log("VideoMixRecorder started: \(url.path) (\(width)x\(height) @ \(Int(fps))fps audio=\(aInput != nil))")
                DispatchQueue.main.async {
                    completion(.success(url))
                }
            } catch {
                self.lock.withLock { s in
                    s.isRecording = false
                    s.errorMessage = error.localizedDescription
                }
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    public func stopRecording(completion: @escaping @Sendable (URL?) -> Void) {
        writerQueue.async { [weak self] in
            guard let self else { return }
            let wasRecording = self.lock.withLock { s -> Bool in
                let active = s.isRecording
                s.isRecording = false
                return active
            }
            guard wasRecording else {
                DispatchQueue.main.async { completion(nil) }
                return
            }

            self.audioSession?.stopRunning()
            self.audioSession = nil

            let outURL = self.lock.withLock { $0.outputURL }
            self.videoInput?.markAsFinished()
            self.audioInput?.markAsFinished()

            if let writer = self.assetWriter, self.sessionStarted {
                writer.finishWriting { [weak self] in
                    guard let self else { return }
                    let status = self.assetWriter?.status
                    let finalURL = (status == .completed) ? outURL : nil
                    DiagLog.log("VideoMixRecorder finished: status=\(status?.rawValue ?? -1) url=\(finalURL?.path ?? "nil")")
                    self.assetWriter = nil
                    self.videoInput = nil
                    self.pixelBufferAdaptor = nil
                    self.audioInput = nil
                    self.sessionStarted = false
                    DispatchQueue.main.async {
                        completion(finalURL)
                    }
                }
            } else {
                self.assetWriter?.cancelWriting()
                self.assetWriter = nil
                self.videoInput = nil
                self.pixelBufferAdaptor = nil
                self.audioInput = nil
                self.sessionStarted = false
                if let outURL { try? FileManager.default.removeItem(at: outURL) }
                DispatchQueue.main.async { completion(nil) }
            }
        }
    }

    /// Acquires a pooled Metal-compatible `CVPixelBuffer` for the current frame if recording is due.
    /// Called from `MetalCompositorRenderer.draw(in:)` on a single Master frame cadence.
    public func checkoutPixelBufferForCapture(hostTime: CFTimeInterval) -> (pixelBuffer: CVPixelBuffer, width: Int, height: Int)? {
        let shouldCapture: (Bool, Int, Int) = lock.withLock { s in
            guard s.isRecording else { return (false, 0, 0) }
            let minInterval = (1.0 / max(15.0, s.targetFPS)) * 0.85
            if s.lastCapturedHostTime > 0 && (hostTime - s.lastCapturedHostTime) < minInterval {
                return (false, 0, 0)
            }
            s.lastCapturedHostTime = hostTime
            return (true, s.width, s.height)
        }
        guard shouldCapture.0 else { return nil }
        guard let vInput = videoInput, vInput.isReadyForMoreMediaData,
              let pool = pixelBufferAdaptor?.pixelBufferPool else {
            return nil
        }

        var pbOut: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pbOut)
        guard status == kCVReturnSuccess, let pb = pbOut else { return nil }
        return (pb, shouldCapture.1, shouldCapture.2)
    }

    /// Appends the GPU-rendered `CVPixelBuffer` on `writerQueue` once Metal completes the render pass.
    public func submitRenderedPixelBuffer(_ pixelBuffer: CVPixelBuffer, hostTime: CFTimeInterval) {
        let box = SendablePixelBuffer(buffer: pixelBuffer)
        writerQueue.async { [weak self] in
            guard let self else { return }
            guard self.lock.withLock({ $0.isRecording }),
                  let writer = self.assetWriter,
                  let vInput = self.videoInput,
                  let adaptor = self.pixelBufferAdaptor,
                  writer.status == .writing,
                  vInput.isReadyForMoreMediaData else {
                return
            }

            if !self.sessionStarted {
                self.firstVideoHostTime = hostTime
                writer.startSession(atSourceTime: .zero)
                self.sessionStarted = true
            }

            let ptsSec = max(0.0, hostTime - self.firstVideoHostTime)
            let pts = CMTime(seconds: ptsSec, preferredTimescale: 60_000)
            _ = adaptor.append(box.buffer, withPresentationTime: pts)
            self.lock.withLock { $0.frameCount += 1 }
        }
    }

    private func startAudioCaptureIfAuthorized() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .authorized {
            setupAudioSession()
        } else if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                if granted {
                    self?.writerQueue.async { self?.setupAudioSession() }
                }
            }
        }
    }

    private func setupAudioSession() {
        guard let device = AVCaptureDevice.default(for: .audio) else { return }
        do {
            let session = AVCaptureSession()
            let input = try AVCaptureDeviceInput(device: device)
            let output = AVCaptureAudioDataOutput()
            output.setSampleBufferDelegate(self, queue: audioQueue)
            if session.canAddInput(input) && session.canAddOutput(output) {
                session.addInput(input)
                session.addOutput(output)
                self.audioSession = session
                session.startRunning()
            }
        } catch {
            DiagLog.log("VideoMixRecorder audio setup skipped: \(error.localizedDescription)")
        }
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let box = SendableSampleBuffer(sample: sampleBuffer)
        writerQueue.async { [weak self] in
            guard let self else { return }
            guard self.lock.withLock({ $0.isRecording }),
                  self.sessionStarted,
                  let aInput = self.audioInput,
                  aInput.isReadyForMoreMediaData else {
                return
            }
            let elapsed = max(0.0, CACurrentMediaTime() - self.firstVideoHostTime)
            var timing = CMSampleTimingInfo(
                duration: CMSampleBufferGetDuration(box.sample),
                presentationTimeStamp: CMTime(seconds: elapsed, preferredTimescale: 48_000),
                decodeTimeStamp: .invalid
            )
            var retimed: CMSampleBuffer?
            if CMSampleBufferCreateCopyWithNewTiming(
                allocator: kCFAllocatorDefault,
                sampleBuffer: box.sample,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleBufferOut: &retimed
            ) == noErr, let retimed {
                aInput.append(retimed)
            }
        }
    }

    private struct SendablePixelBuffer: @unchecked Sendable {
        let buffer: CVPixelBuffer
    }

    private struct SendableSampleBuffer: @unchecked Sendable {
        let sample: CMSampleBuffer
    }
}
