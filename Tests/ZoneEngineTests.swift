// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import CoreVideo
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
    Zone(name: name, color: .orange, points: [CGPoint(x: x, y: y), CGPoint(x: x + w, y: y), CGPoint(x: x + w, y: y + h), CGPoint(x: x, y: y + h)])
}

/// Left half / right half of the frame.
let leftZone = rectZone("Zone 1", 0, 0, 0.5, 1)
let rightZone = rectZone("Zone 2", 0.5, 0, 0.5, 1)

/// A standing person (aspect ≈ 2.4 in a 16:9 frame) whose feet are at (x + 0.05, y + 0.3).
func standing(_ x: Double, _ y: Double = 0.3, _ score: Float = 0.9) -> Detection { person(x, y, 0.07, 0.3, score) }

/// Runs frames 200 ms apart (5 fps), doing second looks with `secondLook` (default: pass).
struct Runner {
    var engine: DetectionEngine
    var t: ContinuousClock.Instant = .now
    var events: [TriggerEvent] = []
    var outputs: [EngineOutput] = []
    var secondLookCalls = 0
    var secondLook: (VerificationRequest) -> SecondLook.Verdict = { _ in SecondLook.Verdict(passed: true, personScore: 0.9, birdScore: 0) }
    var night = false

    init(_ config: EngineConfig) { engine = DetectionEngine(config: config) }

    @discardableResult
    mutating func frame(_ d: [Detection], dt: Duration = .milliseconds(200)) -> EngineOutput {
        t = t + dt
        var out = engine.update(result(d, at: t), at: t, night: night)
        var (ev, reqs) = engine.evaluate(at: t)
        for r in reqs {
            secondLookCalls += 1
            engine.recordSecondLook(secondLook(r), trackID: r.trackID, at: t)
        }
        if !reqs.isEmpty { ev += engine.evaluate(at: t).events }
        out.events = ev
        events += ev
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

    @Test func anyOverlap() {
        #expect(Geometry.intersects(rect: CGRect(x: 0.5, y: 0.5, width: 0.3, height: 0.3), polygon: square))   // corner inside
        #expect(Geometry.intersects(rect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8), polygon: square))   // contains polygon
        #expect(Geometry.intersects(rect: CGRect(x: 0.3, y: 0.1, width: 0.05, height: 0.8), polygon: square))  // crosses edges only
        #expect(!Geometry.intersects(rect: CGRect(x: 0.7, y: 0.7, width: 0.2, height: 0.2), polygon: square))
        #expect(!Geometry.intersects(rect: CGRect(x: 0.25, y: 0.3, width: 0.1, height: 0.2), polygon: lShape)) // in the notch
    }

    @Test func iouAndMedian() {
        let a = CGRect(x: 0, y: 0, width: 1, height: 1)
        #expect(Geometry.iou(a, a) == 1)
        #expect(abs(Geometry.iou(a, CGRect(x: 0.5, y: 0, width: 1, height: 1)) - 1.0 / 3) < 1e-9)
        #expect(Geometry.iou(a, CGRect(x: 2, y: 2, width: 1, height: 1)) == 0)
        #expect(median([0.9, 0.1, 0.5]) == 0.5)
        #expect(median([0.2, 0.8, 0.4, 0.6]) == 0.5)
        #expect(median([]) == 0)
    }
}

// MARK: - Per-frame filters (Layers 1, 2, 3, 5)

@Suite("Person filter")
struct PersonFilterTests {
    let f = PersonFilter(FilterSettings.strict, masks: [], minHeight: 0.06)
    let aspect = 16.0 / 9

    @Test func layer3MinScore() {
        #expect(f.check(standing(0.1, 0.3, 0.49), birds: [], frameAspect: aspect) == .lowScore)
        #expect(f.check(standing(0.1, 0.3, 0.5), birds: [], frameAspect: aspect) == nil)
    }

