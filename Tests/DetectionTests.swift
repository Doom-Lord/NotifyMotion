// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import ImageIO
import Testing
import VideoToolbox
@testable import NotifyMotion

// MARK: - Fixture (Tests/Fixtures/yolov9-s_expected.json, written by tools/convert_model/reference.py)

struct YOLOFixture: Decodable {
    struct Letterbox: Decodable {
        let scale: Double
        let pad_left: Int
        let pad_top: Int
        let resized_w: Int
        let resized_h: Int
    }
    struct Expected: Decodable {
        let `class`: Int
        let score: Float
        let box_xyxy_px: [Double]
        let box_xywh_norm: [Double]
    }
    struct Raw: Decodable {
        let index: Int
        let values: [Float]
    }
    struct Image: Decodable {
        let image: String
        let width: Int
        let height: Int
        let letterbox: Letterbox
        let expected_coreml: [Expected]
        let raw_coreml_candidates: [Raw]
    }
    let imgsz: Int
    let num_anchors: Int
    let images: [Image]

    static func load() throws -> YOLOFixture {
        let url = try #require(Bundle(for: FixtureToken.self).url(forResource: "yolov9-s_expected", withExtension: "json"))
        return try JSONDecoder().decode(YOLOFixture.self, from: Data(contentsOf: url))
    }
}

private final class FixtureToken {}

extension YOLOFixture.Image {
    /// Rebuilds the `[84, 8400]` output tensor: every column whose best score ≥ 0.25 is in the
    /// fixture; all other columns are below the threshold anyway, so zeros are equivalent.
    func rawTensor(anchors: Int) -> [Float] {
        var t = [Float](repeating: 0, count: 84 * anchors)
        for column in raw_coreml_candidates {
            for (row, v) in column.values.enumerated() { t[row * anchors + column.index] = v }
        }
        return t
    }

    var geometry: LetterboxGeometry { LetterboxGeometry(frameWidth: width, frameHeight: height, inputSize: 640) }
}

/// Greedy one-to-one match (same class, best IoU) between Swift detections and the fixture.
struct DetectionMatch {
    var pairs: [(swift: Detection, expected: YOLOFixture.Expected, boxDevPx: Double, scoreDev: Float)] = []
    var unmatchedSwift: [Detection] = []
    var unmatchedExpected: [YOLOFixture.Expected] = []

    init(_ swift: [Detection], _ expected: [YOLOFixture.Expected], width: Int, height: Int, minIoU: Double = 0.5) {
        var remaining = swift
        for e in expected.sorted(by: { $0.score > $1.score }) {
            let er = CGRect(x: e.box_xyxy_px[0], y: e.box_xyxy_px[1], width: e.box_xyxy_px[2] - e.box_xyxy_px[0], height: e.box_xyxy_px[3] - e.box_xyxy_px[1])
            let scored = remaining.enumerated().filter { $0.element.classID == e.class }.map { (i, d) -> (Int, Double, CGRect) in
                let r = CGRect(x: d.rect.minX * Double(width), y: d.rect.minY * Double(height),
                               width: d.rect.width * Double(width), height: d.rect.height * Double(height))
                return (i, iou(r, er), r)
            }
            guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 >= minIoU else { unmatchedExpected.append(e); continue }
            let r = best.2
            let dev = [abs(r.minX - er.minX), abs(r.minY - er.minY), abs(r.maxX - er.maxX), abs(r.maxY - er.maxY)].max()!
            pairs.append((remaining[best.0], e, dev, abs(remaining[best.0].score - e.score)))
            remaining.remove(at: best.0)
        }
        unmatchedSwift = remaining
    }

    var maxBoxDev: Double { pairs.map(\.boxDevPx).max() ?? 0 }
    var maxScoreDev: Float { pairs.map(\.scoreDev).max() ?? 0 }
}

func iou(_ a: CGRect, _ b: CGRect) -> Double {
    let i = a.intersection(b)
    guard !i.isNull, i.width > 0, i.height > 0 else { return 0 }
    let inter = i.width * i.height
    return inter / (a.width * a.height + b.width * b.height - inter)
}

// MARK: - Letterbox geometry

