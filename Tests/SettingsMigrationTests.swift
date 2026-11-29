// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import NotifyMotion

private final class SettingsFixtureToken {}

/// A settings file written by every earlier phase (schema 1) loads into the current schema
/// (`AppSettings.currentSchemaVersion`) with its values kept, new fields at their defaults, and the
/// Getting Started guide not shown.
@Suite("Settings migration")
struct SettingsMigrationTests {
    func fixture(_ phase: Int) throws -> Data {
        let url = try #require(Bundle(for: SettingsFixtureToken.self).url(forResource: "settings_phase\(phase)", withExtension: "json"))
        return try Data(contentsOf: url)
    }

    func load(_ phase: Int) throws -> AppSettings { try SettingsStore.decode(fixture(phase)) }

    @Test(arguments: 1...5)
    func everyEarlierPhaseMigratesToTheCurrentSchema(phase: Int) throws {
        let s = try load(phase)
        #expect(s.schemaVersion == AppSettings.currentSchemaVersion)
        #expect(s.onboardingCompleted) // existing users don't get the first-run guide
        // saving and loading again is stable
        let again = try SettingsStore.decode(SettingsStore.encode(s))
        #expect(again == s)
    }

    @Test func phase1KeepsSourceAndWebcamAndIgnoresTheDroppedTransport() throws {
        let s = try load(1)
        #expect(s.source == .webcam)
        #expect(s.webcam.deviceID == "0x3130000046d085c" && s.webcam.powerLineFrequency == .hz60)
        #expect(s.rtsp.url == "rtsp://192.168.1.20:554/Streaming/Channels/101" && !s.rtsp.useSubStreamForDetection)
        #expect(s.detection == AppSettings.DetectionSettings())
        #expect(s.zones.isEmpty && s.filters == FilterSettings().sanitized() && s.sound == SoundSettings().sanitized())
        #expect(s.library == LibrarySettings())
        let out = try #require(String(data: SettingsStore.encode(s), encoding: .utf8))
        #expect(!out.contains("transport")) // the old UDP/TCP field is gone
    }

    @Test func phase2KeepsDetection() throws {
        let s = try load(2)
        #expect(s.detection.fps == 7 && s.detection.showDebugOverlay)
        #expect(s.rtsp.detectStreamURL == "rtsp://192.168.1.20:554/Streaming/Channels/102")
    }

    @Test func phase3KeepsZonesMasksFiltersAndGetsDefaultSounds() throws {
        let s = try load(3)
        #expect(s.zones.map(\.name) == ["Courtyard", "Street"])
        #expect(s.zones[0].threshold == 0.55 && s.zones[0].rule == .feet && s.zones[0].points.count == 4)
        #expect(!s.zones[1].enabled && s.zones[1].rule == .anyOverlap && s.zones[1].threshold == nil)
        #expect(s.zones.allSatisfy { $0.sound == ZoneSound() })
        #expect(s.masks.first?.name == "Tree")
        #expect(s.filters.cooldownSeconds == 45 && s.filters.minScore == 0.55 && s.filters.persistenceFrames == 4)
        #expect(s.filters.minHeight == FilterSettings().minHeight) // missing filter fields keep their defaults
        #expect(s.falsePositives.count == 1 && s.falsePositives[0].snapshotID == nil)
        #expect(s.sound.armed == false)
    }

    @Test func phase4KeepsSounds() throws {
        let s = try load(4)
        let z = try #require(s.zones.first)
        #expect(z.sound.mode == .repeatCount && z.sound.repeatCount == 4 && z.sound.gapSeconds == 2 && z.sound.volume == 0.5)
        #expect(z.sound.soundID == "imported:9D1C2B3A-4E5F-4A6B-8C7D-0E1F2A3B4C5D")
        #expect(s.sound.armed && s.sound.oneAlarmAtATime && s.sound.loopMaxSeconds == 300)
        #expect(s.sound.outputDeviceUID == "AppleUSBAudioEngine:Generic:USB speaker:1234:1")
        #expect(s.sound.imported.first?.name == "Bark")
        #expect(s.library == LibrarySettings())
    }

    @Test func phase5KeepsLibraryAndLearnedBoxes() throws {
        let s = try load(5)
        #expect(s.library.keepDays == 14 && s.library.keepDaysEnabled && !s.library.maxCountEnabled && s.library.maxCount == 500)
        let fp = try #require(s.falsePositives.first)
        #expect(fp.zoneName == "Gate" && fp.snapshotID != nil && fp.snapshotDate != nil)
        #expect(s.zones.first?.sound.mode == .loop)
        #expect(s.filters == FilterSettings().sanitized()) // "filters": {} → all defaults
    }

    // MARK: - One real file per schema version
    // settings_v2/v3/v4.json were written by the app's own encoder at the last commit of each schema
    // (38ebb80 = v1.0, d62543e = v1.1 before zones per source, 80d8c5c = zones per source), from the
    // same settings: IP camera at 192.168.1.20, zones Gate (45 % override) + Street (off), mask Tree,
    // one learned box, cooldown 45 s, armed, keep 14 days, Tapo hub at 192.168.1.30. v1 = settings_phase1…5.

