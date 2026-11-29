// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// Everything the engine needs from the settings (enabled, valid zones and masks only).
struct EngineConfig: Sendable, Equatable {
    var filters = FilterSettings()
    var zones: [Zone] = []
    var masks: [IgnoreMask] = []
    var falsePositives: [CGRect] = []

    init(filters: FilterSettings = FilterSettings(), zones: [Zone] = [], masks: [IgnoreMask] = [], falsePositives: [CGRect] = []) {
        self.filters = filters
        self.zones = zones.filter { $0.enabled && $0.isValid }
        self.masks = masks.filter { $0.enabled && $0.isValid }
        self.falsePositives = falsePositives
    }

    init(_ s: AppSettings) {
        self.init(filters: s.filters, zones: s.zones, masks: s.masks, falsePositives: s.activeFalsePositives.map(\.rect))
    }
}

/// A zone fired (Phase 4 plays its sound, Phase 5 saves the snapshot).
struct TriggerEvent: Sendable, Identifiable, Equatable {
    var id = UUID()
    var zoneID: UUID
    var zoneName: String
    var trackID: Int
    var at: ContinuousClock.Instant
    var date: Date
    /// Normalised person box.
    var rect: CGRect
    var medianScore: Float
    /// Nil when second look is off.
    var secondLookScore: Float?
    var isNight: Bool
}

/// How one person box was judged this frame (overlay colour + debug reason).
struct PersonAnnotation: Sendable, Equatable {
    var detection: Detection
    var trackID: Int?
    /// Nil → inside a zone and counts (green). Otherwise grey with this reason.
    var rejection: Rejection?
    var note: String?
    /// Zones it counts in.
    var zones: [UUID] = []
    var medianScore: Float?
}

struct EngineOutput: Sendable {
    var persons: [PersonAnnotation] = []
    var birds: [Detection] = []
    /// Zones with a person (past the per-frame filters) inside.
    var occupied: Set<UUID> = []
    var events: [TriggerEvent] = []
    var isNight = false
    /// Normalised region the model looked at (nil = whole frame).
    var roi: CGRect?
    var secondLooks: [SecondLook.Verdict] = []
}

/// Second-look work the pipeline must do before a zone may fire.
struct VerificationRequest: Sendable, Equatable {
    var trackID: Int
    var rect: CGRect
}

/// Layers 0–8 glued together: per-frame filters → tracker → learned FPs → zones →
/// second look → cooldown. Pure value type; time comes from the frames, so it replays deterministically.
struct DetectionEngine: Sendable {
    static let secondLookRetry: Duration = .seconds(3)

    private(set) var config: EngineConfig
    private(set) var tracker = Tracker()
    private(set) var zones = ZoneEngine()
    private var candidates: [(zone: ResolvedZone, trackID: Int)] = []
    private var isNight = false

    init(config: EngineConfig = EngineConfig()) {
        self.config = config
    }

    mutating func setConfig(_ c: EngineConfig) {
        guard c != config else { return }
        config = c
        candidates = []
    }

    /// Per-frame minimum height: the global (or night) one, lowered by any zone that allows smaller people.
    func frameMinHeight(night: Bool) -> Double {
        let base = night ? config.filters.night.minHeight : config.filters.minHeight
        return config.zones.compactMap(\.minHeight).reduce(base, min)
    }

    func resolvedZones(night: Bool) -> [ResolvedZone] {
        config.zones.map { ResolvedZone($0, filters: config.filters, night: night) }
    }

