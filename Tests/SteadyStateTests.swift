// SPDX-License-Identifier: GPL-3.0-or-later
import CoreML
import CoreVideo
import Darwin
import Foundation
import Synchronization
import Testing
@testable import NotifyMotion

/// Counts heap allocations process-wide through libmalloc's `malloc_logger` hook (the one
/// MallocStackLogging uses). The callback must not allocate: atomics only.
enum AllocationCounter {
    typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void

    struct Counts: CustomStringConvertible {
        var all = 0, bytes = 0, large = 0, largeBytes = 0
        static func - (a: Counts, b: Counts) -> Counts {
            Counts(all: a.all - b.all, bytes: a.bytes - b.bytes, large: a.large - b.large, largeBytes: a.largeBytes - b.largeBytes)
        }
        var description: String { "\(all) allocs / \(bytes / 1024) KB, \(large) ≥ 64 KB (\(largeBytes / 1024) KB)" }
    }

    static let largeLimit = 64 * 1024
    // Only `let`s and atomics are touched inside the malloc hook: reading a `static var` there runs
    // Swift's exclusivity check, whose first use on a new thread mallocs → the hook → … → stack
    // overflow (crashed CI on a libdispatch thread, 2026-11-29).
    static let sampling = Atomic<Bool>(false)
    static let maxSamples = 20000
    /// Call-site samples (size + 23 return addresses each), only allocated when NM_ALLOC_SITES is set.
    nonisolated(unsafe) static let samples: UnsafeMutablePointer<UnsafeMutableRawPointer?>? =
        ProcessInfo.processInfo.environment["NM_ALLOC_SITES"] != nil ? .allocate(capacity: maxSamples * 24) : nil
    static let sampled = Atomic<Int>(0)

    static func report() {
        guard let samples else { return }
        let n = min(sampled.load(ordering: .relaxed), maxSamples)
        var bySite: [String: (Int, Int)] = [:]
        for k in 0..<n {
            let base = samples.advanced(by: k * 24)
            let size = Int(bitPattern: base.pointee)
            var names: [String] = []
            for f in 1..<24 {
                guard let a = base.advanced(by: f).pointee else { break }
                var info = Dl_info()
                if dladdr(a, &info) != 0, let sym = info.dli_sname {
                    let name = String(cString: sym)
                    if name.contains("malloc") || name.contains("swift_slowAlloc") || name.contains("swift_allocObject") || name.contains("_swift_allocObject") { continue }
                    names.append(name.count > 90 ? String(name.prefix(90)) : name)
                }
                if names.count == 6 { break }
            }
            let key = (size >= largeLimit ? "LARGE \(size) " : "") + names.joined(separator: " < ")
            let v = bySite[key] ?? (0, 0)
            bySite[key] = (v.0 + 1, v.1 + size)
        }
        for (k, v) in bySite.sorted(by: { $0.value.0 > $1.value.0 }).prefix(40) { print("SITE \(v.0)x \(v.1 / 1024) KB: \(k)") }
    }
    static let all = Atomic<Int>(0)
    static let bytes = Atomic<Int>(0)
    static let large = Atomic<Int>(0)
    static let largeBytes = Atomic<Int>(0)

    private static let logger: Logger = { type, _, arg2, arg3, _, _ in
        // MALLOC_LOG_TYPE_ALLOCATE = 2, DEALLOCATE = 4; realloc logs both with the size in arg3
        guard type & 2 != 0 else { return }
        let size = Int(type & 4 != 0 ? arg3 : arg2)
        AllocationCounter.all.add(1, ordering: .relaxed)
        AllocationCounter.bytes.add(size, ordering: .relaxed)
        let n = AllocationCounter.all.load(ordering: .relaxed)
        if AllocationCounter.sampling.load(ordering: .relaxed), (size >= AllocationCounter.largeLimit || n % 211 == 0) {
            let k = AllocationCounter.sampled.add(1, ordering: .relaxed).oldValue
            if k < AllocationCounter.maxSamples, let samples = AllocationCounter.samples {
                let base = samples.advanced(by: k * 24)
                base.pointee = UnsafeMutableRawPointer(bitPattern: size)
                _ = backtrace(base.advanced(by: 1), 23)
            }
        }
        if size >= AllocationCounter.largeLimit {
            AllocationCounter.large.add(1, ordering: .relaxed)
            AllocationCounter.largeBytes.add(size, ordering: .relaxed)
        }
    }

    private static var slot: UnsafeMutablePointer<Logger?>? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger")?.assumingMemoryBound(to: Logger?.self) // RTLD_DEFAULT
    }

    static func install() -> Bool {
        guard let slot, slot.pointee == nil else { return false } // MallocStackLogging owns it
        // initialise every lazy static now: swift_once inside the malloc callback would recurse
        _ = (all.load(ordering: .relaxed), bytes.load(ordering: .relaxed), large.load(ordering: .relaxed),
             largeBytes.load(ordering: .relaxed), sampled.load(ordering: .relaxed), samples, sampling.load(ordering: .relaxed), largeLimit, maxSamples)
        slot.pointee = logger
        return true
    }

    static func uninstall() { slot?.pointee = nil }

    static var now: Counts {
        Counts(all: all.load(ordering: .relaxed), bytes: bytes.load(ordering: .relaxed),
               large: large.load(ordering: .relaxed), largeBytes: largeBytes.load(ordering: .relaxed))
    }
}

