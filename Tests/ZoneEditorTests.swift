// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import CoreVideo
import Foundation
import Testing
@testable import NotifyMotion

@Suite("Polygon editor")
struct PolygonEditorTests {
    let scale = CGSize(width: 1000, height: 500) // video on screen, points

    func click(_ e: inout PolygonEditor, _ x: Double, _ y: Double) {
        let p = CGPoint(x: x, y: y)
        e.mouseDown(p, scale: scale)
        e.mouseUp(p, scale: scale)
    }

    @Test func clickPointsThenFirstPointCloses() {
        var e = PolygonEditor()
        click(&e, 0.1, 0.1)
        click(&e, 0.5, 0.1)
        #expect(!e.canFinish)
        click(&e, 0.5, 0.5)
        click(&e, 0.1, 0.5)
        #expect(e.phase == .drawing && e.points.count == 4)
        click(&e, 0.103, 0.104) // within 8 pt of the first point
        #expect(e.phase == .editing && e.points.count == 4 && e.canFinish)
    }

    @Test func returnClosesOnlyAValidShape() {
        var e = PolygonEditor()
        click(&e, 0.1, 0.1)
        click(&e, 0.5, 0.1)
        let early = e.close()
        #expect(!early)
        click(&e, 0.3, 0.4)
        let closed = e.close()
        #expect(closed && e.phase == .editing)
        var bow = PolygonEditor()
        for (x, y) in [(0.1, 0.1), (0.5, 0.5), (0.5, 0.1), (0.1, 0.5)] { click(&bow, x, y) }
        let bowClosed = bow.close()
        #expect(!bow.canFinish && !bowClosed) // edges cross
    }

    /// A shape the settings would drop on load (flat or tiny) can't be finished.
    @Test func flatOrTinyShapesCantBeFinished() {
        var flat = PolygonEditor()
        for (x, y) in [(0.1, 0.1), (0.2, 0.1), (0.3, 0.1), (0.4, 0.1)] { click(&flat, x, y) }
        #expect(!flat.canFinish && !flat.close())
        // a 16-pt rectangle on a large canvas (the main window) is a big enough drag but a tiny zone
        let big = CGSize(width: 4000, height: 4000)
        var tiny = PolygonEditor()
        tiny.mouseDown(CGPoint(x: 0.5, y: 0.5), scale: big)
        tiny.mouseUp(CGPoint(x: 0.504, y: 0.504), scale: big)
        #expect(tiny.points.count == 4)
        #expect(!tiny.canFinish)
        #expect(!Zone(name: "t", points: tiny.points).isValid)
        var ok = PolygonEditor()
        for (x, y) in [(0.1, 0.1), (0.3, 0.1), (0.3, 0.3)] { click(&ok, x, y) }
        #expect(ok.canFinish && Zone(name: "ok", points: ok.points).isValid)
    }

    @Test func dragOnEmptyCanvasDrawsARectangle() {
        var e = PolygonEditor()
        e.mouseDown(CGPoint(x: 0.2, y: 0.6), scale: scale)
        e.mouseDragged(CGPoint(x: 0.5, y: 0.7))
        e.mouseUp(CGPoint(x: 0.6, y: 0.9), scale: scale)
        #expect(e.phase == .editing)
        #expect(e.points == [CGPoint(x: 0.2, y: 0.6), CGPoint(x: 0.6, y: 0.6), CGPoint(x: 0.6, y: 0.9), CGPoint(x: 0.2, y: 0.9)])
        // a tiny drag is just a click
        var c = PolygonEditor()
        c.mouseDown(CGPoint(x: 0.2, y: 0.6), scale: scale)
        c.mouseUp(CGPoint(x: 0.205, y: 0.605), scale: scale)
        #expect(c.phase == .drawing && c.points == [CGPoint(x: 0.2, y: 0.6)])
    }

    @Test func atMostTwelvePointsAndClampedToThePicture() {
        var e = PolygonEditor()
        for i in 0..<15 { click(&e, 0.05 + 0.06 * Double(i), i % 2 == 0 ? 0.1 : 1.3) }
        #expect(e.points.count == Zone.maxPoints)
        #expect(e.points.allSatisfy { $0.y <= 1 })
    }

    @Test func editingMovesInsertsAndDeletesPoints() {
        var e = PolygonEditor(points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.6, y: 0.2), CGPoint(x: 0.6, y: 0.6), CGPoint(x: 0.2, y: 0.6)])
        #expect(e.phase == .editing)
        e.mouseDown(CGPoint(x: 0.601, y: 0.601), scale: scale) // grab a corner
        e.mouseDragged(CGPoint(x: 0.7, y: 0.8))
        e.mouseUp(CGPoint(x: 0.7, y: 0.8), scale: scale)
        #expect(e.points[2] == CGPoint(x: 0.7, y: 0.8))
        e.mouseDown(CGPoint(x: 0.4, y: 0.201), scale: scale) // on the top edge: insert
        e.mouseUp(CGPoint(x: 0.4, y: 0.201), scale: scale)
        #expect(e.points.count == 5 && e.points[1] == CGPoint(x: 0.4, y: 0.201) && e.selected == 1)
        e.deleteSelected()
        #expect(e.points.count == 4)
        click(&e, 0.2, 0.2)
        e.deleteSelected()
        #expect(e.points.count == 3)
        click(&e, 0.6, 0.2)
        e.deleteSelected()
        #expect(e.points.count == 3) // never below 3 once closed
        click(&e, 0.9, 0.05) // empty area: deselect, nothing added
        #expect(e.selected == nil && e.points.count == 3)
    }
}