    mutating func update(_ r: DetectionResult, at now: ContinuousClock.Instant, night: Bool) -> EngineOutput {
        isNight = night
        let f = config.filters
        let birds = r.birds
        let frameAspect = r.frameHeight > 0 ? Double(r.frameWidth) / Double(r.frameHeight) : 16.0 / 9
        let filter = PersonFilter(f, masks: config.masks.map(\.points), minHeight: frameMinHeight(night: night))

        var out = EngineOutput(birds: birds, isNight: night)
        var accepted: [Detection] = []
        for d in r.persons {
            if let why = filter.check(d, birds: birds, frameAspect: frameAspect) {
                out.persons.append(PersonAnnotation(detection: d, rejection: why))
            } else {
                accepted.append(d)
            }
        }

        let ids = tracker.update(accepted, at: now, Tracker.Parameters(
            iouThreshold: f.trackIoU, maxAgeSeconds: f.trackMaxAgeSeconds,
            scoreWindow: f.scoreWindow, stationaryDistance: f.stationaryDistance))

        var zonePersons: [ZoneEngine.Person] = []
        var annotations: [PersonAnnotation] = []
        for (d, id) in zip(accepted, ids) {
            guard let t = tracker.track(id) else { continue }
            var a = PersonAnnotation(detection: d, trackID: id, rejection: nil, medianScore: t.medianScore)
            // Layer 7: a learned "Not a person" box that hasn't moved.
            let still = t.stationaryFor(at: now) >= min(t.age(at: now), f.falsePositiveStationarySeconds)
            if still, config.falsePositives.contains(where: { Geometry.iou($0, d.rect) >= f.falsePositiveIoU }) {
                a.rejection = .learnedFalsePositive
            } else {
                zonePersons.append(ZoneEngine.Person(trackID: id, detection: d, medianScore: t.medianScore,
                                                     stationaryFor: t.stationaryFor(at: now)))
            }
            annotations.append(a)
        }

        let resolved = resolvedZones(night: night)
        let memberships = zones.update(zones: resolved, persons: zonePersons, at: now)
        out.occupied = Set(memberships.map(\.zoneID))
        candidates = []
        for i in annotations.indices where annotations[i].rejection == nil {
            let id = annotations[i].trackID!
            let mine = memberships.filter { $0.trackID == id }
            guard !mine.isEmpty else {
                annotations[i].rejection = .outsideZones
                continue
            }
            var counting = mine.filter { $0.rejection == nil }
            if !counting.isEmpty, f.secondLook, case .failed(let score, let retryAt) = tracker.track(id)?.secondLook, now < retryAt {
                annotations[i].rejection = .secondLookFailed
                annotations[i].note = String(format: "re-check %.2f", score)
                counting = []
            }
            if counting.isEmpty {
                if annotations[i].rejection == nil {
                    let best = mine.min { $0.rejection! < $1.rejection! }!
                    annotations[i].rejection = best.rejection
                    annotations[i].note = best.note
                }
            } else {
                annotations[i].zones = counting.map(\.zoneID)
                for m in counting {
                    if let z = resolved.first(where: { $0.id == m.zoneID }), zones.isArmed(z.id) {
                        candidates.append((z, id))
                    }
                }
                if counting.allSatisfy({ !zones.isArmed($0.zoneID) }) { annotations[i].note = "cooldown" }
            }
        }
        out.persons += annotations
        return out
    }

    /// Fires every candidate that is verified (or when second look is off) and asks for second
    /// looks for the others. Call again after `recordSecondLook` to fire the ones that passed.
    mutating func evaluate(at now: ContinuousClock.Instant, date: Date = Date()) -> (events: [TriggerEvent], requests: [VerificationRequest]) {
        var events: [TriggerEvent] = []
        var requests: [VerificationRequest] = []
        for (z, id) in candidates where zones.isArmed(z.id) {
            guard let t = tracker.track(id) else { continue }
            var secondScore: Float?
            if config.filters.secondLook {
                switch t.secondLook {
                case .passed(let s):
                    secondScore = s
                case .unchecked:
                    if !requests.contains(where: { $0.trackID == id }) { requests.append(VerificationRequest(trackID: id, rect: t.rect)) }
                    continue
                case .failed(_, let retryAt):
                    if now >= retryAt, !requests.contains(where: { $0.trackID == id }) {
                        requests.append(VerificationRequest(trackID: id, rect: t.rect))
                    }
                    continue
                }
            }
            zones.fire(z, at: now)
            events.append(TriggerEvent(zoneID: z.id, zoneName: z.zone.name, trackID: id, at: now, date: date, rect: t.rect,
                                       medianScore: t.medianScore, secondLookScore: secondScore, isNight: isNight))
        }
        return (events, requests)
    }

    mutating func recordSecondLook(_ v: SecondLook.Verdict, trackID: Int, at now: ContinuousClock.Instant) {
        tracker.modify(trackID) { t in
            t.secondLook = v.passed ? .passed(score: v.personScore) : .failed(score: v.personScore, retryAt: now + Self.secondLookRetry)
        }
    }

    mutating func reset() {
        tracker.reset()
        zones.reset()
        candidates = []
    }
}
