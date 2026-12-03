// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import NotifyMotion

private func dev(_ uid: String, _ id: AudioDeviceID = 1, transport: UInt32 = kAudioDeviceTransportTypeUSB) -> AudioOutputDevice {
    AudioOutputDevice(id: id, uid: uid, name: uid, transport: transport)
}

@Suite struct OutputRoutingTests {
    let speakers = dev("speakers", 1, transport: kAudioDeviceTransportTypeBuiltIn)
    let usb = dev("usb", 2)
    let airplay = dev("airplay", 3, transport: kAudioDeviceTransportTypeAirPlay)

    @Test func systemDefaultWhenNothingChosen() {
        let r = OutputRouting.resolve(wanted: nil, devices: [speakers, usb], systemDefault: usb)
        #expect(r == .init(device: usb, isFallback: false))
    }

    @Test func chosenDeviceWhenPresent() {
        let r = OutputRouting.resolve(wanted: "airplay", devices: [speakers, usb, airplay], systemDefault: speakers)
        #expect(r == .init(device: airplay, isFallback: false))
    }

    @Test func missingDeviceFallsBackToSystemDefaultWithWarning() {
        let r = OutputRouting.resolve(wanted: "usb", devices: [speakers, airplay], systemDefault: speakers)
        #expect(r == .init(device: speakers, isFallback: true))
    }

    @Test func switchesBackWhenTheDeviceReturns() {
        var devices = [speakers, usb]
        #expect(OutputRouting.resolve(wanted: "usb", devices: devices, systemDefault: speakers).device == usb)
        devices.removeAll { $0.uid == "usb" }
        #expect(OutputRouting.resolve(wanted: "usb", devices: devices, systemDefault: speakers).device == speakers)
        // replugged: new AudioDeviceID, same UID
        devices.append(dev("usb", 9))
        let r = OutputRouting.resolve(wanted: "usb", devices: devices, systemDefault: speakers)
        #expect(r.device?.id == 9 && !r.isFallback)
    }

    @Test func noDefaultUsesFirstDevice() {
        #expect(OutputRouting.resolve(wanted: "gone", devices: [usb], systemDefault: nil).device == usb)
        #expect(OutputRouting.resolve(wanted: nil, devices: [], systemDefault: nil).device == nil)
    }

    @Test func zoneOverrideWins() {
        #expect(OutputRouting.wantedUID(zone: "usb", global: "airplay") == "usb")
        #expect(OutputRouting.wantedUID(zone: nil, global: "airplay") == "airplay")
        #expect(OutputRouting.wantedUID(zone: nil, global: nil) == nil)
    }

    @Test(.enabled(if: AudioDeviceList.defaultOutputID() != nil, "no audio output device"))
    func realDeviceListHasTheDefaultOutput() throws {
        let devices = AudioDeviceList.outputDevices()
        let d = try #require(AudioDeviceList.defaultOutput(in: devices))
        #expect(devices.contains(d))
        #expect(Set(devices.map(\.uid)).count == devices.count)
        // built-in speakers sort first when present
        if let i = devices.firstIndex(where: { $0.transport == kAudioDeviceTransportTypeBuiltIn }) { #expect(i == 0) }
    }
}

@Suite struct PlaybackScheduleTests {
    @Test func onceStopsAfterOnePlay() {
        #expect(PlaybackSchedule(mode: .once).next(elapsed: 1) == .done)
    }

    @Test func twiceStopsAfterTheSecondPlay() {
        let s = PlaybackSchedule(mode: .twice)
        #expect(s.next(elapsed: 1, plays: 1) == .again(after: 1))
        #expect(s.next(elapsed: 3, plays: 2) == .done)
        #expect(s.hardStopAfter == nil)
    }

    @Test func twiceDecodesAndRoundTrips() throws {
        var z = ZoneSound()
        z.mode = .twice
        let back = try JSONDecoder().decode(ZoneSound.self, from: JSONEncoder().encode(z))
        #expect(back.mode == .twice)
    }

