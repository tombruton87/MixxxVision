@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import os

public struct CameraDeviceInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
}

/// Lightweight native `AVCaptureSession` camera / HDMI capture card feed (including iPhone Continuity Camera).
/// Only activates hardware capture when enabled so the camera LED and CPU stay 100% idle when off.
public final class LiveCameraManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let sessionQueue = DispatchQueue(label: "com.mixxxvision.camera.session", qos: .userInitiated)
    private let frameQueue = DispatchQueue(label: "com.mixxxvision.camera.frames", qos: .userInteractive)

    private struct FrameBox {
        var buffer: CVPixelBuffer?
    }

    private var captureSession: AVCaptureSession?
    private let frameLock = OSAllocatedUnfairLock(initialState: FrameBox())

    public var onStatusChanged: ((_ devices: [CameraDeviceInfo], _ activeID: String?, _ errorMessage: String?) -> Void)?

    public override init() {
        super.init()
    }

    public func discoverDevices() -> [CameraDeviceInfo] {
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external]
        if #available(macOS 14.0, *) {
            types.append(.continuityCamera)
        }
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: types,
            mediaType: .video,
            position: .unspecified
        )
        return discovery.devices.map { CameraDeviceInfo(id: $0.uniqueID, name: $0.localizedName) }
    }

    public func start(preferredDeviceID: String?) {
        let authStatus = AVCaptureDevice.authorizationStatus(for: .video)
        switch authStatus {
        case .authorized:
            startSession(preferredDeviceID: preferredDeviceID)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                if granted {
                    self.startSession(preferredDeviceID: preferredDeviceID)
                } else {
                    self.notify(activeID: nil, error: "Camera access denied in System Settings → Privacy & Security.")
                }
            }
        case .denied, .restricted:
            notify(activeID: nil, error: "Camera access denied in System Settings → Privacy & Security.")
        @unknown default:
            notify(activeID: nil, error: "Camera unavailable.")
        }
    }

    public func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.captureSession?.stopRunning()
            self.captureSession = nil
            self.frameLock.withLockUnchecked { $0.buffer = nil }
            self.notify(activeID: nil, error: nil)
        }
    }

    public func latestPixelBuffer() -> CVPixelBuffer? {
        frameLock.withLockUnchecked { $0.buffer }
    }

    private func startSession(preferredDeviceID: String?) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.captureSession?.stopRunning()
            self.captureSession = nil

            let devices = self.discoverDevices()
            let chosenDevice: AVCaptureDevice?
            if let preferredDeviceID, let exact = AVCaptureDevice(uniqueID: preferredDeviceID) {
                chosenDevice = exact
            } else if let firstID = devices.first?.id {
                chosenDevice = AVCaptureDevice(uniqueID: firstID)
            } else {
                chosenDevice = AVCaptureDevice.default(for: .video)
            }

            guard let device = chosenDevice else {
                self.notify(activeID: nil, error: "No camera or video capture device found.")
                return
            }

            do {
                let session = AVCaptureSession()
                session.beginConfiguration()
                if session.canSetSessionPreset(.hd1280x720) {
                    session.sessionPreset = .hd1280x720
                }
                let input = try AVCaptureDeviceInput(device: device)
                guard session.canAddInput(input) else {
                    session.commitConfiguration()
                    self.notify(activeID: nil, error: "Could not attach camera input.")
                    return
                }
                session.addInput(input)

                let output = AVCaptureVideoDataOutput()
                output.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
                ]
                output.alwaysDiscardsLateVideoFrames = true
                output.setSampleBufferDelegate(self, queue: self.frameQueue)
                guard session.canAddOutput(output) else {
                    session.commitConfiguration()
                    self.notify(activeID: nil, error: "Could not attach camera video output.")
                    return
                }
                session.addOutput(output)
                session.commitConfiguration()

                self.captureSession = session
                session.startRunning()
                DiagLog.log("LiveCameraManager started: \(device.localizedName)")
                self.notify(activeID: device.uniqueID, error: nil)
            } catch {
                self.notify(activeID: nil, error: error.localizedDescription)
            }
        }
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if let copy = FrameCache.makeIndependentCopy(of: pb) {
            frameLock.withLockUnchecked { $0.buffer = copy }
        } else {
            frameLock.withLockUnchecked { $0.buffer = pb }
        }
    }

    private func notify(activeID: String?, error: String?) {
        let devices = discoverDevices()
        DispatchQueue.main.async { [weak self] in
            self?.onStatusChanged?(devices, activeID, error)
        }
    }
}
