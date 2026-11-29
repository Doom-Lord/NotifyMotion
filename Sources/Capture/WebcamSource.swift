// SPDX-License-Identifier: GPL-3.0-or-later
@preconcurrency import AVFoundation
import CoreMedia
import Foundation

struct WebcamDevice: Identifiable, Equatable, Sendable {
    let id: String          // AVCaptureDevice.uniqueID
    let name: String
    let usb: USBCameraID?

    var isC922: Bool { usb?.isC922 ?? false }
}

enum WebcamDevices {
    static func discoverySession() -> AVCaptureDevice.DiscoverySession {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
    }

    /// Listing devices needs no permission; opening one does.
    static func list() -> [WebcamDevice] {
        discoverySession().devices.map {
            WebcamDevice(id: $0.uniqueID, name: $0.localizedName, usb: USBCameraID(uniqueID: $0.uniqueID))
        }
    }
}

/// Result of the anti-flicker (UVC power line frequency) step, shown next to the selector.
enum AntiFlickerStatus: Equatable, Sendable {
    case unknown
    /// Not a USB UVC camera (Continuity Camera, virtual cameras…).
    case notApplicable
    case unsupported(String)
    case applied(requested: PowerLineFrequency, readBack: PowerLineFrequency)
    case failed(String)
}

