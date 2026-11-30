// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// One detect frame through the whole chain: ROI crop → model → `DetectionEngine` → second look →
/// trigger events. Shared by `DetectionPipeline` (live) and `tools/replay`.
/// Not thread-safe: owned by one actor (it runs in the caller's isolation).
final class FrameProcessor {
    struct Output: Sendable {
        var result: DetectionResult
        var engine: EngineOutput
        /// Main-stream frame nearest in time to the detect frame, set only when `engine.events`
        /// isn't empty (the snapshot is drawn from it, PRD §2.1 / §6).
        var snapshotFrame: Frame?
    }

    /// A main-stream frame is used for crops when it is at most this far (in time) from the detect frame.
    static let fullResMaxSkew: Duration = .milliseconds(500)

    let runner: ModelRunner
    private(set) var engine: DetectionEngine

    init(runner: ModelRunner, config: EngineConfig) {
        self.runner = runner
        engine = DetectionEngine(config: config)
    }

    func setConfig(_ c: EngineConfig) { engine.setConfig(c) }

    /// `fullRes`: the newest main-stream frame when detection runs on the detect stream (nil otherwise).
    func process(_ frame: Frame, fullRes: Frame?, date: Date = Date(),
                 isolation: isolated (any Actor)? = #isolation) async throws -> Output {
        let now = frame.receivedAt
        let big = Self.usable(fullRes, for: frame)

        // Region of interest: crop around the zone and the line, preferably from the main stream (more pixels).
        var source = frame
        var crop: CGRect?
        var roi: CGRect?
        if let r = RegionOfInterest.rect(around: RegionOfInterest.boxes(zone: engine.config.zone, line: engine.config.line)) {
            let candidate = big ?? frame
            if let c = RegionOfInterest.cropPixels(r, frameWidth: candidate.width, frameHeight: candidate.height) {
                source = candidate
                crop = c
                roi = CGRect(x: c.minX / Double(candidate.width), y: c.minY / Double(candidate.height),
                             width: c.width / Double(candidate.width), height: c.height / Double(candidate.height))
            }
        }

        let result = try await runner.detect(source, crop: crop)
        var out = engine.update(result, at: now)
        out.roi = roi

        let full = big ?? source
        let minScore = Float(engine.config.filters.secondLookScore)
        for req in engine.secondLookRequests {
            let c = SecondLook.cropRect(for: req.rect, frameWidth: full.width, frameHeight: full.height)
            let check = try await runner.detect(full, crop: c)
            let v = SecondLook.verdict(check.detections, target: req.rect, minScore: minScore)
            out.secondLooks.append(v)
            Log.zone.notice("""
                second look on \(Int(c.width), privacy: .public)x\(Int(c.height), privacy: .public) \
                of \(full.width, privacy: .public)x\(full.height, privacy: .public): person \(String(format: "%.2f", v.personScore), privacy: .public) \
                other \(String(format: "%.2f", v.otherScore), privacy: .public) → \(v.passed ? "pass" : "FAIL", privacy: .public)
                """)
        }
        out.events = engine.resolve(out.secondLooks, at: now, date: date)
        for e in out.events {
            Log.zone.notice("""
                TRIGGER \(e.zoneName, privacy: .public)\(e.crossing.map { " " + $0.label } ?? "", privacy: .public): score \(String(format: "%.2f", e.score), privacy: .public), \
                second look \(String(format: "%.2f", e.secondLookScore), privacy: .public), \
                box \(String(format: "%.3f,%.3f %.3fx%.3f", e.rect.minX, e.rect.minY, e.rect.width, e.rect.height), privacy: .public)
                """)
        }
        return Output(result: result, engine: out)
    }

    /// The main-stream frame, if it has more pixels than the detect frame and is close in time.
    static func usable(_ full: Frame?, for frame: Frame) -> Frame? {
        guard let full, full.width * full.height > frame.width * frame.height else { return nil }
        let skew = full.receivedAt > frame.receivedAt ? full.receivedAt - frame.receivedAt : frame.receivedAt - full.receivedAt
        return skew <= fullResMaxSkew ? full : nil
    }
}
