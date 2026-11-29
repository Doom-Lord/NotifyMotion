// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import NotifyMotion

/// v1.1: the IP camera and the webcam each keep their own zones, masks and learned boxes.
@Suite("Zones per source")
struct PerSourceZonesTests {
    let square = [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.5, y: 0.1), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.1, y: 0.5)]

    @Test func eachSourceHasItsOwnShapesAndTheWebcamStartsEmpty() throws {
        var s = AppSettings()
        s.zones = [Zone(name: "Gate", color: .orange, points: square)]
        s.masks = [IgnoreMask(name: "Ledge", points: square)]
        #expect(s.cameraZones.map(\.name) == ["Gate"] && s.cameraMasks.count == 1)

        s.source = .webcam
        #expect(s.zones.isEmpty && s.masks.isEmpty) // never triggers until a zone is drawn on it
        s.zones = [Zone(name: "Desk", color: .blue, points: square)]
        #expect(s.cameraZones.map(\.name) == ["Gate"]) // editing on the webcam leaves the camera alone

        s.source = .rtsp
        #expect(s.zones.map(\.name) == ["Gate"] && s.masks.map(\.name) == ["Ledge"])
        #expect(s.allZones.map(\.name) == ["Gate", "Desk"])
        #expect(s.sourceKind(ofZone: s.webcamZones[0].id) == .webcam && s.sourceKind(ofZone: UUID()) == nil)

        let back = try SettingsStore.decode(SettingsStore.encode(s))
        #expect(back == s)
        // the camera's keep the old keys, so v1.0 can still read them
        let json = try #require(try JSONSerialization.jsonObject(with: SettingsStore.encode(s)) as? [String: Any])
        #expect((json["zones"] as? [Any])?.count == 1 && (json["webcamZones"] as? [Any])?.count == 1)
        #expect(json["cameraZones"] == nil)
    }

    @Test func eachSourceIsSanitizedOnItsOwn() {
        var s = AppSettings()
        s.webcamZones = (1...3).map { Zone(name: "Z\($0)", color: .orange, points: square) }
        s.webcamZones.append(Zone(name: "Bad", color: .orange, points: [square[0]]))
        s.cameraZones = [Zone(name: "A", color: .orange, points: square), Zone(name: "B", color: .orange, points: square)]
        let t = s.sanitized()
        #expect(t.webcamZones.map(\.name) == ["Z1", "Z2"] && t.cameraZones.map(\.name) == ["A", "B"])
    }

    @Test func anOlderFileKeepsItsShapesOnTheSourceItWasSavedWith() throws {
        var old = AppSettings()
        old.cameraZones = [Zone(name: "Gate", color: .orange, points: square)]
        old.cameraMasks = [IgnoreMask(name: "Ledge", points: square)]
        old.falsePositives = [LearnedFalsePositive(rect: CGRect(x: 0.2, y: 0.2, width: 0.1, height: 0.2), added: Date())]
        var json = try #require(try JSONSerialization.jsonObject(with: SettingsStore.encode(old)) as? [String: Any])
        json["schemaVersion"] = 3
        json.removeValue(forKey: "webcamZones")
        json.removeValue(forKey: "webcamMasks")
        var fps = try #require(json["falsePositives"] as? [[String: Any]])
        fps[0].removeValue(forKey: "source")
        json["falsePositives"] = fps

        let camera = try SettingsStore.decode(JSONSerialization.data(withJSONObject: json))
        #expect(camera.cameraZones.map(\.name) == ["Gate"] && camera.webcamZones.isEmpty && camera.cameraMasks.count == 1)
        #expect(camera.falsePositives.first?.source == .rtsp)

        json["source"] = "webcam" // drawn on the webcam's picture
        let webcam = try SettingsStore.decode(JSONSerialization.data(withJSONObject: json))
        #expect(webcam.webcamZones.map(\.name) == ["Gate"] && webcam.cameraZones.isEmpty)
        #expect(webcam.webcamMasks.count == 1 && webcam.cameraMasks.isEmpty)
        #expect(webcam.falsePositives.first?.source == .webcam)
        #expect(webcam.zones.map(\.name) == ["Gate"])
    }

    @Test func theEngineGetsOnlyTheLiveSourcesShapesAndBoxes() {
        var s = AppSettings()
        s.cameraZones = [Zone(name: "Gate", color: .orange, points: square)]
        s.webcamZones = [Zone(name: "Desk", color: .blue, points: square)]
        s.webcamMasks = [IgnoreMask(name: "Lamp", points: square)]
        let camBox = CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1)
        let webBox = CGRect(x: 0.6, y: 0.6, width: 0.1, height: 0.1)
        s.falsePositives = [LearnedFalsePositive(rect: camBox, added: Date()),
                            LearnedFalsePositive(rect: webBox, added: Date(), source: .webcam)]
        let cam = EngineConfig(s)
        #expect(cam.zones.map(\.name) == ["Gate"] && cam.masks.isEmpty && cam.falsePositives == [camBox])
        s.source = .webcam
        let web = EngineConfig(s)
        #expect(web.zones.map(\.name) == ["Desk"] && web.masks.count == 1 && web.falsePositives == [webBox])
    }
}
