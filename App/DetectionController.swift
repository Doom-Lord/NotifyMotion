// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation
import Observation

/// What the preview overlay draws for one detect frame.
struct OverlayFrame: Sendable {
    var result: DetectionResult
    var output: EngineOutput
}

/// Main-actor face of the detection pipeline: latest detections for the overlay, applied at most
/// 10 times a second (CLAUDE.md rule 6); stats for the status bar once a second; the Settings pages'
/// counts only when they change. (Profiling showed that letting every result invalidate SwiftUI
/// views made AppKit re-layout the window: more CPU than the inference itself.)
/// Trigger events are handled at once (never throttled). Zone, mask and filter changes go through
/// here so the pipeline gets the new configuration.
@MainActor
@Observable
final class DetectionController {
    static let uiInterval: Duration = .milliseconds(100)
    static let statsInterval: Duration = .seconds(1)
    /// Boxes disappear when no newer result arrives for this long (source stopped or stalled).
    static let staleAfter: Duration = .milliseconds(1500)
    /// How long a zone flashes after it fires.
    static let flashDuration: Duration = .seconds(3)
    static let calibrationDuration: Duration = .seconds(5)

    struct ZoneActivity: Equatable {
        var lastEvent: Date?
        var count = 0
    }

    enum Calibration: Equatable {
        case idle
        case measuring(zoneID: UUID?, samples: Int)
        /// Median person height (fraction of the frame) and the suggested minimum (half of it).
        case done(zoneID: UUID?, height: Double, suggested: Double, samples: Int)
        case failed(zoneID: UUID?, String)

        var zoneID: UUID? {
            switch self {
            case .idle: nil
            case .measuring(let z, _), .done(let z, _, _, _), .failed(let z, _): z
            }
        }
    }

    /// Latest overlay data (≤ 10 Hz). Not observed by SwiftUI on purpose: the overlay gets it
    /// through `overlaySink` so a new result never invalidates any SwiftUI view.
    @ObservationIgnored private(set) var latest: OverlayFrame?
    /// The preview overlay's NSView (see `DetectionOverlay`).
    @ObservationIgnored var overlaySink: ((OverlayFrame?) -> Void)?
    /// Pipeline numbers for the status bar and debug HUD (1 Hz).
    private(set) var stats = DetectionPipeline.Stats()
    /// Persons that count in a zone / all persons ≥ minScore / birds in the latest result; assigned only when they change.
    private(set) var personCount = 0
    private(set) var countingCount = 0
    private(set) var birdCount = 0
    private(set) var isRunning = false
    private(set) var isNight = false
    /// Per zone: last trigger and count this session.
    private(set) var activity: [UUID: ZoneActivity] = [:]
    /// Zones flashing right now (fired in the last 3 s).
    private(set) var flashing: Set<UUID> = []
    private(set) var recentEvents: [TriggerEvent] = []
    private(set) var calibration: Calibration = .idle

    @ObservationIgnored private let camera: CameraController
    @ObservationIgnored private let runner: ModelRunner
    @ObservationIgnored private var pipeline: DetectionPipeline?
    @ObservationIgnored private var pending: (OverlayFrame, DetectionPipeline.Stats)?
    @ObservationIgnored private var lastApplied: ContinuousClock.Instant?
    @ObservationIgnored private var lastStats: ContinuousClock.Instant?
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var staleTask: Task<Void, Never>?
    @ObservationIgnored private var flashTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var calibrationHeights: [Double] = []
    @ObservationIgnored private var calibrationTask: Task<Void, Never>?
    @ObservationIgnored private var pushedConfig: EngineConfig?
    /// Plays the zone's sound (`SoundController.trigger`), called at once for every event.
    @ObservationIgnored var onTrigger: ((TriggerEvent) -> AlarmPolicy.Decision)?
    /// Saves the snapshot (`LibraryController.capture`): only for events whose sound plays (PRD §6).
    @ObservationIgnored var onSnapshot: ((TriggerEvent, Frame) -> Void)?

    init(camera: CameraController, runner: ModelRunner) {
        self.camera = camera
        self.runner = runner
    }

    var settings: AppSettings.DetectionSettings { camera.settings.detection }
    var filters: FilterSettings { camera.settings.filters }
    var zones: [Zone] { camera.settings.zones }
    var masks: [IgnoreMask] { camera.settings.masks }

