// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// The line's minimal person tracker, crossings and cooldown (DETECTION_AND_PIGEONS.md). Pure value
/// type; time comes from the frames, so it replays deterministically.
///
/// Tracker: each frame's person boxes are matched greedily to the tracks by IoU ≥ 0.3, then the rest by
/// the nearest feet point within 10 % of the frame width; a track not seen for 1.5 s is forgotten.
/// A track remembers its last feet point that was off the line (its "anchor") and when.
/// Crossing: the move from the anchor (≤ 1.5 s old) to the current feet point goes across the segment.
struct LineState: Sendable, Equatable {
    static let matchIoU = 0.3
    /// Fallback match: feet points at most this far apart (fraction of the frame width).
    static let matchDistance = 0.10
    /// A track not seen for this long is forgotten; an older anchor can't make a crossing.
    static let forgetAfter: Duration = .milliseconds(1500)
    /// After a failed second look, the same track's crossings aren't checked again for this long
    /// (someone or something hovering on the line shouldn't cost an inference every frame).
    static let secondLookRetry = ZoneState.secondLookRetry

    struct Track: Sendable, Equatable {
        var id: Int
        var rect: CGRect
        var lastSeen: ContinuousClock.Instant
        /// The last feet point that was on one side of the line, and when it was seen.
        var anchor: CGPoint?
        var anchorAt: ContinuousClock.Instant?
        /// Directions this track has already fired (at most one event per track per direction).
        var fired: Set<CrossingLine.Crossing> = []
        var retryAt: ContinuousClock.Instant?
    }

    /// A tracked person who crossed the line this frame, in a direction the line wants.
    struct Candidate: Sendable, Equatable {
        /// Index into the persons passed to `update`.
        var person: Int
        var track: Int
        var crossing: CrossingLine.Crossing
    }

    private(set) var tracks: [Track] = []
    private(set) var cooldownUntil: ContinuousClock.Instant?
    private var nextID = 1

    var isArmed: Bool { cooldownUntil == nil }

    /// Call once per detect frame with the persons that pass the line's score. Returns the crossings this
    /// frame that match `line.direction` and that the track hasn't fired yet (cooldown not applied:
    /// see `isArmed`). `aspect` = frame height / width (for the fallback distance).
    mutating func update(_ persons: [Detection], line: CrossingLine, aspect: Double,
                         at now: ContinuousClock.Instant) -> [Candidate] {
        if let until = cooldownUntil, now >= until { cooldownUntil = nil }
        tracks.removeAll { now - $0.lastSeen > Self.forgetAfter }

        let match = Self.match(persons, tracks, aspect: aspect)
        var out: [Candidate] = []
        for (i, d) in persons.enumerated() {
            let feet = d.feetPoint
            let side = line.side(of: feet)
            guard let ti = match[i] else {
                tracks.append(Track(id: nextID, rect: d.rect, lastSeen: now, anchor: side == nil ? nil : feet,
                                    anchorAt: side == nil ? nil : now))
                nextID += 1
                continue
            }
            var t = tracks[ti]
            t.rect = d.rect
            t.lastSeen = now
            if side != nil {
                if let a = t.anchor, let at = t.anchorAt, now - at <= Self.forgetAfter,
                   let c = line.crossing(from: a, to: feet), line.direction.matches(c), !t.fired.contains(c),
                   !(t.retryAt.map { now < $0 } ?? false) {
                    out.append(Candidate(person: i, track: t.id, crossing: c))
                }
                t.anchor = feet
                t.anchorAt = now
            }
            tracks[ti] = t
        }
        return out
    }

    /// The line fired for this track: the direction is used up for it and the cooldown starts.
    mutating func fire(_ c: Candidate, at now: ContinuousClock.Instant, cooldownSeconds: Double) {
        if let i = tracks.firstIndex(where: { $0.id == c.track }) { tracks[i].fired.insert(c.crossing) }
        cooldownUntil = now + .milliseconds(Int64(cooldownSeconds * 1000))
    }

    mutating func secondLookFailed(_ c: Candidate, at now: ContinuousClock.Instant) {
        if let i = tracks.firstIndex(where: { $0.id == c.track }) { tracks[i].retryAt = now + Self.secondLookRetry }
    }

    /// Greedy matching: for each person, the index of its track (nil = new track). Pairs by IoU first
    /// (highest first), then the rest by feet distance (nearest first).
    static func match(_ persons: [Detection], _ tracks: [Track], aspect: Double) -> [Int?] {
        var result = [Int?](repeating: nil, count: persons.count)
        guard !persons.isEmpty, !tracks.isEmpty else { return result }
        var usedTrack = Set<Int>()
        var pairs: [(p: Int, t: Int, v: Double)] = []
        for (i, d) in persons.enumerated() {
            for (j, t) in tracks.enumerated() {
                let v = Geometry.iou(d.rect, t.rect)
                if v >= matchIoU { pairs.append((i, j, v)) }
            }
        }
        for pr in pairs.sorted(by: { $0.v > $1.v }) where result[pr.p] == nil && !usedTrack.contains(pr.t) {
            result[pr.p] = pr.t
            usedTrack.insert(pr.t)
        }
        pairs.removeAll()
        for (i, d) in persons.enumerated() where result[i] == nil {
            for (j, t) in tracks.enumerated() where !usedTrack.contains(j) {
                let a = d.feetPoint, b = CGPoint(x: t.rect.midX, y: t.rect.maxY)
                let dist = hypot(Double(a.x - b.x), Double(a.y - b.y) * aspect)
                if dist <= matchDistance { pairs.append((i, j, dist)) }
            }
        }
        for pr in pairs.sorted(by: { $0.v < $1.v }) where result[pr.p] == nil && !usedTrack.contains(pr.t) {
            result[pr.p] = pr.t
            usedTrack.insert(pr.t)
        }
        return result
    }
}
