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
        /// The detected frame, set only when `engine.events` isn't empty (the snapshot is drawn
        /// from it, PRD §6); nil otherwise, so no pixel buffer is held past the frame.
        var snapshotFrame: Frame?
    }

    let runner: ModelRunner
    private(set) var engine: DetectionEngine

    init(runner: ModelRunner, config: EngineConfig) {
        self.runner = runner
        engine = DetectionEngine(config: config)
    }

    func setConfig(_ c: EngineConfig) { engine.setConfig(c) }

    func process(_ frame: Frame, date: Date = Date(),
                 isolation: isolated (any Actor)? = #isolation) async throws -> Output {
        let now = frame.receivedAt

        // Always the whole frame (owner, 2026-11-30): a crop around the zone hid people at the gate and
        // on the street, and the zone's own results were the same on the owner's clips (DECISIONS.md).
        let result = try await runner.detect(frame, crop: nil)
        var out = engine.update(result, at: now)

        let minScore = Float(engine.config.filters.secondLookScore)
        for req in engine.secondLookRequests {
            let c = SecondLook.cropRect(for: req.rect, frameWidth: frame.width, frameHeight: frame.height)
            // Person + animals only: an animal scoring higher vetoes, a bicycle or a backpack can't.
            let check = try await runner.detect(frame, crop: c, keepClasses: DetectionClass.secondLookKept)
            let v = SecondLook.verdict(check.detections, target: req.rect, minScore: minScore)
            out.secondLooks.append(v)
            Log.zone.notice("""
                second look on \(Int(c.width), privacy: .public)x\(Int(c.height), privacy: .public) \
                of \(frame.width, privacy: .public)x\(frame.height, privacy: .public): person \(String(format: "%.2f", v.personScore), privacy: .public) \
                other \(String(format: "%.2f", v.otherScore), privacy: .public) → \(v.passed ? "pass" : "FAIL", privacy: .public)
                """)
        }
        out.events = engine.resolve(out.secondLooks, at: now, date: date)
        out.zoneCooldownUntil = engine.zoneState.cooldownUntil
        out.lineCooldownUntil = engine.lineState.cooldownUntil
        for e in out.events {
            Log.zone.notice("""
                TRIGGER \(e.zoneName, privacy: .public)\(e.crossing.map { " " + $0.label } ?? "", privacy: .public): score \(String(format: "%.2f", e.score), privacy: .public), \
                second look \(String(format: "%.2f", e.secondLookScore), privacy: .public), \
                box \(String(format: "%.3f,%.3f %.3fx%.3f", e.rect.minX, e.rect.minY, e.rect.width, e.rect.height), privacy: .public)
                """)
        }
        return Output(result: result, engine: out, snapshotFrame: out.events.isEmpty ? nil : frame)
    }
}
