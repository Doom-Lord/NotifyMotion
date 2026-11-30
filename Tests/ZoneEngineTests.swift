// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation
import Testing
@testable import NotifyMotion

// MARK: - Helpers

func person(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ score: Float = 0.9) -> Detection {
    Detection(classID: DetectionClass.person, score: score, rect: CGRect(x: x, y: y, width: w, height: h))
}

func bird(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ score: Float = 0.8) -> Detection {
    Detection(classID: DetectionClass.bird, score: score, rect: CGRect(x: x, y: y, width: w, height: h))
}

func result(_ d: [Detection], at t: ContinuousClock.Instant, width: Int = 1920, height: Int = 1080) -> DetectionResult {
    DetectionResult(detections: d, frameWidth: width, frameHeight: height, frameReceivedAt: t, finishedAt: t, timings: DetectTimings())
}

func rectZone(_ name: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Zone {
    Zone(name: name, points: [CGPoint(x: x, y: y), CGPoint(x: x + w, y: y), CGPoint(x: x + w, y: y + h), CGPoint(x: x, y: y + h)])
}

/// The left half of the frame.
let leftZone = rectZone("Zone", 0, 0, 0.5, 1)

/// A standing person whose feet are at (x + 0.035, y + 0.3).
func standing(_ x: Double, _ y: Double = 0.3, _ score: Float = 0.9) -> Detection { person(x, y, 0.07, 0.3, score) }

/// Runs frames 200 ms apart (5 fps), doing second looks with `secondLook` (default: pass).
struct Runner {
    var engine: DetectionEngine
    var t: ContinuousClock.Instant = .now
    var events: [TriggerEvent] = []
    var outputs: [EngineOutput] = []
    var secondLookCalls = 0
    var secondLook: (VerificationRequest) -> SecondLook.Verdict = { _ in SecondLook.Verdict(passed: true, personScore: 0.9, otherScore: 0) }

    init(_ config: EngineConfig) { engine = DetectionEngine(config: config) }

    @discardableResult
    mutating func frame(_ d: [Detection], dt: Duration = .milliseconds(200)) -> EngineOutput {
        t = t + dt
        var out = engine.update(result(d, at: t), at: t)
        let verdicts = engine.secondLookRequests.map { r in secondLookCalls += 1; return secondLook(r) }
        out.secondLooks = verdicts
        out.events = engine.resolve(verdicts, at: t)
        events += out.events
        outputs.append(out)
        return out
    }

    mutating func frames(_ n: Int, _ d: [Detection], dt: Duration = .milliseconds(200)) {
        for _ in 0..<n { frame(d, dt: dt) }
    }
}

// MARK: - Geometry

@Suite("Geometry")
struct GeometryTests {
    let square = [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.6, y: 0.2), CGPoint(x: 0.6, y: 0.6), CGPoint(x: 0.2, y: 0.6)]
    let lShape = [CGPoint(x: 0, y: 0), CGPoint(x: 0.4, y: 0), CGPoint(x: 0.4, y: 0.2), CGPoint(x: 0.2, y: 0.2),
                  CGPoint(x: 0.2, y: 0.6), CGPoint(x: 0, y: 0.6)]

    @Test func pointInPolygon() {
        #expect(Geometry.contains(CGPoint(x: 0.4, y: 0.4), polygon: square))
        #expect(!Geometry.contains(CGPoint(x: 0.7, y: 0.4), polygon: square))
        #expect(Geometry.contains(CGPoint(x: 0.1, y: 0.5), polygon: lShape))
        #expect(!Geometry.contains(CGPoint(x: 0.3, y: 0.4), polygon: lShape)) // in the notch
        #expect(!Geometry.contains(CGPoint(x: 0.1, y: 0.1), polygon: Array(lShape.prefix(2)))) // < 3 points
    }

    @Test func areaBoundsAndSimplicity() {
        #expect(abs(Geometry.area(square) - 0.16) < 1e-9)
        #expect(Geometry.boundingRect(lShape) == CGRect(x: 0, y: 0, width: 0.4, height: 0.6))
        #expect(Geometry.isSimple(square))
        let bowTie = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)]
        #expect(!Geometry.isSimple(bowTie))
    }

    @Test func iou() {
        let a = CGRect(x: 0, y: 0, width: 1, height: 1)
        #expect(Geometry.iou(a, a) == 1)
        #expect(abs(Geometry.iou(a, CGRect(x: 0.5, y: 0, width: 1, height: 1)) - 1.0 / 3) < 1e-9)
        #expect(Geometry.iou(a, CGRect(x: 2, y: 2, width: 1, height: 1)) == 0)
    }

    @Test func theZoneCountsTheFeetPoint() {
        let z = rectZone("Z", 0.2, 0.5, 0.4, 0.4) // y 0.5…0.9
        #expect(z.contains(person(0.3, 0.3, 0.1, 0.3)))   // feet at y 0.6
        #expect(!z.contains(person(0.3, 0.1, 0.1, 0.3)))  // body overlaps, feet at 0.4: outside
        #expect(!z.contains(person(0.7, 0.3, 0.1, 0.3)))  // beside it
    }

    @Test func theLegsRuleCountsTheLowerPartOfTheBox() {
        var z = rectZone("Z", 0.2, 0.5, 0.4, 0.4) // y 0.5…0.9
        z.rule = .legs
        #expect(z.contains(person(0.3, 0.3, 0.1, 0.3)))   // feet inside
        let besideFeet = person(0.12, 0.3, 0.1, 0.3)       // x 0.12…0.22: feet at x 0.17 outside, legs reach in
        #expect(z.contains(besideFeet))
        z.rule = .feet
        #expect(!z.contains(besideFeet))
        z.rule = .legs
        #expect(!z.contains(person(0.3, 0.1, 0.1, 0.3)))  // legs y 0.28…0.4: above the zone
        #expect(!z.contains(person(0.7, 0.3, 0.1, 0.3)))  // beside it
        let below = person(0.3, 0.7, 0.1, 0.3)             // y 0.7…1.0: legs 0.88…1.0, upper body in the zone
        #expect(!z.contains(person(0.3, 0.75, 0.1, 0.25))) // legs 0.9…1.0: below the zone
        #expect(z.contains(below))
        z.rule = .anyOverlap
        #expect(z.contains(person(0.3, 0.75, 0.1, 0.25)))
    }

    @Test func theAnyOverlapRuleCountsAnyPartOfTheBox() {
        var z = rectZone("Z", 0.2, 0.5, 0.4, 0.4)
        z.rule = .anyOverlap
        #expect(z.contains(person(0.3, 0.3, 0.1, 0.3)))
        #expect(z.contains(person(0.3, 0.1, 0.1, 0.45)))  // only the feet end reaches y 0.55
        #expect(z.contains(person(0.1, 0.0, 0.8, 1.0)))   // box around the whole zone
        #expect(!z.contains(person(0.3, 0.1, 0.1, 0.3)))  // ends at 0.4, above
        // a triangle: the box overlaps its bounding box but not the triangle itself
        let tri = Zone(name: "T", points: [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.9, y: 0.9), CGPoint(x: 0.5, y: 0.9)])
        var t = tri; t.rule = .anyOverlap
        #expect(!t.contains(person(0.75, 0.5, 0.1, 0.1)))
        #expect(t.contains(person(0.55, 0.75, 0.1, 0.1)))
    }

}

