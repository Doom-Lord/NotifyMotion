// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// Main-actor face of the detection pipeline: latest detections for the overlay, applied at most
/// 10 times a second (CLAUDE.md rule 6); stats for the status bar once a second; the side panel's
/// counts only when they change. (Profiling showed that letting every result invalidate SwiftUI
/// views made AppKit re-layout the window: more CPU than the inference itself.)
/// The work itself runs in `DetectionPipeline` / `ModelRunner`, off the main actor.
@MainActor
@Observable
final class DetectionController {
    static let uiInterval: Duration = .milliseconds(100)
    static let statsInterval: Duration = .seconds(1)
    /// Boxes disappear when no newer result arrives for this long (source stopped or stalled).
    static let staleAfter: Duration = .milliseconds(1500)
    /// Persons below this are "low score": shown only in the debug overlay. Same value as the
    /// per-frame `minScore` in DETECTION_AND_PIGEONS.md Layer 3 (Phase 3 makes it a setting).
    static let displayMinScore: Float = 0.5

    /// Latest detections (≤ 10 Hz). Not observed by SwiftUI on purpose: the overlay gets them
    /// through `overlaySink` so a new result never invalidates any SwiftUI view.
    @ObservationIgnored private(set) var latestResult: DetectionResult?
    /// The preview overlay's NSView (see `DetectionOverlay`).
    @ObservationIgnored var overlaySink: ((DetectionResult?) -> Void)?
    /// Pipeline numbers for the status bar and debug HUD (1 Hz).
    private(set) var stats = DetectionPipeline.Stats()
    /// Persons ≥ `displayMinScore` / birds in the latest result; assigned only when they change.
    private(set) var personCount = 0
    private(set) var birdCount = 0
    private(set) var isRunning = false

    @ObservationIgnored private let camera: CameraController
    @ObservationIgnored private let runner: ModelRunner
    @ObservationIgnored private var pipeline: DetectionPipeline?
    @ObservationIgnored private var pending: (DetectionResult, DetectionPipeline.Stats)?
    @ObservationIgnored private var lastApplied: ContinuousClock.Instant?
    @ObservationIgnored private var lastStats: ContinuousClock.Instant?
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var staleTask: Task<Void, Never>?

    init(camera: CameraController, runner: ModelRunner) {
        self.camera = camera
        self.runner = runner
    }

    var settings: AppSettings.DetectionSettings { camera.settings.detection }

    /// Call once the model is loaded.
    func start() {
        guard pipeline == nil else { return }
        let pipeline = DetectionPipeline(runner: runner, targetFPS: Double(settings.fps)) { [weak self] result, stats in
            Task { @MainActor in self?.receive(result, stats) }
        }
        self.pipeline = pipeline
        isRunning = true
        camera.onDetectHubChange = { [weak self] hub in self?.run(on: hub) }
        run(on: camera.detectHub)
    }

    func setFPS(_ fps: Int) {
        let clamped = min(max(fps, AppSettings.DetectionSettings.fpsRange.lowerBound), AppSettings.DetectionSettings.fpsRange.upperBound)
        camera.updateSettings { $0.detection.fps = clamped }
        let pipeline = self.pipeline
        Task { await pipeline?.setTargetFPS(Double(clamped)) }
    }

    func setShowDebugOverlay(_ on: Bool) {
        camera.updateSettings { $0.detection.showDebugOverlay = on }
    }

    // MARK: - Private

    private func run(on hub: FrameHub) {
        clear()
        let pipeline = self.pipeline
        Task { await pipeline?.run(on: hub) }
    }

    private func receive(_ result: DetectionResult, _ stats: DetectionPipeline.Stats) {
        pending = (result, stats)
        let now = ContinuousClock.now
        if let last = lastApplied, now - last < Self.uiInterval {
            guard flushTask == nil else { return } // a trailing update is already scheduled
            flushTask = Task { [weak self] in
                try? await Task.sleep(until: last + Self.uiInterval, clock: .continuous)
                self?.flush()
            }
            return
        }
        flush()
    }

    private func flush() {
        flushTask = nil
        guard let (result, stats) = pending else { return }
        pending = nil
        let now = ContinuousClock.now
        setResult(result)
        setCounts(persons: result.persons.filter { $0.score >= Self.displayMinScore }.count, birds: result.birds.count)
        if lastStats.map({ now - $0 >= Self.statsInterval }) ?? true {
            lastStats = now
            if stats != self.stats { self.stats = stats }
        }
        lastApplied = now
        staleTask?.cancel()
        staleTask = Task { [weak self] in
            try? await Task.sleep(for: Self.staleAfter)
            guard !Task.isCancelled else { return }
            self?.setResult(nil)
            self?.setCounts(persons: 0, birds: 0)
        }
    }

    private func setCounts(persons: Int, birds: Int) {
        if persons != personCount { personCount = persons }
        if birds != birdCount { birdCount = birds }
    }

    private func clear() {
        flushTask?.cancel()
        flushTask = nil
        staleTask?.cancel()
        pending = nil
        setResult(nil)
        setCounts(persons: 0, birds: 0)
    }

    private func setResult(_ r: DetectionResult?) {
        latestResult = r
        overlaySink?(r)
    }
}