@Suite("Letterbox geometry")
struct LetterboxGeometryTests {
    @Test func matchesPythonReferenceForEveryFixture() throws {
        let fixture = try YOLOFixture.load()
        for image in fixture.images {
            let g = image.geometry
            #expect(abs(g.scale - image.letterbox.scale) < 1e-9, "\(image.image)")
            #expect(g.resizedWidth == image.letterbox.resized_w, "\(image.image)")
            #expect(g.resizedHeight == image.letterbox.resized_h, "\(image.image)")
            #expect(g.padLeft == image.letterbox.pad_left, "\(image.image)")
            #expect(g.padTop == image.letterbox.pad_top, "\(image.image)")
        }
    }

    @Test func cameraSizes() {
        let g1080 = LetterboxGeometry(frameWidth: 1920, frameHeight: 1080, inputSize: 640)
        #expect(g1080.resizedWidth == 640 && g1080.resizedHeight == 360 && g1080.padLeft == 0 && g1080.padTop == 140)
        let sub = LetterboxGeometry(frameWidth: 640, frameHeight: 360, inputSize: 640)
        #expect(sub.scale == 1 && sub.resizedHeight == 360 && sub.padTop == 140)
        // Python: round((640-523)/2 - 0.1) = round(58.4) = 58; round(576·640/704) = round(523.6) = 524
        let d1 = LetterboxGeometry(frameWidth: 704, frameHeight: 576, inputSize: 640)
        #expect(d1.resizedWidth == 640 && d1.resizedHeight == 524 && d1.padTop == 58)
    }

    @Test func roundsHalfToEvenLikePython() {
        // dw = (640 - 639) / 2 = 0.5 → round(0.4) = 0 (and the far side gets 1)
        let g = LetterboxGeometry(frameWidth: 639, frameHeight: 640, inputSize: 640)
        #expect(g.resizedWidth == 639 && g.padLeft == 0)
        // 3 × 0.64 = 1.92 → 2
        let tiny = LetterboxGeometry(frameWidth: 1000, frameHeight: 3, inputSize: 640)
        #expect(tiny.resizedHeight == 2)
    }

    @Test func mapsInputBoxesBackToNormalisedFrame() {
        let g = LetterboxGeometry(frameWidth: 1920, frameHeight: 1080, inputSize: 640)
        // Model-input box (64, 140)–(128, 500) = frame (192, 0)–(384, 1080)
        let r = g.normalized(x1: 64, y1: 140, x2: 128, y2: 500)
        #expect(abs(r.minX - 0.1) < 1e-6 && abs(r.minY) < 1e-6 && abs(r.width - 0.1) < 1e-6 && abs(r.height - 1) < 1e-6)
        // Boxes in the padding are clipped to the image.
        let clipped = g.normalized(x1: -10, y1: 0, x2: 10, y2: 150)
        #expect(clipped.minX == 0 && clipped.minY == 0)
    }

    @Test func cropMapsToFullFrameCoordinates() {
        let crop = CGRect(x: 960, y: 540, width: 960, height: 540)
        let g = LetterboxGeometry(frameWidth: 1920, frameHeight: 1080, inputSize: 640, crop: crop)
        #expect(g.crop == crop)
        #expect(abs(g.scale - 640.0 / 960.0) < 1e-12)
        // the whole letterboxed content = the crop = bottom-right quarter of the frame
        let r = g.normalized(x1: 0, y1: Float(g.padTop), x2: 640, y2: Float(g.padTop + g.resizedHeight))
        #expect(abs(r.minX - 0.5) < 1e-4 && abs(r.minY - 0.5) < 1e-4 && abs(r.maxX - 1) < 1e-4 && abs(r.maxY - 1) < 1e-4)
    }
}

// MARK: - Postprocess

@Suite("YOLO postprocess")
struct YOLOPostprocessTests {
    @Test(arguments: ["people_pigeons.jpg", "pedestrians_portrait.jpg", "pigeon_only.jpg"])
    func rawTensorReproducesPythonDetections(name: String) throws {
        let fixture = try YOLOFixture.load()
        let image = try #require(fixture.images.first { $0.image == name })
        let tensor = image.rawTensor(anchors: fixture.num_anchors)
        let swift = YOLOPostprocessor().detectionsFloat(tensor, anchors: fixture.num_anchors, geometry: image.geometry)
        let m = DetectionMatch(swift, image.expected_coreml, width: image.width, height: image.height)
        #expect(swift.count == image.expected_coreml.count)
        #expect(m.unmatchedSwift.isEmpty && m.unmatchedExpected.isEmpty)
        #expect(m.maxBoxDev <= 1.0, "max box deviation \(m.maxBoxDev) px")
        #expect(m.maxScoreDev <= 0.01)
        // normalised coordinates too (fixture: x, y = top-left)
        for p in m.pairs {
            let n = p.expected.box_xywh_norm
            #expect(abs(p.swift.rect.minX - n[0]) < 0.002 && abs(p.swift.rect.minY - n[1]) < 0.002)
            #expect(abs(p.swift.rect.width - n[2]) < 0.002 && abs(p.swift.rect.height - n[3]) < 0.002)
        }
    }

