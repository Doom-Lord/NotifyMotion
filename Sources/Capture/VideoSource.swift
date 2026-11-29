// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import CoreMedia
import CoreVideo

/// One decoded video frame. The pixel buffer is never written after it is published,
/// so handing it to other threads is safe (hence `@unchecked`).
struct Frame: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
    /// Stream presentation time (`.invalid` if the source has none).
    let pts: CMTime
    /// When the frame was handed to the app (monotonic). Used for FPS and nearest-in-time lookups.
    let receivedAt: ContinuousClock.Instant

    init(pixelBuffer: CVPixelBuffer, pts: CMTime, receivedAt: ContinuousClock.Instant = .now) {
        self.pixelBuffer = pixelBuffer
        self.pts = pts
        self.receivedAt = receivedAt
    }

    var width: Int { CVPixelBufferGetWidth(pixelBuffer) }
    var height: Int { CVPixelBufferGetHeight(pixelBuffer) }
    var size: CGSize { CGSize(width: width, height: height) }
}

/// Why a source stopped for good (until the user does something).
enum SourceFailure: Error, Equatable, Sendable {
    /// Camera rejected the username/password → show the login sheet again.
    case authenticationFailed
    /// macOS Local Network privacy blocks us from reaching a LAN host.
    case localNetworkDenied(host: String)
    /// The user denied camera access in Privacy & Security.
    case cameraAccessDenied
    /// Webcam missing / unplugged.
    case deviceUnavailable(String)
    /// The sub-stream probe or a one-shot open failed.
    case unreachable(String)
    case other(String)
}

enum SourceState: Equatable, Sendable {
    case idle
    case connecting
    case live
    /// Lost the stream (or never got it); will retry after `retryIn` seconds.
    case reconnecting(attempt: Int, retryIn: Double, reason: String)
    case failed(SourceFailure)

    var isLive: Bool { self == .live }
}

/// A camera. Implementations decode on their own thread/queue and publish every frame to
/// the `FrameHub` they were created with. `onState` is called on an arbitrary thread.
protocol VideoSource: AnyObject, Sendable {
    /// For logs and the status bar. Never contains credentials.
    var displayName: String { get }
    var hub: FrameHub { get }
    func start(onState: @escaping @Sendable (SourceState) -> Void)
    /// Idempotent. After `stop()` no more frames or states are delivered.
    func stop()
}