// MARK: - The chain

@Suite("Zone engine")
struct ZoneEngineTests {
    func config(_ zone: Zone = leftZone, _ change: (inout FilterSettings) -> Void = { _ in }) -> EngineConfig {
        var f = FilterSettings()
        change(&f)
        return EngineConfig(filters: f, zone: zone)
    }

    @Test func firesOnTheFirstFrameAfterTheSecondLook() {
        var r = Runner(config())
        r.frame([standing(0.6)]) // right half: outside
        #expect(r.events.isEmpty && r.secondLookCalls == 0)
        #expect(r.outputs[0].persons.first?.rejection == .outsideZone)
        r.frame([standing(0.1)])
        #expect(r.events.count == 1 && r.secondLookCalls == 1)
        let e = r.events[0]
        #expect(e.zoneID == leftZone.id && e.zoneName == "Zone" && e.score == 0.9 && e.secondLookScore == 0.9)
        #expect(r.outputs[1].persons.first?.rejection == nil)
    }

    @Test func theZoneRuleDecidesWhoCounts() {
        // the left half's edge at x 0.5; box from x 0.48 to 0.55, feet at x 0.515 (right half)
        let straddling = standing(0.48)
        var feet = Runner(config())
        feet.frames(3, [straddling])
        #expect(feet.events.isEmpty && feet.outputs[0].persons[0].rejection == .outsideZone)
        var z = leftZone
        z.rule = .anyOverlap
        var any = Runner(config(z))
        any.frame([straddling])
        #expect(any.events.count == 1 && any.outputs[0].persons[0].rejection == nil)
    }

