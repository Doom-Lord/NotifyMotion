// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation

/// Main-actor face of the sound system (PRD §5, §7): Arm/Disarm, mute/snooze, output devices,
/// per-zone sounds, Test and Stop. `trigger(_:)` is called straight from
/// `DetectionController.handle(_:)` (never through the throttled overlay path); the actual audio
/// work happens on `SoundPlayer`'s queue.
@MainActor
@Observable
final class SoundController {
    struct Fallback: Equatable {
        /// Name of the chosen device that is missing.
        var wanted: String
        /// Where sound goes instead.
        var using: String
    }

    private(set) var devices: [AudioOutputDevice] = []
    private(set) var systemDefault: AudioOutputDevice?
    /// Zones whose sound is playing (or about to start) right now.
    private(set) var playing: Set<UUID> = []
    /// Device each playing zone actually uses.
    private(set) var playingOn: [UUID: AudioOutputDevice] = [:]
    private(set) var snooze: Snooze = .off
    /// Result of the latest trigger per zone ("played", "disarmed", "muted"…).
    private(set) var lastDecision: [UUID: AlarmPolicy.Decision] = [:]
    /// Shown in Settings → Sounds (import errors, playback failures).
    var message: String?
    /// Spoken alerts being rendered (no view shows it).
    @ObservationIgnored private var rendering: Set<String> = []

    @ObservationIgnored let library: SoundLibrary
    @ObservationIgnored private let camera: CameraController
    /// Tapo hub siren: rings with a zone's sound, stops with Stop / Disarm / Mute.
    let tapo: TapoController
    @ObservationIgnored private var player: SoundPlayer!
    @ObservationIgnored private var watcher: AudioDeviceWatcher?
    @ObservationIgnored private var tokens: [UUID: UInt64] = [:]
    @ObservationIgnored private var nextToken: UInt64 = 0
    @ObservationIgnored private var snoozeTask: Task<Void, Never>?

    init(camera: CameraController, tapo: TapoController, library: SoundLibrary = SoundLibrary()) {
        self.camera = camera
        self.tapo = tapo
        self.library = library
        player = SoundPlayer { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
    }

    /// Held while armed: the Mac doesn't idle-sleep (display may). PRD §7.
    @ObservationIgnored private let power = PowerAssertion()

    var settings: SoundSettings { camera.settings.sound }
    var armed: Bool { settings.armed }
    /// A zone's sound plays or the Tapo hub siren we rang is on (Stop button, menu-bar bell).
    var isPlaying: Bool { !playing.isEmpty || tapo.isRinging }
    var isMuted: Bool { snooze.isActive(at: Date()) }
    var entries: [SoundLibrary.Entry] { library.entries(imported: settings.imported) }

    func start() {
        guard watcher == nil else { return }
        refreshDevices()
        watcher = AudioDeviceWatcher { [weak self] in Task { @MainActor in self?.devicesChanged() } }
        Log.audio.notice("audio outputs: \(self.devices.map { "\($0.name) [\($0.transportLabel)]" }.joined(separator: ", "), privacy: .public); default \(self.systemDefault?.name ?? "none", privacy: .public); \(self.armed ? "armed" : "disarmed", privacy: .public)")
        prepareZoneSounds()
        power.set(armed)
    }

    // MARK: - Arm / mute

    func setArmed(_ on: Bool) {
        guard on != armed else { return }
        camera.updateSettings { $0.sound.armed = on }
        power.set(on)
        if on {
            setSnooze(.off) // re-arming ends every snooze
            prepareZoneSounds()
        } else {
            stopAll()
        }
        Log.audio.notice("\(on ? "armed" : "disarmed", privacy: .public)")
    }

    func toggleArmed() { setArmed(!armed) }

    func setSnooze(_ s: Snooze) {
        snooze = s
        snoozeTask?.cancel()
        snoozeTask = nil
        if s.isActive(at: Date()) { stopAll() }
        if case .until(let end) = s {
            snoozeTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                self?.snooze = .off
                Log.audio.notice("snooze ended")
            }
        }
        switch s {
        case .off: Log.audio.notice("sound on")
        case .until(let d): Log.audio.notice("muted until \(d.formatted(date: .omitted, time: .shortened), privacy: .public)")
        case .untilRearmed: Log.audio.notice("muted until re-armed")
        }
    }

    var snoozeText: String? {
        switch snooze {
        case .off: nil
        case .until(let d) where d > Date(): "Muted until \(d.formatted(date: .omitted, time: .shortened))"
        case .until: nil
        case .untilRearmed: "Muted until re-armed"
        }
    }

    // MARK: - Triggers, test, stop

    /// A zone fired (DetectionController, main actor, unthrottled).
    @discardableResult
    func trigger(_ e: TriggerEvent) -> AlarmPolicy.Decision {
        guard let zone = sources.first(where: { $0.id == e.zoneID }) else { return .noSound }
        let url = library.url(for: zone.sound.soundID, imported: settings.imported)
        let decision = AlarmPolicy.decide(zoneID: zone.id, armed: armed, snooze: snooze, now: Date(), playing: playing,
                                          oneAlarmAtATime: settings.oneAlarmAtATime, hasSound: url != nil || isSpoken(zone.sound.soundID))
        lastDecision[zone.id] = decision
        Log.audio.notice("trigger \(zone.name, privacy: .public): \(decision.label, privacy: .public)")
        if decision.plays {
            play(zone)
            if zone.sound.ringsHub { tapo.ring(reason: zone.name) }
        }
        return decision
    }

