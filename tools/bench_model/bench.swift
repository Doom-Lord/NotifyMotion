// SPDX-License-Identifier: GPL-3.0-or-later
//
// Core ML benchmark for the detector: wall-clock latency AND CPU time per inference (getrusage,
// user + system, so driver/ANE submission overhead counts) for each compute-unit option.
// Runs outside the app sandbox; nothing here ships in the app.
//
// usage: tools/bench_model/run.sh <model.mlpackage>... [--runs N] [--fps F]
//   --fps F   pace the calls at F per second (like the app) instead of back to back
import CoreML
import CoreVideo
import Foundation

struct Options {
    var models: [URL] = []
    var runs = 200
    var fps: Double?
}

var opts = Options()
var it = CommandLine.arguments.dropFirst().makeIterator()
while let a = it.next() {
    switch a {
    case "--runs": opts.runs = Int(it.next() ?? "") ?? opts.runs
    case "--fps": opts.fps = Double(it.next() ?? "")
    default: opts.models.append(URL(fileURLWithPath: a))
    }
}
guard !opts.models.isEmpty else {
    print("usage: bench <model.mlpackage>... [--runs N] [--fps F]")
    exit(2)
}

func cpuSeconds() -> Double {
    var u = rusage()
    getrusage(RUSAGE_SELF, &u)
    func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
    return s(u.ru_utime) + s(u.ru_stime)
}

func percentile(_ xs: [Double], _ p: Double) -> Double {
    let s = xs.sorted()
    return s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))]
}

func grayInput(side: Int) -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()]
    CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
    CVPixelBufferLockBaseAddress(pb!, [])
    let base = CVPixelBufferGetBaseAddress(pb!)!.assumingMemoryBound(to: UInt8.self)
    var seed: UInt32 = 1
    for i in 0..<(CVPixelBufferGetBytesPerRow(pb!) * side) { // deterministic noise, not a flat image
        seed = seed &* 1_664_525 &+ 1_013_904_223
        base[i] = 64 + UInt8(truncatingIfNeeded: seed >> 25)
    }
    CVPixelBufferUnlockBaseAddress(pb!, [])
    return pb!
}

let units: [(String, MLComputeUnits)] = [("all", .all), ("cpuAndNeuralEngine", .cpuAndNeuralEngine), ("cpuAndGPU", .cpuAndGPU), ("cpuOnly", .cpuOnly)]
let pace = opts.fps.map { "paced at \($0) fps" } ?? "back to back"
print("runs=\(opts.runs) \(pace); macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
print("model                      units               load s   p50 ms   p95 ms   CPU ms/inf   CPU % @5fps")

for url in opts.models {
    let compiled = try await MLModel.compileModel(at: url)
    defer { try? FileManager.default.removeItem(at: compiled) }
    for (name, u) in units {
        let config = MLModelConfiguration()
        config.computeUnits = u
        let t0 = ContinuousClock.now
        let model = try await MLModel.load(contentsOf: compiled, configuration: config)
        let load = t0.duration(to: .now)
        guard let input = model.modelDescription.inputDescriptionsByName.first,
              let side = input.value.imageConstraint?.pixelsWide else { fatalError("no image input") }
        let features = try MLDictionaryFeatureProvider(dictionary: [input.key: MLFeatureValue(pixelBuffer: grayInput(side: side))])
        for _ in 0..<10 { _ = try model.prediction(from: features) } // warm-up (ANE compile, caches)

        var walls: [Double] = []
        var cpu = 0.0
        for _ in 0..<opts.runs {
            let c0 = cpuSeconds()
            let w0 = ContinuousClock.now
            _ = try model.prediction(from: features)
            let wall = w0.duration(to: .now)
            cpu += cpuSeconds() - c0
            let ms = Double(wall.components.attoseconds) / 1e15 + Double(wall.components.seconds) * 1000
            walls.append(ms)
            if let fps = opts.fps {
                let rest = 1 / fps - ms / 1000
                if rest > 0 { try await Task.sleep(for: .seconds(rest)) }
            }
        }
        let cpuMS = cpu / Double(opts.runs) * 1000
        let loadS = Double(load.components.seconds) + Double(load.components.attoseconds) / 1e18
        let label = url.deletingPathExtension().lastPathComponent + " (\(side))"
        print(label.padding(toLength: 27, withPad: " ", startingAt: 0)
              + name.padding(toLength: 20, withPad: " ", startingAt: 0)
              + String(format: "%6.2f  %7.2f  %7.2f  %11.2f  %12.1f", loadS, percentile(walls, 0.5), percentile(walls, 0.95), cpuMS, cpuMS * 5 / 10))
    }
}
