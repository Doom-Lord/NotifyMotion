// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Decides which frames get detected so the detect rate stays at the target (default 5 fps)
/// while the source runs at 25–30 fps. Keeps a steady cadence (a frame that arrives a little
/// early, within `tolerance`, still counts) and never "catches up" with a burst after a stall.
/// Pure value type (unit-tested).
struct DetectThrottle: Sendable {
    private(set) var interval: Duration
    var tolerance: Duration = .milliseconds(15)
    private var next: ContinuousClock.Instant?

    init(fps: Double) {
        interval = Self.interval(for: fps)
    }

    static let fpsRange: ClosedRange<Double> = 2...15

    static func interval(for fps: Double) -> Duration {
        .milliseconds(1000 / min(max(fps, fpsRange.lowerBound), fpsRange.upperBound))
    }

    mutating func setFPS(_ fps: Double) {
        interval = Self.interval(for: fps)
        next = nil
    }

    /// True → run detection on the frame that arrived at `now` (and schedule the next slot).
    mutating func shouldRun(at now: ContinuousClock.Instant) -> Bool {
        if let next, now < next - tolerance { return false }
        var n = (next ?? now) + interval
        if n <= now { n = now + interval } // fell behind (busy or stalled): restart the cadence
        next = n
        return true
    }

    mutating func reset() { next = nil }
}

/// Exponential moving average.
struct EMA: Sendable, Equatable {
    var alpha = 0.2
    private(set) var value: Double?

    init(alpha: Double = 0.2) { self.alpha = alpha }

    mutating func add(_ x: Double) {
        value = value.map { $0 + alpha * (x - $0) } ?? x
    }
}

