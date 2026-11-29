// SPDX-License-Identifier: GPL-3.0-or-later
//
// tools/replay — runs the app's real detection chain (FrameProcessor: ROI crop → YOLOv9 →
// filters → tracker → zones → second look) over still images and video clips and prints
// per-layer reject counts and triggers. Used to tune the pigeon defence on the owner's private
// snapshots in samples/ (never committed). See tools/replay/README.md.
import AVFoundation
import CoreImage
import CoreML
import Foundation
import ImageIO
import VideoToolbox

// MARK: - Options

struct Options {
    var settingsPath: String?
    var wholeFrame = false
    var fps = 5.0
    var repeatStill = 5
    var detectSize: (Int, Int)? = (640, 360)
    var dumpDir: String?
    var model = "Resources/Models/yolov9-s.mlpackage"
    var labels = "Resources/Models/coco80.txt"
    var set: [String: String] = [:]
    var inputs: [String] = []
    var verbose = false
}

func usage() -> Never {
    print("""
    usage: replay [options] <file or folder>...
      --settings <file>    AppSettings JSON (zones, masks, filters), e.g. the app's settings.json
      --whole-frame        one zone covering the whole picture (worst case for pigeons)
      --fps <n>            detect rate (default 5)
      --repeat <n>         frames per still image (default 5 = 1 s at 5 fps)
      --detect-size <WxH|full>  emulate the camera sub-stream for detection (default 640x360;
                           the original frame is used for ROI and second-look crops, like the app)
      --set key=value      override a filter, e.g. --set minHeight=0.08 (FilterSettings field names)
      --dump <dir>         write annotated JPEGs of trigger / second-look frames
      --verbose            one line per detect frame
    """)
    exit(2)
}

var opt = Options()
var args = Array(CommandLine.arguments.dropFirst())
while let a = args.first {
    args.removeFirst()
    func next() -> String { guard !args.isEmpty else { usage() }; return args.removeFirst() }
    switch a {
    case "--settings": opt.settingsPath = next()
    case "--whole-frame": opt.wholeFrame = true
    case "--fps": opt.fps = Double(next()) ?? 5
    case "--repeat": opt.repeatStill = Int(next()) ?? 5
    case "--detect-size":
        let v = next()
        if v == "full" { opt.detectSize = nil } else {
            let p = v.split(separator: "x").compactMap { Int($0) }
            guard p.count == 2 else { usage() }
            opt.detectSize = (p[0], p[1])
        }
    case "--dump": opt.dumpDir = next()
    case "--model": opt.model = next()
    case "--set":
        let kv = next().split(separator: "=", maxSplits: 1).map(String.init)
        guard kv.count == 2 else { usage() }
        opt.set[kv[0]] = kv[1]
    case "--verbose": opt.verbose = true
    case "-h", "--help": usage()
    default: opt.inputs.append(a)
    }
}
if opt.inputs.isEmpty { usage() }

// MARK: - Configuration

var settings = AppSettings()
if let path = opt.settingsPath {
    settings = try SettingsStore.decode(Data(contentsOf: URL(fileURLWithPath: path)))
}
if opt.wholeFrame {
    settings.zones = [Zone(name: "Whole frame", color: .orange,
                           points: [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)])]
}
if !opt.set.isEmpty {
    // apply --set through JSON so every FilterSettings field works by name
    var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings.filters)) as! [String: Any]
    for (k, v) in opt.set {
        guard json[k] != nil else { print("unknown filter \(k)"); exit(2) }
        json[k] = Double(v).map { $0 as Any } ?? (v == "true" ? true as Any : (v == "false" ? false as Any : v as Any))
    }
    settings.filters = try JSONDecoder().decode(FilterSettings.self, from: JSONSerialization.data(withJSONObject: json)).sanitized()
}
let config = EngineConfig(settings)
if config.zones.isEmpty { print("No zones: pass --settings with zones or --whole-frame"); exit(2) }

// MARK: - Model

let runner = ModelRunner()
let compiled = try await MLModel.compileModel(at: URL(fileURLWithPath: opt.model))
let info = try await runner.load(compiledModel: compiled, labels: URL(fileURLWithPath: opt.labels))
print("model \(info.name) \(info.inputWidth)×\(info.inputHeight) on \(info.computeUnits); zones: \(config.zones.map(\.name).joined(separator: ", ")); masks \(config.masks.count); detect at \(opt.fps) fps on \(opt.detectSize.map { "\($0.0)x\($0.1) (main frame for crops)" } ?? "full frames")")

// MARK: - Frame sources

/// NV12 IOSurface frames from a still image (decoded through ImageIO + VideoToolbox, like a camera frame).
@MainActor func nv12(from image: CGImage) throws -> CVPixelBuffer {
    let w = image.width & ~1, h = image.height & ~1
    var bgra: CVPixelBuffer?
    let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()]
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &bgra)
    CVPixelBufferLockBaseAddress(bgra!, [])
    let ctx = CGContext(data: CVPixelBufferGetBaseAddress(bgra!), width: w, height: h, bitsPerComponent: 8,
                        bytesPerRow: CVPixelBufferGetBytesPerRow(bgra!), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    CVPixelBufferUnlockBaseAddress(bgra!, [])
    return try scaled(bgra!, width: w, height: h)
}