    @Test func loopRunsUntilTheSafetyLimit() {
        let s = PlaybackSchedule(mode: .loop, gap: 0.5, maxDuration: 120)
        #expect(s.next(elapsed: 100) == .again(after: 0.5))
        #expect(s.next(elapsed: 119.6) == .done)
        #expect(s.hardStopAfter == 120)
    }

    @Test func fromZoneSoundLoopsWithAFixedOneSecondGap() {
        var z = ZoneSound()
        z.mode = .loop
        let s = PlaybackSchedule(z, loopMax: 60)
        #expect(s == PlaybackSchedule(mode: .loop, gap: 1, maxDuration: 60))
        #expect(s.next(elapsed: 2) == .again(after: 1))
        #expect(PlaybackSchedule(mode: .once).hardStopAfter == nil)
    }
}

@Suite struct AlarmPolicyTests {
    let a = UUID(), b = UUID()
    let now = Date(timeIntervalSince1970: 1_000_000)

    func decide(armed: Bool = true, snooze: Snooze = .off, playing: Set<UUID> = [], one: Bool = false, zone: UUID? = nil) -> AlarmPolicy.Decision {
        AlarmPolicy.decide(zoneID: zone ?? a, armed: armed, snooze: snooze, now: now, playing: playing, oneAlarmAtATime: one)
    }