    /// Plays the zone's sound with its own mode, volume and device, armed or not.
    func test(_ zoneID: UUID) {
        guard let zone = sources.first(where: { $0.id == zoneID }) else { return }
        play(zone, label: "test")
    }

    /// Settings → Detection: plays the zone or line as shown on the page (unsaved edits included).
    func test(_ source: some AlarmSource) {
        play(source, label: "test")
    }

    func stop(_ zoneID: UUID) {
        player.stop(zoneID)
        markStopped(zoneID)
    }

    /// Stop button, ⌘., menu-bar Stop.
    func stopAll() {
        tapo.stop()
        guard !playing.isEmpty else { return }
        Log.audio.notice("stop all sounds")
        player.stopAll()
        for id in playing { markStopped(id) }
    }

    private func play(_ zone: any AlarmSource, label: String = "") {
        let sound = zone.sound
        guard let url = library.url(for: sound.soundID, imported: settings.imported) else {
            if isSpoken(sound.soundID) {
                // first use: render with the system voice, then play
                playing.insert(zone.id)
                Task {
                    await renderSpoken(sound.soundID)
                    guard playing.contains(zone.id), library.url(for: sound.soundID, imported: settings.imported) != nil else {
                        markStopped(zone.id)
                        return
                    }
                    playing.remove(zone.id)
                    play(zone, label: label)
                }
            } else {
                message = "\(zone.name): its sound is missing. Pick another one."
                Log.audio.error("\(zone.name, privacy: .public): sound \(sound.soundID, privacy: .public) missing")
            }
            return
        }
        nextToken += 1
        tokens[zone.id] = nextToken
        playing.insert(zone.id)
        let name = library.name(of: sound.soundID, imported: settings.imported) ?? sound.soundID
        player.play(SoundPlayer.Request(
            key: zone.id, token: nextToken, url: url, volume: Float(sound.volume),
            schedule: PlaybackSchedule(sound, loopMax: settings.loopMaxSeconds),
            wantedDeviceUID: OutputRouting.wantedUID(zone: sound.outputDeviceUID, global: settings.outputDeviceUID),
            label: "\(zone.name)\(label.isEmpty ? "" : " \(label)") “\(name)” \(sound.mode.rawValue)"))
    }

    private func handle(_ event: SoundPlayer.Event) {
        switch event {
        case .started(let key, let token, let device):
            guard tokens[key] == token else { return }
            playingOn[key] = device
        case .finished(let key, let token):
            guard tokens[key] == token else { return }
            markStopped(key)
        case .failed(let key, let token, let reason):
            guard tokens[key] == token else { return }
            markStopped(key)
            let zone = sources.first { $0.id == key }?.name ?? "Sound"
            message = "\(zone): \(reason)"
        }
    }

    private func markStopped(_ id: UUID) {
        playing.remove(id)
        playingOn[id] = nil
        tokens[id] = nil
    }

    // MARK: - Devices

    private func refreshDevices() {
        let list = AudioDeviceList.outputDevices()
        if list != devices { devices = list }
        let d = AudioDeviceList.defaultOutput(in: list)
        if d != systemDefault { systemDefault = d }
    }

    private func devicesChanged() {
        let before = Set(devices.map(\.uid))
        refreshDevices()
        let after = Set(devices.map(\.uid))
        for uid in before.subtracting(after) { Log.audio.notice("output removed: \(self.deviceName(uid), privacy: .public)") }
        for d in devices where !before.contains(d.uid) { Log.audio.notice("output added: \(d.name, privacy: .public) [\(d.transportLabel, privacy: .public)]") }
        if let f = globalFallback { Log.audio.notice("chosen output \(f.wanted, privacy: .public) missing, using \(f.using, privacy: .public)") }
        player.devicesChanged()
    }

    func deviceName(_ uid: String) -> String {
        devices.first { $0.uid == uid }?.name
            ?? (settings.outputDeviceUID == uid ? settings.outputDeviceName : nil)
            ?? sources.first { $0.sound.outputDeviceUID == uid }?.sound.outputDeviceName
            ?? "Unknown device"
    }

    func isConnected(_ uid: String) -> Bool { devices.contains { $0.uid == uid } }

    /// nil = system default.
    func setGlobalDevice(_ uid: String?) {
        camera.updateSettings {
            $0.sound.outputDeviceUID = uid
            $0.sound.outputDeviceName = uid.map { deviceName($0) }
        }
        updateRouting()
    }

    /// Active alarms take the newly chosen output (each zone's override, else the global device).
    private func updateRouting() {
        let global = settings.outputDeviceUID
        var wanted: [UUID: String?] = [:]
        for zone in sources { wanted[zone.id] = OutputRouting.wantedUID(zone: zone.sound.outputDeviceUID, global: global) }
        player.updateRouting(wanted)
    }

