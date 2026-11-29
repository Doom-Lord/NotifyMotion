// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// One person followed across detect frames (DETECTION_AND_PIGEONS.md Layers 3, 4, 7).
struct Track: Sendable, Equatable, Identifiable {
    enum SecondLookState: Sendable, Equatable {
        case unchecked
        case passed(score: Float)
        /// Re-check allowed again at `retryAt` (a pigeon track shouldn't cost an inference every frame).
        case failed(score: Float, retryAt: ContinuousClock.Instant)
    }

    let id: Int
    var detection: Detection
    /// Last `scoreWindow` scores, oldest first.
    var scores: [Float]
    let firstSeen: ContinuousClock.Instant
    var lastSeen: ContinuousClock.Instant
    var hits = 1
    /// Box centre where the track last "settled"; it re-anchors when it moves more than `stationaryDistance`.
    var anchor: CGPoint
    var stationarySince: ContinuousClock.Instant
    var secondLook: SecondLookState = .unchecked

    var rect: CGRect { detection.rect }
    /// Median of the last few scores: one lucky frame isn't enough, one unlucky frame doesn't kill a real person.
    var medianScore: Float { median(scores) }

    func age(at now: ContinuousClock.Instant) -> Double { (now - firstSeen).seconds }
    func stationaryFor(at now: ContinuousClock.Instant) -> Double { (now - stationarySince).seconds }
}

/// Greedy IoU tracker: each frame, pairs with the highest IoU (≥ threshold) are matched first;
/// unmatched detections start new tracks; tracks unseen for `maxAge` die. Pure value type.
struct Tracker: Sendable {
    struct Parameters: Sendable, Equatable {
        var iouThreshold = 0.3
        var maxAgeSeconds = 1.5
        var scoreWindow = 5
        var stationaryDistance = 0.02
    }

    private(set) var tracks: [Track] = []
    private var nextID = 1

    /// Returns the track id for each detection (same order).
    mutating func update(_ detections: [Detection], at now: ContinuousClock.Instant, _ p: Parameters) -> [Int] {
        tracks.removeAll { (now - $0.lastSeen).seconds > p.maxAgeSeconds }

        var pairs: [(iou: Double, t: Int, d: Int)] = []
        for (ti, t) in tracks.enumerated() {
            for (di, d) in detections.enumerated() {
                let v = Geometry.iou(t.rect, d.rect)
                if v >= p.iouThreshold { pairs.append((v, ti, di)) }
            }
        }
        pairs.sort { $0.iou > $1.iou }
        var trackUsed = Set<Int>(), detTrack = [Int?](repeating: nil, count: detections.count)
        for pair in pairs where !trackUsed.contains(pair.t) && detTrack[pair.d] == nil {
            trackUsed.insert(pair.t)
            detTrack[pair.d] = pair.t
        }

        var ids = [Int](repeating: 0, count: detections.count)
        for (di, d) in detections.enumerated() {
            let center = CGPoint(x: d.rect.midX, y: d.rect.midY)
            if let ti = detTrack[di] {
                var t = tracks[ti]
                t.detection = d
                t.scores.append(d.score)
                if t.scores.count > p.scoreWindow { t.scores.removeFirst(t.scores.count - p.scoreWindow) }
                t.lastSeen = now
                t.hits += 1
                if Geometry.distance(center, t.anchor) > p.stationaryDistance {
                    t.anchor = center
                    t.stationarySince = now
                }
                tracks[ti] = t
                ids[di] = t.id
            } else {
                let t = Track(id: nextID, detection: d, scores: [d.score], firstSeen: now, lastSeen: now,
                              anchor: center, stationarySince: now)
                nextID += 1
                tracks.append(t)
                ids[di] = t.id
            }
        }
        return ids
    }

    func track(_ id: Int) -> Track? { tracks.first { $0.id == id } }

    mutating func modify(_ id: Int, _ change: (inout Track) -> Void) {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return }
        change(&tracks[i])
    }

    mutating func reset() { tracks = [] }
}

/// Median of a small list (mean of the middle two for even counts). 0 for an empty list.
func median(_ values: [Float]) -> Float {
    guard !values.isEmpty else { return 0 }
    let s = values.sorted()
    let m = s.count / 2
    return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
}
