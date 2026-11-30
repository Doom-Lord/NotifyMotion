// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import AVFoundation
import CoreVideo
import Foundation
import Synchronization

/// Debug builds only: a local video clip played as if it were the camera (owner request 2026-11-30, for
/// testing the zone and the line on recordings). The file comes from a drop on the main window, so the
/// sandbox grants read access without a file entitlement (docs/DECISIONS.md).
///
/// Decodes with AVAssetReader to the same NV12 (`420v`, IOSurface) frames as `VideoDecoder`, paced at
/// the clip's own timestamps, and publishes them to the hub stamped with the current time. Loops with a
/// gap of `loopGap` without frames, so the line tracker forgets the last position (1.5 s) instead of
/// seeing a jump from the clip's end to its start as a crossing.
final class ClipSource: @unchecked Sendable {
    static let loopGap: Duration = .seconds(2)

    let url: URL
    let hub: FrameHub
    var displayName: String { url.deletingPathExtension().lastPathComponent }

    private let stopped = Atomic<Bool>(false)
    private let startedOnce = Atomic<Bool>(false)

    init(url: URL, hub: FrameHub) {
        self.url = url
        self.hub = hub
    }

    func start(onState: @escaping @Sendable (SourceState) -> Void) {
        guard !startedOnce.exchange(true, ordering: .relaxed) else { return }
        let thread = Thread { [self] in run(onState: onState) }
        thread.name = "NotifyMotion.clip"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Idempotent. After `stop()` no more frames or states are delivered.
    func stop() {
        stopped.store(true, ordering: .sequentiallyConsistent)
    }

    private var isStopped: Bool { stopped.load(ordering: .sequentiallyConsistent) }

    private func run(onState: @escaping @Sendable (SourceState) -> Void) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        onState(.connecting)
        var loops = 0
        while !isStopped {
            do {
                let frames = try playOnce(onFirstFrame: loops == 0 ? { onState(.live) } : nil)
                if frames == 0 { throw ClipError.noFrames }
                loops += 1
                Log.capture.notice("clip \(self.displayName, privacy: .public): played \(frames, privacy: .public) frames (loop \(loops, privacy: .public))")
            } catch {
                guard !isStopped else { return }
                Log.capture.error("clip \(self.displayName, privacy: .public): \(error.localizedDescription, privacy: .public)")
                onState(.reconnecting(attempt: loops + 1, retryIn: 0, reason: "can't play the clip: \(error.localizedDescription)"))
                return
            }
            pause(Self.loopGap)
        }
    }

    /// Plays the clip once in real time. Returns the number of frames published.
    private func playOnce(onFirstFrame: (() -> Void)?) throws -> Int {
        let asset = AVURLAsset(url: url)
        guard let track = try waitFor({ TrackBox(track: try await asset.loadTracks(withMediaType: .video).first) }).track else {
            throw ClipError.noVideoTrack
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ClipError.noFrames }
        defer { reader.cancelReading() }

        let clock = ContinuousClock()
        var start: (wall: ContinuousClock.Instant, pts: Double)?
        var count = 0
        while !isStopped, let sample = output.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if let s = start, pts.isFinite {
                let due = s.wall + .milliseconds(Int64((pts - s.pts) * 1000))
                let now = clock.now
                if due > now { pause(due - now) }
            } else {
                start = (clock.now, pts.isFinite ? pts : 0)
            }
            guard !isStopped else { break }
            hub.publish(Frame(pixelBuffer: pb, receivedAt: clock.now))
            if count == 0 { onFirstFrame?() }
            count += 1
        }
        if reader.status == .failed { throw reader.error ?? ClipError.noFrames }
        return count
    }

    /// Sleeps in short steps so `stop()` is quick.
    private func pause(_ d: Duration) {
        let end = ContinuousClock.now + d
        while !isStopped {
            let left = end - ContinuousClock.now
            guard left > .zero else { return }
            Thread.sleep(forTimeInterval: min(left.seconds, 0.05))
        }
    }

    /// Runs an async AVFoundation load from this (non-async) thread.
    private func waitFor<T: Sendable>(_ op: @escaping @Sendable () async throws -> T) throws -> T {
        let result = Mutex<Result<T, any Error>?>(nil)
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {   // same QoS as this thread: no priority inversion
            let r: Result<T, any Error>
            do { r = .success(try await op()) } catch { r = .failure(error) }
            result.withLock { $0 = r }
            done.signal()
        }
        done.wait()
        return try result.withLock { $0! }.get()
    }

    /// Hands the loaded track back to this thread (only this thread uses it afterwards).
    private struct TrackBox: @unchecked Sendable { let track: AVAssetTrack? }

    enum ClipError: LocalizedError {
        case noVideoTrack, noFrames
        var errorDescription: String? {
            switch self {
            case .noVideoTrack: "no video track"
            case .noFrames: "no frames"
            }
        }
    }
}
#endif
