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
final class FrameHub: Sendable {
    /// What the UI shows. Only the shown fields, `fps` rounded to 0.1, so equal stats compare equal and
    /// the 2 Hz stats loop only republishes on a visible change.
    struct Stats: Equatable, Sendable {
        var fps: Double = 0
        var width = 0
        var height = 0
    }

    typealias ObserverID = UInt64

    private struct State {
        var latest: Frame?
        var published: UInt64 = 0
        var meter = RateMeter()
        var nextID: UInt64 = 1
        var observers: [ObserverID: @Sendable (Frame) -> Void] = [:]
        var streams: [ObserverID: AsyncStream<Frame>.Continuation] = [:]
    }

    let name: String
    private let state = Mutex(State())

    init(name: String) {
        self.name = name
    }

    func publish(_ frame: Frame) {
        let (observers, streams) = state.withLock { s in
            s.latest = frame
            s.published &+= 1
            s.meter.record(frame.receivedAt)
            return (Array(s.observers.values), Array(s.streams.values))
        }
        for observer in observers { observer(frame) }
        for stream in streams { stream.yield(frame) }
    }

    var latest: Frame? { state.withLock { $0.latest } }

    func stats(now: ContinuousClock.Instant = .now) -> Stats {
        state.withLock { s in
            Stats(
                fps: (s.meter.rate(now: now) * 10).rounded() / 10,
                width: s.latest?.width ?? 0,
                height: s.latest?.height ?? 0
            )
        }
    }

    /// Frames published since this hub was made (tests).
    var publishedCount: UInt64 { state.withLock { $0.published } }

    /// Forget the last frame and the FPS history (source switched or stopped).
    func reset() {
        state.withLock { s in
            s.latest = nil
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