    func fixture(_ name: String) throws -> AppSettings {
        let url = try #require(Bundle(for: SettingsFixtureToken.self).url(forResource: name, withExtension: "json"))
        return try SettingsStore.decode(Data(contentsOf: url))
    }

    func expectCommonValues(_ s: AppSettings) throws {
        #expect(s.schemaVersion == AppSettings.currentSchemaVersion)
        #expect(s.onboardingCompleted)
        #expect(s.rtsp.url == "rtsp://192.168.1.20:554/Streaming/Channels/101" && s.rtsp.rememberLogin)
        #expect(s.rtsp.detectStreamURL == "rtsp://192.168.1.20:554/Streaming/Channels/102")
        #expect(s.webcam.deviceID == "0x3130000046d085c" && s.detection.fps == 7)
        #expect(s.filters.cooldownSeconds == 45)
        #expect(s.sound.armed && s.sound.loopMaxSeconds == 300 && s.library.keepDays == 14)
        #expect(s.tapo.host == "192.168.1.30" && s.tapo.email == "someone@example.com" && s.tapo.enabled)
        #expect(s.falsePositives.count == 1 && s.falsePositives[0].zoneName == "Gate")
        #expect(try SettingsStore.decode(SettingsStore.encode(s)) == s) // stable after one save
    }

    @Test func realV1FileMigrates() throws {
        let s = try load(5)
        #expect(s.schemaVersion == AppSettings.currentSchemaVersion && s.onboardingCompleted)
        #expect(s.filters.sensitivity == .balanced) // "filters": {} = the old defaults → Balanced
        #expect(s.source == .rtsp && s.cameraZones.map(\.name) == s.zones.map(\.name) && s.webcamZones.isEmpty)
    }

    @Test func realV2FileMigrates() throws {
        let s = try fixture("settings_v2")
        try expectCommonValues(s)
        #expect(s.cameraName.isEmpty)
        // v3 step: the old defaults written out in full (Strict) become Balanced, other knobs kept
        #expect(s.filters.sensitivity == .balanced && s.filters.threshold == 0.5 && s.filters.persistenceFrames == 1)
        // v4 step: saved with the IP camera live → the shapes stay the camera's
        #expect(s.source == .rtsp)
        #expect(s.cameraZones.map(\.name) == ["Gate", "Street"] && s.cameraZones[0].threshold == 0.45 && !s.cameraZones[1].enabled)
        #expect(s.cameraMasks.map(\.name) == ["Tree"] && s.webcamZones.isEmpty && s.webcamMasks.isEmpty)
        #expect(s.falsePositives[0].source == .rtsp)
    }

    @Test func realV3FileMigrates() throws {
        let s = try fixture("settings_v3")
        try expectCommonValues(s)
        #expect(s.cameraName == "Shop")
        #expect(s.filters.sensitivity == .balanced)
        // v4 step: saved with the webcam live → its shapes and learned boxes move to the webcam
        #expect(s.source == .webcam)
        #expect(s.webcamZones.map(\.name) == ["Gate", "Street"] && s.webcamZones[0].threshold == 0.45)
        #expect(s.webcamMasks.map(\.name) == ["Tree"] && s.cameraZones.isEmpty && s.cameraMasks.isEmpty)
        #expect(s.falsePositives[0].source == .webcam)
    }

    @Test func realV4FileLoadsUnchanged() throws {
        let s = try fixture("settings_v4")
        try expectCommonValues(s)
        #expect(s.cameraName == "Shop" && s.filters.sensitivity == .balanced)
        #expect(s.source == .webcam)
        #expect(s.webcamZones.map(\.name) == ["Gate", "Street"] && s.webcamMasks.map(\.name) == ["Tree"])
        #expect(s.cameraZones.map(\.name) == ["Desk"] && s.cameraMasks.isEmpty)
        #expect(s.falsePositives[0].source == .rtsp) // already per source: not moved
    }

    @Test func oldDefaultFiltersMoveToBalancedHandTunedOnesStay() throws {
        // a v1.0 file wrote the old defaults (= Strict) out in full, plus one non-preset change
        var old = AppSettings()
        old.filters = FilterSettings.strict
        old.filters.cooldownSeconds = 45
        var json = try #require(try JSONSerialization.jsonObject(with: SettingsStore.encode(old)) as? [String: Any])
        json["schemaVersion"] = 2
        let s = try SettingsStore.decode(JSONSerialization.data(withJSONObject: json))
        #expect(s.filters.sensitivity == .balanced && s.filters.persistenceFrames == 1 && s.filters.threshold == 0.5)
        #expect(s.filters.cooldownSeconds == 45) // only the preset knobs change
        // a hand-tuned v1.0 file (Custom) is left alone
        json["filters"] = ["minScore": 0.55, "persistenceFrames": 4]
        let t = try SettingsStore.decode(JSONSerialization.data(withJSONObject: json))
        #expect(t.filters.sensitivity == nil && t.filters.minScore == 0.55 && t.filters.persistenceFrames == 4)
        // Strict picked in v1.1 stays Strict
        var picked = AppSettings()
        picked.filters = picked.filters.applying(.strict)
        #expect(try SettingsStore.decode(SettingsStore.encode(picked)).filters.sensitivity == .strict)
    }

