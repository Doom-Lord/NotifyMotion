// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation
import Testing
@testable import NotifyMotion

/// A horizontal line across the middle, drawn left to right: A above (y < 0.5), B below.
func midLine(_ direction: CrossingLine.Direction = .both, cooldown: Double = 10) -> CrossingLine {
    var l = CrossingLine(name: "Gate", start: CGPoint(x: 0.2, y: 0.5), end: CGPoint(x: 0.8, y: 0.5), direction: direction)
    l.cooldownSeconds = cooldown
    return l
}

/// A person (0.07 × 0.3) whose feet point is at (fx, fy).
func feet(_ fx: Double, _ fy: Double, _ score: Float = 0.9) -> Detection { person(fx - 0.035, fy - 0.3, 0.07, 0.3, score) }

/// Walks one person from feet y `from` to `to` in `steps` frames at x `fx`.
func walk(_ r: inout Runner, x fx: Double = 0.5, from: Double, to: Double, steps: Int = 6) {
    for k in 0...steps { r.frame([feet(fx, from + (to - from) * Double(k) / Double(steps))]) }
}

@Suite("Line geometry")
struct LineGeometryTests {
    let line = midLine()

    @Test func sides() {
        #expect(line.side(of: CGPoint(x: 0.5, y: 0.4)) == .a)
        #expect(line.side(of: CGPoint(x: 0.5, y: 0.6)) == .b)
        #expect(line.side(of: CGPoint(x: 0.5, y: 0.5)) == nil)
        // reversed line: sides swap
        let rev = CrossingLine(start: line.end, end: line.start)
        #expect(rev.side(of: CGPoint(x: 0.5, y: 0.4)) == .b)
    }

    @Test func crossingAndDirection() {
        #expect(line.crossing(from: CGPoint(x: 0.5, y: 0.45), to: CGPoint(x: 0.5, y: 0.55)) == .aToB)
        #expect(line.crossing(from: CGPoint(x: 0.5, y: 0.55), to: CGPoint(x: 0.5, y: 0.45)) == .bToA)
        // diagonal move across the segment
        #expect(line.crossing(from: CGPoint(x: 0.3, y: 0.4), to: CGPoint(x: 0.6, y: 0.6)) == .aToB)
        // same side: nothing
        #expect(line.crossing(from: CGPoint(x: 0.5, y: 0.4), to: CGPoint(x: 0.5, y: 0.45)) == nil)
    }

    @Test func endpointsAndTouching() {
        // past the ends of the segment: the infinite line is crossed, the segment isn't
        #expect(line.crossing(from: CGPoint(x: 0.1, y: 0.4), to: CGPoint(x: 0.1, y: 0.6)) == nil)
        #expect(line.crossing(from: CGPoint(x: 0.9, y: 0.4), to: CGPoint(x: 0.85, y: 0.6)) == nil)
        // exactly through an endpoint counts
        #expect(line.crossing(from: CGPoint(x: 0.2, y: 0.4), to: CGPoint(x: 0.2, y: 0.6)) == .aToB)
        #expect(line.crossing(from: CGPoint(x: 0.8, y: 0.6), to: CGPoint(x: 0.8, y: 0.4)) == .bToA)
        // ending on the line, or starting on it, is not a crossing (no side)
        #expect(line.crossing(from: CGPoint(x: 0.5, y: 0.4), to: CGPoint(x: 0.5, y: 0.5)) == nil)
        #expect(line.crossing(from: CGPoint(x: 0.5, y: 0.5), to: CGPoint(x: 0.5, y: 0.6)) == nil)
        // moving along the line
        #expect(line.crossing(from: CGPoint(x: 0.3, y: 0.5), to: CGPoint(x: 0.6, y: 0.5)) == nil)
    }

    @Test func validitySanitizeAndDecoding() throws {
        #expect(!CrossingLine(start: CGPoint(x: 0.5, y: 0.5), end: CGPoint(x: 0.505, y: 0.5)).isValid)
        var l = CrossingLine(start: CGPoint(x: -0.2, y: 0.5), end: CGPoint(x: 1.4, y: 0.5))
        l.cooldownSeconds = 9999
        l.minScore = 2
        let s = l.sanitized()
        #expect(s.start == CGPoint(x: 0, y: 0.5) && s.end == CGPoint(x: 1, y: 0.5))
        #expect(s.cooldownSeconds == CrossingLine.cooldownRange.upperBound)
        #expect(s.minScore == FilterSettings.scoreRange.upperBound)
        // tolerant: a bad direction takes the default
        let json = #"{"name":"L","start":[0.1,0.5],"end":[0.9,0.5],"direction":"sideways","cooldownSeconds":"x"}"#
        let d = try JSONDecoder().decode(CrossingLine.self, from: Data(json.utf8))
        #expect(d.direction == .both && d.cooldownSeconds == 10 && d.isValid)
    }

