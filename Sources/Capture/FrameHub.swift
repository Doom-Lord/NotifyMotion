// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Synchronization

/// Fan-out point between a video source and its consumers, with a strict "latest frame wins"
/// policy: nothing ever queues behind a slow consumer.
///
/// - `observe(_:)` blocks run synchronously on the producer's thread (keep them tiny, e.g. the
///   preview enqueues to its own queue and drops when busy).
/// - `frames()` streams buffer at most one frame: a busy consumer (detection) only ever sees
///   the newest frame when it asks for the next one; the frames in between are counted as dropped.
/// - With `history` set, the hub also remembers the frames of the last `history.span` (at most
///   `history.maxFrames`) so a snapshot can use the main-stream frame nearest in time to a detect
///   frame (PRD §2.1). Off by default: every kept frame holds a decoder buffer.
final class FrameHub: Sendable {
    struct History: Sendable, Equatable {
        var span: Duration
        var maxFrames: Int
        /// ~0.4 s of 25 fps 1080p NV12 ≈ 10 × 3 MB.
        static let snapshots = History(span: .milliseconds(400), maxFrames: 12)
    }

    struct Stats: Equatable, Sendable {
        var published: UInt64 = 0
        var fps: Double = 0
        var width = 0
        var height = 0
        var secondsSinceLastFrame: Double?
    }

    typealias ObserverID = UInt64

    private struct State {
        var latest: Frame?
        var recent = FrameRing()
        var published: UInt64 = 0
        var meter = RateMeter()
        var nextID: UInt64 = 1
        var observers: [ObserverID: @Sendable (Frame) -> Void] = [:]
        var streams: [ObserverID: AsyncStream<Frame>.Continuation] = [:]
    }

    let name: String
    private let state = Mutex(State())

    init(name: String, history: History? = nil) {
        self.name = name
        if let history {
            state.withLock { $0.recent = FrameRing(span: history.span, maxFrames: history.maxFrames) }
        }
    }

    func publish(_ frame: Frame) {
        let (observers, streams) = state.withLock { s in
            s.latest = frame
            s.recent.append(frame)
            s.published &+= 1
            s.meter.record(frame.receivedAt)
            return (Array(s.observers.values), Array(s.streams.values))
        }
        for observer in observers { observer(frame) }
        for stream in streams { stream.yield(frame) }
    }

    var latest: Frame? { state.withLock { $0.latest } }

    /// The remembered frame whose arrival is closest to `t` (the latest frame without history).
    func nearest(to t: ContinuousClock.Instant) -> Frame? {
        state.withLock { s in s.recent.nearest(to: t) ?? s.latest }
    }

    func stats(now: ContinuousClock.Instant = .now) -> Stats {
        state.withLock { s in
            Stats(
                published: s.published,
                fps: s.meter.rate(now: now),
                width: s.latest?.width ?? 0,
                height: s.latest?.height ?? 0,
                secondsSinceLastFrame: s.latest.map { (now - $0.receivedAt).seconds }
            )
        }
    }

    /// Forget the last frame and the FPS history (source switched or stopped).
    func reset() {
        state.withLock { s in
            s.latest = nil
            s.recent.removeAll()
            s.meter = RateMeter()
        }
    }

    @discardableResult
    func observe(_ block: @escaping @Sendable (Frame) -> Void) -> ObserverID {
        state.withLock { s in
            let id = s.nextID
            s.nextID += 1
            s.observers[id] = block
            return id
        }
    }

    func removeObserver(_ id: ObserverID) {
        _ = state.withLock { $0.observers.removeValue(forKey: id) }
    }

    /// Latest-frame stream: buffers one frame, older ones are dropped.
    func frames() -> AsyncStream<Frame> {
        let (stream, continuation) = AsyncStream.makeStream(of: Frame.self, bufferingPolicy: .bufferingNewest(1))
        let id = state.withLock { s in
            let id = s.nextID
            s.nextID += 1
            s.streams[id] = continuation
            return id
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.streams.removeValue(forKey: id) }
        }
        return stream
    }
}

/// The frames of the last `span` (at most `maxFrames`), oldest first. `maxFrames == 0` keeps nothing.
/// Pure value type (unit-tested).
struct FrameRing: Sendable {
    var span: Duration = .zero
    var maxFrames = 0
    private(set) var frames: [Frame] = []

    init(span: Duration = .zero, maxFrames: Int = 0) {
        self.span = span
        self.maxFrames = maxFrames
        frames.reserveCapacity(maxFrames)
    }

    mutating func append(_ f: Frame) {
        guard maxFrames > 0 else { return }
        if frames.count >= maxFrames { frames.removeFirst(frames.count - maxFrames + 1) }
        frames.append(f)
        let cutoff = f.receivedAt - span
        if let keep = frames.firstIndex(where: { $0.receivedAt >= cutoff }), keep > 0 { frames.removeFirst(keep) }
    }

    func nearest(to t: ContinuousClock.Instant) -> Frame? {
        frames.min { a, b in Self.distance(a.receivedAt, t) < Self.distance(b.receivedAt, t) }
    }

    mutating func removeAll() { frames.removeAll(keepingCapacity: true) }

    private static func distance(_ a: ContinuousClock.Instant, _ b: ContinuousClock.Instant) -> Duration {
        a > b ? a - b : b - a
    }
}

/// Events per second over a sliding window. Pure value type (unit-tested).
struct RateMeter: Sendable {
    var window: Duration = .seconds(2)
    private var stamps: [ContinuousClock.Instant] = []

    init(window: Duration = .seconds(2)) {
        self.window = window
    }

    mutating func record(_ t: ContinuousClock.Instant) {
        stamps.append(t)
        let cutoff = t - window
        if let firstKept = stamps.firstIndex(where: { $0 > cutoff }), firstKept > 0 {
            stamps.removeFirst(firstKept)
        }
    }

    /// 0 when fewer than 2 events, or when the newest event is older than the window (stalled).
    func rate(now: ContinuousClock.Instant) -> Double {
        guard stamps.count >= 2, let first = stamps.first, let last = stamps.last,
              now - last < window else { return 0 }
        let span = (last - first).seconds
        return span > 0 ? Double(stamps.count - 1) / span : 0
    }
}