    @Test func presetsAreDistinctAndSurviveSanitizing() {
        #expect(FilterSettings().sensitivity == .balanced)
        for p in FilterSettings.Sensitivity.allCases {
            let f = FilterSettings().applying(p)
            #expect(f.sensitivity == p && f.sanitized() == f)
        }
    }

    @Test func cameraNameDefaultsEmptyRoundTripsAndIsCleanedUp() throws {
        #expect(try load(5).cameraName.isEmpty) // older files: no name, the title shows the address
        var s = AppSettings()
        s.cameraName = "  Front\nGate  "
        #expect(s.sanitized().cameraName == "Front Gate")
        s.cameraName = String(repeating: "x", count: 100)
        #expect(s.sanitized().cameraName.count == AppSettings.cameraNameMaxLength)
        s.cameraName = "Shop"
        #expect(try SettingsStore.decode(SettingsStore.encode(s)).cameraName == "Shop")
    }

    @Test func aFreshInstallShowsTheGuide() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nm-fresh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SettingsStore(fileURL: dir.appending(path: "settings.json"))
        let s = store.load() // no file
        #expect(!s.onboardingCompleted && s.schemaVersion == AppSettings.currentSchemaVersion)
        #expect(s.source == .rtsp && !s.sound.armed && s.zones.isEmpty)
        try store.save(s)
        #expect(store.load() == s) // a file written at first run still shows the guide until it's done
        var done = s
        done.onboardingCompleted = true
        try store.save(done)
        #expect(store.load().onboardingCompleted)
    }

    @Test func anUnreadableFileIsKeptAsACopy() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nm-bad-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "settings.json")
        try Data("{ not json".utf8).write(to: url)
        let s = SettingsStore(fileURL: url).load()
        #expect(s == AppSettings())
        let copy = dir.appending(path: "settings.unreadable.json")
        #expect(try String(contentsOf: copy, encoding: .utf8) == "{ not json")
    }

    @Test func aFileFromANewerVersionIsKeptAsACopyAndStillLoads() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nm-new-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "settings.json")
        let json = #"{"schemaVersion":9,"onboardingCompleted":true,"futureThing":{"x":1},"detection":{"fps":9}}"#
        try Data(json.utf8).write(to: url)
        let s = SettingsStore(fileURL: url).load()
        #expect(s.detection.fps == 9 && s.onboardingCompleted)
        #expect(s.schemaVersion == AppSettings.currentSchemaVersion)
        let copy = dir.appending(path: "settings.v9.json")
        #expect(try String(contentsOf: copy, encoding: .utf8) == json)
    }

    @Test func credentialsInAnOldFileAreStrippedOnLoad() throws {
        let json = #"{"schemaVersion":1,"rtsp":{"url":"rtsp://admin:secret@192.168.1.20:554/Streaming/Channels/101","detectStreamURL":"rtsp://admin:secret@192.168.1.20/Streaming/Channels/102"}}"#
        let s = try SettingsStore.decode(Data(json.utf8))
        #expect(s.rtsp.url == "rtsp://192.168.1.20:554/Streaming/Channels/101")
        #expect(s.rtsp.detectStreamURL?.contains("secret") == false)
        let out = try #require(String(data: SettingsStore.encode(s), encoding: .utf8))
        #expect(!out.contains("secret") && !out.contains("admin"))
    }

    @Test func onboardingSteps() {
        var s = OnboardingSteps(cameraLive: false, zoneCount: 0, armed: false)
        #expect(s.current == .camera && !s.allDone)
        s.cameraLive = true
        #expect(s.current == .zones)
        s.armed = true // arming before drawing a zone doesn't finish step 3
        #expect(s.current == .zones && !s.isDone(.sounds))
        s.zoneCount = 1
        #expect(s.current == nil && s.allDone)
        s.cameraLive = false // camera drops later: step 1 is open again
        #expect(s.current == .camera)
    }

    @Test func diagnosticsNeverContainAPassword() {
        #expect(Diagnostics.redact("open rtsp://admin:s3cret@10.0.0.2:554/x and rtsp://u:***@h/y")
                == "open rtsp://admin:***@10.0.0.2:554/x and rtsp://u:***@h/y")
        var s = AppSettings()
        // a username no other test logs in with (the URL's login is stripped from settings entirely)
        s.rtsp.url = "rtsp://diaguser:s3cret@10.0.0.2:554/Streaming/Channels/101"
        let report = Diagnostics.report(settings: s, since: 60)
        #expect(report.contains("10.0.0.2") && !report.contains("s3cret") && !report.contains("diaguser"))
        #expect(report.contains("== Log"))
    }
}