    @Test func scoreBelowTheThresholdNeverCounts() {
        var r = Runner(config())
        r.frames(10, [standing(0.1, 0.3, 0.45)])
        #expect(r.events.isEmpty && r.secondLookCalls == 0)
        #expect(r.outputs.last?.persons.first?.rejection == .lowScore)
        // the zone's own confidence wins over the global one
        var z = leftZone
        z.minScore = 0.4
        var s = Runner(config(z))
        s.frame([standing(0.1, 0.3, 0.45)])
        #expect(s.events.count == 1)
        z.minScore = 0.95
        var t = Runner(config(z))
        t.frames(5, [standing(0.1)])
        #expect(t.events.isEmpty && t.outputs[0].persons[0].rejection == .lowScore)
        // outside the zone the global threshold decides grey "low score" vs "outside"
        let outside = t.engine.update(result([standing(0.6, 0.3, 0.3)], at: t.t), at: t.t)
        #expect(outside.persons[0].rejection == .lowScore)
    }

    @Test func onlyTheBestPersonGetsASecondLook() {
        var r = Runner(config())
        var asked: [CGRect] = []
        r.secondLook = { asked.append($0.rect); return SecondLook.Verdict(passed: true, personScore: 0.8, otherScore: 0) }
        r.frame([standing(0.05, 0.3, 0.7), standing(0.25, 0.3, 0.85)])
        #expect(asked == [standing(0.25).rect] && r.events.count == 1 && r.events[0].score == 0.85)
    }

    @Test func cooldownHoldsWhileOccupiedThenExpires() {
        var z = leftZone
        z.cooldownSeconds = 10
        var r = Runner(config(z))
        r.frame([standing(0.1)])
        r.frames(20, [standing(0.1)]) // 4 s, still inside
        #expect(r.events.count == 1 && r.secondLookCalls == 1)
        #expect(r.outputs.last?.persons.first?.note == "cooldown" && r.outputs.last?.persons.first?.rejection == nil)
        r.frames(31, [standing(0.1)]) // past 10 s
        #expect(r.events.count == 2)
    }

    @Test func rearmsOnceTheZoneHasBeenEmptyForFiveSeconds() {
        var r = Runner(config()) // cooldown 30 s, re-arm 5 s (the default)
        r.frame([standing(0.1)])
        r.frames(20, []) // 4 s
        r.frame([standing(0.1)])
        #expect(r.events.count == 1) // only 4 s empty
        r.frames(26, []) // 5.2 s
        r.frame([standing(0.1)])
        #expect(r.events.count == 2)
    }

    @Test func rearmTimeIsTheZonesOwnAndOffKeepsTheWholeCooldown() {
        var z = leftZone
        z.rearmAfterSeconds = 2
        var r = Runner(config(z))
        r.frame([standing(0.1)])
        r.frames(11, []) // 2.2 s
        #expect(r.engine.zoneState.isArmed)   // ended early (the title-bar badge goes with it)
        r.frame([standing(0.1)])
        #expect(r.events.count == 2)

        z.rearmAfterSeconds = 0 // off
        z.cooldownSeconds = 10
        var off = Runner(config(z))
        off.frame([standing(0.1)])
        off.frames(40, []) // 8 s empty
        off.frame([standing(0.1)])
        #expect(off.events.count == 1)
        off.frames(10, []) // past 10 s
        off.frame([standing(0.1)])
        #expect(off.events.count == 2)
    }

