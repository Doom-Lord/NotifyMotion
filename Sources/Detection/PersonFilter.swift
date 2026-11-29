// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// Why a person box doesn't count. Shown next to grey boxes in the debug overlay and counted by
/// `tools/replay`. Ordered by the layer that rejects it (DETECTION_AND_PIGEONS.md).
enum Rejection: String, Sendable, Hashable, CaseIterable, Comparable {
    // per frame, before tracking
    case lowScore, masked, tooSmall, tooLarge, tooShort, wrongShape, birdOverlap
    // per track / zone
    case learnedFalsePositive, outsideZones, notConfirmed, notPersistent, dwell, stationary, secondLookFailed

    var label: String {
        switch self {
        case .lowScore: "low score"
        case .masked: "ignore mask"
        case .tooSmall: "too small"
        case .tooLarge: "too large"
        case .tooShort: "too short"
        case .wrongShape: "wrong shape"
        case .birdOverlap: "bird overlap"
        case .learnedFalsePositive: "not a person (learned)"
        case .outsideZones: "outside zones"
        case .notConfirmed: "not confirmed"
        case .notPersistent: "too short-lived"
        case .dwell: "dwell"
        case .stationary: "stationary"
        case .secondLookFailed: "second look failed"
        }
    }

    var layer: String {
        switch self {
        case .lowScore, .notConfirmed: "L3"
        case .masked, .outsideZones: "L1"
        case .tooSmall, .tooLarge, .tooShort, .wrongShape: "L2"
        case .notPersistent, .dwell: "L4"
        case .birdOverlap: "L5"
        case .secondLookFailed: "L6"
        case .learnedFalsePositive, .stationary: "L7"
        }
    }

    static func < (a: Rejection, b: Rejection) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// Per-frame checks on one person box, before tracking: Layers 3 (minScore), 1 (masks),
/// 2 (size & shape) and 5 (bird veto). Layer 0 is implicit: only persons are passed in.
struct PersonFilter: Sendable {
    var minScore: Float
    var masks: [[CGPoint]]
    var minArea: Double
    var maxArea: Double
    var minHeight: Double
    var minAspect: Double
    var maxAspect: Double
    var birdVetoIoU: Double
    var birdVetoScore: Float

    init(_ f: FilterSettings, masks: [[CGPoint]], minHeight: Double) {
        minScore = Float(f.minScore)
        self.masks = masks
        minArea = f.minArea
        maxArea = f.maxArea
        self.minHeight = minHeight
        minAspect = f.minAspect
        maxAspect = f.maxAspect
        birdVetoIoU = f.birdVetoIoU
        birdVetoScore = Float(f.birdVetoScore)
    }

    /// `frameAspect` = frame width / height (aspect ratio is measured in pixels, boxes are normalised).
    func check(_ d: Detection, birds: [Detection], frameAspect: Double) -> Rejection? {
        if d.score < minScore { return .lowScore }
        if masks.contains(where: { Geometry.contains(d.feetPoint, polygon: $0) }) { return .masked }
        let area = Double(d.rect.width * d.rect.height)
        if area < minArea { return .tooSmall }
        if area > maxArea { return .tooLarge }
        if Double(d.rect.height) < minHeight { return .tooShort }
        let aspect = Self.aspect(d.rect, frameAspect: frameAspect)
        if aspect < minAspect || aspect > maxAspect { return .wrongShape }
        if birds.contains(where: { $0.score >= birdVetoScore && Geometry.iou($0.rect, d.rect) >= birdVetoIoU }) { return .birdOverlap }
        return nil
    }

    /// Height / width in pixels.
    static func aspect(_ r: CGRect, frameAspect: Double) -> Double {
        guard r.width > 0 else { return .infinity }
        return Double(r.height) / (Double(r.width) * frameAspect)
    }
}