    @Test func float16PathMatchesFloat32Path() throws {
        let fixture = try YOLOFixture.load()
        let image = try #require(fixture.images.first { $0.image == "people_pigeons.jpg" })
        let n = fixture.num_anchors
        // fixture values are rounded to 4 decimals, so round them to FP16 first for an exact comparison
        let tensor = image.rawTensor(anchors: n).map { Float(Float16($0)) }
        let padded = n + 16 // like an ANE output with padded rows
        var half = [Float16](repeating: 0, count: 84 * padded)
        for r in 0..<84 { for a in 0..<n { half[r * padded + a] = Float16(tensor[r * n + a]) } }
        let p = YOLOPostprocessor()
        let from16 = half.withUnsafeBytes { p.detections(raw16: $0.baseAddress!, numAnchors: n, rowStride: padded, geometry: image.geometry) }
        let from32 = p.detectionsFloat(tensor, anchors: n, geometry: image.geometry)
        #expect(from16 == from32)
    }

    @Test func classWiseNMS() {
        typealias C = YOLOPostprocessor.Candidate
        let p = YOLOPostprocessor()
        let a = C(classID: 0, score: 0.9, x1: 0, y1: 0, x2: 10, y2: 10)
        let b = C(classID: 0, score: 0.8, x1: 1, y1: 1, x2: 11, y2: 11)   // IoU 0.68 with a → suppressed
        let bird = C(classID: 14, score: 0.7, x1: 1, y1: 1, x2: 11, y2: 11) // other class → kept
        let far = C(classID: 0, score: 0.6, x1: 50, y1: 50, x2: 60, y2: 60)
        let edge = C(classID: 0, score: 0.5, x1: 0, y1: 0, x2: 10, y2: 18) // IoU 0.556 with a → suppressed
        let ok = C(classID: 0, score: 0.4, x1: 0, y1: 5.5, x2: 10, y2: 15.5) // IoU 0.29 with a → kept
        #expect(p.nms([a, b, bird, far, edge, ok]) == [a, bird, far, ok])
    }

    @Test func argmaxDecidesTheClass() {
        // one anchor: person 0.3 but car 0.6 → best class is car → dropped (not person 0.3)
        // second anchor: bird 0.5 → kept as bird; third: person 0.2 → below conf
        let n = 3
        var t = [Float](repeating: 0, count: 84 * n)
        func set(_ row: Int, _ a: Int, _ v: Float) { t[row * n + a] = v }
        for a in 0..<n { set(0, a, 100); set(1, a, 100); set(2, a, 20); set(3, a, 40) }
        set(4 + 0, 0, 0.3); set(4 + 2, 0, 0.6)
        set(4 + 14, 1, 0.5); set(4 + 0, 1, 0.45)
        set(4 + 0, 2, 0.2)
        let g = LetterboxGeometry(frameWidth: 640, frameHeight: 640, inputSize: 640)
        let d = YOLOPostprocessor().detectionsFloat(t, anchors: n, geometry: g)
        #expect(d.count == 1)
        #expect(d.first?.classID == DetectionClass.bird && d.first?.score == 0.5)
        #expect(abs((d.first?.rect.minX ?? 0) - 90.0 / 640) < 1e-6)
    }
}

extension YOLOPostprocessor {
    func detectionsFloat(_ t: [Float], anchors: Int, geometry: LetterboxGeometry, keepClasses: Set<Int>? = nil) -> [Detection] {
        t.withUnsafeBufferPointer { detections(raw: $0, numAnchors: anchors, geometry: geometry, keepClasses: keepClasses) }
    }
}

