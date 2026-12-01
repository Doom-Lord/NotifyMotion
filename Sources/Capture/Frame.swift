// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import CoreVideo

/// One decoded video frame. The pixel buffer is never written after it is published,
/// so handing it to other threads is safe (hence `@unchecked`).
struct Frame: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
    /// When the frame was handed to the app (monotonic). Used for FPS and nearest-in-time lookups.
    let receivedAt: ContinuousClock.Instant

    init(pixelBuffer: CVPixelBuffer, receivedAt: ContinuousClock.Instant = .now) {
        self.pixelBuffer = pixelBuffer
        self.receivedAt = receivedAt
    }

    var width: Int { CVPixelBufferGetWidth(pixelBuffer) }
    var height: Int { CVPixelBufferGetHeight(pixelBuffer) }
    var size: CGSize { CGSize(width: width, height: height) }
}

/// Why a source stopped for good (until the user does something).
enum SourceFailure: Error, Equatable, Sendable {
    /// SecuritySpy rejected the token (auth=) → show the login sheet again.
    case authenticationFailed
    /// macOS Local Network privacy blocks us from reaching a LAN host.
    case localNetworkDenied(host: String)
    #if DEBUG
    /// Debug only: a dropped clip that can't be played (not a video, no frames). Not retried.
    case clipUnplayable(reason: String)
    #endif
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