    @Test func layer1MaskUsesFeetPoint() {
        let ledge = [CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5), CGPoint(x: 1, y: 0.7), CGPoint(x: 0, y: 0.7)]
        let masked = PersonFilter(FilterSettings.strict, masks: [ledge], minHeight: 0.06)
        #expect(masked.check(standing(0.1, 0.3), birds: [], frameAspect: aspect) == .masked)  // feet at y 0.6
        #expect(masked.check(standing(0.1, 0.0), birds: [], frameAspect: aspect) == nil)      // box overlaps, feet at 0.3 don't
    }

    @Test func layer2SizeAndShape() {
        #expect(f.check(person(0.1, 0.1, 0.02, 0.1), birds: [], frameAspect: aspect) == .tooSmall)      // 0.2 % of frame
        #expect(f.check(person(0.0, 0.0, 0.9, 0.9), birds: [], frameAspect: aspect) == .tooLarge)
        #expect(f.check(person(0.1, 0.1, 0.12, 0.05), birds: [], frameAspect: aspect) == .tooShort)     // 5 % high
        #expect(f.check(person(0.1, 0.1, 0.2, 0.2), birds: [], frameAspect: aspect) == .wrongShape)     // wide: h/w px 0.56
        #expect(f.check(person(0.1, 0.1, 0.02, 0.4), birds: [], frameAspect: aspect) == .wrongShape)    // h/w px 11
        #expect(f.check(person(0.1, 0.1, 0.1, 0.2), birds: [], frameAspect: aspect) == nil)             // h/w px 1.125 (crouching)
        #expect(abs(PersonFilter.aspect(CGRect(x: 0, y: 0, width: 0.1, height: 0.2), frameAspect: aspect) - 1.125) < 1e-9)
    }

    @Test func layer5BirdVeto() {
        let p = standing(0.1)
        #expect(f.check(p, birds: [bird(0.1, 0.3, 0.07, 0.28, 0.5)], frameAspect: aspect) == .birdOverlap)
        #expect(f.check(p, birds: [bird(0.1, 0.3, 0.07, 0.28, 0.3)], frameAspect: aspect) == nil)  // bird too unsure
        #expect(f.check(p, birds: [bird(0.1, 0.3, 0.07, 0.08, 0.9)], frameAspect: aspect) == nil)  // small overlap
    }
}

// MARK: - Tracker

@Suite("Tracker")
struct TrackerTests {
    let p = Tracker.Parameters()

    @Test func matchesByIoUAndStartsNewTracks() {
        var tr = Tracker()
        let t0 = ContinuousClock.now
        let a = tr.update([standing(0.1), standing(0.6)], at: t0, p)
        #expect(a == [1, 2])
        let b = tr.update([standing(0.61), standing(0.11), standing(0.3)], at: t0 + .milliseconds(200), p)
        #expect(b == [2, 1, 3])
        #expect(tr.track(1)?.hits == 2)
    }

    @Test func greedyPrefersHighestIoU() {
        var tr = Tracker()
        let t0 = ContinuousClock.now
        _ = tr.update([standing(0.10)], at: t0, p)
        // two candidates overlap track 1; the closer one wins, the other starts track 2
        let ids = tr.update([standing(0.13), standing(0.105)], at: t0 + .milliseconds(200), p)
        #expect(ids == [2, 1])
    }

    @Test func tracksDieAfterMaxAge() {
        var tr = Tracker()
        let t0 = ContinuousClock.now
        _ = tr.update([standing(0.1)], at: t0, p)
        _ = tr.update([], at: t0 + .milliseconds(1400), p)
        #expect(tr.tracks.count == 1)
        let ids = tr.update([standing(0.1)], at: t0 + .milliseconds(1600), p)
        #expect(ids == [2])
    }

    @Test func medianOfLastFiveScores() {
        var tr = Tracker()
        var t = ContinuousClock.now
        for s: Float in [0.95, 0.3, 0.3, 0.9, 0.9, 0.9, 0.3] {
            _ = tr.update([standing(0.1, 0.3, s)], at: t, p)
            t = t + .milliseconds(200)
        }
        #expect(tr.track(1)?.scores == [0.3, 0.9, 0.9, 0.9, 0.3])
        #expect(tr.track(1)?.medianScore == 0.9)
    }

