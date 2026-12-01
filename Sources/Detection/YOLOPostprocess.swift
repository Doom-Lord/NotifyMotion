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
    /// `keepClasses` overrides `config.keepClasses` for this call (second-look crops).
    func detections(raw: UnsafeBufferPointer<Float>, numAnchors: Int, rowStride: Int? = nil,
                    geometry: LetterboxGeometry, keepClasses: Set<Int>? = nil) -> [Detection] {
        let stride = rowStride ?? numAnchors
        return map(nms(decode(raw: raw, numAnchors: numAnchors, rowStride: stride, keepClasses: keepClasses)), geometry)
    }

    private func map(_ kept: [Candidate], _ geometry: LetterboxGeometry) -> [Detection] {
        kept.compactMap { c in
            let rect = geometry.normalized(x1: c.x1, y1: c.y1, x2: c.x2, y2: c.y2)
            guard rect.width > 0, rect.height > 0 else { return nil }
            return Detection(classID: c.classID, score: c.score, rect: rect)
        }
    }

    /// Raw output as Float16 (what the bundled FP16 model returns): converted to Float32 with vImage
    /// into reused scratch, then decoded. Library code (vImage/vDSP) does the 705 k-value work, so this
    /// is fast in Debug builds too; a hand-written SIMD Float16 loop took 0.1 ms with -O but 20 ms at -Onone.
    func detections(raw16: UnsafeRawPointer, numAnchors: Int, rowStride: Int, geometry: LetterboxGeometry,
                    keepClasses: Set<Int>? = nil) -> [Detection] {
        let rows = 4 + numClasses
        if floats.count != rows * numAnchors { floats = [Float](repeating: 0, count: rows * numAnchors) }
        floats.withUnsafeMutableBytes { dst in
            var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: raw16), height: vImagePixelCount(rows),
                                    width: vImagePixelCount(numAnchors), rowBytes: rowStride * 2)
            var out = vImage_Buffer(data: dst.baseAddress, height: vImagePixelCount(rows),
                                    width: vImagePixelCount(numAnchors), rowBytes: numAnchors * 4)
            // One thread: the work is ~0.3 ms; waking a thread pool for it costs more CPU than it saves.
            _ = vImageConvert_Planar16FtoPlanarF(&src, &out, vImage_Flags(kvImageDoNotTile))
        }
        let converted = floats // shares storage (no copy): decode() only touches maxScores
        return converted.withUnsafeBufferPointer {
            detections(raw: $0, numAnchors: numAnchors, rowStride: numAnchors, geometry: geometry, keepClasses: keepClasses)
        }
    }

    // MARK: - Steps

    /// Candidates sorted by score, highest first.
    func decode(raw: UnsafeBufferPointer<Float>, numAnchors n: Int, rowStride: Int, keepClasses: Set<Int>? = nil) -> [Candidate] {
        let keep = keepClasses ?? config.keepClasses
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
        maxScores.withUnsafeBufferPointer { best in
            let b = best.baseAddress!
            // `while`, not `for a in 0..<n`: unoptimised (Debug) builds run Range iteration through
            // generic IndexingIterator calls, which made this 8400-step loop cost milliseconds.
            var a = -1
            while true {
                a += 1
                guard a < n else { break }
                guard b[a] >= conf else { continue }
                // argmax over the strided class column; vDSP returns the first maximum, like torch.max
                var score: Float = 0
                var offset: vDSP_Length = 0
                vDSP_maxvi(base + 4 * rowStride + a, vDSP_Stride(rowStride), &score, &offset, vDSP_Length(numClasses))
                let cls = Int(offset) / rowStride
                guard keep.contains(cls) else { continue }
                let cx = base[a], cy = base[rowStride + a]
                let hw = base[2 * rowStride + a] / 2, hh = base[3 * rowStride + a] / 2
                out.append(Candidate(classID: cls, score: score, x1: cx - hw, y1: cy - hh, x2: cx + hw, y2: cy + hh))
            }
        }
        return Self.sortedByScore(out)
    }

    /// Highest score first, stable for equal scores (like the stable sort it replaces). vDSP sorts
    /// an index array; the generic `sort` heap-allocated per comparison in -Onone builds (thousands
    /// of allocations per frame, `SteadyStateTests`).
    static func sortedByScore(_ c: [Candidate]) -> [Candidate] {
        let n = c.count
        guard n > 1 else { return c }
        // vDSP_vsorti isn't stable: break ties by the original position (score - tiny * index)
        var keys = [Float](repeating: 0, count: n)
        var order = [vDSP_Length](repeating: 0, count: n)
        var out = [Candidate]()
        out.reserveCapacity(n)
        c.withUnsafeBufferPointer { cb in
            let cp = cb.baseAddress!
            keys.withUnsafeMutableBufferPointer { kb in
                order.withUnsafeMutableBufferPointer { ob in
                    let k = kb.baseAddress!, o = ob.baseAddress!
                    var i = 0
                    while i < n { k[i] = cp[i].score; o[i] = vDSP_Length(i); i += 1 }
                    vDSP_vsorti(k, o, nil, vDSP_Length(n), -1)
                    // restore stability inside runs of equal scores (rare: FP16 outputs can tie)
                    var start = 0
                    while start < n {
                        var end = start + 1
                        while end < n && k[Int(o[end])] == k[Int(o[start])] { end += 1 }
                        if end - start > 1 {
                            // insertion sort by index on the small run
                            var a = start + 1
                            while a < end {
                                let v = o[a]
                                var b = a - 1
                                while b >= start && o[b] > v { o[b + 1] = o[b]; b -= 1 }
                                o[b + 1] = v
                                a += 1
                            }
                        }
                        start = end
                    }
                    i = 0
                    while i < n { out.append(cp[Int(o[i])]); i += 1 }
                }
            }
        }
        return out
    }

    /// Class-wise greedy NMS over score-sorted candidates; result stays score-sorted.
    func nms(_ sorted: [Candidate]) -> [Candidate] {
        let limit = min(sorted.count, config.maxDetections)
        guard limit > 0 else { return [] }
        let iouLimit = config.iou
        // pointer loops, not `contains(where:)`: the closure + generic iteration allocated per step in Debug builds
        let keptPtr = UnsafeMutablePointer<Candidate>.allocate(capacity: limit)
        defer { keptPtr.deallocate() }
        var kept = 0
        sorted.withUnsafeBufferPointer { sb in
            let sp = sb.baseAddress!
            var i = 0
            outer: while i < sb.count {
                let c = sp[i]
                i += 1
                var j = 0
                while j < kept {
                    if keptPtr[j].classID == c.classID && keptPtr[j].iou(c) > iouLimit { continue outer }
                    j += 1
                }
                (keptPtr + kept).initialize(to: c)
                kept += 1
                if kept == limit { break }
            }
        }
        return Array(UnsafeBufferPointer(start: keptPtr, count: kept))
    }
}