    @Test func marksPointFromAToB() {
        // view space, y down: B is below a left-to-right line
        let m = LineMarks(CGPoint(x: 0, y: 100), CGPoint(x: 200, y: 100), direction: .aToB, length: 40)
        #expect(m.arrows.count == 1)
        #expect(m.arrows[0].tail.y < 100 && m.arrows[0].head.y > 100)
        #expect(m.aLabel.y < 100 && m.bLabel.y > 100)
        #expect(LineMarks(CGPoint(x: 0, y: 100), CGPoint(x: 200, y: 100), direction: .both, length: 40).arrows.count == 2)
        let ba = LineMarks(CGPoint(x: 0, y: 100), CGPoint(x: 200, y: 100), direction: .bToA, length: 40)
        #expect(ba.arrows[0].head.y < 100)
    }
}

@Suite("Line tracker")
struct LineTrackerTests {
    @Test func matchesByIoUThenDistance() {
        let t0 = ContinuousClock.now
        let tracks = [LineState.Track(id: 1, rect: feet(0.3, 0.5).rect, lastSeen: t0),
                      LineState.Track(id: 2, rect: feet(0.7, 0.5).rect, lastSeen: t0)]
        // slight move → IoU; a bigger jump of the second → nearest feet within 10 % width
        let m = LineState.match([feet(0.71, 0.5), feet(0.305, 0.51)], tracks, aspect: 9.0 / 16)
        #expect(m == [1, 0])
        let far = LineState.match([feet(0.3 + 0.08, 0.5)], [tracks[0]], aspect: 9.0 / 16)
        #expect(far == [0]) // IoU < 0.3 but feet 0.08 apart
        #expect(LineState.match([feet(0.3 + 0.15, 0.5)], [tracks[0]], aspect: 9.0 / 16) == [nil])
    }
}

@Suite("Line crossing engine")
struct LineEngineTests {
    @Test func crossingFiresOnceWithDirection() {
        var r = Runner(EngineConfig(line: midLine()))
        walk(&r, from: 0.4, to: 0.6)
        #expect(r.events.count == 1)
        #expect(r.events[0].crossing == .aToB && r.events[0].zoneName == "Gate" && r.events[0].isLine)
        #expect(r.secondLookCalls == 1)
    }

    @Test func directionFilter() {
        var ab = Runner(EngineConfig(line: midLine(.aToB)))
        walk(&ab, from: 0.6, to: 0.4) // B → A: ignored
        #expect(ab.events.isEmpty && ab.secondLookCalls == 0)
        walk(&ab, from: 0.4, to: 0.6)
        #expect(ab.events.map(\.crossing) == [.aToB])

        var ba = Runner(EngineConfig(line: midLine(.bToA)))
        walk(&ba, from: 0.4, to: 0.6)
        #expect(ba.events.isEmpty)
        walk(&ba, from: 0.6, to: 0.4)
        #expect(ba.events.map(\.crossing) == [.bToA])
    }

    @Test func outsideTheSegmentDoesNotFire() {
        var r = Runner(EngineConfig(line: midLine()))
        walk(&r, x: 0.9, from: 0.4, to: 0.6)
        #expect(r.events.isEmpty)
        #expect(r.outputs.last?.persons.first?.rejection == .outsideLine)
    }

    @Test func standingOnTheLineThenStepping() {
        var r = Runner(EngineConfig(line: midLine()))
        r.frame([feet(0.5, 0.45)])
        r.frames(3, [feet(0.5, 0.5)]) // exactly on the line: no side, the anchor stays above
        #expect(r.events.isEmpty)
        r.frame([feet(0.5, 0.55)])
        #expect(r.events.map(\.crossing) == [.aToB])
    }

    @Test func jitterOnTheLineFiresOnce() {
        var r = Runner(EngineConfig(line: midLine()))
        for k in 0..<30 { r.frame([feet(0.5, k % 2 == 0 ? 0.49 : 0.51)]) } // 6 s of jitter
        #expect(r.events.count == 1) // the reverse jitter is in the 10 s cooldown, A→B is used up
        #expect(r.secondLookCalls == 1)
    }