    @Test func stationaryClockResetsWhenMoving() {
        var tr = Tracker()
        var p = self.p
        p.maxAgeSeconds = 100
        let t0 = ContinuousClock.now
        _ = tr.update([standing(0.1)], at: t0, p)
        _ = tr.update([standing(0.11)], at: t0 + .seconds(5), p)   // moved 1 %: still
        #expect(tr.track(1)!.stationaryFor(at: t0 + .seconds(5)) == 5)
        _ = tr.update([standing(0.135)], at: t0 + .seconds(6), p)  // 3.5 % from the anchor: moving
        #expect(tr.track(1)!.stationaryFor(at: t0 + .seconds(6)) == 0)
    }
}

// MARK: - Zones (Layers 4, 7, 8, second look, night)

@Suite("Zone engine")
struct ZoneEngineTests {
    func config(_ change: (inout FilterSettings) -> Void = { _ in }) -> EngineConfig {
        var f = FilterSettings.strict
        change(&f)
        return EngineConfig(filters: f, zones: [leftZone, rightZone])
    }

    @Test func firesAfterPersistenceFramesInTheRightZoneOnly() {
        var r = Runner(config())
        r.frame([standing(0.1)])
        r.frame([standing(0.1)])
        #expect(r.events.isEmpty)
        #expect(r.outputs.last?.persons.first?.rejection == .notPersistent)
        #expect(r.outputs.last?.persons.first?.note == "2/3 frames")
        r.frame([standing(0.1)])
        #expect(r.events.count == 1)
        #expect(r.events.first?.zoneID == leftZone.id)
        #expect(r.events.first?.secondLookScore == 0.9)
        #expect(r.outputs.last?.persons.first?.zones == [leftZone.id])
        r.frames(10, [standing(0.1)])
        #expect(r.events.count == 1) // cooldown
        #expect(r.outputs.last?.persons.first?.note == "cooldown")
    }

    @Test func zonesAreIndependent() {
        var r = Runner(config())
        r.frames(3, [standing(0.1)])
        #expect(r.events.map(\.zoneID) == [leftZone.id])
        r.frames(3, [standing(0.1), standing(0.7)])
        #expect(r.events.map(\.zoneID) == [leftZone.id, rightZone.id]) // zone 2 fires despite zone 1's cooldown
    }

    @Test func personInBothZonesFiresBoth() {
        let a = rectZone("A", 0, 0, 0.6, 1), b = rectZone("B", 0.3, 0, 0.7, 1)
        var r = Runner(EngineConfig(filters: .strict, zones: [a, b]))
        r.frames(3, [standing(0.4)]) // feet at x 0.435: inside both
        #expect(Set(r.events.map(\.zoneID)) == [a.id, b.id])
        #expect(r.secondLookCalls == 1) // one re-check per track, not per zone
    }

    @Test func feetRuleVersusAnyOverlap() {
        // zone on the left; the person's box pokes into it but the feet (x 0.435) are outside
        var side = rectZone("Side", 0, 0, 0.42, 1)
        var r = Runner(EngineConfig(filters: .strict, zones: [side]))
        r.frames(5, [standing(0.4)])
        #expect(r.events.isEmpty)
        #expect(r.outputs.last?.persons.first?.rejection == .outsideZones)
        side.rule = .anyOverlap
        var r2 = Runner(EngineConfig(filters: .strict, zones: [side]))
        r2.frames(5, [standing(0.4)])
        #expect(r2.events.count == 1)
    }

    @Test func missingAFrameRestartsPersistence() {
        var r = Runner(config())
        r.frames(2, [standing(0.1)])
        r.frame([])
        r.frames(2, [standing(0.1)])
        #expect(r.events.isEmpty)
        r.frame([standing(0.1)])
        #expect(r.events.count == 1)
    }

    @Test func singleFlickerNeverFires() {
        var r = Runner(config())
        for i in 0..<30 { r.frame(i % 2 == 0 ? [standing(0.1)] : []) }
        #expect(r.events.isEmpty)
    }