    @Test func aFailedSecondLookIsRetriedAfterThreeSeconds() {
        var r = Runner(config())
        r.secondLook = { _ in SecondLook.Verdict(passed: false, personScore: 0.4, otherScore: 0.7) }
        r.frame([standing(0.1)])
        r.frames(10, [standing(0.1)]) // 2 s
        #expect(r.secondLookCalls == 1 && r.events.isEmpty)
        let p = r.outputs.last?.persons.first
        #expect(p?.rejection == .secondLookFailed && p?.note == "re-check 0.40")
        r.frames(5, [standing(0.1)]) // 3 s after the first
        #expect(r.secondLookCalls == 2)
        // leaving the zone clears the wait: the next person is checked at once
        r.secondLook = { _ in SecondLook.Verdict(passed: true, personScore: 0.9, otherScore: 0) }
        r.frame([])
        r.frame([standing(0.1)])
        #expect(r.secondLookCalls == 3 && r.events.count == 1)
    }

    @Test func noZoneOrADisabledOneNeverFires() {
        var none = Runner(EngineConfig())
        none.frames(5, [standing(0.1)])
        #expect(none.events.isEmpty && none.outputs[0].persons[0].rejection == .outsideZone)
        var off = leftZone
        off.enabled = false
        #expect(EngineConfig(filters: FilterSettings(), zone: off).zone == nil)
        #expect(EngineConfig(filters: FilterSettings(), zone: Zone(points: [])).zone == nil)
        #expect(EngineConfig(filters: FilterSettings(), zone: leftZone).zone == leftZone)
    }

    @Test func aNewZoneStartsFresh() {
        var r = Runner(config())
        r.frame([standing(0.1)])
        #expect(r.events.count == 1)
        r.engine.setConfig(config(rectZone("Other", 0, 0, 0.5, 1)))
        r.frame([standing(0.1)])
        #expect(r.events.count == 2) // no cooldown carried over from the old zone
        // editing the same zone keeps its cooldown
        var same = r.engine.config.zone!
        same.name = "Renamed"
        r.engine.setConfig(config(same))
        r.frame([standing(0.1)])
        #expect(r.events.count == 2)
    }

    @Test func birdsAreReportedButNeverCount() {
        var r = Runner(config())
        r.frames(5, [bird(0.1, 0.5, 0.05, 0.05)])
        #expect(r.events.isEmpty && r.outputs[0].birds.count == 1 && r.outputs[0].persons.isEmpty)
    }

    @Test func rejectionsAreOrderedLikeTheChain() {
        #expect(Rejection.allCases.sorted() == [.lowScore, .outsideZone, .outsideLine, .secondLookFailed])
        #expect(Rejection.outsideZone.label == "outside the zone")
    }
}

// MARK: - ROI, second look

@Suite("Regions")
struct RegionTests {
    @Test func roiCoversTheZoneWithMarginAndHeadroom() throws {
        let z = rectZone("Gate", 0.6, 0.6, 0.2, 0.2)
        let roi = try #require(RegionOfInterest.rect(around: [Geometry.boundingRect(z.points)]))
        #expect(abs(roi.minX - 0.57) < 1e-9 && abs(roi.maxX - 0.83) < 1e-9)
        #expect(abs(roi.minY - (0.57 - RegionOfInterest.headroom)) < 1e-9 && abs(roi.maxY - 0.83) < 1e-9)
        #expect(RegionOfInterest.rect(around: []) == nil)
        let crop = try #require(RegionOfInterest.cropPixels(roi, frameWidth: 1920, frameHeight: 1080))
        #expect(crop.width == 640) // 0.26 × 1920 = 499 px → min 640
        #expect(crop.maxY <= 1080 && crop.minX >= 0)
        // whole-frame zone: no crop
        #expect(RegionOfInterest.cropPixels(CGRect(x: 0, y: 0, width: 1, height: 1), frameWidth: 1920, frameHeight: 1080) == nil)
        // a 640×360 frame can't be cropped below 640 px wide
        #expect(RegionOfInterest.cropPixels(roi, frameWidth: 640, frameHeight: 360) == nil)
    }

    @Test func secondLookCrop() {
        let box = CGRect(x: 0.5, y: 0.5, width: 0.05, height: 0.1)
        let crop = SecondLook.cropRect(for: box, frameWidth: 1920, frameHeight: 1080)
        #expect(crop.width == 160 && crop.height >= 172 && crop.height <= 174) // 96 px wide + 30 % < 160
        #expect(abs(crop.midX - 1008) <= 1 && abs(crop.midY - 594) <= 1)
        let big = SecondLook.cropRect(for: CGRect(x: 0.9, y: 0.0, width: 0.1, height: 0.5), frameWidth: 1920, frameHeight: 1080)
        #expect(big.maxX == 1920 && big.minY == 0 && big.width >= 307 && big.width <= 308)
    }

