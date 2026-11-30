// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import NotifyMotion

/// Webcam support was removed (2026-11-30): an older file's webcam shapes and learned boxes are dropped,
/// the IP camera's are kept, and the old keys are not written back.
@Suite("Webcam removal")
struct WebcamRemovalTests {
    let square = [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.5, y: 0.1), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.1, y: 0.5)]

    /// A schema-4 style file: the IP camera's shapes at the top level, the webcam's under their own keys.
    func v4JSON(source: String) throws -> [String: Any] {
        var s = AppSettings()
        s.zones = [Zone(name: "Gate", color: .orange, points: square)]
        s.masks = [IgnoreMask(name: "Ledge", points: square)]
        var json = try #require(try JSONSerialization.jsonObject(with: SettingsStore.encode(s)) as? [String: Any])
        let desk = try JSONSerialization.jsonObject(with: JSONEncoder().encode([Zone(name: "Desk", color: .blue, points: square)]))
        json["source"] = source
        json["webcam"] = ["deviceID": "0x3130000046d085c", "powerLineFrequency": "hz60"]
        json["webcamZones"] = desk
        json["webcamMasks"] = []
        return json
    }

    @Test(arguments: ["rtsp", "webcam"])
    func aV4FileKeepsTheCamerasShapesAndDropsTheWebcams(source: String) throws {
        let s = try SettingsStore.decode(JSONSerialization.data(withJSONObject: v4JSON(source: source)))
        #expect(s.zones.map(\.name) == ["Gate"] && s.masks.map(\.name) == ["Ledge"])
        #expect(EngineConfig(s).zones.map(\.name) == ["Gate"])

        let out = try #require(try JSONSerialization.jsonObject(with: SettingsStore.encode(s)) as? [String: Any])
        for key in ["source", "webcam", "webcamZones", "webcamMasks"] { #expect(out[key] == nil, "\(key)") }
    }

    @Test func anOlderFileSavedWithTheWebcamLiveLosesItsShapes() throws {
        var json = try v4JSON(source: "rtsp")
        json["schemaVersion"] = 3
        for key in ["webcamZones", "webcamMasks"] { json.removeValue(forKey: key) }

        let camera = try SettingsStore.decode(JSONSerialization.data(withJSONObject: json))
        #expect(camera.zones.map(\.name) == ["Gate"] && camera.masks.count == 1)

        json["source"] = "webcam" // the top-level shapes were drawn on the webcam's picture
        let webcam = try SettingsStore.decode(JSONSerialization.data(withJSONObject: json))
        #expect(webcam.zones.isEmpty && webcam.masks.isEmpty)
        #expect(webcam.schemaVersion == AppSettings.currentSchemaVersion)
    }
}
