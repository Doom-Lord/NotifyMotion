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
        /// The best animal overlapping the person (a bird, a dog…). Carried or ridden objects (bicycle,
        /// backpack, umbrella) aren't kept on the crop, so they never count here.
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

    /// Pass = the best person overlapping the target scores ≥ `minScore` and beats every animal overlapping
    /// it (bird, dog…). `detections` holds only `Detection.secondLookKept` classes, so carried or ridden
    /// objects (bicycle, backpack, umbrella) don't count.
    static func verdict(_ detections: [Detection], target: CGRect, minScore: Float, matchIoU: Double = 0.3) -> Verdict {
        var person: Float = 0, other: Float = 0
        for d in detections where Geometry.iou(d.rect, target) >= matchIoU {
            if d.isPerson { person = max(person, d.score) } else { other = max(other, d.score) }
        }
        return Verdict(passed: person >= minScore && person > other, personScore: person, otherScore: other)
    }
}