/// Second looks keep person + animals: an animal over the person vetoes it, an object carried or ridden
/// (bicycle, backpack, umbrella…) does not (owner, 2026-12-01).
@Suite("Second-look classes")
struct SecondLookClassTests {
    /// Two anchors on the same box: a person at 0.7 and `other` at 0.8 (its own best class).
    func crop(other: Int) -> [Float] {
        let n = 2
        var t = [Float](repeating: 0, count: 84 * n)
        func set(_ row: Int, _ a: Int, _ v: Float) { t[row * n + a] = v }
        for a in 0..<n { set(0, a, 320); set(1, a, 320); set(2, a, 100); set(3, a, 200) }
        set(4 + DetectionClass.person, 0, 0.7)
        set(4 + other, 1, 0.8); set(4 + DetectionClass.person, 1, 0.3)
        return t
    }

    func verdict(other: Int, keep: Set<Int>?) -> SecondLook.Verdict {
        let g = LetterboxGeometry(frameWidth: 640, frameHeight: 640, inputSize: 640)
        let d = YOLOPostprocessor().detectionsFloat(crop(other: other), anchors: 2, geometry: g, keepClasses: keep)
        let target = CGRect(x: 270.0 / 640, y: 220.0 / 640, width: 100.0 / 640, height: 200.0 / 640)
        return SecondLook.verdict(d, target: target, minScore: 0.6)
    }

    @Test func dogOverPersonFails() {
        let v = verdict(other: 16, keep: DetectionClass.secondLookKept) // dog
        #expect(!v.passed && v.personScore == 0.7 && v.otherScore == 0.8)
    }

    @Test func bicycleOverPersonPasses() {
        let v = verdict(other: 1, keep: DetectionClass.secondLookKept) // bicycle: dropped by the postprocess
        #expect(v.passed && v.personScore == 0.7 && v.otherScore == 0)
        for carried in [24, 25, 3] { #expect(verdict(other: carried, keep: DetectionClass.secondLookKept).passed) } // backpack, umbrella, motorbike
    }

    @Test func everyAnimalVetoes() {
        for animal in 14...23 { #expect(!verdict(other: animal, keep: DetectionClass.secondLookKept).passed, "class \(animal)") }
    }

    @Test func wholeFrameStillKeepsOnlyPersonAndBird() {
        #expect(YOLOPostprocessor.Config().keepClasses == [DetectionClass.person, DetectionClass.bird])
        #expect(verdict(other: 16, keep: nil).passed) // the default config drops the dog
    }

    @Test func animalIDsMatchTheLabelsFile() throws {
        let labels = try ModelRunner.loadLabels(from: .main)
        #expect(DetectionClass.animals.sorted().map { labels[$0] }
                == ["bird", "cat", "dog", "horse", "sheep", "cow", "elephant", "bear", "zebra", "giraffe"])
        #expect(!DetectionClass.secondLookKept.contains(1) && DetectionClass.secondLookKept.contains(0))
    }
}

// MARK: - Letterbox pixels

@Suite("Letterbox pixels")
struct LetterboxPixelTests {
    @Test func bgraIsScaledAndPaddedWith114() throws {
        let src = solidBGRA(width: 200, height: 100, b: 10, g: 200, r: 50)
        let lb = try Letterboxer(inputSize: 640)
        let (out, g) = try lb.letterbox(src)
        #expect(g.padTop == 160 && g.resizedHeight == 320)
        #expect(pixel(out, 320, 10) == [114, 114, 114, 255])      // top band
        #expect(pixel(out, 320, 630) == [114, 114, 114, 255])     // bottom band
        #expect(pixel(out, 320, 320) == [10, 200, 50, 255])       // content
        #expect(CVPixelBufferGetPixelFormatType(out) == kCVPixelFormatType_32BGRA)
    }