/// Phase 6: the frame pipeline must not allocate frame-sized buffers per frame in steady state
/// (pixel buffers and model outputs come from pools / reused backings) and must not grow.
@Suite("Steady state", .serialized)
struct SteadyStateTests {
    /// CI runners (virtual Macs) have no Neural Engine, so Core ML runs the model on the CPU there
    /// (`.cpuAndNeuralEngine` falls back to it). NM_STEADY_CPU_ONLY=1 forces that path with `.cpuOnly`
    /// on a Mac that has one (to reproduce CI's numbers).
    static let forceCPU = ProcessInfo.processInfo.environment["NM_STEADY_CPU_ONLY"] != nil
    static let onCPU = forceCPU
        || !MLComputeDevice.allComputeDevices.contains { if case .neuralEngine = $0 { true } else { false } }

    @Test func framePipelineHasNoPerFrameBufferAllocationsAndDoesNotGrow() async throws {
        let runner = ModelRunner()
        try await runner.load(from: .main, computeUnits: Self.forceCPU ? .cpuOnly : .cpuAndNeuralEngine)
        var zone = rectZone("Square", 0, 0.45, 0.55, 0.55)
        zone.cooldownSeconds = 1
        let processor = FrameProcessor(runner: runner, config: EngineConfig(filters: FilterSettings(), zone: zone))
        let pb = try toNV12(try loadBGRA("people_pigeons.jpg"))
        let t0 = ContinuousClock.now
        var i = 0
        var secondLooks = 0
        func step(_ n: Int) async throws {
            for _ in 0..<n {
                let frame = Frame(pixelBuffer: pb, receivedAt: t0 + .milliseconds(200 * i))
                secondLooks += try await processor.process(frame, fullRes: nil).engine.secondLooks.count
                i += 1
            }
        }
        try await step(30) // warm-up: pools, Core ML caches, first second looks

        guard AllocationCounter.install() else {
            Issue.record("malloc_logger is taken (MallocStackLogging on?)")
            return
        }
        defer { AllocationCounter.uninstall() }
        let frames = 200
        let footprint0 = residentFootprint()
        secondLooks = 0
        let c0 = AllocationCounter.now
        AllocationCounter.sampling.store(AllocationCounter.samples != nil, ordering: .relaxed) // NM_ALLOC_SITES=1 prints the top call sites
        try await step(frames)
        AllocationCounter.sampling.store(false, ordering: .relaxed)
        AllocationCounter.report()
        let c1 = AllocationCounter.now
        try await step(frames)
        let c2 = AllocationCounter.now
        let footprint2 = residentFootprint()

        let a = c1 - c0, b = c2 - c1
        let perFrame = Double(a.all + b.all) / Double(2 * frames)
        let kbPerFrame = Double(a.bytes + b.bytes) / 1024 / Double(2 * frames)
        print("steady state: \(frames) frames: \(a); next \(frames): \(b); \(String(format: "%.0f", perFrame)) allocs and \(String(format: "%.1f", kbPerFrame)) KB per frame; footprint \(footprint0 / 1_048_576) → \(footprint2 / 1_048_576) MB")

        // A 1080p NV12 frame is 3 MB, the model input 1.6 MB, its output 1.4 MB: none of them may be
        // allocated per frame (pools / reused backings). The only large ones left are vImageScale's own
        // 4 transient shear buffers (1–1.5 MB, freed at once; a temp buffer is passed but its shear stages
        // still allocate). Small bookkeeping (Core ML feature dictionaries, detection arrays) is fine.
        // On the CPU path Core ML's BNNS kernels add 4 scratch buffers of ~215 KB per inference and
        // ~200 KB of small ones (measured on the CI runner and with NM_STEADY_CPU_ONLY, 2026-11-29):
        // inside the system framework, not ours. A frame-sized buffer of ours would still add one more.
        // +0.25: the counter is process-wide, and other threads add a few dozen large allocations
        // over 400 frames now and then (was the 4.04–4.06 flake). One buffer of ours per frame is +1.
        // Each second look is one more inference with the same 4 (CPU: 8) transient buffers; the people
        // in the photo stand still, so with a 1 s cooldown one fires about every 6 frames.
        let lookShare = Double(secondLooks) / Double(2 * frames)
        let (perInference, smallLimit) = Self.onCPU ? (8.0, 640.0) : (4.0, 256.0)
        let largeLimit = perInference * (1 + lookShare) + 0.25
        let largePerFrame = Double(a.large + b.large) / Double(2 * frames)
        #expect(largePerFrame <= largeLimit, "large allocations per frame (\(Self.onCPU ? "CPU" : "Neural Engine"), \(secondLooks) second looks): \(a) / \(b)")
        let smallKB = Double(a.bytes - a.largeBytes + b.bytes - b.largeBytes) / 1024 / Double(2 * frames)
        #expect(smallKB < smallLimit, "small allocations: \(smallKB) KB per frame")
        // Debug (-Onone) build: was ~15,000 per frame before NMS/sort used pointer loops (Phase 6)
        #expect(perFrame < 3000)
        // no growth: the second batch allocates about as much as the first, and the footprint stays flat
        #expect(Double(b.all) < Double(a.all) * 1.25 + 100)
        #expect(footprint2 < footprint0 + 20 * 1_048_576, "footprint grew \(footprint0) → \(footprint2)")
    }

    private func residentFootprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
}
