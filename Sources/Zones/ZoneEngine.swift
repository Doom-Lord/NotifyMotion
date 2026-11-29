// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// A zone with its effective rules (zone overrides → global defaults → night adjustments).
struct ResolvedZone: Sendable, Equatable {
    var zone: Zone
    var threshold: Float
    var persistenceFrames: Int
    var minDwellSeconds: Double
    /// The zone's own minimum height, or the global (night) one.
    var minHeight: Double
    var cooldownSeconds: Double
    var rearmAfterSeconds: Double
    var stationaryRetriggerSeconds: Double

    var id: UUID { zone.id }

    init(_ zone: Zone, filters f: FilterSettings, night: Bool) {
        self.zone = zone
        threshold = Float((zone.threshold ?? f.threshold) + (night ? f.night.thresholdDelta : 0))
        persistenceFrames = (zone.persistenceFrames ?? f.persistenceFrames) + (night ? f.night.extraPersistenceFrames : 0)
        minDwellSeconds = zone.minDwellSeconds ?? f.minDwellSeconds
        minHeight = zone.minHeight ?? (night ? f.night.minHeight : f.minHeight)
        cooldownSeconds = zone.cooldownSeconds ?? f.cooldownSeconds
        rearmAfterSeconds = f.rearmAfterSeconds
        stationaryRetriggerSeconds = f.stationaryRetriggerSeconds
    }

    /// Feet-point rule (default) or any overlap (PRD §4).
    func contains(_ d: Detection) -> Bool {
        switch zone.rule {
        case .feet: Geometry.contains(d.feetPoint, polygon: zone.points)
        case .anyOverlap: Geometry.intersects(rect: d.rect, polygon: zone.points)
        }
    }
}

/// Layers 4 and 8 per zone: which confirmed tracks are inside, for how many consecutive detect
/// frames, and whether the zone may fire (cooldown / re-arm). Pure value type; zones are independent.
struct ZoneEngine: Sendable {
    struct Person: Sendable {
        var trackID: Int
        var detection: Detection
        var medianScore: Float
        var stationaryFor: Double
    }

    struct Occupant: Sendable, Equatable {
        var consecutiveFrames: Int
        var enteredAt: ContinuousClock.Instant
    }

    struct State: Sendable, Equatable {
        var armed = true
        var cooldownUntil: ContinuousClock.Instant?
        var emptySince: ContinuousClock.Instant?
        var occupants: [Int: Occupant] = [:]
        var lastEvent: ContinuousClock.Instant?
        var eventCount = 0
    }

    /// One person's standing in one zone this frame. `rejection == nil` → it counts.
    struct Membership: Sendable, Equatable {
        var zoneID: UUID
        var trackID: Int
        var rejection: Rejection?
        var note: String?
    }

    private(set) var states: [UUID: State] = [:]

    func state(_ id: UUID) -> State? { states[id] }

    /// Feed the persons that passed the per-frame filters (with their tracks). Returns the
    /// membership of every person that is inside a zone.
    mutating func update(zones: [ResolvedZone], persons: [Person], at now: ContinuousClock.Instant) -> [Membership] {
        let ids = Set(zones.map(\.id))
        states = states.filter { ids.contains($0.key) }
        var result: [Membership] = []
        for z in zones {
            var s = states[z.id] ?? State()
            var occupants: [Int: Occupant] = [:]
            for p in persons where z.contains(p.detection) {
                var o = s.occupants[p.trackID] ?? Occupant(consecutiveFrames: 0, enteredAt: now)
                o.consecutiveFrames += 1
                occupants[p.trackID] = o
                result.append(Membership(zoneID: z.id, trackID: p.trackID, rejection: nil, note: nil))
                let i = result.count - 1
                if Double(p.detection.rect.height) < z.minHeight {
                    result[i].rejection = .tooShort
                    result[i].note = "< \(Int((z.minHeight * 100).rounded())) % high"
                } else if p.medianScore < z.threshold {
                    result[i].rejection = .notConfirmed
                    result[i].note = String(format: "median %.2f < %.2f", p.medianScore, z.threshold)
                } else if o.consecutiveFrames < z.persistenceFrames {
                    result[i].rejection = .notPersistent
                    result[i].note = "\(o.consecutiveFrames)/\(z.persistenceFrames) frames"
                } else if (now - o.enteredAt).seconds < z.minDwellSeconds {
                    result[i].rejection = .dwell
                    result[i].note = String(format: "%.1f/%.0f s", (now - o.enteredAt).seconds, z.minDwellSeconds)
                } else if p.stationaryFor >= z.stationaryRetriggerSeconds {
                    result[i].rejection = .stationary
                    result[i].note = "still for \(Self.duration(p.stationaryFor))"
                }
            }
            // Missing a frame (or stepping out) restarts the count: persistence = consecutive frames.
            s.occupants = occupants
            if occupants.isEmpty { s.emptySince = s.emptySince ?? now } else { s.emptySince = nil }
            if !s.armed {
                let cooled = s.cooldownUntil.map { now >= $0 } ?? true
                let emptyLongEnough = s.emptySince.map { (now - $0).seconds >= z.rearmAfterSeconds } ?? false
                if cooled || emptyLongEnough {
                    s.armed = true
                    s.cooldownUntil = nil
                }
            }
            states[z.id] = s
        }
        return result
    }

    func isArmed(_ id: UUID) -> Bool { states[id]?.armed ?? true }

    /// "45 s" under a minute (the retrigger can be as short as 10 s), else whole minutes.
    static func duration(_ seconds: Double) -> String {
        seconds < 60 ? "\(Int(seconds)) s" : "\(Int(seconds / 60)) min"
    }

    /// The zone played its sound: cooldown starts (Layer 8).
    mutating func fire(_ z: ResolvedZone, at now: ContinuousClock.Instant) {
        var s = states[z.id] ?? State()
        s.armed = false
        s.cooldownUntil = now + .milliseconds(Int64(z.cooldownSeconds * 1000))
        s.emptySince = nil
        s.lastEvent = now
        s.eventCount += 1
        states[z.id] = s
    }

    mutating func reset() { states = [:] }
}