    @Test(arguments: [(1920, 1080), (640, 360), (1001, 333)])
    func nv12ConvertsColours(size: (Int, Int)) throws {
        // pure red-ish BGRA → NV12 (VideoToolbox) → letterbox → back near the original colour
        let bgra = solidBGRA(width: size.0, height: size.1, b: 40, g: 60, r: 200)
        let nv12 = try toNV12(bgra)
        let lb = try Letterboxer(inputSize: 640)
        let (out, g) = try lb.letterbox(nv12)
        let c = pixel(out, g.padLeft + g.resizedWidth / 2, g.padTop + g.resizedHeight / 2)
        #expect(abs(Int(c[0]) - 40) <= 4 && abs(Int(c[1]) - 60) <= 4 && abs(Int(c[2]) - 200) <= 4, "\(c)")
        // last content column/row is real colour, first padding pixel is 114
        let last = pixel(out, g.padLeft + g.resizedWidth - 1, g.padTop + g.resizedHeight - 1)
        #expect(abs(Int(last[2]) - 200) <= 6, "\(last)")
        if g.padTop > 0 { #expect(pixel(out, 5, g.padTop - 1) == [114, 114, 114, 255]) }
        if g.padTop + g.resizedHeight < 640 { #expect(pixel(out, 5, g.padTop + g.resizedHeight) == [114, 114, 114, 255]) }
    }

    @Test func nv12CropIsSnappedToEvenPixels() throws {
        let nv12 = try toNV12(solidBGRA(width: 1920, height: 1080, b: 0, g: 0, r: 0))
        let (_, g) = try Letterboxer(inputSize: 640).letterbox(nv12, crop: CGRect(x: 101, y: 51, width: 641, height: 301))
        #expect(Int(g.crop.minX) % 2 == 0 && Int(g.crop.minY) % 2 == 0)
        #expect(Int(g.crop.width) % 2 == 0 && Int(g.crop.height) % 2 == 0)
        #expect(g.crop.contains(CGRect(x: 101, y: 51, width: 641, height: 301)))
    }

    @Test func rejectsUnsupportedFormats() throws {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_OneComponent8, nil, &pb)
        #expect(throws: LetterboxError.self) { try Letterboxer(inputSize: 640).letterbox(pb!) }
    }
}

// MARK: - End to end (model on the fixture photos)

@Suite("Detection end to end", .serialized)
struct DetectionEndToEndTests {
    /// Same pipeline as the app (vImage letterbox → Core ML → postprocess) on the JPEG fixtures.
    /// The Python reference used OpenCV (libjpeg decode, bilinear resize); we use ImageIO + vImage
    /// Lanczos, so the input pixels differ slightly. Confident detections must still match closely.
    @Test(arguments: ["people_pigeons.jpg", "pedestrians_portrait.jpg", "pigeon_only.jpg"])
    func bgraMatchesFixture(name: String) async throws {
        try await check(name: name, nv12: false)
    }

    /// Camera frames arrive as NV12: chroma subsampling costs a little more accuracy.
    @Test(arguments: ["people_pigeons.jpg", "pedestrians_portrait.jpg", "pigeon_only.jpg"])
    func nv12MatchesFixture(name: String) async throws {
        try await check(name: name, nv12: true)
    }

    private func check(name: String, nv12: Bool) async throws {
        let fixture = try YOLOFixture.load()
        let image = try #require(fixture.images.first { $0.image == name })
        let runner = ModelRunner()
        try await runner.load(from: .main, computeUnits: .cpuOnly) // the reference ran CPU_ONLY too
        var buffer = try loadBGRA(name)
        if nv12 { buffer = try toNV12(buffer) }
        let result = try await runner.detect(Frame(pixelBuffer: buffer))
        #expect(result.frameWidth == image.width && result.frameHeight == image.height)

        let m = DetectionMatch(result.detections, image.expected_coreml, width: image.width, height: image.height)
        let confident = m.pairs.filter { $0.expected.score >= 0.5 }
        let confidentMissed = m.unmatchedExpected.filter { $0.score >= 0.5 }
        print("e2e \(name) \(nv12 ? "nv12" : "bgra"): swift=\(result.detections.count) expected=\(image.expected_coreml.count) matched=\(m.pairs.count) "
              + "maxBoxDev=\(String(format: "%.2f", m.maxBoxDev))px maxScoreDev=\(String(format: "%.3f", m.maxScoreDev)) "
              + "confident maxBoxDev=\(String(format: "%.2f", confident.map(\.boxDevPx).max() ?? 0))px "
              + "unmatched swift=\(m.unmatchedSwift.map { "\($0.label) \(String(format: "%.2f", $0.score))" }) "
              + "expected=\(m.unmatchedExpected.map { "\($0.class) \(String(format: "%.2f", $0.score))" }) "
              + "timings=\(result.timings)")
        #expect(confidentMissed.isEmpty, "confident fixture detections missed: \(confidentMissed.map(\.score))")
        #expect(!m.unmatchedSwift.contains { $0.score >= 0.5 }, "extra confident detections")
        let boxTol = nv12 ? 6.0 : 4.0, scoreTol: Float = nv12 ? 0.08 : 0.05
        for p in confident {
            #expect(p.boxDevPx <= boxTol, "\(name): box off by \(p.boxDevPx) px (score \(p.expected.score))")
            #expect(p.scoreDev <= scoreTol, "\(name): score off by \(p.scoreDev)")
        }
    }

