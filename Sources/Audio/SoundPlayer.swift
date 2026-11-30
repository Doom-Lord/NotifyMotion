// SPDX-License-Identifier: GPL-3.0-or-later
@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

/// Plays zone sounds (ARCHITECTURE.md Audio): one `AVAudioEngine` per output device in use, its
/// output unit pointed at that CoreAudio device; one player node per sounding zone, so zones mix
/// and each has its own volume. Decoded buffers are cached. Everything runs on one serial queue,
/// never the main thread. Output only: `inputNode` is never touched, so there is no microphone use.
///
/// Device loss: a playback whose device disappears is restarted on the system default (and moved
/// back when the device returns) — `devicesChanged()` and the engine's configuration-change
/// notification both re-resolve every active playback with `OutputRouting`.
final class SoundPlayer: @unchecked Sendable {
    struct Request: Sendable {
        /// Zone id (one playback per zone; a new request for the same key replaces the old one).
        var key: UUID
        /// Chosen by the caller, echoed in events so a stale "finished" can be told apart.
        var token: UInt64
        var url: URL
        var volume: Float
        var schedule: PlaybackSchedule
        /// nil = system default.
        var wantedDeviceUID: String?
        var label: String
        var requestedAt = ContinuousClock.now
    }

    enum Event: Sendable {
        /// Sound is playing on `device` (sent again when it moves to another device).
        case started(key: UUID, token: UInt64, device: AudioOutputDevice)
        case finished(key: UUID, token: UInt64)
        case failed(key: UUID, token: UInt64, reason: String)
    }

    /// An engine stays running this long after its last sound (a restart costs a few tens of ms).
    static let idleStopAfter: Double = 30

    /// Default QoS, the same as AVAudioEngine's internal timer queue: `AVAudioPlayerNode.stop()` waits on
    /// that queue (`AVAEDispatchQueueTimer::CancelTimer`), so a higher QoS here was a priority inversion
    /// (Xcode "Hang Risk"). Rendering runs on CoreAudio's real-time thread; this queue only schedules.
    private let queue = DispatchQueue(label: "com.doomlord.NotifyMotion.audio", qos: .default)
    private let onEvent: @Sendable (Event) -> Void
    private var outputs: [String: Output] = [:]
    private var active: [UUID: Playback] = [:]
    private var buffers: [String: AVAudioPCMBuffer] = [:]
    /// Unique across playbacks, so a callback from a replaced node can never match a new one.
    private var generationCounter = 0
    private func nextGeneration() -> Int { generationCounter += 1; return generationCounter }

    // Both are only touched on `queue`.
    private final class Output: @unchecked Sendable {
        let engine: AVAudioEngine
        let device: AudioOutputDevice
        var observer: (any NSObjectProtocol)?
        var idleWork: DispatchWorkItem?
        init(engine: AVAudioEngine, device: AudioOutputDevice) {
            self.engine = engine
            self.device = device
        }
    }

    private final class Playback: @unchecked Sendable {
        var request: Request
        let buffer: AVAudioPCMBuffer
        let started = ContinuousClock.now
        var node: AVAudioPlayerNode?
        var outputUID: String?
        var plays = 0
        /// Bumped whenever the node is replaced, so callbacks from an old node are ignored.
        var generation = 0
        var hardStop: DispatchWorkItem?
        var reportedStart = false
        init(request: Request, buffer: AVAudioPCMBuffer) {
            self.request = request
            self.buffer = buffer
        }
    }

    init(onEvent: @escaping @Sendable (Event) -> Void) {
        self.onEvent = onEvent
    }

    // MARK: - API (any thread)

    func play(_ request: Request) {
        queue.async { self.startPlayback(request) }
    }

    func stop(_ key: UUID) {
        queue.async { if let p = self.active[key] { self.finish(p) } }
    }

    func stopAll() {
        queue.async { for p in self.active.values { self.finish(p) } }
    }

    /// Decodes files ahead of the first trigger.
    func preload(_ urls: [URL]) {
        queue.async { for url in urls { _ = self.buffer(for: url) } }
    }

    /// Devices were added/removed or the system default changed.
    func devicesChanged() {
        queue.async { self.reroute(reason: "devices changed") }
    }

