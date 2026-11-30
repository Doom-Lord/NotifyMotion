// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// Re-check a person about to fire on a crop of the full-resolution frame.
enum SecondLook {
    /// Room around the person box on every side (fraction of the box).
    static let padding = 0.3
    /// Crops are at least this many pixels square where the frame allows.
    static let minPixels = 160

    struct Verdict: Sendable, Equatable {
        var passed: Bool
        var personScore: Float
        /// The best other class overlapping the person (a bird, a dog…).
        var otherScore: Float
    }

    /// Box (normalised) + `padding` on every side, at least `minPixels` square where the frame allows,
    /// in frame pixels, inside the frame.
    static func cropRect(for rect: CGRect, frameWidth: Int, frameHeight: Int,
                         padding: Double = SecondLook.padding, minPixels: Int = SecondLook.minPixels) -> CGRect {
        let fw = Double(frameWidth), fh = Double(frameHeight)
        var w = Double(rect.width) * fw * (1 + 2 * padding)
        var h = Double(rect.height) * fh * (1 + 2 * padding)
        w = min(max(w, Double(minPixels)), fw)
        h = min(max(h, Double(minPixels)), fh)
        let cx = Double(rect.midX) * fw, cy = Double(rect.midY) * fh
        let x = min(max(cx - w / 2, 0), fw - w)
        let y = min(max(cy - h / 2, 0), fh - h)
        return CGRect(x: x, y: y, width: w, height: h).integral.intersection(CGRect(x: 0, y: 0, width: fw, height: fh))
    }

    /// Pass = the best person overlapping the target scores ≥ `minScore` and beats every other class
    /// overlapping it (person must be the crop's best class there).
    static func verdict(_ detections: [Detection], target: CGRect, minScore: Float, matchIoU: Double = 0.3) -> Verdict {
        var person: Float = 0, other: Float = 0
        for d in detections where Geometry.iou(d.rect, target) >= matchIoU {
            if d.isPerson { person = max(person, d.score) } else { other = max(other, d.score) }
        }
        return Verdict(passed: person >= minScore && person > other, personScore: person, otherScore: other)
    }
}

/// Region-of-interest crop: the model looks only at the area around the zone, so small, far people get
/// more model pixels (ARCHITECTURE.md).
enum RegionOfInterest {
    /// Extra room above (fraction of the frame height): the zone is drawn on the ground, so a person
    /// standing at its far edge reaches above it.
    static let headroom = 0.35
    /// Extra room on every side (fraction of the shape's size).
    static let margin = 0.15
    /// Crops are at least this many pixels per side (smaller adds no detail).
    static let minPixels = 640

    /// Extra room around the line's bounding box on every side (fraction of the frame): a near-horizontal
    /// line has no height of its own, and the people crossing it stand beside it (docs/DECISIONS.md).
    static let lineMargin = 0.10

    /// The shapes the crop must cover: the zone's bounding box, the line's (+ `lineMargin`).
    static func boxes(zone: Zone?, line: CrossingLine?) -> [CGRect] {
        var out: [CGRect] = []
        if let zone { out.append(Geometry.boundingRect(zone.points)) }
        if let line {
            out.append(Geometry.boundingRect([line.start, line.end]).insetBy(dx: -lineMargin, dy: -lineMargin))
        }
        return out
    }

    /// Normalised region around `boxes` (+ margin, + headroom), nil without boxes.
    static func rect(around boxes: [CGRect], margin: Double = RegionOfInterest.margin) -> CGRect? {
        guard var r = boxes.first else { return nil }
        for b in boxes.dropFirst() { r = r.union(b) }
        let mx = r.width * margin, my = r.height * margin
        r = CGRect(x: r.minX - mx, y: r.minY - my - headroom, width: r.width + 2 * mx, height: r.height + 2 * my + headroom)
        return r.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// Crop in frame pixels, grown to at least `minPixels` per side and kept inside the frame. Nil when it
    /// would cover (nearly) the whole frame anyway.
    static func cropPixels(_ roi: CGRect, frameWidth: Int, frameHeight: Int, minPixels: Int = RegionOfInterest.minPixels) -> CGRect? {
        let fw = Double(frameWidth), fh = Double(frameHeight)
        var w = max(Double(roi.width) * fw, min(Double(minPixels), fw))
        var h = max(Double(roi.height) * fh, min(Double(minPixels), fh))
        w = min(w, fw); h = min(h, fh)
        if w >= 0.9 * fw, h >= 0.9 * fh { return nil }
        let cx = Double(roi.midX) * fw, cy = Double(roi.midY) * fh
        let x = min(max(cx - w / 2, 0), fw - w)
        let y = min(max(cy - h / 2, 0), fh - h)
        return CGRect(x: x, y: y, width: w, height: h).integral.intersection(CGRect(x: 0, y: 0, width: fw, height: fh))
    }
}