    @Test func layer3MedianMustReachThreshold() {
        var r = Runner(config())
        r.frames(6, [standing(0.1, 0.3, 0.62)])
        #expect(r.events.isEmpty)
        #expect(r.outputs.last?.persons.first?.rejection == .notConfirmed)
        // one lucky frame isn't enough
        var r2 = Runner(config())
        r2.frame([standing(0.1, 0.3, 0.98)])
        r2.frames(4, [standing(0.1, 0.3, 0.6)])
        #expect(r2.events.isEmpty)
        // one unlucky frame doesn't kill a real person
        var r3 = Runner(config())
        r3.frames(2, [standing(0.1, 0.3, 0.9)])
        r3.frame([standing(0.1, 0.3, 0.55)])
        #expect(r3.events.count == 1)
    }

    @Test func perZoneOverrides() {
        var strict = leftZone
        strict.threshold = 0.95
        strict.persistenceFrames = 5
        var r = Runner(EngineConfig(filters: .strict, zones: [strict, rightZone]))
        r.frames(4, [standing(0.1, 0.3, 0.97), standing(0.7, 0.3, 0.9)])
        #expect(r.events.map(\.zoneID) == [rightZone.id])
        r.frame([standing(0.1, 0.3, 0.97), standing(0.7, 0.3, 0.9)])
        #expect(r.events.map(\.zoneID) == [rightZone.id, leftZone.id])
        // a zone can allow smaller people than the global minimum height
        var near = leftZone
        near.minHeight = 0.03
        var r2 = Runner(EngineConfig(filters: .strict, zones: [near, rightZone]))
        var f = FilterSettings.strict
        f.minArea = 0.001
        r2 = Runner(EngineConfig(filters: f, zones: [near, rightZone]))
        r2.frames(3, [person(0.1, 0.3, 0.025, 0.045), person(0.7, 0.3, 0.025, 0.045)])
        #expect(r2.events.map(\.zoneID) == [near.id])
    }

    @Test func minDwell() {
        var r = Runner(config { $0.minDwellSeconds = 2 })
        r.frames(10, [standing(0.1)])
        #expect(r.events.isEmpty)
        #expect(r.outputs.last?.persons.first?.rejection == .dwell)
        r.frames(1, [standing(0.1)])
        #expect(r.events.count == 1)
    }

    @Test func rearmsAfterZoneEmptyForFiveSeconds() {
        var r = Runner(config())
        r.frames(3, [standing(0.1)])
        r.frames(20, [])                      // 4 s empty: still cooling down
        r.frames(3, [standing(0.1)])
        #expect(r.events.count == 1)
        r.frames(26, [])                      // > 5 s empty
        r.frames(3, [standing(0.1)])
        #expect(r.events.count == 2)
    }

    @Test func rearmsWhenCooldownExpiresWhileOccupied() {
        var r = Runner(config { $0.cooldownSeconds = 10 })
        r.frames(3, [standing(0.1)])
        r.frames(49, [standing(0.1)]) // ~9.8 s later
        #expect(r.events.count == 1)
        r.frames(2, [standing(0.1)])
        #expect(r.events.count == 2)
    }

    @Test func stationaryPersonStopsRetriggering() {
        var r = Runner(config { $0.cooldownSeconds = 30; $0.stationaryRetriggerSeconds = 60 })
        r.frames(400, [standing(0.1)], dt: .milliseconds(1000)) // 400 s, not moving (track max age > dt)
        #expect(r.events.count == 2) // t≈3 s and t≈33 s; from 60 s on it is "stationary"
        #expect(r.outputs.last?.persons.first?.rejection == .stationary)
    }

    @Test func secondLookFailureBlocksAndRetries() {
        var r = Runner(config())
        r.secondLook = { _ in SecondLook.Verdict(passed: false, personScore: 0.4, birdScore: 0.7) }
        r.frames(10, [standing(0.1)]) // 2 s
        #expect(r.events.isEmpty)
        #expect(r.secondLookCalls == 1)
        #expect(r.outputs.last?.persons.first?.rejection == .secondLookFailed)
        r.frames(8, [standing(0.1)])  // reaches the 3 s retry
        #expect(r.secondLookCalls == 2)
        r.secondLook = { _ in SecondLook.Verdict(passed: true, personScore: 0.8, birdScore: 0) }
        r.frames(16, [standing(0.1)])
        #expect(r.events.count == 1)
        #expect(r.events.first?.secondLookScore == 0.8)
    }