    /// The user picked another output (global or a zone's): active playbacks whose key is in `wanted`
    /// take the new device (nil = system default) and move to it now. Other playbacks are left alone.
    func updateRouting(_ wanted: [UUID: String?]) {
        queue.async {
            for (key, uid) in wanted { self.active[key]?.request.wantedDeviceUID = uid }
            self.reroute(reason: "output changed")
        }
    }

    /// For tests: waits until the queue has run everything sent before.
    func sync() { queue.sync {} }

    // MARK: - Queue

    private func startPlayback(_ r: Request) {
        if let old = active[r.key] { finish(old) }
        guard let buffer = buffer(for: r.url) else {
            onEvent(.failed(key: r.key, token: r.token, reason: "can't read \(r.url.lastPathComponent)"))
            return
        }
        let p = Playback(request: r, buffer: buffer)
        active[r.key] = p
        if let limit = r.schedule.hardStopAfter {
            let work = DispatchWorkItem { [weak self] in
                guard let self, let p = self.active[r.key], p.request.token == r.token else { return }
                Log.audio.notice("\(r.label, privacy: .public): loop auto-stopped after \(Int(limit), privacy: .public) s")
                self.finish(p)
            }
            p.hardStop = work
            queue.asyncAfter(deadline: .now() + limit, execute: work)
        }
        attach(p)
    }

    /// Puts `p` on the device it should use now and starts the current play from the beginning.
    private func attach(_ p: Playback) {
        let devices = AudioDeviceList.outputDevices()
        let resolution = OutputRouting.resolve(wanted: p.request.wantedDeviceUID, devices: devices,
                                               systemDefault: AudioDeviceList.defaultOutput(in: devices))
        guard let device = resolution.device else {
            fail(p, "no output device")
            return
        }
        let output: Output
        do { output = try self.output(for: device) } catch {
            fail(p, "can't open \(device.name): \(error.localizedDescription)")
            return
        }
        output.idleWork?.cancel()
        output.idleWork = nil
        let node = AVAudioPlayerNode()
        output.engine.attach(node)
        output.engine.connect(node, to: output.engine.mainMixerNode, format: p.buffer.format)
        node.volume = p.request.volume
        if !output.engine.isRunning {
            do { try output.engine.start() } catch {
                output.engine.detach(node)
                drop(output)
                fail(p, "can't start \(device.name): \(error.localizedDescription)")
                return
            }
        }
        p.generation = nextGeneration()
        p.node = node
        p.outputUID = device.uid
        scheduleOne(p)
        node.play()
        if !p.reportedStart {
            p.reportedStart = true
            let ms = (ContinuousClock.now - p.request.requestedAt) / .milliseconds(1)
            Log.audio.notice("play \(p.request.label, privacy: .public) on \(device.name, privacy: .public)\(resolution.isFallback ? " (fallback: chosen device missing)" : "", privacy: .public), \(String(format: "%.0f", ms), privacy: .public) ms after request")
        } else {
            Log.audio.notice("\(p.request.label, privacy: .public) moved to \(device.name, privacy: .public)\(resolution.isFallback ? " (fallback)" : "", privacy: .public)")
        }
        onEvent(.started(key: p.request.key, token: p.request.token, device: device))
    }

