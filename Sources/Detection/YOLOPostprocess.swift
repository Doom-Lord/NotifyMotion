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
    private var floats: [Float] = []
    private var maxScores: [Float] = []

    init(config: Config = Config(), numClasses: Int = 80) {
        self.config = config
        self.numClasses = numClasses
    }

    // MARK: - Entry points

    /// Raw output as Float32, row-major `[4 + C, numAnchors]`, rows `rowStride` elements apart.
    func detections(raw: UnsafeBufferPointer<Float>, numAnchors: Int, rowStride: Int? = nil,
                    geometry: LetterboxGeometry) -> [Detection] {
        let stride = rowStride ?? numAnchors
        let kept = nms(decode(raw: raw, numAnchors: numAnchors, rowStride: stride))
        return kept.compactMap { c in
            let rect = geometry.normalized(x1: c.x1, y1: c.y1, x2: c.x2, y2: c.y2)
            guard rect.width > 0, rect.height > 0 else { return nil }
            return Detection(classID: c.classID, score: c.score, rect: rect)
        }
    }

    /// Raw output as Float16 (what the bundled FP16 model returns). Converted to Float32 with vImage
    /// into a reused buffer, then decoded.
    func detections(raw16: UnsafeRawPointer, numAnchors: Int, rowStride: Int, geometry: LetterboxGeometry) -> [Detection] {
        let rows = 4 + numClasses
        if floats.count != rows * numAnchors { floats = [Float](repeating: 0, count: rows * numAnchors) }
        floats.withUnsafeMutableBytes { dstBytes in
            var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: raw16), height: vImagePixelCount(rows),
                                    width: vImagePixelCount(numAnchors), rowBytes: rowStride * 2)
            var dst = vImage_Buffer(data: dstBytes.baseAddress, height: vImagePixelCount(rows),
                                    width: vImagePixelCount(numAnchors), rowBytes: numAnchors * 4)
            _ = vImageConvert_Planar16FtoPlanarF(&src, &dst, vImage_Flags(kvImageNoFlags))
        }
        // Move the scratch out while decoding so `self` isn't borrowed twice.
        let buffer = floats
        return buffer.withUnsafeBufferPointer {
            detections(raw: $0, numAnchors: numAnchors, rowStride: numAnchors, geometry: geometry)
        }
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
        var out: [Candidate] = []
        let conf = config.confidence
        for a in 0..<n where maxScores[a] >= conf {
            // argmax (first index wins ties, like torch.max)
            var bestClass = 0
            var bestScore = base[4 * rowStride + a]
            for c in 1..<numClasses {
                let s = base[(4 + c) * rowStride + a]
                if s > bestScore { bestScore = s; bestClass = c }
            }
            guard config.keepClasses.contains(bestClass) else { continue }
            let cx = base[a], cy = base[rowStride + a]
            let hw = base[2 * rowStride + a] / 2, hh = base[3 * rowStride + a] / 2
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
