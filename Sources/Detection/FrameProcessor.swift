// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// One detect frame through the whole chain: night check → ROI crop → model → `DetectionEngine`
/// → second look → trigger events. Shared by `DetectionPipeline` (live) and `tools/replay`.
/// Not thread-safe: owned by one actor (it runs in the caller's isolation).
final class FrameProcessor {
    struct Output: Sendable {
        var result: DetectionResult
        var engine: EngineOutput
        /// Time spent on second looks for this frame.
        var secondLookMS: Double
        var chromaRMS: Double?
        /// Main-stream frame nearest in time to the detect frame, set only when `engine.events`
        /// isn't empty (the snapshot is drawn from it, PRD §2.1 / §6).
        var snapshotFrame: Frame?
    }

    /// A main-stream frame is used for crops when it is at most this far (in time) from the detect frame.
    static let fullResMaxSkew: Duration = .milliseconds(500)
    static let chromaInterval: Duration = .seconds(1)

    let runner: ModelRunner
    private(set) var engine: DetectionEngine
    private(set) var night = NightDetector()
    private var lastChroma: ContinuousClock.Instant?

    init(runner: ModelRunner, config: EngineConfig) {
        self.runner = runner
        engine = DetectionEngine(config: config)
    }

    var config: EngineConfig { engine.config }

    func setConfig(_ c: EngineConfig) { engine.setConfig(c) }

    var isNight: Bool {
        switch engine.config.filters.night.mode {
        case .auto: night.isNight
        case .alwaysDay: false
        case .alwaysNight: true
        }
    }

    /// `fullRes`: the newest main-stream frame when detection runs on a sub-stream (nil otherwise).
    func process(_ frame: Frame, fullRes: Frame?, date: Date = Date(),
                 isolation: isolated (any Actor)? = #isolation) async throws -> Output {
        let now = frame.receivedAt
        var rms: Double?
        if lastChroma.map({ now - $0 >= Self.chromaInterval }) ?? true, let v = ChromaMeter.rms(frame.pixelBuffer) {
            lastChroma = now
            rms = v
            let was = night.isNight
            night.update(rms: v, at: now)
            if night.isNight != was {
                Log.detect.notice("picture looks like \(self.night.isNight ? "night/IR (grayscale)" : "day (colour)", privacy: .public), chroma \(String(format: "%.2f", v), privacy: .public)")
            }
        }
        let f = engine.config.filters
        let big = Self.usable(fullRes, for: frame)

        // Region of interest: crop around the zones, preferably from the main stream (more pixels).
        var source = frame
        var crop: CGRect?
        var roi: CGRect?
        if f.roiCrop, let r = RegionOfInterest.rect(zones: engine.config.zones, margin: f.roiMargin) {
            let candidate = big ?? frame
            if let c = RegionOfInterest.cropPixels(r, frameWidth: candidate.width, frameHeight: candidate.height, minPixels: f.roiMinPixels) {
                source = candidate
                crop = c
                roi = CGRect(x: c.minX / Double(candidate.width), y: c.minY / Double(candidate.height),
                             width: c.width / Double(candidate.width), height: c.height / Double(candidate.height))
            }
        }

        let result = try await runner.detect(source, crop: crop)
        let night = isNight
        var out = engine.update(result, at: now, night: night)
        out.roi = roi
        var (events, requests) = engine.evaluate(at: now, date: date)

        var secondMS = 0.0
        if !requests.isEmpty {
            let full = big ?? source
            let start = ContinuousClock.now
            for req in requests {
                let c = SecondLook.cropRect(for: req.rect, frameWidth: full.width, frameHeight: full.height,
                                            padding: f.secondLookPadding, minPixels: f.secondLookMinPixels)
                let check = try await runner.detect(full, crop: c)
                var v = SecondLook.verdict(check.detections, target: req.rect, minScore: Float(f.secondLookScore))
                v.trackID = req.trackID
                engine.recordSecondLook(v, trackID: req.trackID, at: now)
                out.secondLooks.append(v)
                Log.zone.notice("""
                    second look track \(req.trackID, privacy: .public) on \(Int(c.width), privacy: .public)x\(Int(c.height), privacy: .public) \
                    of \(full.width, privacy: .public)x\(full.height, privacy: .public): person \(String(format: "%.2f", v.personScore), privacy: .public) \
                    bird \(String(format: "%.2f", v.birdScore), privacy: .public) → \(v.passed ? "pass" : "FAIL", privacy: .public)
                    """)
            }
            secondMS = (ContinuousClock.now - start).seconds * 1000
            events += engine.evaluate(at: now, date: date).events
        }
        out.events = events
        for e in events {
            Log.zone.notice("""
                TRIGGER \(e.zoneName, privacy: .public): track \(e.trackID, privacy: .public), median \(String(format: "%.2f", e.medianScore), privacy: .public), \
                second look \(e.secondLookScore.map { String(format: "%.2f", $0) } ?? "off", privacy: .public), \
                box \(String(format: "%.3f,%.3f %.3fx%.3f", e.rect.minX, e.rect.minY, e.rect.width, e.rect.height), privacy: .public)\
                \(e.isNight ? " (night)" : "", privacy: .public)
                """)
        }
        return Output(result: result, engine: out, secondLookMS: secondMS, chromaRMS: rms)
    }

    /// The main-stream frame, if it has more pixels than the detect frame and is close in time.
    static func usable(_ full: Frame?, for frame: Frame) -> Frame? {
        guard let full, full.width * full.height > frame.width * frame.height else { return nil }
        let skew = full.receivedAt > frame.receivedAt ? full.receivedAt - frame.receivedAt : frame.receivedAt - full.receivedAt
        return skew <= fullResMaxSkew ? full : nil
    }

    func reset() {
        engine.reset()
    }
}