    @Test func oneEventPerTrackPerDirection() {
        var r = Runner(EngineConfig(line: midLine(cooldown: 0)))
        walk(&r, from: 0.4, to: 0.6)
        walk(&r, from: 0.6, to: 0.4)
        walk(&r, from: 0.4, to: 0.6) // same person, same direction again
        #expect(r.events.map(\.crossing) == [.aToB, .bToA])
    }

    @Test func cooldownBlocksOthersThenEnds() {
        var r = Runner(EngineConfig(line: midLine(cooldown: 10)))
        walk(&r, x: 0.3, from: 0.4, to: 0.6)
        #expect(r.events.count == 1)
        r.frames(5, []) // 1 s later, someone else crosses inside the cooldown
        walk(&r, x: 0.6, from: 0.4, to: 0.6)
        #expect(r.events.count == 1)
        #expect(r.outputs.contains { $0.persons.contains { $0.note?.contains("line cooldown") == true } })
        r.frame([], dt: .seconds(10))
        walk(&r, x: 0.4, from: 0.6, to: 0.4)
        #expect(r.events.count == 2)
    }

    @Test func trackLossForgetsTheAnchor() {
        var lost = Runner(EngineConfig(line: midLine()))
        lost.frame([feet(0.5, 0.45)])
        lost.frame([], dt: .seconds(2)) // unseen for 2 s → forgotten
        lost.frame([feet(0.5, 0.55)])
        #expect(lost.events.isEmpty)

        var kept = Runner(EngineConfig(line: midLine()))
        kept.frame([feet(0.5, 0.45)])
        kept.frame([], dt: .seconds(1)) // a 1.2 s gap keeps the track
        kept.frame([feet(0.5, 0.55)])
        #expect(kept.events.map(\.crossing) == [.aToB])
    }

    @Test func secondLookFailDoesNotFire() {
        var r = Runner(EngineConfig(line: midLine()))
        r.secondLook = { _ in SecondLook.Verdict(passed: false, personScore: 0.3, otherScore: 0.7) }
        walk(&r, from: 0.4, to: 0.6)
        #expect(r.events.isEmpty && r.secondLookCalls == 1)
        // hovering back and forth right after: not re-checked for 3 s
        r.frame([feet(0.5, 0.45)])
        r.frame([feet(0.5, 0.55)])
        #expect(r.secondLookCalls == 1)
        // later the same track crossing again is checked (and passes this time)
        r.secondLook = { _ in SecondLook.Verdict(passed: true, personScore: 0.9, otherScore: 0) }
        r.frames(15, [feet(0.5, 0.55)])
        walk(&r, from: 0.55, to: 0.45, steps: 2)
        #expect(r.events.map(\.crossing) == [.bToA])
    }

    @Test func lineMinScoreOverride() {
        var line = midLine()
        line.minScore = 0.8
        var r = Runner(EngineConfig(line: line))
        for k in 0...6 { r.frame([feet(0.5, 0.4 + 0.2 * Double(k) / 6, 0.7)]) }
        #expect(r.events.isEmpty)
    }

    @Test func zoneAndLineShareOneSecondLook() {
        // the zone covers the line's crossing point: the same box is checked once, both fire
        var r = Runner(EngineConfig(zone: rectZone("Zone", 0, 0.52, 1, 0.48), line: midLine()))
        walk(&r, from: 0.4, to: 0.6, steps: 2)
        #expect(Set(r.events.map(\.zoneName)) == ["Zone", "Gate"])
        #expect(r.secondLookCalls == 1)
    }

    @Test func offOrInvalidLineIsIgnored() {
        var off = midLine()
        off.enabled = false
        #expect(EngineConfig(line: off).line == nil)
        #expect(EngineConfig(line: CrossingLine(start: .zero, end: CGPoint(x: 0.001, y: 0))).line == nil)
    }

    @Test func settingsRoundTripKeepsTheLine() throws {
        var s = AppSettings()
        var l = midLine(.bToA)
        l.sound.volume = 0.4
        s.line = l
        let back = try SettingsStore.decode(SettingsStore.encode(s))
        #expect(back.line == l.sanitized())
        #expect(back.schemaVersion == 5)
        // a line too short to use is dropped on load
        s.line = CrossingLine(start: CGPoint(x: 0.5, y: 0.5), end: CGPoint(x: 0.5, y: 0.505))
        #expect(try SettingsStore.decode(SettingsStore.encode(s)).line == nil)
    }
}

@Suite("Line editor")
struct LineEditorTests {
    let scale = CGSize(width: 1000, height: 500)

