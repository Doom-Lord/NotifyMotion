// SPDX-License-Identifier: GPL-3.0-or-later
import Accelerate
import Foundation

/// Decodes the raw YOLOv9 output `[1, 4 + C, N]` (rows: cx, cy, w, h in input pixels, then C
/// sigmoid class scores; no objectness) into detections, exactly like YOLO's own
/// `non_max_suppression(classes=…)` and the Python fixtures:
/// best class per anchor (argmax over all C) → keep if score ≥ `confidence` and the class is in
/// `keepClasses` → class-wise greedy NMS (IoU > `iou` suppresses) → undo the letterbox.
///
/// Holds reusable scratch memory, so one instance belongs to one actor.
final class YOLOPostprocessor {
    struct Config: Sendable, Equatable {
        var confidence: Float = 0.25
        var iou: Float = 0.45
        var keepClasses: Set<Int> = DetectionClass.kept
        var maxDetections = 300
    }

    /// A box in model-input pixels.
    struct Candidate: Equatable, Sendable {
        var classID: Int
        var score: Float
        var x1: Float, y1: Float, x2: Float, y2: Float

        var area: Float { max(0, x2 - x1) * max(0, y2 - y1) }

        func iou(_ o: Candidate) -> Float {
            let iw = min(x2, o.x2) - max(x1, o.x1)
            let ih = min(y2, o.y2) - max(y1, o.y1)
            guard iw > 0, ih > 0 else { return 0 }
            let inter = iw * ih
            return inter / (area + o.area - inter)
        }
    }

    var config: Config
    let numClasses: Int
    private var maxScores: [Float] = []
    private var maxScores16: [Float16] = []

    init(config: Config = Config(), numClasses: Int = 80) {
        self.config = config
        self.numClasses = numClasses
    }

    // MARK: - Entry points

    /// Raw output as Float32, row-major `[4 + C, numAnchors]`, rows `rowStride` elements apart.
    func detections(raw: UnsafeBufferPointer<Float>, numAnchors: Int, rowStride: Int? = nil,
                    geometry: LetterboxGeometry) -> [Detection] {
        let stride = rowStride ?? numAnchors
        return map(nms(decode(raw: raw, numAnchors: numAnchors, rowStride: stride)), geometry)
    }

    private func map(_ kept: [Candidate], _ geometry: LetterboxGeometry) -> [Detection] {
        kept.compactMap { c in
            let rect = geometry.normalized(x1: c.x1, y1: c.y1, x2: c.x2, y2: c.y2)
            guard rect.width > 0, rect.height > 0 else { return nil }
            return Detection(classID: c.classID, score: c.score, rect: rect)
        }
    }

    /// Raw output as Float16 (what the bundled FP16 model returns). The class maxima are computed
    /// directly in FP16 with SIMD (no conversion of the 705 k values); only candidate columns are
    /// read as Float.
    func detections(raw16: UnsafeRawPointer, numAnchors: Int, rowStride: Int, geometry: LetterboxGeometry) -> [Detection] {
        let kept = nms(decode(raw16: raw16.assumingMemoryBound(to: Float16.self), numAnchors: numAnchors, rowStride: rowStride))
        return map(kept, geometry)
    }

    // MARK: - Steps

    /// Candidates sorted by score, highest first.
    func decode(raw: UnsafeBufferPointer<Float>, numAnchors n: Int, rowStride: Int) -> [Candidate] {
        guard let base = raw.baseAddress, raw.count >= (3 + numClasses) * rowStride + n else { return [] }
        // Best class score per anchor: element-wise max over the C class rows (vectorised).
        if maxScores.count != n { maxScores = [Float](repeating: 0, count: n) }
        maxScores.withUnsafeMutableBufferPointer { best in
            let bestBase = best.baseAddress!
            bestBase.update(from: base + 4 * rowStride, count: n)
            for c in 1..<numClasses {
                vDSP_vmax(bestBase, 1, base + (4 + c) * rowStride, 1, bestBase, 1, vDSP_Length(n))
            }
        }
        let conf = config.confidence
        return maxScores.withUnsafeBufferPointer { best in
            candidates(anchors: n, isCandidate: { best[$0] >= conf }, value: { base[$0 * rowStride + $1] })
        }
    }

    /// FP16 version of `decode(raw:)`: same result as converting to Float first (FP16 → Float is exact,
    /// and comparing in FP16 against the FP16-rounded threshold only pre-selects; the exact check is in Float).
    func decode(raw16 base: UnsafePointer<Float16>, numAnchors n: Int, rowStride: Int) -> [Candidate] {
        if maxScores16.count != n { maxScores16 = [Float16](repeating: 0, count: n) }
        let lanes = 16
        let vectorEnd = n - n % lanes
        maxScores16.withUnsafeMutableBufferPointer { best in
            let b = best.baseAddress!
            b.update(from: base + 4 * rowStride, count: n)
            for c in 1..<numClasses {
                let row = base + (4 + c) * rowStride
                var a = 0
                while a < vectorEnd {
                    let v = UnsafeRawPointer(row + a).loadUnaligned(as: SIMD16<Float16>.self)
                    let m = UnsafeRawPointer(b + a).loadUnaligned(as: SIMD16<Float16>.self)
                    UnsafeMutableRawPointer(b + a).storeBytes(of: m.replacing(with: v, where: v .> m), as: SIMD16<Float16>.self)
                    a += lanes
                }
                while a < n { b[a] = max(b[a], row[a]); a += 1 }
            }
        }
        // Round the threshold *down* to FP16 so no anchor that is ≥ conf in Float is missed.
        var conf16 = Float16(config.confidence)
        if Float(conf16) > config.confidence { conf16 = conf16.nextDown }
        return maxScores16.withUnsafeBufferPointer { best in
            candidates(anchors: n, isCandidate: { best[$0] >= conf16 }, value: { Float(base[$0 * rowStride + $1]) })
        }
    }

    /// For every anchor passing the pre-check: argmax over all classes (first index wins ties, like
    /// torch.max), keep if score ≥ confidence and the class is wanted. `value(row, anchor)`.
    @inline(__always)
    private func candidates(anchors n: Int, isCandidate: (Int) -> Bool, value: (Int, Int) -> Float) -> [Candidate] {
        var out: [Candidate] = []
        let conf = config.confidence
        for a in 0..<n where isCandidate(a) {
            var bestClass = 0
            var bestScore = value(4, a)
            for c in 1..<numClasses {
                let s = value(4 + c, a)
                if s > bestScore { bestScore = s; bestClass = c }
            }
            guard bestScore >= conf, config.keepClasses.contains(bestClass) else { continue }
            let cx = value(0, a), cy = value(1, a)
            let hw = value(2, a) / 2, hh = value(3, a) / 2
            out.append(Candidate(classID: bestClass, score: bestScore, x1: cx - hw, y1: cy - hh, x2: cx + hw, y2: cy + hh))
        }
        out.sort { $0.score > $1.score }
        return out
    }

    /// Class-wise greedy NMS over score-sorted candidates; result stays score-sorted.
    func nms(_ sorted: [Candidate]) -> [Candidate] {
        var kept: [Candidate] = []
        kept.reserveCapacity(min(sorted.count, config.maxDetections))
        for c in sorted {
            if kept.contains(where: { $0.classID == c.classID && $0.iou(c) > config.iou }) { continue }
            kept.append(c)
            if kept.count == config.maxDetections { break }
        }
        return kept
    }
}