    @Test func secondLookMustBeatEveryOtherClass() {
        let target = CGRect(x: 0.5, y: 0.5, width: 0.05, height: 0.1)
        func dog(_ s: Float) -> Detection { Detection(classID: 16, score: s, rect: target) }
        #expect(SecondLook.verdict([person(0.5, 0.5, 0.05, 0.1, 0.8)], target: target, minScore: 0.6).passed)
        #expect(!SecondLook.verdict([person(0.5, 0.5, 0.05, 0.1, 0.55)], target: target, minScore: 0.6).passed)
        let v = SecondLook.verdict([person(0.5, 0.5, 0.05, 0.1, 0.7), bird(0.5, 0.5, 0.05, 0.1, 0.75)], target: target, minScore: 0.6)
        #expect(!v.passed && v.personScore == 0.7 && v.otherScore == 0.75)
        #expect(!SecondLook.verdict([person(0.5, 0.5, 0.05, 0.1, 0.7), dog(0.72)], target: target, minScore: 0.6).passed)
        #expect(SecondLook.verdict([person(0.5, 0.5, 0.05, 0.1, 0.8), dog(0.72)], target: target, minScore: 0.6).passed)
        // another class elsewhere in the crop doesn't matter
        #expect(SecondLook.verdict([person(0.5, 0.5, 0.05, 0.1, 0.7), bird(0.1, 0.1, 0.05, 0.05, 0.9)], target: target, minScore: 0.6).passed)
        #expect(!SecondLook.verdict([person(0.2, 0.2, 0.05, 0.1, 0.9)], target: target, minScore: 0.6).passed) // someone else
    }
}

// MARK: - Settings

@Suite("Zone settings")
struct ZoneSettingsTests {
    @Test func roundTripsTheZoneAndFilters() throws {
        var s = AppSettings()
        var z = leftZone
        z.minScore = 0.8
        z.cooldownSeconds = 12
        z.sound.volume = 0.3
        s.zone = z
        s.filters.minScore = 0.4
        s.filters.secondLookScore = 0.7
        let back = try SettingsStore.decode(SettingsStore.encode(s))
        #expect(back.zone == s.zone && back.filters == s.filters)
    }

    @Test func badValuesAreClampedAndBadFieldsTakeDefaults() throws {
        let bad = #"""
        {"schemaVersion":5,"filters":{"minScore":7,"secondLookScore":"x"},
         "zone":{"name":"A","enabled":"yes","cooldownSeconds":9999,"rearmAfterSeconds":-3,"points":[[0,0],[2,0],[1,1]]}}
        """#
        let t = try SettingsStore.decode(Data(bad.utf8))
        #expect(t.filters.minScore == 0.99 && t.filters.secondLookScore == 0.60)
        let z = try #require(t.zone)
        #expect(z.points[1] == CGPoint(x: 1, y: 0))    // clamped into the frame
        #expect(z.enabled && z.cooldownSeconds == Zone.cooldownRange.upperBound)
        #expect(z.rearmAfterSeconds == 0)
        #expect(z.minScore == nil)
        // a file from before the setting: 5 s, as before
        let old = try SettingsStore.decode(Data(#"{"schemaVersion":5,"zone":{"name":"A","points":[[0,0],[1,0],[1,1]]}}"#.utf8))
        #expect(old.zone?.rearmAfterSeconds == 5)
        #expect(old.zone?.rule == .feet) // from before the rule setting: feet, as before
        let badRule = try SettingsStore.decode(Data(#"{"schemaVersion":5,"zone":{"name":"A","rule":"elbows","points":[[0,0],[1,0],[1,1]]}}"#.utf8))
        #expect(badRule.zone?.rule == .feet)
    }

    @Test func theRuleRoundTrips() throws {
        var s = AppSettings()
        for rule in ZoneRule.allCases {
            var z = leftZone; z.rule = rule; s.zone = z
            #expect(try SettingsStore.decode(SettingsStore.encode(s)).zone?.rule == rule)
        }
    }
}
