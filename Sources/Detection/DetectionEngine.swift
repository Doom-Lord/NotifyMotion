// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// Everything the engine needs from the settings (an enabled, valid zone and line only).
struct EngineConfig: Sendable, Equatable {
    var filters = FilterSettings()
    /// Nil when there is no zone, or it is off or invalid.
    var zone: Zone?
    /// Nil when there is no line, or it is off or too short.
    var line: CrossingLine?

    init(filters: FilterSettings = FilterSettings(), zone: Zone? = nil, line: CrossingLine? = nil) {
        self.filters = filters
        self.zone = zone.flatMap { $0.enabled && $0.isValid ? $0 : nil }
        self.line = line.flatMap { $0.enabled && $0.isValid ? $0 : nil }
    }

    init(_ s: AppSettings) {
        self.init(filters: s.filters, zone: s.zone, line: s.line)
    }
}

/// The zone or the line fired: its sound plays, and a snapshot is saved if the sound does play.
struct TriggerEvent: Sendable, Identifiable, Equatable {
    var id = UUID()
    /// The zone's or the line's id and name (snapshot records keep these field names, docs/DECISIONS.md).
    var zoneID: UUID
    var zoneName: String
    var at: ContinuousClock.Instant
    var date: Date
    /// Normalised person box.
    var rect: CGRect
    /// The box's score on the detect frame.
    var score: Float
    var secondLookScore: Float
    /// Set when the line fired: which way the person crossed.
    var crossing: CrossingLine.Crossing?

    var isLine: Bool { crossing != nil }
}

/// How one person box was judged this frame (overlay colour + debug reason).
struct PersonAnnotation: Sendable, Equatable {
    var detection: Detection
    /// Nil → in the zone or crossing the line, and counts (green). Otherwise grey with this reason.
    var rejection: Rejection?
    var note: String?
}

struct EngineOutput: Sendable {
    var persons: [PersonAnnotation] = []
    var birds: [Detection] = []
    var events: [TriggerEvent] = []
    /// Normalised region the model looked at (nil = whole frame).
    var roi: CGRect?
    var secondLooks: [SecondLook.Verdict] = []
    /// When the zone's / the line's cooldown ends (nil = armed), after this frame's triggers. The zone's can
    /// end earlier: once it has been empty for `Zone.rearmAfterSeconds`.
    var zoneCooldownUntil: ContinuousClock.Instant?
    var lineCooldownUntil: ContinuousClock.Instant?
}

/// A second look the frame processor must run before the zone or the line may fire.
struct VerificationRequest: Sendable, Equatable {
    var rect: CGRect
}

/// The chain after the model (DETECTION_AND_PIGEONS.md): person score → feet in the zone, or feet
/// crossing the line → second look on a full-resolution crop → cooldown. Pure value type; time comes
/// from the frames, so it replays deterministically.
///
/// Per frame: `update` judges the boxes, `secondLookRequests` says what to re-check (at most the zone's
/// best person and the line's best crosser, once if they are the same box), `resolve` takes the
/// verdicts and returns the triggers.
struct DetectionEngine: Sendable {
    private(set) var config: EngineConfig
    private(set) var zoneState = ZoneState()
    private(set) var lineState = LineState()
    /// The zone's best person this frame, waiting for its second look.
    private var candidate: Detection?
    /// The line's best crosser this frame, waiting for its second look.
    private var lineCandidate: (crossing: LineState.Candidate, detection: Detection)?

    init(config: EngineConfig = EngineConfig()) {
        self.config = config
    }

    mutating func setConfig(_ c: EngineConfig) {
        guard c != config else { return }
        if c.zone?.id != config.zone?.id { zoneState = ZoneState() }
        if c.line?.id != config.line?.id { lineState = LineState() }
        config = c
        candidate = nil
        lineCandidate = nil
    }