    @Test func secondLookOffFiresWithoutReCheck() {
        var r = Runner(config { $0.secondLook = false })
        r.frames(3, [standing(0.1)])
        #expect(r.events.count == 1 && r.secondLookCalls == 0 && r.events[0].secondLookScore == nil)
    }

    @Test func layer7LearnedFalsePositiveSuppressesOnlyStillBoxes() {
        let perch = standing(0.1)
        var c = config()
        c.falsePositives = [perch.rect]
        var r = Runner(c)
        r.frames(20, [perch])
        #expect(r.events.isEmpty)
        #expect(r.outputs.last?.persons.first?.rejection == .learnedFalsePositive)
        // a person walking through the same spot still counts
        var r2 = Runner(c)
        for i in 0..<6 { r2.frame([standing(0.06 + 0.025 * Double(i))]) }
        #expect(r2.events.count == 1)
    }

    @Test func birdOverlapIsVetoedEveryFrame() {
        var r = Runner(config())
        r.frames(10, [standing(0.1), bird(0.1, 0.31, 0.07, 0.28, 0.6)])
        #expect(r.events.isEmpty)
        #expect(r.outputs.last?.persons.first?.rejection == .birdOverlap)
    }

    @Test func nightProfileIsStricter() {
        var r = Runner(config())
        r.night = true
        r.frames(3, [standing(0.1, 0.3, 0.72)]) // threshold 0.75 at night
        #expect(r.events.isEmpty)
        var r2 = Runner(config())
        r2.night = true
        r2.frames(3, [standing(0.1)])
        #expect(r2.events.isEmpty)            // 4 frames at night
        r2.frame([standing(0.1)])
        #expect(r2.events.count == 1 && r2.events[0].isNight)
        var r3 = Runner(config { $0.night.minHeight = 0.2 })
        r3.night = true
        r3.frames(5, [person(0.1, 0.3, 0.05, 0.15)])
        #expect(r3.outputs.last?.persons.first?.rejection == .tooShort)
    }

    @Test func disabledZonesAndMasksAreIgnored() {
        var off = leftZone
        off.enabled = false
        var r = Runner(EngineConfig(filters: .strict, zones: [off, rightZone]))
        r.frames(5, [standing(0.1)])
        #expect(r.events.isEmpty)
        let mask = IgnoreMask(name: "ledge", points: leftZone.points)
        var r2 = Runner(EngineConfig(filters: .strict, zones: [leftZone], masks: [mask]))
        r2.frames(5, [standing(0.1)])
        #expect(r2.events.isEmpty)
        #expect(r2.outputs.last?.persons.first?.rejection == .masked)
    }

    @Test func pigeonLikeBoxesNeverFire() {
        // wide (bird-shaped), tiny far, and low-score boxes in a whole-frame zone for 20 s
        var r = Runner(EngineConfig(filters: .strict, zones: [rectZone("All", 0, 0, 1, 1)]))
        for i in 0..<100 {
            let x = 0.1 + 0.005 * Double(i % 20)
            r.frame([person(x, 0.2, 0.25, 0.2, 0.9), person(0.6, 0.1, 0.015, 0.05, 0.8), person(0.4, 0.5, 0.07, 0.3, 0.45)])
        }
        #expect(r.events.isEmpty)
    }
}

// MARK: - ROI, second look, night