    /// Call once the model is loaded.
    func start() {
        guard pipeline == nil else { return }
        let config = EngineConfig(camera.settings)
        pushedConfig = config
        let pipeline = DetectionPipeline(runner: runner, targetFPS: Double(settings.fps), config: config) { [weak self] out, stats in
            let frame = OverlayFrame(result: out.result, output: out.engine)
            let snapshot = out.snapshotFrame
            Task { @MainActor in self?.receive(frame, stats, snapshot: snapshot) }
        }
        self.pipeline = pipeline
        isRunning = true
        camera.onSourceChange = { [weak self] in
            guard let self else { return }
            Log.zone.notice("source is now \(self.camera.settings.source.rawValue, privacy: .public): its own zones")
            self.pushConfig()
        }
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

    // MARK: - Zones, masks, filters

    func updateZones(_ change: (inout [Zone]) -> Void) {
        camera.updateSettings { change(&$0.zones) }
        pushConfig()
    }

    func updateZone(_ id: UUID, _ change: (inout Zone) -> Void) {
        updateZones { zones in
            if let i = zones.firstIndex(where: { $0.id == id }) { change(&zones[i]) }
        }
    }

    func updateMasks(_ change: (inout [IgnoreMask]) -> Void) {
        camera.updateSettings { change(&$0.masks) }
        pushConfig()
    }

    func updateFilters(_ change: (inout FilterSettings) -> Void) {
        camera.updateSettings { s in
            change(&s.filters)
            s.filters = s.filters.sanitized()
        }
        pushConfig()
    }

    func clearFalsePositives() {
        camera.updateSettings { $0.falsePositives = [] }
        pushConfig()
    }

    /// "Not a person" on a snapshot (Layer 7).
    func addFalsePositive(_ fp: LearnedFalsePositive) {
        camera.updateSettings { $0.falsePositives.append(fp) }
        pushConfig()
    }

    func removeFalsePositives(where match: (LearnedFalsePositive) -> Bool) {
        camera.updateSettings { $0.falsePositives.removeAll(where: match) }
        pushConfig()
    }

    /// Next unused name and colour for a new zone.
    func newZone(points: [CGPoint]) -> Zone {
        let used = Set(zones.map(\.color))
        let color = ZoneColor.allCases.first { !used.contains($0) } ?? .orange
        var n = zones.count + 1
        while zones.contains(where: { $0.name == "Zone \(n)" }) { n += 1 }
        var zone = Zone(name: "Zone \(n)", color: color, points: points)
        // a sound no other zone uses, so the two zones can be told apart by ear
        let usedSounds = Set(zones.map(\.sound.soundID))
        zone.sound = ZoneSound(soundID: ["builtin:doorbell", "builtin:triple-beep"].first { !usedSounds.contains($0) } ?? ZoneSound.defaultSoundID)
        return zone
    }

    func newMask(points: [CGPoint]) -> IgnoreMask {
        var n = masks.count + 1
        while masks.contains(where: { $0.name == "Mask \(n)" }) { n += 1 }
        return IgnoreMask(name: "Mask \(n)", points: points)
    }

    private func pushConfig() {
        let config = EngineConfig(camera.settings)
        guard config != pushedConfig else { return }
        pushedConfig = config
        let pipeline = self.pipeline
        Task { await pipeline?.setConfig(config) }
        Log.zone.notice("config: \(config.zones.count, privacy: .public) zones, \(config.masks.count, privacy: .public) masks, \(config.falsePositives.count, privacy: .public) learned FPs")
    }

    // MARK: - Calibrate size (DETECTION_AND_PIGEONS.md Layer 2)

    /// Measures people standing in `zoneID` (or anywhere when nil) for 5 s; suggests minHeight = ½ × their median height.
    func startCalibration(zoneID: UUID?) {
        calibrationTask?.cancel()
        calibrationHeights = []
        calibration = .measuring(zoneID: zoneID, samples: 0)
        calibrationTask = Task { [weak self] in
            try? await Task.sleep(for: Self.calibrationDuration)
            guard !Task.isCancelled else { return }
            self?.finishCalibration()
        }
    }

    func cancelCalibration() {
        calibrationTask?.cancel()
        calibration = .idle
    }

    private func finishCalibration() {
        let zoneID = calibration.zoneID
        guard calibrationHeights.count >= 3 else {
            calibration = .failed(zoneID: zoneID, "No person seen\(zoneID == nil ? "" : " in the zone"). Stand in it and try again.")
            return
        }
        let h = Double(median(calibrationHeights.map(Float.init)))
        calibration = .done(zoneID: zoneID, height: h, suggested: (h * 0.5 * 1000).rounded() / 1000, samples: calibrationHeights.count)
        Log.zone.notice("calibrate size: median person height \(String(format: "%.3f", h), privacy: .public) from \(self.calibrationHeights.count, privacy: .public) boxes")
    }

    private func collectCalibration(_ f: OverlayFrame) {
        guard case .measuring(let zoneID, _) = calibration else { return }
        let zone = zoneID.flatMap { id in zones.first { $0.id == id } }
        let minScore = Float(filters.minScore)
        let candidates = f.result.persons.filter { d in
            d.score >= minScore && (zone.map { Geometry.contains(d.feetPoint, polygon: $0.points) } ?? true)
        }
        // the most confident one: the person calibrating
        if let best = candidates.max(by: { $0.score < $1.score }) {
            calibrationHeights.append(Double(best.rect.height))
            calibration = .measuring(zoneID: zoneID, samples: calibrationHeights.count)
        }
    }

    // MARK: - Private

    private func run(on hub: FrameHub) {
        clear()
        let pipeline = self.pipeline
        let preview = camera.previewHub
        Task { await pipeline?.run(on: hub, fullRes: preview) }
    }

    private func receive(_ frame: OverlayFrame, _ stats: DetectionPipeline.Stats, snapshot: Frame?) {
        for e in frame.output.events { handle(e, snapshot: snapshot) }
        if frame.output.isNight != isNight { isNight = frame.output.isNight }
        collectCalibration(frame)
        pending = (frame, stats)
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

    /// Internal (not private) so tests can check the "snapshot only when the sound plays" rule.
    func handle(_ e: TriggerEvent, snapshot: Frame?) {
        let decision = onTrigger?(e) // sound first: nothing else on this path may delay it
        if decision?.plays == true, let snapshot { onSnapshot?(e, snapshot) }
        var a = activity[e.zoneID] ?? ZoneActivity()
        a.lastEvent = e.date
        a.count += 1
        activity[e.zoneID] = a
        recentEvents.insert(e, at: 0)
        if recentEvents.count > 20 { recentEvents.removeLast() }
        flashing.insert(e.zoneID)
        flashTasks[e.zoneID]?.cancel()
        flashTasks[e.zoneID] = Task { [weak self] in
            try? await Task.sleep(for: Self.flashDuration)
            guard !Task.isCancelled else { return }
            self?.flashing.remove(e.zoneID)
        }
    }

    private func flush() {
        flushTask = nil
        guard let (frame, stats) = pending else { return }
        pending = nil
        let now = ContinuousClock.now
        setLatest(frame)
        let minScore = Float(filters.minScore)
        setCounts(persons: frame.result.persons.filter { $0.score >= minScore }.count,
                  counting: frame.output.persons.filter { $0.rejection == nil }.count,
                  birds: frame.result.birds.count)
        if lastStats.map({ now - $0 >= Self.statsInterval }) ?? true {
            lastStats = now
            if stats != self.stats { self.stats = stats }
        }
        lastApplied = now
        staleTask?.cancel()
        staleTask = Task { [weak self] in
            try? await Task.sleep(for: Self.staleAfter)
            guard !Task.isCancelled else { return }
            self?.setLatest(nil)
            self?.setCounts(persons: 0, counting: 0, birds: 0)
        }
    }

    private func setCounts(persons: Int, counting: Int, birds: Int) {
        if persons != personCount { personCount = persons }
        if counting != countingCount { countingCount = counting }
        if birds != birdCount { birdCount = birds }
    }

    private func clear() {
        flushTask?.cancel()
        flushTask = nil
        staleTask?.cancel()
        pending = nil
        setLatest(nil)
        setCounts(persons: 0, counting: 0, birds: 0)
    }

    private func setLatest(_ f: OverlayFrame?) {
        latest = f
        overlaySink?(f)
    }
}