    @Test func twoClicksDrawTheLine() {
        var e = LineEditor()
        e.mouseDown(CGPoint(x: 0.2, y: 0.5), scale: scale)
        e.mouseUp(CGPoint(x: 0.2, y: 0.5), scale: scale)
        #expect(e.phase == .drawing && !e.canFinish)
        e.mouseDragged(CGPoint(x: 0.5, y: 0.5))
        #expect(e.hover == CGPoint(x: 0.5, y: 0.5))
        e.mouseDown(CGPoint(x: 0.8, y: 0.6), scale: scale)
        e.mouseUp(CGPoint(x: 0.8, y: 0.6), scale: scale)
        #expect(e.phase == .editing && e.canFinish)
        #expect(e.start == CGPoint(x: 0.2, y: 0.5) && e.end == CGPoint(x: 0.8, y: 0.6) && e.hover == nil)
    }

    @Test func pressAndDragDrawsInOneGo() {
        var e = LineEditor()
        e.mouseDown(CGPoint(x: 0.1, y: 0.1), scale: scale)
        e.mouseDragged(CGPoint(x: 0.4, y: 0.3))
        e.mouseUp(CGPoint(x: 0.4, y: 0.3), scale: scale)
        #expect(e.phase == .editing && e.end == CGPoint(x: 0.4, y: 0.3))
        // a tiny drag is a click: only P1
        var c = LineEditor()
        c.mouseDown(CGPoint(x: 0.1, y: 0.1), scale: scale)
        c.mouseUp(CGPoint(x: 0.105, y: 0.1), scale: scale)
        #expect(c.phase == .drawing && c.end == nil)
    }

    @Test func dragAnEndpointAndUndo() {
        var e = LineEditor(start: CGPoint(x: 0.2, y: 0.5), end: CGPoint(x: 0.8, y: 0.5))
        e.mouseDown(CGPoint(x: 0.803, y: 0.505), scale: scale) // within 8 pt of P2
        e.mouseDragged(CGPoint(x: 0.9, y: 0.7))
        e.mouseUp(CGPoint(x: 0.9, y: 0.7), scale: scale)
        #expect(e.end == CGPoint(x: 0.9, y: 0.7) && e.start == CGPoint(x: 0.2, y: 0.5))
        // a click away from both ends changes nothing
        e.mouseDown(CGPoint(x: 0.5, y: 0.1), scale: scale)
        e.mouseUp(CGPoint(x: 0.5, y: 0.1), scale: scale)
        #expect(e.end == CGPoint(x: 0.9, y: 0.7))
        e.undo()
        #expect(e.phase == .drawing && e.start != nil)
        e.undo()
        #expect(e.start == nil)
    }

    @Test func tooShortCantFinish() {
        let e = LineEditor(start: CGPoint(x: 0.5, y: 0.5), end: CGPoint(x: 0.505, y: 0.5))
        #expect(!e.canFinish)
    }
}

@Suite("Line on the Detection page")
struct LinePageTests {
    @Test func pageHoldsTheLineWithoutItsEndsAndMerges() {
        var s = AppSettings()
        let live = midLine()
        s.line = live
        var page = DetectionPage(s)
        #expect(page.line?.start == .zero && page.line?.name == "Gate")
        page.line?.direction = .aToB
        page.line?.cooldownSeconds = 20
        var moved = live
        moved.end = CGPoint(x: 0.9, y: 0.6) // dragged on the main window before Save
        let saved = page.mergedLine(into: moved)
        #expect(saved?.direction == .aToB && saved?.cooldownSeconds == 20 && saved?.end == moved.end)
        page.line?.sound.volume = 0.1
        #expect(page.mergedLine(into: live)?.sound == live.sound) // the sound is on the Alarm page
        // deleted meanwhile: saving never brings it back
        #expect(page.mergedLine(into: nil) == nil)
        s.line = nil
        #expect(page.reconciled(with: DetectionPage(s)).line == nil)
    }

    @Test func aLineReplacedElsewhereOrNotOnThePageStaysAsItIsLive() {
        var s = AppSettings()
        s.line = midLine()
        var page = DetectionPage(s)
        page.line?.direction = .bToA
        let replaced = midLine(.aToB, cooldown: 30) // drawn anew on the main window: a new id
        #expect(page.mergedLine(into: replaced) == replaced)
        s.line = nil
        #expect(DetectionPage(s).mergedLine(into: replaced) == replaced) // the page had no line
    }
}