@Suite("Regions and night")
struct RegionTests {
    @Test func roiCoversZonesWithMarginAndHeadroom() throws {
        let z = rectZone("Gate", 0.6, 0.6, 0.2, 0.2)
        let roi = try #require(RegionOfInterest.rect(zones: [z], margin: 0.15))
        #expect(abs(roi.minX - 0.57) < 1e-9 && abs(roi.maxX - 0.83) < 1e-9)
        #expect(abs(roi.minY - (0.57 - RegionOfInterest.headroom)) < 1e-9 && abs(roi.maxY - 0.83) < 1e-9)
        #expect(RegionOfInterest.rect(zones: [], margin: 0.15) == nil)
        let crop = try #require(RegionOfInterest.cropPixels(roi, frameWidth: 1920, frameHeight: 1080, minPixels: 640))
        #expect(crop.width == 640) // 0.26 × 1920 = 499 px → min 640
        #expect(crop.maxY <= 1080 && crop.minX >= 0)
        // whole-frame zones: no crop
        #expect(RegionOfInterest.cropPixels(CGRect(x: 0, y: 0, width: 1, height: 1), frameWidth: 1920, frameHeight: 1080, minPixels: 640) == nil)
        // a 640×360 sub-stream can't be cropped below 640 px wide
        let sub = RegionOfInterest.cropPixels(roi, frameWidth: 640, frameHeight: 360, minPixels: 640)
        #expect(sub == nil)
    }

    @Test func secondLookCropAndVerdict() {
        let box = CGRect(x: 0.5, y: 0.5, width: 0.05, height: 0.1)
        let crop = SecondLook.cropRect(for: box, frameWidth: 1920, frameHeight: 1080, padding: 0.3, minPixels: 160)
        #expect(crop.width == 160 && crop.height >= 172 && crop.height <= 174) // 96 px wide + 30 % < 160
        #expect(abs(crop.midX - 1008) <= 1 && abs(crop.midY - 594) <= 1)
        let big = SecondLook.cropRect(for: CGRect(x: 0.9, y: 0.0, width: 0.1, height: 0.5), frameWidth: 1920, frameHeight: 1080, padding: 0.3, minPixels: 160)
        #expect(big.maxX == 1920 && big.minY == 0 && big.width >= 307 && big.width <= 308)
        let target = CGRect(x: 0.5, y: 0.5, width: 0.05, height: 0.1)
        #expect(SecondLook.verdict([person(0.5, 0.5, 0.05, 0.1, 0.8)], target: target, minScore: 0.6).passed)
        #expect(!SecondLook.verdict([person(0.5, 0.5, 0.05, 0.1, 0.55)], target: target, minScore: 0.6).passed)
        #expect(!SecondLook.verdict([person(0.5, 0.5, 0.05, 0.1, 0.7), bird(0.5, 0.5, 0.05, 0.1, 0.75)], target: target, minScore: 0.6).passed)
        #expect(!SecondLook.verdict([person(0.2, 0.2, 0.05, 0.1, 0.9)], target: target, minScore: 0.6).passed) // someone else
    }

    @Test func nightDetectorHysteresis() {
        var n = NightDetector()
        let t0 = ContinuousClock.now
        func step(_ rms: Double, _ t: ContinuousClock.Instant) -> Bool { n.update(rms: rms, at: t) }
        #expect(!step(4, t0))                       // first reading decides: day
        #expect(!step(1.0, t0 + .seconds(1)))       // IR starts…
        #expect(!step(2.0, t0 + .seconds(5)))       // inside the band: resets the clock
        #expect(!step(1.0, t0 + .seconds(6)))
        #expect(!step(1.0, t0 + .seconds(15)))
        #expect(step(1.0, t0 + .seconds(16)))       // 10 s below 1.5 → night
        #expect(step(2.2, t0 + .seconds(30)))       // band: stays night
        #expect(step(3.0, t0 + .seconds(31)))
        #expect(!step(3.0, t0 + .seconds(41)))      // 10 s above 2.5 → day
        var m = NightDetector()
        let startsAtNight = m.update(rms: 0.4, at: t0)
        #expect(startsAtNight)
    }

    @Test func chromaOfGrayVersusColourFrames() throws {
        let gray = solidBGRA(width: 320, height: 180, b: 120, g: 120, r: 120)
        let colour = solidBGRA(width: 320, height: 180, b: 60, g: 120, r: 200)
        #expect(try #require(ChromaMeter.rms(gray)) < 0.5)
        #expect(try #require(ChromaMeter.rms(colour)) > 20)
        #expect(try #require(ChromaMeter.rms(try toNV12(gray))) < 1.5)
        #expect(try #require(ChromaMeter.rms(try toNV12(colour))) > 20)
        // real photos: colour, and the same photo in grayscale (what an IR camera sends)
        let photo = try loadBGRA("people_pigeons.jpg")
        #expect(try #require(ChromaMeter.rms(try toNV12(photo))) > 2.5)
        #expect(try #require(ChromaMeter.rms(try toNV12(grayscale(photo)))) < 1.5)
    }
}