    /// Concurrent calls wait their turn on the actor's serial queue: both succeed, never overlapping.
    @Test func concurrentCallsAreSerialised() async throws {
        let runner = ModelRunner()
        try await runner.load(from: .main, computeUnits: .cpuOnly)
        let frame = Frame(pixelBuffer: try loadBGRA("pigeon_only.jpg"))
        async let a = runner.detect(frame)
        async let b = runner.detect(frame)
        let results = try await [a, b]
        #expect(results.count == 2)
        let spans = results.map { ($0.finishedAt - .milliseconds($0.timings.totalMS), $0.finishedAt) }.sorted { $0.0 < $1.0 }
        #expect(spans[1].0 >= spans[0].1 - .milliseconds(1), "inferences overlapped: \(spans)")
        #expect(results[0].detections == results[1].detections)
    }
}

extension Result where Failure == any Error {
    init(catching body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}

// MARK: - Pixel helpers

func solidBGRA(width: Int, height: Int, b: UInt8, g: UInt8, r: UInt8) -> CVPixelBuffer {
    let pb = makeIOSurfaceBGRA(width: width, height: height)
    CVPixelBufferLockBaseAddress(pb, [])
    let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
    let rb = CVPixelBufferGetBytesPerRow(pb)
    for y in 0..<height {
        for x in 0..<width {
            let p = base + y * rb + x * 4
            p[0] = b; p[1] = g; p[2] = r; p[3] = 255
        }
    }
    CVPixelBufferUnlockBaseAddress(pb, [])
    return pb
}

func makeIOSurfaceBGRA(width: Int, height: Int) -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()]
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
    return pb!
}

func pixel(_ pb: CVPixelBuffer, _ x: Int, _ y: Int) -> [UInt8] {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let p = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self) + y * CVPixelBufferGetBytesPerRow(pb) + x * 4
    return [p[0], p[1], p[2], p[3]]
}

/// JPEG from the test bundle → BGRA (sRGB, as decoded by ImageIO).
func loadBGRA(_ name: String) throws -> CVPixelBuffer {
    let url = try #require(Bundle(for: FixtureToken.self).url(forResource: name, withExtension: nil))
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let pb = makeIOSurfaceBGRA(width: image.width, height: image.height)
    CVPixelBufferLockBaseAddress(pb, [])
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
    let ctx = try #require(CGContext(
        data: CVPixelBufferGetBaseAddress(pb), width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return pb
}