var transfer: VTPixelTransferSession?
VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)

/// Any pixel buffer → NV12 (420v, BT.709 like the camera and Tests' `toNV12`) at the given size.
@MainActor func scaled(_ src: CVPixelBuffer, width: Int, height: Int) throws -> CVPixelBuffer {
    var out: CVPixelBuffer?
    let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()]
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs as CFDictionary, &out)
    if let out { CVBufferSetAttachment(out, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate) }
    guard let out, VTPixelTransferSessionTransferImage(transfer!, from: src, to: out) == noErr else {
        throw NSError(domain: "replay", code: 1, userInfo: [NSLocalizedDescriptionKey: "pixel transfer failed"])
    }
    return out
}

/// Reads a clip and hands out (pixel buffer, seconds) at the detect rate.
final class ClipReader {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let fps: Double
    private var next = 0.0

    init(_ url: URL, fps: Double) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "replay", code: 2, userInfo: [NSLocalizedDescriptionKey: "no video track"])
        }
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.startReading()
        self.fps = fps
    }

    func nextFrame() throws -> (CVPixelBuffer, Double)? {
        while let sample = output.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sample) else { continue }
            let t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            if t + 0.001 >= next {
                next = max(next + 1 / fps, t)
                return (pb, t)
            }
        }
        if let e = reader.error { throw e }
        return nil
    }
}

// MARK: - Report

struct Tally {
    var frames = 0
    var personBoxes = 0
    var counted = 0
    var rejected: [Rejection: Int] = [:]
    var birds = 0
    var secondPass = 0
    var secondFail = 0
    var triggers: [(zone: String, t: Double, median: Float, second: Float?)] = []
    var maxPerson: Float = 0
    var nightFrames = 0
    var chroma: [Double] = []

    mutating func add(_ o: FrameProcessor.Output, t: Double) {
        frames += 1
        if o.engine.isNight { nightFrames += 1 }
        if let c = o.chromaRMS { chroma.append(c) }
        personBoxes += o.engine.persons.count
        birds += o.engine.birds.count
        maxPerson = max(maxPerson, o.result.persons.map(\.score).max() ?? 0)
        for p in o.engine.persons {
            if let r = p.rejection { rejected[r, default: 0] += 1 } else { counted += 1 }
        }
        for v in o.engine.secondLooks { if v.passed { secondPass += 1 } else { secondFail += 1 } }
        for e in o.engine.events { triggers.append((e.zoneName, t, e.medianScore, e.secondLookScore)) }
    }

    mutating func merge(_ o: Tally) {
        frames += o.frames; personBoxes += o.personBoxes; counted += o.counted; birds += o.birds
        secondPass += o.secondPass; secondFail += o.secondFail; triggers += o.triggers
        maxPerson = max(maxPerson, o.maxPerson)
        nightFrames += o.nightFrames
        chroma += o.chroma
        for (k, v) in o.rejected { rejected[k, default: 0] += v }
    }

    var rejectText: String {
        rejected.isEmpty ? "none" : rejected.sorted { $0.key < $1.key }.map { "\($0.key.layer) \($0.key.rawValue) \($0.value)" }.joined(separator: ", ")
    }
}

func label(_ s: String) -> String { s.count > 44 ? "…" + s.suffix(43) : s }

// MARK: - Dump (annotated frames for eyeballing)

let ciContext = CIContext()

@MainActor func dump(_ pb: CVPixelBuffer, _ o: FrameProcessor.Output, name: String) {
    guard let dir = opt.dumpDir, let cg = ciContext.createCGImage(CIImage(cvPixelBuffer: pb), from: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))) else { return }
    let w = cg.width, h = cg.height
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    func box(_ r: CGRect, _ c: CGColor, _ width: CGFloat = 3) {
        ctx.setStrokeColor(c); ctx.setLineWidth(width)
        ctx.stroke(CGRect(x: r.minX * CGFloat(w), y: (1 - r.maxY) * CGFloat(h), width: r.width * CGFloat(w), height: r.height * CGFloat(h)))
    }
    for z in config.zones {
        let path = CGMutablePath()
        path.addLines(between: z.points.map { CGPoint(x: $0.x * CGFloat(w), y: (1 - $0.y) * CGFloat(h)) })
        path.closeSubpath()
        ctx.addPath(path); ctx.setStrokeColor(CGColor(red: 1, green: 0.6, blue: 0, alpha: 1)); ctx.setLineWidth(2); ctx.strokePath()
    }
    if let roi = o.engine.roi { box(roi, CGColor(gray: 1, alpha: 0.7), 1) }
    for b in o.engine.birds { box(b.rect, CGColor(red: 0, green: 0.8, blue: 1, alpha: 1)) }
    for p in o.engine.persons {
        box(p.detection.rect, p.rejection == nil ? CGColor(red: 0, green: 1, blue: 0, alpha: 1) : CGColor(gray: 0.6, alpha: 1))
    }
    let dest = URL(fileURLWithPath: dir).appending(path: name + ".jpg")
    if let d = CGImageDestinationCreateWithURL(dest as CFURL, "public.jpeg" as CFString, 1, nil) {
        CGImageDestinationAddImage(d, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        CGImageDestinationFinalize(d)
    }
}