/// AVFoundation webcam, **video only** (no audio input is ever added, so no microphone prompt).
/// Camera permission is requested only when this source is started.
final class WebcamSource: NSObject, VideoSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let hub: FrameHub
    let deviceID: String?
    private(set) var displayName: String

    // All mutable state below is touched only on `sessionQueue`.
    private let sessionQueue = DispatchQueue(label: "com.doomlord.NotifyMotion.webcam.session")
    private let outputQueue = DispatchQueue(label: "com.doomlord.NotifyMotion.webcam.frames", qos: .userInitiated)
    private var session: AVCaptureSession?
    private var device: AVCaptureDevice?
    private var onState: (@Sendable (SourceState) -> Void)?
    private var onAntiFlicker: (@Sendable (AntiFlickerStatus) -> Void)?
    private var powerLine: PowerLineFrequency
    private var observers: [NSObjectProtocol] = []
    private var stopped = false
    private let firstFrameLock = NSLock()
    private var sawFirstFrame = false

    init(deviceID: String?, powerLine: PowerLineFrequency, hub: FrameHub,
         onAntiFlicker: (@Sendable (AntiFlickerStatus) -> Void)? = nil) {
        self.deviceID = deviceID
        self.powerLine = powerLine
        self.hub = hub
        self.onAntiFlicker = onAntiFlicker
        self.displayName = "Webcam"
        super.init()
    }

    func start(onState: @escaping @Sendable (SourceState) -> Void) {
        sessionQueue.async { [self] in
            self.onState = onState
            stopped = false
            emit(.connecting)
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                startSession()
            case .notDetermined:
                Log.capture.notice("webcam: requesting camera permission")
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    Log.capture.notice("webcam: camera permission \(granted ? "granted" : "denied", privacy: .public)")
                    self.sessionQueue.async {
                        granted ? self.startSession() : self.emit(.failed(.cameraAccessDenied))
                    }
                }
            default:
                emit(.failed(.cameraAccessDenied))
            }
        }
        observeConnections()
    }

    func stop() {
        sessionQueue.sync {
            stopped = true
            for o in observers { NotificationCenter.default.removeObserver(o) }
            observers.removeAll()
            tearDown()
            onState = nil
            onAntiFlicker = nil
        }
    }

    /// Change anti-flicker live (the selector in the UI).
    func setPowerLineFrequency(_ f: PowerLineFrequency) {
        sessionQueue.async { [self] in
            powerLine = f
            applyAntiFlicker(reason: "user changed")
        }
    }

    // MARK: - Session

    private func startSession() {
        guard !stopped else { return }
        tearDown()
        let devices = WebcamDevices.discoverySession().devices
        guard let device = devices.first(where: { $0.uniqueID == deviceID }) ?? (deviceID == nil ? devices.first : nil) else {
            emit(.failed(.deviceUnavailable("Webcam not connected. Plug it in or pick another camera.")))
            return
        }
        self.device = device
        displayName = device.localizedName

        let session = AVCaptureSession()
        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 } else { session.sessionPreset = .high }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { throw CaptureSetupError("cannot add camera input") }
            session.addInput(input)
        } catch {
            session.commitConfiguration()
            emit(.failed(.other("Could not open \(device.localizedName): \(error.localizedDescription)")))
            return
        }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.setSampleBufferDelegate(self, queue: outputQueue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            emit(.failed(.other("Could not add video output")))
            return
        }
        session.addOutput(output)
        session.commitConfiguration()

        firstFrameLock.withLock { sawFirstFrame = false }
        self.session = session
        session.startRunning()
        Log.capture.notice("webcam started: \(device.localizedName, privacy: .public) id=\(device.uniqueID, privacy: .public) preset=\(session.sessionPreset.rawValue, privacy: .public)")

        // Cameras forget anti-flicker on replug and some reset it on stream start:
        // apply now, then check again shortly after streaming settles.
        applyAntiFlicker(reason: "connect")
        sessionQueue.asyncAfter(deadline: .now() + 1.5) { [self] in
            guard self.session === session else { return }
            applyAntiFlicker(reason: "after stream start", onlyIfDifferent: true)
        }
    }

    private func tearDown() {
        session?.stopRunning()
        session = nil
        device = nil
    }

    private func applyAntiFlicker(reason: String, onlyIfDifferent: Bool = false) {
        guard let device, !stopped else { return }
        guard let usb = USBCameraID(uniqueID: device.uniqueID) else {
            onAntiFlicker?(.notApplicable)
            return
        }
        do {
            let uvc = try UVCControl(cameraID: usb)
            Log.capture.info("uvc: \(usb.description, privacy: .public) VC interface \(uvc.processingUnit.videoControlInterface, privacy: .public) PU \(uvc.processingUnit.unitID, privacy: .public) configDescriptor=\(uvc.configurationDescriptor.hexString, privacy: .public)")
            if onlyIfDifferent, let current = try? uvc.powerLineFrequency(), current == powerLine {
                Log.capture.notice("uvc: anti-flicker still \(current.label, privacy: .public) (\(reason, privacy: .public))")
                onAntiFlicker?(.applied(requested: powerLine, readBack: current))
                return
            }
            let readBack = try uvc.applyPowerLineFrequency(powerLine)
            Log.capture.notice("uvc: anti-flicker SET_CUR \(self.powerLine.label, privacy: .public) → GET_CUR \(readBack.label, privacy: .public) (\(reason, privacy: .public))")
            onAntiFlicker?(.applied(requested: powerLine, readBack: readBack))
        } catch UVCError.powerLineNotSupported, UVCError.noProcessingUnit {
            onAntiFlicker?(.unsupported("This camera has no anti-flicker control"))
        } catch {
            Log.capture.error("uvc: anti-flicker failed: \(error.localizedDescription, privacy: .public)")
            onAntiFlicker?(.failed(error.localizedDescription))
        }
    }

    private func observeConnections() {
        let center = NotificationCenter.default
        let disconnected = center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil) { [weak self] note in
            guard let self, let d = note.object as? AVCaptureDevice else { return }
            let id = d.uniqueID
            sessionQueue.async {
                guard !self.stopped, id == self.device?.uniqueID else { return }
                Log.capture.notice("webcam unplugged: \(id, privacy: .public)")
                self.tearDown()
                self.hub.reset()
                self.emit(.failed(.deviceUnavailable("Webcam unplugged. Plug it back in to continue.")))
            }
        }
        let connected = center.addObserver(forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: nil) { [weak self] note in
            guard let self, let d = note.object as? AVCaptureDevice else { return }
            let id = d.uniqueID
            sessionQueue.async {
                guard !self.stopped, self.session == nil, self.deviceID == nil || id == self.deviceID else { return }
                Log.capture.notice("webcam connected: \(id, privacy: .public), restarting")
                self.emit(.connecting)
                self.startSession()
            }
        }
        let runtimeError = center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: nil, queue: nil) { [weak self] note in
            guard let self else { return }
            let message = (note.userInfo?[AVCaptureSessionErrorKey] as? Error)?.localizedDescription ?? "unknown"
            let failed = note.object.map { ObjectIdentifier($0 as AnyObject) }
            sessionQueue.async {
                guard !self.stopped, let session = self.session, failed == ObjectIdentifier(session) else { return }
                Log.capture.error("webcam runtime error: \(message, privacy: .public), restarting in 1 s")
                self.emit(.reconnecting(attempt: 1, retryIn: 1, reason: message))
                self.sessionQueue.asyncAfter(deadline: .now() + 1) { self.startSession() }
            }
        }
        sessionQueue.async { self.observers = [disconnected, connected, runtimeError] }
    }

    private func emit(_ state: SourceState) {
        onState?(state)
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate (on outputQueue)

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        hub.publish(Frame(pixelBuffer: pixelBuffer, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)))
        let first = firstFrameLock.withLock { () -> Bool in
            defer { sawFirstFrame = true }
            return !sawFirstFrame
        }
        if first {
            Log.capture.notice("webcam live: \(CVPixelBufferGetWidth(pixelBuffer), privacy: .public)x\(CVPixelBufferGetHeight(pixelBuffer), privacy: .public)")
            sessionQueue.async { self.emit(.live) }
        }
    }
}

struct CaptureSetupError: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension Array where Element == UInt8 {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
