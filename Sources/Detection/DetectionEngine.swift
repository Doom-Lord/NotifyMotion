// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// Everything the engine needs from the settings (an enabled, valid zone only).
struct EngineConfig: Sendable, Equatable {
    var filters = FilterSettings()
    /// Nil when there is no zone, or it is off or invalid.
    var zone: Zone?

    init(filters: FilterSettings = FilterSettings(), zone: Zone? = nil) {
        self.filters = filters
        self.zone = zone.flatMap { $0.enabled && $0.isValid ? $0 : nil }
    }

    init(_ s: AppSettings) {
        self.init(filters: s.filters, zone: s.zone)
    }
}

/// The zone fired: its sound plays, and a snapshot is saved if the sound does play.
struct TriggerEvent: Sendable, Identifiable, Equatable {
    var id = UUID()
    /// The zone's id and name.
    var zoneID: UUID
    var zoneName: String
    var at: ContinuousClock.Instant
    var date: Date
    /// Normalised person box.
    var rect: CGRect
    /// The box's score on the detect frame.
    var score: Float
    var secondLookScore: Float
}

/// How one person box was judged this frame (overlay colour + debug reason).
struct PersonAnnotation: Sendable, Equatable {
    var detection: Detection
    /// Nil → in the zone, and counts (green). Otherwise grey with this reason.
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
    /// When the zone's cooldown ends (nil = armed), after this frame's triggers. It can end earlier: once
    /// the zone has been empty for `Zone.rearmAfterSeconds`.
    var zoneCooldownUntil: ContinuousClock.Instant?
}

/// A second look the frame processor must run before the zone may fire.
struct VerificationRequest: Sendable, Equatable {
    var rect: CGRect
}

/// The chain after the model (DETECTION_AND_PIGEONS.md): person score → in the zone → second look on a
/// full-resolution crop → cooldown. Pure value type; time comes from the frames, so it replays
/// deterministically.
///
/// Per frame: `update` judges the boxes, `secondLookRequests` says what to re-check (at most the zone's
/// best person), `resolve` takes the verdict and returns the trigger.
struct DetectionEngine: Sendable {
    private(set) var config: EngineConfig
    private(set) var zoneState = ZoneState()
    /// The zone's best person this frame, waiting for its second look.
    private var candidate: Detection?

    init(config: EngineConfig = EngineConfig()) {
        self.config = config
    }

    mutating func setConfig(_ c: EngineConfig) {
        guard c != config else { return }
        if c.zone?.id != config.zone?.id { zoneState = ZoneState() }
        config = c
        candidate = nil
    }

    mutating func update(_ r: DetectionResult, at now: ContinuousClock.Instant) -> EngineOutput {
        var out = EngineOutput(birds: r.birds)
        let globalMin = Float(config.filters.minScore)
        var inside: [Int] = []
        for d in r.persons {
            var a = PersonAnnotation(detection: d)
            if let z = config.zone, z.contains(d) {
                if d.score < Float(z.minScore ?? config.filters.minScore) { a.rejection = .lowScore } else { inside.append(out.persons.count) }
            } else {
                a.rejection = d.score < globalMin ? .lowScore : .outsideZone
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
        return out
    }

    /// Second looks to run on this frame, in order.
    var secondLookRequests: [VerificationRequest] {
        candidate.map { [VerificationRequest(rect: $0.rect)] } ?? []
    }

    /// The verdicts for `secondLookRequests`, in the same order. Returns the triggers.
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
        candidate = nil
        return events
    }
}