// MARK: - Run

let imageExts: Set<String> = ["jpg", "jpeg", "png", "heic"]
let clipExts: Set<String> = ["mp4", "m4v", "mov"]
var files: [(group: String, url: URL)] = []
for input in opt.inputs {
    let url = URL(fileURLWithPath: input)
    var isDir: ObjCBool = false
    FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
    if isDir.boolValue {
        let items = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
        for f in items where imageExts.union(clipExts).contains(f.pathExtension.lowercased()) { files.append((url.lastPathComponent, f)) }
    } else {
        files.append((url.deletingLastPathComponent().lastPathComponent, url))
    }
}
if let dir = opt.dumpDir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }

var groups: [String: Tally] = [:]
var groupOrder: [String] = []
let t0 = ContinuousClock.now
var clock = t0
for (group, url) in files {
    let processor = FrameProcessor(runner: runner, config: config)
    var tally = Tally()
    var dumped = 0
    func handle(_ detectPB: CVPixelBuffer, full: CVPixelBuffer?, t: Double) async throws {
        let frame = Frame(pixelBuffer: detectPB, pts: .invalid, receivedAt: clock)
        let fullFrame = full.map { Frame(pixelBuffer: $0, pts: .invalid, receivedAt: clock) }
        let o = try await processor.process(frame, fullRes: fullFrame)
        tally.add(o, t: t)
        if opt.verbose {
            let ps = o.engine.persons.map { p in String(format: "%.2f", p.detection.score) + (p.rejection.map { "/" + $0.rawValue } ?? "/OK") }
            print(String(format: "  %6.1fs ", t) + "persons [\(ps.joined(separator: " "))] birds \(o.engine.birds.count)"
                  + (o.engine.events.isEmpty ? "" : "  TRIGGER " + o.engine.events.map(\.zoneName).joined(separator: ",")))
        }
        if opt.dumpDir != nil, !o.engine.events.isEmpty || !o.engine.secondLooks.isEmpty, dumped < 40 {
            dumped += 1
            dump(full ?? detectPB, o, name: "\(url.deletingPathExtension().lastPathComponent)-\(String(format: "%06.1f", t))")
        }
    }
    let ext = url.pathExtension.lowercased()
    do {
        if imageExts.contains(ext) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                print("can't read \(url.lastPathComponent)"); continue
            }
            let full = try nv12(from: img)
            let detect = try opt.detectSize.map { try scaled(full, width: $0.0, height: $0.1) }
            for i in 0..<opt.repeatStill {
                try await handle(detect ?? full, full: detect == nil ? nil : full, t: Double(i) / opt.fps)
                clock = clock + .milliseconds(Int64(1000 / opt.fps))
            }
        } else {
            var start: ContinuousClock.Instant?
            let clip = try await ClipReader(url, fps: opt.fps)
            while let (pb, t) = try clip.nextFrame() {
                if start == nil { start = clock }
                clock = start! + .milliseconds(Int64(t * 1000))
                let detect = try opt.detectSize.map { try scaled(pb, width: $0.0, height: $0.1) }
                try await handle(detect ?? pb, full: detect == nil ? nil : pb, t: t)
            }
            clock = clock + .seconds(10) // a gap between clips: tracks and cooldowns end
        }
    } catch {
        print("\(url.lastPathComponent): \(error.localizedDescription)")
    }
    let trig = tally.triggers.isEmpty ? "0 triggers" : "\(tally.triggers.count) triggers: " + tally.triggers.map {
        String(format: "%@ at %.1fs (median %.2f, 2nd %@)", $0.zone, $0.t, $0.median, $0.second.map { String(format: "%.2f", $0) } ?? "off")
    }.joined(separator: "; ")
    print("[\(group)] \(label(url.lastPathComponent)): \(tally.frames) frames, person boxes \(tally.personBoxes) (max \(String(format: "%.2f", tally.maxPerson))), counted \(tally.counted), birds \(tally.birds), second look pass/fail \(tally.secondPass)/\(tally.secondFail), \(trig)")
    let ch = tally.chroma.isEmpty ? "–" : String(format: "%.1f–%.1f", tally.chroma.min()!, tally.chroma.max()!)
    print("    rejected: \(tally.rejectText); night profile \(tally.nightFrames)/\(tally.frames) frames, chroma \(ch)")
    if groups[group] == nil { groupOrder.append(group) }
    groups[group, default: Tally()].merge(tally)
}

print("\nTotals per folder")
print("| Folder | Frames | Person boxes | Counted | Rejected (layer reason count) | 2nd look pass/fail | Night frames | Triggers |")
print("|---|---|---|---|---|---|---|---|")
for g in groupOrder {
    let t = groups[g]!
    print("| \(g) | \(t.frames) | \(t.personBoxes) | \(t.counted) | \(t.rejectText) | \(t.secondPass)/\(t.secondFail) | \(t.nightFrames) | \(t.triggers.count) |")
}
