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
/// Trigger events are handled at once (never throttled). Zone and filter changes go through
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

    struct ZoneActivity: Equatable {
        var lastEvent: Date?
        var count = 0
    }

    /// Latest overlay data (≤ 10 Hz). Not observed by SwiftUI on purpose: the overlay gets it
    /// through `overlaySink` so a new result never invalidates any SwiftUI view.
    @ObservationIgnored private(set) var latest: OverlayFrame?
    /// The preview overlay's NSView (see `DetectionOverlay`).
    @ObservationIgnored var overlaySink: ((OverlayFrame?) -> Void)?
    /// Pipeline numbers for the status bar and debug HUD (1 Hz).
    private(set) var stats = DetectionPipeline.Stats()
    /// Persons that count (in the zone or crossing the line) / all persons ≥ minScore / birds in the latest result; assigned only when they change.
    private(set) var personCount = 0
    private(set) var countingCount = 0
    private(set) var birdCount = 0
    /// Per zone / line: last trigger and count this session.
    private(set) var activity: [UUID: ZoneActivity] = [:]
    /// The zone and / or line flashing right now (fired in the last 3 s).
    private(set) var flashing: Set<UUID> = []
    private(set) var recentEvents: [TriggerEvent] = []
    /// Per zone / line in cooldown: when it ends (the preview shows a countdown). Assigned only when it changes.
    private(set) var cooldownUntil: [UUID: ContinuousClock.Instant] = [:]

    @ObservationIgnored private let camera: CameraController
    @ObservationIgnored private let runner: ModelRunner
    @ObservationIgnored private var pipeline: DetectionPipeline?
    @ObservationIgnored private var pending: (OverlayFrame, DetectionPipeline.Stats)?
    @ObservationIgnored private var lastApplied: ContinuousClock.Instant?
    @ObservationIgnored private var lastStats: ContinuousClock.Instant?
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var staleTask: Task<Void, Never>?
    @ObservationIgnored private var flashTasks: [UUID: Task<Void, Never>] = [:]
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
    var zone: Zone? { camera.settings.zone }
    var line: CrossingLine? { camera.settings.line }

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
        clear()
        let hub = camera.previewHub
        Task { await pipeline.run(on: hub) }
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

    // MARK: - Zone, filters

    func updateZone(_ change: (inout Zone?) -> Void) {
        camera.updateSettings { change(&$0.zone) }
        pushConfig()
    }

    func updateFilters(_ change: (inout FilterSettings) -> Void) {
        camera.updateSettings { s in
            change(&s.filters)
            s.filters = s.filters.sanitized()
        }
        pushConfig()
    }

    func updateLine(_ change: (inout CrossingLine?) -> Void) {
        camera.updateSettings { s in
            change(&s.line)
            s.line = s.line.map { $0.sanitized() }
        }
        pushConfig()
    }

    /// A new line, both ways, with the default name and the doorbell sound.
    func newLine(start: CGPoint, end: CGPoint) -> CrossingLine {
        var line = CrossingLine(name: "Line", start: start, end: end)
        line.sound = ZoneSound(soundID: "builtin:doorbell")
        return line
    }

    /// A new zone with the default name and the doorbell sound.
    func newZone(points: [CGPoint]) -> Zone {
        var zone = Zone(name: "Zone", points: points)
        zone.sound = ZoneSound(soundID: "builtin:doorbell")
        return zone
    }

    private func pushConfig() {
        let config = EngineConfig(camera.settings)
        guard config != pushedConfig else { return }
        pushedConfig = config
        let pipeline = self.pipeline
        Task { await pipeline?.setConfig(config) }
        Log.zone.notice("config: zone \(config.zone == nil ? "none" : "on", privacy: .public), line \(config.line.map { $0.direction.label } ?? "none", privacy: .public)")
    }

    // MARK: - Private

    private func receive(_ frame: OverlayFrame, _ stats: DetectionPipeline.Stats, snapshot: Frame?) {
        for e in frame.output.events { handle(e, snapshot: snapshot) }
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
        var cooldowns: [UUID: ContinuousClock.Instant] = [:]
        if let id = zone?.id, let t = frame.output.zoneCooldownUntil { cooldowns[id] = t }
        if let id = line?.id, let t = frame.output.lineCooldownUntil { cooldowns[id] = t }
        setCooldowns(cooldowns)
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
            self?.setCooldowns([:])
        }
    }

    /// Whole seconds left (rounded up) while `until` is in the future, else nil.
    nonisolated static func cooldownSecondsLeft(until: ContinuousClock.Instant, now: ContinuousClock.Instant = .now) -> Int? {
        let left = (until - now).seconds
        return left > 0 ? Int(left.rounded(.up)) : nil
    }

    private func setCooldowns(_ c: [UUID: ContinuousClock.Instant]) {
        if c != cooldownUntil { cooldownUntil = c }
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
        setCooldowns([:])
    }

    private func setLatest(_ f: OverlayFrame?) {
        latest = f
        overlaySink?(f)
    }
}