func grayscale(_ pb: CVPixelBuffer) -> CVPixelBuffer {
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
    let out = makeIOSurfaceBGRA(width: w, height: h)
    CVPixelBufferLockBaseAddress(pb, .readOnly); CVPixelBufferLockBaseAddress(out, [])
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly); CVPixelBufferUnlockBaseAddress(out, []) }
    let s = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
    let d = CVPixelBufferGetBaseAddress(out)!.assumingMemoryBound(to: UInt8.self)
    let srb = CVPixelBufferGetBytesPerRow(pb), drb = CVPixelBufferGetBytesPerRow(out)
    for y in 0..<h {
        for x in 0..<w {
            let i = y * srb + 4 * x
            // split up: Xcode 26's type checker times out on the one-line version (CI)
            let b: Double = 0.114 * Double(s[i])
            let g: Double = 0.587 * Double(s[i + 1])
            let r: Double = 0.299 * Double(s[i + 2])
            let l = UInt8((b + g + r).rounded())
            let o = y * drb + 4 * x
            d[o] = l; d[o + 1] = l; d[o + 2] = l; d[o + 3] = 255
        }
    }
    return out
}

// MARK: - Settings

@Suite("Zone settings")
struct ZoneSettingsTests {
    @Test func roundTripsZonesMasksAndFilters() throws {
        var s = AppSettings()
        var z = leftZone
        z.threshold = 0.8
        z.rule = .anyOverlap
        s.zones = [z, rightZone]
        s.masks = [IgnoreMask(name: "Ledge", points: rightZone.points)]
        s.filters.minHeight = 0.1
        s.filters.night.mode = .alwaysNight
        s.falsePositives = [LearnedFalsePositive(rect: CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.2), added: Date(timeIntervalSince1970: 0))]
        let back = try SettingsStore.decode(SettingsStore.encode(s))
        #expect(back.zones == s.zones && back.masks == s.masks && back.filters == s.filters && back.falsePositives == s.falsePositives)
    }

    @Test func oldFilesGetDefaultsAndBadValuesAreClamped() throws {
        let phase2 = #"{"schemaVersion":1,"source":"rtsp","detection":{"fps":5}}"#
        let s = try SettingsStore.decode(Data(phase2.utf8))
        #expect(s.zones.isEmpty && s.filters == FilterSettings())
        let bad = #"""
        {"filters":{"minScore":7,"threshold":"x","maxAspect":0.1,"minAspect":2},
         "zones":[{"name":"A","points":[[0,0],[2,0],[1,1]]},{"name":"tiny","points":[[0,0],[0.001,0]]},
                  {"name":"B","points":[[0,0],[1,0],[1,1]],"color":"nope"},{"name":"C","points":[[0,0],[1,0],[0,1]]}]}
        """#
        let t = try SettingsStore.decode(Data(bad.utf8))
        #expect(t.filters.minScore == 0.99 && t.filters.threshold == 0.50)
        #expect(t.filters.maxAspect >= t.filters.minAspect)
        #expect(t.zones.map(\.name) == ["A", "B"])             // invalid dropped, max 2
        #expect(t.zones[0].points[1] == CGPoint(x: 1, y: 0))    // clamped into the frame
        #expect(t.zones[1].color == .orange)                    // bad field → default, zone kept
    }

    @Test func engineConfigSkipsDisabledAndInvalid() {
        var off = leftZone
        off.enabled = false
        let c = EngineConfig(filters: .strict, zones: [off, rightZone, Zone(name: "x", color: .blue, points: [])])
        #expect(c.zones == [rightZone])
    }

    @Test func stationaryNoteShowsSecondsUnderAMinute() {
        #expect(ZoneEngine.duration(45) == "45 s")
        #expect(ZoneEngine.duration(60) == "1 min")
        #expect(ZoneEngine.duration(330) == "5 min")
    }
}