    private func scheduleOne(_ p: Playback) {
        guard let node = p.node else { return }
        let generation = p.generation
        let key = p.request.key
        node.scheduleBuffer(p.buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                guard let p = self.active[key], p.generation == generation else { return }
                self.playedBack(p)
            }
        }
    }

    private func playedBack(_ p: Playback) {
        p.plays += 1
        let elapsed = (ContinuousClock.now - p.started) / .seconds(1)
        switch p.request.schedule.next(completed: p.plays, elapsed: elapsed) {
        case .done:
            finish(p)
        case .again(let gap) where gap <= 0:
            scheduleOne(p)
        case .again(let gap):
            let generation = p.generation, key = p.request.key
            queue.asyncAfter(deadline: .now() + gap) { [weak self] in
                guard let self, let p = self.active[key], p.generation == generation else { return }
                self.scheduleOne(p)
            }
        }
    }

    private func finish(_ p: Playback) {
        guard active[p.request.key] === p else { return }
        active[p.request.key] = nil
        p.hardStop?.cancel()
        detachNode(p)
        Log.audio.info("\(p.request.label, privacy: .public) finished after \(p.plays, privacy: .public) plays, \(String(format: "%.1f", (ContinuousClock.now - p.started) / .seconds(1)), privacy: .public) s")
        onEvent(.finished(key: p.request.key, token: p.request.token))
    }

    private func fail(_ p: Playback, _ reason: String) {
        Log.audio.error("\(p.request.label, privacy: .public): \(reason, privacy: .public)")
        if active[p.request.key] === p {
            active[p.request.key] = nil
            p.hardStop?.cancel()
            detachNode(p)
        }
        onEvent(.failed(key: p.request.key, token: p.request.token, reason: reason))
    }

    private func detachNode(_ p: Playback) {
        p.generation = nextGeneration()
        guard let node = p.node else { return }
        p.node = nil
        let uid = p.outputUID
        node.stop()
        node.engine?.detach(node)
        if let uid, let output = outputs[uid] { scheduleIdleStop(output) }
    }

    private func reroute(reason: String) {
        let devices = AudioDeviceList.outputDevices()
        let present = Set(devices.map(\.uid))
        let systemDefault = AudioDeviceList.defaultOutput(in: devices)
        for p in active.values {
            let want = OutputRouting.resolve(wanted: p.request.wantedDeviceUID, devices: devices, systemDefault: systemDefault)
            let dead = p.outputUID.map { outputs[$0] == nil || !present.contains($0) } ?? true
            if dead || want.device?.uid != p.outputUID {
                Log.audio.notice("\(p.request.label, privacy: .public): rerouting (\(reason, privacy: .public))")
                detachNode(p)
                attach(p)
            }
        }
        for (uid, output) in outputs where !present.contains(uid) { drop(output) }
    }

    private func output(for device: AudioOutputDevice) throws -> Output {
        if let o = outputs[device.uid], o.device.id == device.id { return o }
        if let stale = outputs[device.uid] { drop(stale) }
        let engine = AVAudioEngine()
        guard let unit = engine.outputNode.audioUnit else { throw PlayerError.noOutputUnit }
        var id = device.id
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else { throw PlayerError.coreAudio(status) }
        _ = engine.mainMixerNode // connects mixer → output in the device's format
        engine.prepare()
        let output = Output(engine: engine, device: device)
        output.observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                guard let o = self.outputs[device.uid], o.engine === engine else { return }
                Log.audio.notice("output \(device.name, privacy: .public) changed configuration")
                self.drop(o)
                self.reroute(reason: "\(device.name) changed")
            }
        }
        outputs[device.uid] = output
        Log.audio.info("output engine for \(device.name, privacy: .public) (\(device.transportLabel, privacy: .public))")
        return output
    }

    private func drop(_ output: Output) {
        output.idleWork?.cancel()
        if let o = output.observer { NotificationCenter.default.removeObserver(o) }
        output.observer = nil
        output.engine.stop()
        if outputs[output.device.uid] === output { outputs[output.device.uid] = nil }
    }

    private func scheduleIdleStop(_ output: Output) {
        guard !active.values.contains(where: { $0.outputUID == output.device.uid && $0.node != nil }) else { return }
        output.idleWork?.cancel()
        let work = DispatchWorkItem { [weak self, weak output] in
            guard let self, let output, self.outputs[output.device.uid] === output,
                  !self.active.values.contains(where: { $0.outputUID == output.device.uid && $0.node != nil }) else { return }
            Log.audio.info("output \(output.device.name, privacy: .public) idle, engine stopped")
            self.drop(output)
        }
        output.idleWork = work
        queue.asyncAfter(deadline: .now() + Self.idleStopAfter, execute: work)
    }

    private func buffer(for url: URL) -> AVAudioPCMBuffer? {
        if let b = buffers[url.path] { return b }
        do {
            let file = try AVAudioFile(forReading: url)
            guard file.length > 0,
                  let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return nil }
            try file.read(into: b)
            if buffers.count > 16 { buffers.removeAll() }
            buffers[url.path] = b
            return b
        } catch {
            Log.audio.error("can't decode \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    enum PlayerError: LocalizedError {
        case noOutputUnit
        case coreAudio(OSStatus)
        var errorDescription: String? {
            switch self {
            case .noOutputUnit: "no output unit"
            case .coreAudio(let s): "CoreAudio error \(s)"
            }
        }
    }
}