/// Runs the model on the detect stream: reads `FrameHub.frames()` (one-frame buffer, so a busy
/// pipeline only ever sees the newest frame), throttles to the target fps, never queues.
/// Results go to `onResult` (any thread) together with running stats.
actor DetectionPipeline {
    struct Stats: Sendable, Equatable {
        var targetFPS: Double = 5
        /// Achieved detections per second.
        var fps: Double = 0
        var preprocessMS: Double = 0
        var inferenceMS: Double = 0
        var postprocessMS: Double = 0
        /// Frame arrival → detections ready (includes waiting for the model).
        var latencyMS: Double = 0
        var processed: UInt64 = 0
        /// Frames the detect stream delivered that we skipped (throttle or busy).
        var skipped: UInt64 = 0
        var errors: UInt64 = 0
        var lastError: String?
        // Phase 3
        var secondLooks: UInt64 = 0
        var events: UInt64 = 0
        var isNight = false
        var chromaRMS: Double?
        /// Frames run on a main-stream crop around the zones.
        var roiActive = false

        var totalMS: Double { preprocessMS + inferenceMS + postprocessMS }
    }

    typealias ResultHandler = @Sendable (FrameProcessor.Output, Stats) -> Void

    private let runner: ModelRunner
    private let processor: FrameProcessor
    private let onResult: ResultHandler
    private var hub: FrameHub?
    /// Main-stream hub for ROI / second-look crops when detection runs on the sub-stream.
    private var fullResHub: FrameHub?
    private var task: Task<Void, Never>?
    private var throttle: DetectThrottle
    private var stats = Stats()
    private var meter = RateMeter(window: .seconds(3))
    private var pre = EMA(), inference = EMA(), post = EMA(), latency = EMA()
    private var summary = Summary()

    init(runner: ModelRunner, targetFPS: Double = 5, config: EngineConfig = EngineConfig(), onResult: @escaping ResultHandler) {
        self.runner = runner
        processor = FrameProcessor(runner: runner, config: config)
        self.onResult = onResult
        throttle = DetectThrottle(fps: targetFPS)
        stats.targetFPS = targetFPS
    }

    /// Start (or move to) a hub. No-op when already running on it. `fullRes` is the preview (main
    /// stream) hub; it is used for crops only when it has more pixels than `hub`.
    func run(on hub: FrameHub, fullRes: FrameHub? = nil) {
        fullResHub = fullRes === hub ? nil : fullRes
        guard hub !== self.hub || task == nil else { return }
        task?.cancel()
        self.hub = hub
        throttle.reset()
        Log.detect.notice("detection running on \(hub.name, privacy: .public) stream at \(self.stats.targetFPS, privacy: .public) fps")
        let frames = hub.frames()
        task = Task { [weak self] in
            for await frame in frames {
                guard let self, !Task.isCancelled else { return }
                await self.handle(frame)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        hub = nil
    }

    func setTargetFPS(_ fps: Double) {
        let clamped = min(max(fps, DetectThrottle.fpsRange.lowerBound), DetectThrottle.fpsRange.upperBound)
        throttle.setFPS(clamped)
        stats.targetFPS = clamped
        Log.detect.notice("detect fps target \(clamped, privacy: .public)")
    }

    var currentStats: Stats { stats }

    func setConfig(_ c: EngineConfig) {
        processor.setConfig(c)
    }

    private func handle(_ frame: Frame) async {
        let now = ContinuousClock.now
        // A frame that sat in the buffer longer than a second (source stalled) is not worth detecting.
        guard (now - frame.receivedAt) < .seconds(1), throttle.shouldRun(at: now) else {
            stats.skipped &+= 1
            return
        }
        do {
            var out = try await processor.process(frame, fullRes: fullResHub?.latest)
            if !out.engine.events.isEmpty {
                // Snapshot source: the main-stream frame nearest in time (the detect frame when it is the main stream).
                out.snapshotFrame = fullResHub?.nearest(to: frame.receivedAt) ?? frame
            }
            stats.secondLooks &+= UInt64(out.engine.secondLooks.count)
            stats.events &+= UInt64(out.engine.events.count)
            stats.isNight = processor.isNight
            if let rms = out.chromaRMS { stats.chromaRMS = rms }
            stats.roiActive = out.engine.roi != nil
            summary.add(out.engine)
            record(out.result)
            onResult(out, stats)
        } catch ModelError.busy {
            stats.skipped &+= 1
        } catch {
            stats.errors &+= 1
            if stats.lastError != error.localizedDescription {
                Log.detect.error("detection failed: \(error.localizedDescription, privacy: .public)")
            }
            stats.lastError = error.localizedDescription
        }
    }

    private func record(_ r: DetectionResult) {
        meter.record(r.finishedAt)
        pre.add(r.timings.preprocessMS)
        inference.add(r.timings.inferenceMS)
        post.add(r.timings.postprocessMS)
        latency.add(r.latencyMS)
        stats.processed &+= 1
        stats.fps = meter.rate(now: r.finishedAt)
        stats.preprocessMS = pre.value ?? 0
        stats.inferenceMS = inference.value ?? 0
        stats.postprocessMS = post.value ?? 0
        stats.latencyMS = latency.value ?? 0
        stats.lastError = nil
        if stats.processed == 1 {
            Log.detect.notice("""
                first detection: \(r.frameWidth, privacy: .public)x\(r.frameHeight, privacy: .public) frame, \
                \(String(format: "%.1f", r.timings.totalMS), privacy: .public) ms \
                (pre \(String(format: "%.1f", r.timings.preprocessMS), privacy: .public) / \
                model \(String(format: "%.1f", r.timings.inferenceMS), privacy: .public) / \
                post \(String(format: "%.1f", r.timings.postprocessMS), privacy: .public))
                """)
        }
        summary.add(r)
        if r.finishedAt - summary.since >= .seconds(60) {
            summary.log(stats)
            summary = Summary(since: r.finishedAt)
        }
    }

    /// Once-a-minute log line (notice level) so detection health is visible in `log show`.
    private struct Summary {
        var since = ContinuousClock.now
        var frames = 0
        var personFrames = 0
        var maxPerson: Float = 0
        var birdFrames = 0
        var rejected: [Rejection: Int] = [:]
        var counted = 0
        var events = 0
        var secondLooks = 0

        mutating func add(_ o: EngineOutput) {
            for p in o.persons {
                if let r = p.rejection { rejected[r, default: 0] += 1 } else { counted += 1 }
            }
            events += o.events.count
            secondLooks += o.secondLooks.count
        }

        mutating func add(_ r: DetectionResult) {
            frames += 1
            let persons = r.persons
            if !persons.isEmpty { personFrames += 1 }
            maxPerson = max(maxPerson, persons.map(\.score).max() ?? 0)
            if !r.birds.isEmpty { birdFrames += 1 }
        }

        func log(_ s: Stats) {
            Log.detect.notice("""
                detect: \(String(format: "%.1f", s.fps), privacy: .public)/\(String(format: "%.0f", s.targetFPS), privacy: .public) fps, \
                pre \(String(format: "%.1f", s.preprocessMS), privacy: .public) / model \(String(format: "%.1f", s.inferenceMS), privacy: .public) / \
                post \(String(format: "%.1f", s.postprocessMS), privacy: .public) ms, latency \(String(format: "%.0f", s.latencyMS), privacy: .public) ms; \
                last 60 s: \(frames, privacy: .public) frames, person in \(personFrames, privacy: .public) (max \(String(format: "%.2f", maxPerson), privacy: .public)), \
                bird in \(birdFrames, privacy: .public); skipped \(s.skipped, privacy: .public), errors \(s.errors, privacy: .public)
                """)
            let reasons = rejected.sorted { $0.key < $1.key }.map { "\($0.key.rawValue) \($0.value)" }.joined(separator: ", ")
            Log.zone.notice("""
                zones last 60 s: \(counted, privacy: .public) person boxes counted, rejected: \(reasons.isEmpty ? "none" : reasons, privacy: .public); \
                second looks \(secondLooks, privacy: .public), triggers \(events, privacy: .public)\(s.isNight ? ", night" : "", privacy: .public)\
                \(s.roiActive ? ", ROI crop" : "", privacy: .public)
                """)
        }
    }
}