    @Test func playsWhenArmed() { #expect(decide() == .play) }
    @Test func silentWhenDisarmed() { #expect(decide(armed: false) == .disarmed) }

    @Test func snooze() {
        #expect(decide(snooze: .until(now.addingTimeInterval(60))) == .muted)
        #expect(decide(snooze: .until(now.addingTimeInterval(-1))) == .play)
        #expect(decide(snooze: .untilRearmed) == .muted)
    }

    @Test func sameZoneDoesNotStack() { #expect(decide(playing: [a]) == .alreadyPlaying) }
    @Test func otherZoneMixes() { #expect(decide(playing: [b]) == .play) }
    @Test func oneAlarmAtATime() {
        #expect(decide(playing: [b], one: true) == .otherZonePlaying)
        #expect(decide(playing: [], one: true) == .play)
    }
}

@Suite struct SoundLibraryTests {
    let library = SoundLibrary()

    @Test func builtinsAreBundled48kHz() throws {
        #expect(SoundLibrary.builtins.count == 8)
        for b in SoundLibrary.builtins {
            let url = try #require(library.url(for: "builtin:\(b.file)"), "\(b.file) missing")
            let f = try AVAudioFile(forReading: url)
            #expect(f.fileFormat.sampleRate == 48_000)
            let seconds = Double(f.length) / f.fileFormat.sampleRate
            #expect(seconds > 0.5 && seconds <= 3, "\(b.file) is \(seconds) s")
        }
    }

    @Test func entriesAndIDs() {
        let e = library.entries
        #expect(e.count == 8)
        #expect(library.name(of: "builtin:modern-buzzer") == "Modern buzzer")
        #expect(e.contains { $0.id == ZoneSound.defaultSoundID })
        #expect(library.name(of: "builtin:bell-ding") == "Bell ding")
        #expect(library.url(for: "builtin:../../etc/passwd") == nil)
        #expect(library.url(for: "spoken:zone-one") == nil)
        #expect(library.url(for: "imported:9D1C2B3A-4E5F-4A6B-8C7D-0E1F2A3B4C5D") == nil)
    }
}

@Suite struct SoundSettingsTests {
    @Test func oldFilesWithoutSoundsLoadWithDefaults() throws {
        let json = #"{"schemaVersion":1,"zones":[{"name":"Gate","color":"blue","points":[[0,0],[1,0],[1,1]]}]}"#
        let s = try SettingsStore.decode(Data(json.utf8))
        #expect(s.sound == SoundSettings().sanitized())
        #expect(s.sound.armed == false)
        #expect(s.zone?.sound == ZoneSound())
    }

    @Test func roundTripAndClamping() throws {
        var s = AppSettings()
        var z = Zone(name: "A", points: [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1)])
        z.sound.soundID = "builtin:siren-sweep"
        z.sound.volume = 3
        z.sound.mode = .loop
        z.sound.outputDeviceUID = "usb-1"
        z.sound.outputDeviceName = "USB speaker"
        s.zone = z
        s.sound.armed = true
        s.sound.outputDeviceUID = "airplay"
        s.sound.loopMaxSeconds = 1
        let back = try SettingsStore.decode(SettingsStore.encode(s))
        let bz = try #require(back.zone).sound
        #expect(bz.soundID == "builtin:siren-sweep")
        #expect(bz.volume == 1)
        #expect(bz.mode == .loop && bz.outputDeviceUID == "usb-1" && bz.outputDeviceName == "USB speaker")
        #expect(back.sound.armed && back.sound.outputDeviceUID == "airplay")
        #expect(back.sound.loopMaxSeconds == SoundSettings.loopMaxRange.lowerBound)
    }

    /// A NaN or infinite loop limit (a hand-edited file) goes back to the default, like every other number.
    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func nonFiniteLoopLimitIsTheDefault(_ v: Double) {
        var s = SoundSettings()
        s.loopMaxSeconds = v
        #expect(s.sanitized().loopMaxSeconds == SoundSettings().loopMaxSeconds)
        s.loopMaxSeconds = 5000
        #expect(s.sanitized().loopMaxSeconds == SoundSettings.loopMaxRange.upperBound)
    }

    @Test func removedSoundsAndModesFallBack() throws {
        // spoken / imported sounds and "repeat N" (removed 2026-11-30) → the doorbell, played once
        let json = #"{"schemaVersion":5,"zone":{"name":"Gate","points":[[0,0],[1,0],[1,1]],"sound":{"soundID":"spoken:zone-one","mode":"repeatCount","repeatCount":4,"gapSeconds":2}},"line":{"name":"L","start":[0.1,0.5],"end":[0.9,0.5],"sound":{"soundID":"imported:9D1C2B3A-4E5F-4A6B-8C7D-0E1F2A3B4C5D","mode":"loop"}},"sound":{"imported":[{"name":"Bark","fileName":"x.wav","duration":1}]}}"#
        let s = try SettingsStore.decode(Data(json.utf8))
        #expect(s.zone?.sound.soundID == ZoneSound.defaultSoundID && s.zone?.sound.mode == .once)
        #expect(s.line?.sound.soundID == ZoneSound.defaultSoundID && s.line?.sound.mode == .loop)
    }

    @Test func badSoundFieldsDontDropTheZone() throws {
        let json = #"{"zones":[{"name":"Gate","color":"blue","points":[[0,0],[1,0],[1,1]],"sound":{"mode":"bogus","volume":"loud","soundID":"builtin:bell-ding"}}],"sound":{"armed":"yes","oneAlarmAtATime":true}}"#
        let s = try SettingsStore.decode(Data(json.utf8))
        let z = try #require(s.zone)
        #expect(z.sound.soundID == "builtin:bell-ding")
        #expect(z.sound.mode == .once && z.sound.volume == 0.8)
        #expect(!s.sound.armed && s.sound.oneAlarmAtATime)
    }
}

/// Real playback on this Mac's default output, at volume 0 (silent). Skips without an output device.
@Suite(.serialized, .enabled(if: AudioDeviceList.defaultOutputID() != nil, "no audio output device"))
struct SoundPlayerTests {
    final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(Date, SoundPlayer.Event)] = []
        func add(_ e: SoundPlayer.Event) { lock.withLock { list.append((Date(), e)) } }
        var all: [(Date, SoundPlayer.Event)] { lock.withLock { list } }
        func finished(_ token: UInt64) -> Date? {
            all.first { if case .finished(_, let t) = $0.1 { t == token } else { false } }?.0
        }
        func started(_ token: UInt64) -> [AudioOutputDevice] {
            all.compactMap { if case .started(_, let t, let d) = $0.1, t == token { d } else { nil } }
        }
    }

    let events = Events()
    var player: SoundPlayer { SoundPlayer { [events] in events.add($0) } }
    let beep = Bundle.main.url(forResource: "triple-beep", withExtension: "caf")!

    func request(_ token: UInt64, _ schedule: PlaybackSchedule, key: UUID = UUID()) -> SoundPlayer.Request {
        SoundPlayer.Request(key: key, token: token, url: beep, volume: 0, schedule: schedule, wantedDeviceUID: nil, label: "test \(token)")
    }

    func wait(_ token: UInt64, timeout: Double) async -> Date? {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let d = events.finished(token) { return d }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    var beepSeconds: Double { (try? AVAudioFile(forReading: beep)).map { Double($0.length) / $0.fileFormat.sampleRate } ?? 0 }

    @Test func oncePlaysOneTime() async throws {
        let p = player
        let start = Date()
        p.play(request(1, PlaybackSchedule(mode: .once)))
        let done = try #require(await wait(1, timeout: 8))
        let took = done.timeIntervalSince(start)
        // one play (+ engine start)
        #expect(took >= beepSeconds - 0.05, "took \(took)")
        #expect(took < beepSeconds + 1.5, "took \(took)")
        #expect(events.started(1).first == AudioDeviceList.defaultOutput())
    }

    @Test func loopAutoStopsAtTheLimit() async throws {
        let p = player
        let start = Date()
        p.play(request(2, PlaybackSchedule(mode: .loop, gap: 0, maxDuration: 1.6)))
        let done = try #require(await wait(2, timeout: 6))
        #expect(abs(done.timeIntervalSince(start) - 1.6) < 0.5)
    }

    @Test func stopEndsAtOnceAndSameKeyReplaces() async throws {
        let p = player
        let key = UUID()
        p.play(request(3, PlaybackSchedule(mode: .loop, maxDuration: 60), key: key))
        try await Task.sleep(for: .milliseconds(300))
        p.play(request(4, PlaybackSchedule(mode: .loop, maxDuration: 60), key: key))
        #expect(await wait(3, timeout: 2) != nil) // replaced
        try await Task.sleep(for: .milliseconds(200))
        let stopAt = Date()
        p.stopAll()
        let done = try #require(await wait(4, timeout: 2))
        #expect(done.timeIntervalSince(stopAt) < 0.3)
    }

    /// The user picks another speaker while an alarm loops: it moves there (and back to the default).
    @Test(.enabled(if: AudioDeviceList.outputDevices().count >= 2, "needs two output devices"))
    func changingTheOutputMovesAnActiveAlarm() async throws {
        let p = player
        let key = UUID()
        let home = try #require(AudioDeviceList.defaultOutput())
        let other = try #require(AudioDeviceList.outputDevices().first { $0.uid != home.uid })
        p.play(request(6, PlaybackSchedule(mode: .loop, maxDuration: 60), key: key))
        func startedOn(_ d: AudioOutputDevice) async -> Bool {
            for _ in 0..<100 {
                if events.started(6).contains(d) { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return false
        }
        #expect(await startedOn(home))
        p.updateRouting([key: other.uid, UUID(): nil])
        #expect(await startedOn(other), "still on \(events.started(6).map(\.name))")
        #expect(events.started(6).last == other)
        p.stopAll()
        #expect(await wait(6, timeout: 2) != nil)
    }

    @Test func unreadableFileFails() async throws {
        let p = player
        var r = request(5, PlaybackSchedule(mode: .once))
        r.url = URL(fileURLWithPath: "/nonexistent.caf")
        p.play(r)
        p.sync()
        #expect(events.all.contains { if case .failed(_, 5, _) = $0.1 { true } else { false } })
    }
}

@Suite("Menu-bar icon")
struct MenuBarLabelTests {
    @Test func accessibilityLabelSaysWhatTheIconShows() {
        #expect(MenuBarLabel.accessibilityLabel(armed: true, playing: false, muted: false) == "NotifyMotion, armed")
        #expect(MenuBarLabel.accessibilityLabel(armed: true, playing: false, muted: true) == "NotifyMotion, armed, muted")
        #expect(MenuBarLabel.accessibilityLabel(armed: false, playing: false, muted: true) == "NotifyMotion, disarmed")
        #expect(MenuBarLabel.accessibilityLabel(armed: true, playing: true, muted: true) == "NotifyMotion, sound playing")
        #expect(MenuBarLabel.symbol(armed: true, playing: false, muted: true) == "shield.lefthalf.filled.slash")
    }
}