/// End to end with the real model: fixture photo → ROI crop → YOLO → engine → second look → events.
@Suite("Frame processor", .serialized)
struct FrameProcessorTests {
    func run(_ image: String, zone: Zone, frames: Int) async throws -> [FrameProcessor.Output] {
        let runner = ModelRunner()
        try await runner.load(from: .main, computeUnits: .cpuAndNeuralEngine)
        let processor = FrameProcessor(runner: runner, config: EngineConfig(filters: FilterSettings(), zone: zone))
        let pb = try toNV12(try loadBGRA(image))
        let t0 = ContinuousClock.now
        var outs: [FrameProcessor.Output] = []
        for i in 0..<frames {
            let frame = Frame(pixelBuffer: pb, receivedAt: t0 + .milliseconds(200 * i))
            outs.append(try await processor.process(frame))
        }
        return outs
    }

    @Test func peopleInTheZoneTriggerOnceAfterTheSecondLook() async throws {
        // people_pigeons: 10 people standing on a square; zone = lower-left part of the picture
        let zone = rectZone("Square", 0, 0.45, 0.55, 0.55)
        let outs = try await run("people_pigeons.jpg", zone: zone, frames: 6)
        let events = outs.flatMap(\.engine.events)
        #expect(events.count == 1)
        #expect(events.first?.zoneID == zone.id)
        #expect(outs.firstIndex { !$0.engine.events.isEmpty } == 0) // the first frame, once the second look passes
        #expect(outs.flatMap(\.engine.secondLooks).contains { $0.passed })
        #expect(outs[1].engine.persons.contains { $0.rejection == nil && $0.note == "cooldown" })
        #expect(outs[0].engine.persons.contains { $0.rejection == .outsideZone })
        // the preview's countdown: the cooldown end travels with every frame until it is over
        let fired = outs[0].engine
        let t0 = events[0].at
        #expect(fired.zoneCooldownUntil == t0 + .seconds(zone.cooldownSeconds))
        #expect(outs[5].engine.zoneCooldownUntil == fired.zoneCooldownUntil)
        #expect(fired.lineCooldownUntil == nil)
    }

    @Test func pigeonPhotoNeverTriggers() async throws {
        let all = rectZone("All", 0, 0, 1, 1)
        let outs = try await run("pigeon_only.jpg", zone: all, frames: 15)
        #expect(outs.flatMap(\.engine.events).isEmpty)
        #expect(outs.allSatisfy { $0.engine.persons.allSatisfy { $0.rejection != nil } })
    }

    @Test func zoneElsewhereDoesNotTrigger() async throws {
        // a zone in the sky above the people: nobody's feet are there
        let sky = rectZone("Sky", 0, 0, 1, 0.12)
        let outs = try await run("people_pigeons.jpg", zone: sky, frames: 8)
        #expect(outs.flatMap(\.engine.events).isEmpty)
    }
}

@Suite("Cooldown countdown")
struct CooldownTextTests {
    @Test func roundsUpAndHidesWhenOver() {
        let now = ContinuousClock.now
        #expect(DetectionController.cooldownSecondsLeft(until: now + .milliseconds(26_200), now: now) == 27)
        #expect(DetectionController.cooldownSecondsLeft(until: now + .milliseconds(300), now: now) == 1)
        #expect(DetectionController.cooldownSecondsLeft(until: now, now: now) == nil)
        #expect(DetectionController.cooldownSecondsLeft(until: now - .seconds(1), now: now) == nil)
    }
}

/// The preview's zone / line editor: new shapes get the default name and sound, edits keep the id.
@MainActor @Suite struct ZoneEditorModelTests {
    func controller() -> DetectionController {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "editor-\(UUID().uuidString)", directoryHint: .isDirectory).appending(path: "settings.json")
        return DetectionController(camera: CameraController(store: SettingsStore(fileURL: file)), runner: ModelRunner())
    }

    let square = [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.5, y: 0.1), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.1, y: 0.5)]

    @Test func newZoneThenEditKeepsTheID() throws {
        let detection = controller()
        let model = ZoneEditorModel()
        model.begin(zone: nil)
        #expect(model.target == .zone(nil) && model.editor.points.isEmpty && !model.isEditingLine)
        #expect(!model.finish(detection) && model.message != nil) // no points yet
        model.editor = PolygonEditor(points: square)
        #expect(model.finish(detection) && !model.isEditing)
        let zone = try #require(detection.zone)
        #expect(zone.name == "Zone" && zone.points == square && zone.sound.soundID == ZoneSound.defaultSoundID)

        model.begin(zone: zone)
        #expect(model.target == .zone(zone.id) && model.editor.points == square)
        let moved = square.map { CGPoint(x: $0.x + 0.1, y: $0.y) }
        model.editor = PolygonEditor(points: moved)
        #expect(model.finish(detection))
        #expect(detection.zone?.id == zone.id && detection.zone?.points == moved)
    }

    @Test func newLineThenCancel() throws {
        let detection = controller()
        let model = ZoneEditorModel()
        model.begin(line: nil)
        #expect(model.isEditingLine)
        model.lineEditor = LineEditor(start: CGPoint(x: 0.1, y: 0.8), end: CGPoint(x: 0.9, y: 0.8))
        #expect(model.finish(detection))
        let line = try #require(detection.line)
        #expect(line.name == "Line" && line.direction == .both && line.sound.soundID == ZoneSound.defaultSoundID)

        model.begin(line: line)
        model.cancel()
        #expect(!model.isEditing && !model.finish(detection))
        #expect(detection.line == line)
    }
}
