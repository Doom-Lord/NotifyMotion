// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// COCO-80 class ids the app cares about (only `person` triggers, DETECTION_AND_PIGEONS.md).
enum DetectionClass {
    static let person = 0
    static let bird = 14
    /// Classes kept by the whole-frame postprocess: people trigger, birds are negative evidence.
    static let kept: Set<Int> = [person, bird]
    /// COCO-80's animals (coco80.txt ids 14–23): bird, cat, dog, horse, sheep, cow, elephant, bear, zebra, giraffe.
    static let animals: Set<Int> = Set(14...23)
    /// Classes kept on a second-look crop: a person, and the animals that may veto it (a dog or a pigeon
    /// scoring higher there means no alarm). Objects a person carries or rides (bicycle, backpack, umbrella…)
    /// are left out so they can't veto a real person (owner, 2026-12-01, DECISIONS.md).
    static let secondLookKept: Set<Int> = animals.union([person])

    static func label(_ id: Int) -> String {
        switch id {
        case person: "person"
        case bird: "bird"
        default: "class \(id)"
        }
    }
}

/// One detected object in **normalised frame coordinates** (0–1, origin top-left, y down).
/// Normalised so a box maps onto the preview at any view size (PRD §2.1).
struct Detection: Sendable, Equatable {
    var classID: Int
    var score: Float
    /// x, y = top-left corner; width/height as fractions of the frame.
    var rect: CGRect

    var label: String { DetectionClass.label(classID) }
    var isPerson: Bool { classID == DetectionClass.person }
    var isBird: Bool { classID == DetectionClass.bird }
    /// Bottom-centre ("feet point"), used by zones.
    var feetPoint: CGPoint { CGPoint(x: rect.midX, y: rect.maxY) }
}

/// Where the time went for one detect frame, in milliseconds.
struct DetectTimings: Sendable, Equatable {
    var preprocessMS: Double = 0
    var inferenceMS: Double = 0
    var postprocessMS: Double = 0
    var totalMS: Double { preprocessMS + inferenceMS + postprocessMS }
}

/// Output of one inference over one frame. Everything the tracker, filters and zones need.
struct DetectionResult: Sendable {
    /// Person + bird detections with score ≥ the postprocess confidence (0.25), after NMS.
    var detections: [Detection]
    /// Size of the frame the detections were computed on.
    var frameWidth: Int
    var frameHeight: Int
    /// When the source frame arrived (monotonic) — for latency and "nearest main frame" lookups.
    var frameReceivedAt: ContinuousClock.Instant
    var finishedAt: ContinuousClock.Instant
    var timings: DetectTimings

    var persons: [Detection] { detections.filter(\.isPerson) }
    var birds: [Detection] { detections.filter(\.isBird) }
    /// Frame arrival → detections ready.
    var latencyMS: Double { (finishedAt - frameReceivedAt).seconds * 1000 }
}