/// BGRA → NV12 video range BT.709 (what VideoToolbox delivers).
func toNV12(_ bgra: CVPixelBuffer) throws -> CVPixelBuffer {
    var session: VTPixelTransferSession?
    #expect(VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session) == noErr)
    defer { if let session { VTPixelTransferSessionInvalidate(session) } }
    var out: CVPixelBuffer?
    let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()]
    CVPixelBufferCreate(nil, CVPixelBufferGetWidth(bgra), CVPixelBufferGetHeight(bgra),
                        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs as CFDictionary, &out)
    let nv12 = try #require(out)
    CVBufferSetAttachment(nv12, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    let status = VTPixelTransferSessionTransferImage(try #require(session), from: bgra, to: nv12)
    #expect(status == noErr)
    return nv12
}

// MARK: - Pipeline pieces

@Suite("Detect throttle")
struct DetectThrottleTests {
    /// Frames every `frameMS` for `seconds`; returns how many the throttle lets through.
    private func run(_ t: inout DetectThrottle, frameMS: Int, seconds: Int, start: ContinuousClock.Instant) -> Int {
        var n = 0
        for i in 0..<(seconds * 1000 / frameMS) where t.shouldRun(at: start + .milliseconds(i * frameMS)) { n += 1 }
        return n
    }

    @Test func fiveFPSFrom25And30FPSSources() {
        let start = ContinuousClock.now
        var t = DetectThrottle(fps: 5)
        #expect(run(&t, frameMS: 40, seconds: 10, start: start) == 50)
        var t30 = DetectThrottle(fps: 5)
        // 33 ms frames: slots fall between frames, the tolerance keeps the average at 5 fps
        let n = run(&t30, frameMS: 33, seconds: 10, start: start)
        #expect((48...51).contains(n), "\(n)")
    }

    @Test func clampsToSupportedRange() {
        #expect(DetectThrottle.interval(for: 100) == .milliseconds(1000.0 / 15))
        #expect(DetectThrottle.interval(for: 0) == .milliseconds(500))
    }

    @Test func noBurstAfterAStall() {
        let start = ContinuousClock.now
        var t = DetectThrottle(fps: 5)
        // source stalls for 3 s, then frames resume at 25 fps: one detection, then the normal cadence
        let resume = start + .seconds(3)
        let ran = [start, resume, resume + .milliseconds(40), resume + .milliseconds(160), resume + .milliseconds(200)]
            .map { t.shouldRun(at: $0) }
        #expect(ran == [true, true, false, false, true])
    }

    @Test func emaSmooths() {
        var e = EMA(alpha: 0.5)
        #expect(e.value == nil)
        e.add(10); e.add(20)
        #expect(e.value == 15)
    }
}

@Suite("Overlay geometry")
@MainActor
struct OverlayGeometryTests {
    @Test func aspectFitMatchesResizeAspect() {
        let r = DetectionOverlay.videoRect(content: CGSize(width: 1920, height: 1080), in: CGSize(width: 800, height: 600))
        #expect(r == CGRect(x: 0, y: 75, width: 800, height: 450))
        let tall = DetectionOverlay.videoRect(content: CGSize(width: 640, height: 360), in: CGSize(width: 400, height: 100))
        #expect(abs(tall.width - 177.777) < 0.01 && tall.height == 100 && abs(tall.minX - 111.11) < 0.01)
        #expect(DetectionOverlay.videoRect(content: .zero, in: CGSize(width: 10, height: 10)) == .zero)
    }

    @Test func stylesAndLabels() {
        let counts = PersonAnnotation(detection: Detection(classID: 0, score: 0.874, rect: .zero), rejection: nil, note: "cooldown")
        let weak = PersonAnnotation(detection: Detection(classID: 0, score: 0.31, rect: .zero), rejection: .lowScore)
        let outside = PersonAnnotation(detection: Detection(classID: 0, score: 0.8, rect: .zero), rejection: .outsideZone)
        let retry = PersonAnnotation(detection: Detection(classID: 0, score: 0.8, rect: .zero), rejection: .secondLookFailed, note: "re-check 0.40")
        let p = try! #require(DetectionOverlay.style(for: counts, debug: false))
        #expect(p.color == .systemGreen)
        #expect(DetectionOverlay.label(for: counts.detection, style: p) == "Human 87%")
        #expect(DetectionOverlay.style(for: weak, debug: false) == nil)
        #expect(DetectionOverlay.style(for: outside, debug: false)?.color == .systemGray)
        #expect(DetectionOverlay.birdStyle(debug: false) == nil)
        let w = try! #require(DetectionOverlay.style(for: weak, debug: true))
        #expect(DetectionOverlay.label(for: weak.detection, style: w) == "Human 31% · low score")
        let y = try! #require(DetectionOverlay.style(for: retry, debug: true))
        #expect(DetectionOverlay.label(for: retry.detection, style: y) == "Human 80% · second look failed (re-check 0.40)")
        // cooldowns are title-bar badges, not box notes
        #expect(DetectionOverlay.label(for: counts.detection, style: DetectionOverlay.style(for: counts, debug: true)!) == "Human 87%")
        let crossed = PersonAnnotation(detection: Detection(classID: 0, score: 0.874, rect: .zero), rejection: nil,
                                       note: "cooldown · crossed A→B · line cooldown")
        #expect(DetectionOverlay.label(for: crossed.detection, style: DetectionOverlay.style(for: crossed, debug: true)!) == "Human 87% · crossed A→B")
        #expect(DetectionOverlay.birdStyle(debug: true) != nil)
    }
}