    mutating func update(_ r: DetectionResult, at now: ContinuousClock.Instant) -> EngineOutput {
        var out = EngineOutput(birds: r.birds)
        let globalMin = Float(config.filters.minScore)
        let elsewhere: Rejection = config.zone == nil && config.line != nil ? .outsideLine : .outsideZone
        var inside: [Int] = []
        for d in r.persons {
            var a = PersonAnnotation(detection: d)
            if let z = config.zone, z.contains(d) {
                if d.score < Float(z.minScore ?? config.filters.minScore) { a.rejection = .lowScore } else { inside.append(out.persons.count) }
            } else {
                a.rejection = d.score < globalMin ? .lowScore : elsewhere
            }
            out.persons.append(a)
        }

        let rearm = config.zone.map(\.rearmAfterSeconds).flatMap { $0 > 0 ? Duration.milliseconds(Int64($0 * 1000)) : nil }
        zoneState.update(occupied: !inside.isEmpty, at: now, rearmAfter: rearm)
        for i in inside {
            if !zoneState.isArmed {
                out.persons[i].note = "cooldown"
            } else if zoneState.isRetrying(at: now) {
                out.persons[i].rejection = .secondLookFailed
                out.persons[i].note = String(format: "re-check %.2f", zoneState.lastFailedScore)
            }
        }
        candidate = zoneState.mayCheck(at: now) ? inside.map { out.persons[$0].detection }.max { $0.score < $1.score } : nil

        lineCandidate = nil
        if let line = config.line {
            let lineMin = Float(line.minScore ?? config.filters.minScore)
            let tracked = out.persons.indices.filter { out.persons[$0].detection.score >= lineMin }
            let aspect = r.frameWidth > 0 && r.frameHeight > 0 ? Double(r.frameHeight) / Double(r.frameWidth) : 9.0 / 16
            let crossings = lineState.update(tracked.map { out.persons[$0].detection }, line: line, aspect: aspect, at: now)
            for c in crossings {
                let i = tracked[c.person]
                if out.persons[i].rejection != .secondLookFailed { out.persons[i].rejection = nil }
                let note = "crossed \(c.crossing.label)" + (lineState.isArmed ? "" : " · line cooldown")
                out.persons[i].note = out.persons[i].note.map { "\($0) · \(note)" } ?? note
                if lineState.isArmed, out.persons[i].detection.score > (lineCandidate?.detection.score ?? -1) {
                    lineCandidate = (c, out.persons[i].detection)
                }
            }
        }
        return out
    }

    /// Second looks to run on this frame, in order.
    var secondLookRequests: [VerificationRequest] {
        var r: [VerificationRequest] = []
        if let c = candidate { r.append(VerificationRequest(rect: c.rect)) }
        if let l = lineCandidate, !r.contains(where: { $0.rect == l.detection.rect }) { r.append(VerificationRequest(rect: l.detection.rect)) }
        return r
    }

    /// The verdicts for `secondLookRequests`, in the same order. Returns the triggers (zone first).
    mutating func resolve(_ verdicts: [SecondLook.Verdict], at now: ContinuousClock.Instant, date: Date = Date()) -> [TriggerEvent] {
        let requests = secondLookRequests
        func verdict(_ rect: CGRect) -> SecondLook.Verdict? {
            requests.firstIndex { $0.rect == rect }.flatMap { $0 < verdicts.count ? verdicts[$0] : nil }
        }
        var events: [TriggerEvent] = []
        if let c = candidate, let z = config.zone, let v = verdict(c.rect) {
            if v.passed {
                zoneState.fire(at: now, cooldownSeconds: z.cooldownSeconds)
                events.append(TriggerEvent(zoneID: z.id, zoneName: z.name, at: now, date: date, rect: c.rect, score: c.score,
                                           secondLookScore: v.personScore))
            } else {
                zoneState.secondLookFailed(score: v.personScore, at: now)
            }
        }
        if let (c, d) = lineCandidate, let l = config.line, let v = verdict(d.rect) {
            if v.passed {
                lineState.fire(c, at: now, cooldownSeconds: l.cooldownSeconds)
                events.append(TriggerEvent(zoneID: l.id, zoneName: l.name, at: now, date: date, rect: d.rect, score: d.score,
                                           secondLookScore: v.personScore, crossing: c.crossing))
            } else {
                lineState.secondLookFailed(c, at: now)
            }
        }
        candidate = nil
        lineCandidate = nil
        return events
    }
}