    var globalResolution: OutputRouting.Resolution {
        OutputRouting.resolve(wanted: settings.outputDeviceUID, devices: devices, systemDefault: systemDefault)
    }

    func resolution(for zone: some AlarmSource) -> OutputRouting.Resolution {
        OutputRouting.resolve(wanted: OutputRouting.wantedUID(zone: zone.sound.outputDeviceUID, global: settings.outputDeviceUID),
                              devices: devices, systemDefault: systemDefault)
    }

    /// Warning for Settings → Sounds and the title-bar badge when the global device is missing.
    var globalFallback: Fallback? {
        guard let uid = settings.outputDeviceUID, !isConnected(uid) else { return nil }
        return Fallback(wanted: deviceName(uid), using: globalResolution.device?.name ?? "no output")
    }

    func zoneFallback(_ zone: some AlarmSource) -> Fallback? {
        guard let uid = zone.sound.outputDeviceUID, !isConnected(uid) else { return nil }
        return Fallback(wanted: deviceName(uid), using: resolution(for: zone).device?.name ?? "no output")
    }

    /// Any chosen device (global or a zone's) is missing.
    var anyFallback: Bool {
        globalFallback != nil || sources.contains { zoneFallback($0) != nil }
    }

    /// The zone and the line (whichever exist): everything that plays a sound.
    private var sources: [any AlarmSource] {
        var out: [any AlarmSource] = []
        if let z = camera.settings.zone { out.append(z) }
        if let l = camera.settings.line { out.append(l) }
        return out
    }

    // MARK: - Per-zone settings

    /// The zone's or the line's sound (by its id).
    func updateSound(_ zoneID: UUID, _ change: (inout ZoneSound) -> Void) {
        guard let old = sources.first(where: { $0.id == zoneID })?.sound else { return }
        func edit(_ sound: inout ZoneSound) {
            change(&sound)
            if let uid = sound.outputDeviceUID { sound.outputDeviceName = deviceName(uid) }
            sound = sound.sanitized()
        }
        camera.updateSettings { s in
            if s.zone?.id == zoneID { edit(&s.zone!.sound) }
            if s.line?.id == zoneID { edit(&s.line!.sound) }
        }
        guard let new = sources.first(where: { $0.id == zoneID })?.sound else { return }
        if new.soundID != old.soundID { prepare(new.soundID) }
        if new.outputDeviceUID != old.outputDeviceUID { updateRouting() }
    }

    func setOneAlarmAtATime(_ on: Bool) { camera.updateSettings { $0.sound.oneAlarmAtATime = on } }

    func setLoopMax(_ seconds: Double) { camera.updateSettings { $0.sound.loopMaxSeconds = seconds; $0.sound = $0.sound.sanitized() } }

    // MARK: - Library

    func importSound(from url: URL) -> ImportedSound? {
        do {
            let imp = try library.importSound(from: url)
            camera.updateSettings { $0.sound.imported.append(imp) }
            Log.audio.notice("imported sound \(imp.fileName, privacy: .public) (\(String(format: "%.1f", imp.duration), privacy: .public) s)")
            message = nil
            return imp
        } catch {
            message = error.localizedDescription
            Log.audio.error("import failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func deleteImported(_ sound: ImportedSound) {
        let id = SoundLibrary.importedID(sound)
        for z in sources where z.sound.soundID == id {
            stop(z.id)
            updateSound(z.id) { $0.soundID = ZoneSound.defaultSoundID }
        }
        camera.updateSettings { $0.sound.imported.removeAll { $0.id == sound.id } }
        library.deleteFile(of: sound)
    }

    func renameImported(_ id: UUID, to name: String) {
        camera.updateSettings { s in
            if let i = s.sound.imported.firstIndex(where: { $0.id == id }) { s.sound.imported[i].name = name }
        }
    }

    private func isSpoken(_ id: String) -> Bool { SoundLibrary.kind(of: id) == .spoken }

    /// Decodes the zones' sounds ahead of the first trigger and renders missing spoken alerts.
    private func prepareZoneSounds() {
        for z in sources { prepare(z.sound.soundID) }
    }

    private func prepare(_ soundID: String) {
        if let url = library.url(for: soundID, imported: settings.imported) {
            player.preload([url])
        } else if isSpoken(soundID) {
            Task { await renderSpoken(soundID) }
        }
    }

    private func renderSpoken(_ soundID: String) async {
        guard let text = library.spokenText(of: soundID), !rendering.contains(soundID) else {
            while rendering.contains(soundID) { try? await Task.sleep(for: .milliseconds(50)) }
            return
        }
        guard library.url(for: soundID, imported: []) == nil else { return }
        rendering.insert(soundID)
        defer { rendering.remove(soundID) }
        let url = library.spokenURL(SoundLibrary.key(of: soundID))
        do {
            try await SpeechRenderer.render(text, to: url)
            Log.audio.notice("rendered spoken alert “\(text, privacy: .public)”")
            player.preload([url])
        } catch {
            message = "Couldn't make the spoken alert: \(error.localizedDescription)"
            Log.audio.error("speech render failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
