// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import NotifyMotion

private final class SettingsFixtureToken {}

/// Older settings files (schema 4 and before) load into the current schema
/// (`AppSettings.currentSchemaVersion`): their first enabled zone becomes the zone, everything else that
/// is gone (second zone, masks, learned boxes, most filters) is dropped, and the file is backed up first.
@Suite("Settings conversion")
struct SettingsMigrationTests {
    func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle(for: SettingsFixtureToken.self).url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }

    /// Shaped like a real schema 4 file: an "any overlap" zone with a confidence override and a size
    /// rule, then a second zone with an imported sound; a mask; default filters.
    static let twoZonesV4 = #"""
        {"schemaVersion":4,"onboardingCompleted":true,
         "filters":{"cooldownSeconds":30,"minScore":0.5,"threshold":0.5,"secondLookScore":0.6,"persistenceFrames":1},
         "masks":[{"id":"00000000-0000-4000-8000-0000000000aa","name":"Ledge","enabled":true,"points":[[0,0],[0.2,0],[0.2,0.2]]}],
         "zones":[
          {"id":"00000000-0000-4000-8000-000000000011","name":"Outside","color":"orange","enabled":true,"rule":"anyOverlap",
           "threshold":0.55,"minHeight":0.05,"points":[[0.1,0.5],[0.6,0.5],[0.6,0.95],[0.1,0.95]],
           "sound":{"soundID":"builtin:triple-beep","mode":"once","ringsHub":true,"volume":0.8}},
          {"id":"00000000-0000-4000-8000-000000000012","name":"Gate","color":"blue","enabled":true,"rule":"feet",
           "threshold":0.45,"points":[[0.6,0.5],[0.9,0.5],[0.9,0.9]],
           "sound":{"soundID":"imported:9D1C2B3A-4E5F-4A6B-8C7D-0E1F2A3B4C5D","mode":"once","ringsHub":false}}]}
        """#

    @Test func theFirstEnabledZoneIsKeptWithItsConfidenceAndSound() throws {
        let s = try SettingsStore.decode(Data(Self.twoZonesV4.utf8))
        #expect(s.schemaVersion == AppSettings.currentSchemaVersion)
        let z = try #require(s.zone)
        #expect(z.id == UUID(uuidString: "00000000-0000-4000-8000-000000000011") && z.name == "Outside" && z.enabled)
        #expect(z.points.count == 4 && z.minScore == 0.55 && z.cooldownSeconds == 30)
        #expect(z.sound.soundID == "builtin:triple-beep" && z.sound.volume == 0.8)
        #expect(s.filters == FilterSettings())
        let out = try #require(String(data: SettingsStore.encode(s), encoding: .utf8))
        for gone in ["anyOverlap", "minHeight", "Gate", "Ledge", "masks", "\"zones\"", "persistenceFrames", "threshold", "ringsHub"] {
            #expect(!out.contains(gone), "\(gone) should be gone")
        }
        #expect(try SettingsStore.decode(SettingsStore.encode(s)) == s) // stable after one save
    }

    @Test func aDisabledFirstZoneLetsTheNextOneIn() throws {
        var json = try #require(try JSONSerialization.jsonObject(with: Data(Self.twoZonesV4.utf8)) as? [String: Any])
        var zones = try #require(json["zones"] as? [[String: Any]])
        zones[0]["enabled"] = false
        zones[1]["cooldownSeconds"] = 12
        json["zones"] = zones
        let s = try SettingsStore.decode(JSONSerialization.data(withJSONObject: json))
        let z = try #require(s.zone)
        #expect(z.name == "Gate" && z.minScore == 0.45 && z.cooldownSeconds == 12 && z.points.count == 3)
        // none enabled → no zone
        zones[1]["enabled"] = false
        json["zones"] = zones
        #expect(try SettingsStore.decode(JSONSerialization.data(withJSONObject: json)).zone == nil)
    }

    /// settings_v4.json was written by the app's own encoder at the last schema 4 commit: IP camera at
    /// 192.168.1.20 with the zone Desk, webcam zones Gate + Street and mask Tree, one learned box,
    /// cooldown 45 s, armed, keep 14 days, Tapo hub at 192.168.1.30 (dropped since the hub was removed).
    @Test func realV4FileConverts() throws {
        let s = try SettingsStore.decode(fixture("settings_v4"))
        #expect(s.schemaVersion == AppSettings.currentSchemaVersion)
        #expect(s.cameraName == "Shop")
        #expect(s.rtsp.url == RTSPURL.defaultMain && s.rtsp.key == nil) // direct camera URLs → SecuritySpy default
        #expect(s.rtsp.legacyRememberLogin) // the Keychain is checked once at launch (RememberedKeyMigrationTests)
        #expect(s.detection.fps == 7)
        let z = try #require(s.zone) // the IP camera's zone; the webcam's are gone
        #expect(z.name == "Desk" && z.minScore == nil && z.cooldownSeconds == 45 && z.sound.volume == 0.8)
        #expect(s.filters.minScore == 0.5 && s.filters.secondLookScore == 0.6)
        #expect(s.sound.armed && s.sound.loopMaxSeconds == 300 && s.library.keepDays == 14)
        let out = try #require(String(data: SettingsStore.encode(s), encoding: .utf8))
        #expect(!out.contains("webcam") && !out.contains("falsePositives") && !out.contains("Tree") && !out.contains("onboarding"))
        #expect(!out.contains("rememberLogin"))
        #expect(!out.contains("tapo") && !out.contains("192.168.1.30") && !out.contains("someone@example.com") && !out.contains("ringsHub"))
        var back = try SettingsStore.decode(SettingsStore.encode(s))
        #expect(!back.rtsp.legacyRememberLogin) // never written back
        back.rtsp.legacyRememberLogin = true
        #expect(back == s)
    }

    @Test func aFileWithoutAVersionIsConvertedToo() throws {
        let s = try SettingsStore.decode(Data(#"{"zones":[{"name":"Old","points":[[0.1,0.1],[0.5,0.1],[0.5,0.5]]}]}"#.utf8))
        #expect(s.zone?.name == "Old" && s.zone?.cooldownSeconds == 30)
    }

    @Test func currentFilesKeepTheirZoneAndIgnoreOldKeys() throws {
        var s = AppSettings()
        var z = Zone(name: "Door", points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.5, y: 0.1), CGPoint(x: 0.5, y: 0.5)])
        z.minScore = 0.7
        z.cooldownSeconds = 15
        s.zone = z
        s.filters.minScore = 0.4
        var json = try #require(try JSONSerialization.jsonObject(with: SettingsStore.encode(s)) as? [String: Any])
        json["zones"] = [] // a stray old key in a schema 5 file means nothing
        let t = try SettingsStore.decode(JSONSerialization.data(withJSONObject: json))
        #expect(t == s.sanitized() && t.zone?.minScore == 0.7 && t.filters.minScore == 0.4)
    }

    @Test func anOldLineAndOneAlarmSettingAreDroppedAndTheZoneKept() throws {
        // the crossing line and "one alarm at a time" were removed on 2026-11-30
        let json = #"{"schemaVersion":5,"zone":{"name":"Gate","points":[[0,0],[1,0],[1,1]]},"line":{"name":"L","start":[0.1,0.5],"end":[0.9,0.5],"direction":"aToB"},"sound":{"armed":true,"oneAlarmAtATime":true}}"#
        let s = try SettingsStore.decode(Data(json.utf8))
        #expect(s.zone?.name == "Gate" && s.sound.armed)
        let out = try #require(String(data: SettingsStore.encode(s), encoding: .utf8))
        #expect(!out.contains("\"line\"") && !out.contains("oneAlarmAtATime"))
    }

    @Test func outOfRangeValuesAreClamped() throws {
        let json = #"{"schemaVersion":5,"filters":{"minScore":0.01,"secondLookScore":2},"zone":{"name":"Z","minScore":5,"cooldownSeconds":-3,"points":[[0.1,0.1],[0.5,0.1],[0.5,0.5]]}}"#
        let s = try SettingsStore.decode(Data(json.utf8))
        #expect(s.filters.minScore == FilterSettings.scoreRange.lowerBound && s.filters.secondLookScore == FilterSettings.scoreRange.upperBound)
        #expect(s.zone?.minScore == FilterSettings.scoreRange.upperBound && s.zone?.cooldownSeconds == 0)
        // a zone that isn't a valid polygon is dropped
        let bad = #"{"schemaVersion":5,"zone":{"name":"Z","points":[[0.1,0.1],[0.2,0.1]]}}"#
        #expect(try SettingsStore.decode(Data(bad.utf8)).zone == nil)
    }

    @Test func anOlderFileIsBackedUpOnceBeforeConversion() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nm-old-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "settings.json")
        try Data(Self.twoZonesV4.utf8).write(to: url)
        let store = SettingsStore(fileURL: url)
        let s = store.load()
        #expect(s.zone?.name == "Outside")
        let copy = dir.appending(path: "settings.v4.json")
        #expect(try String(contentsOf: copy, encoding: .utf8) == Self.twoZonesV4)
        try store.save(s)
        #expect(store.load() == s) // schema 5 now: no second backup, same settings
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["settings.json", "settings.v4.json"])
    }

    @Test func cameraNameDefaultsEmptyRoundTripsAndIsCleanedUp() throws {
        #expect(try SettingsStore.decode(Data(Self.twoZonesV4.utf8)).cameraName.isEmpty) // no name: the title shows the address
        var s = AppSettings()
        s.cameraName = "  Front\nGate  "
        #expect(s.sanitized().cameraName == "Front Gate")
        s.cameraName = String(repeating: "x", count: 100)
        #expect(s.sanitized().cameraName.count == AppSettings.cameraNameMaxLength)
        s.cameraName = "Shop"
        #expect(try SettingsStore.decode(SettingsStore.encode(s)).cameraName == "Shop")
    }

    @Test func aFreshInstallStartsDisarmedWithoutAZone() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nm-fresh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SettingsStore(fileURL: dir.appending(path: "settings.json"))
        let s = store.load() // no file
        #expect(s.schemaVersion == AppSettings.currentSchemaVersion)
        #expect(!s.sound.armed && s.zone == nil)
        try store.save(s)
        #expect(store.load() == s)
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
        #expect(s.detection.fps == 9)
        #expect(s.schemaVersion == AppSettings.currentSchemaVersion)
        let copy = dir.appending(path: "settings.v9.json")
        #expect(try String(contentsOf: copy, encoding: .utf8) == json)
    }

    /// A `user:pass@` login in an old file is dropped on load; an `auth=` token is kept (the URL is saved whole).
    @Test func loginsInAnOldFileAreStrippedOnLoad() throws {
        let json = #"{"schemaVersion":4,"rtsp":{"url":"rtsp://admin:secret@192.168.1.20:8000/stream?cameraNum=0&auth=API_tok","detectStreamURL":"rtsp://admin:secret@192.168.1.20:8000/stream?cameraNum=0&width=640"}}"#
        let s = try SettingsStore.decode(Data(json.utf8))
        #expect(s.rtsp.url == "rtsp://192.168.1.20:8000/stream?cameraNum=0" && s.rtsp.key?.password == "API_tok")
        let out = try #require(String(data: SettingsStore.encode(s), encoding: .utf8))
        #expect(!out.contains("secret") && !out.contains("admin") && !out.contains("detectStreamURL"))
    }
}
