// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Testing
@testable import NotifyMotion

func tempDir(_ name: String = "lib") -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "nm-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func event(zone: Zone, rect: CGRect = CGRect(x: 0.4, y: 0.3, width: 0.08, height: 0.3), date: Date = Date(), score: Float = 0.87) -> TriggerEvent {
    TriggerEvent(zoneID: zone.id, zoneName: zone.name, trackID: 1, at: .now, date: date, rect: rect,
                 medianScore: score, secondLookScore: 0.91, isNight: false)
}

// MARK: - Main-stream history

@Suite("Frame history")
struct FrameHistoryTests {
    @Test func ringKeepsSpanAndCountAndFindsNearest() {
        var ring = FrameRing(span: .milliseconds(400), maxFrames: 12)
        let t0 = ContinuousClock.now
        for i in 0..<25 { ring.append(Frame(pixelBuffer: makePixelBuffer(width: 10 + i), pts: .invalid, receivedAt: t0 + .milliseconds(40 * i))) }
        // newest at 960 ms; 400 ms back = 560 ms → frames 14…24 (11), under the 12 cap
        #expect(ring.frames.count == 11)
        #expect(ring.frames.first?.width == 24)
        #expect(ring.nearest(to: t0 + .milliseconds(745))?.width == 10 + 19) // 760 ms is closest
        #expect(ring.nearest(to: t0)?.width == 24) // older than the ring: its oldest frame
        var capped = FrameRing(span: .seconds(10), maxFrames: 3)
        for i in 0..<5 { capped.append(Frame(pixelBuffer: makePixelBuffer(width: 10 + i), pts: .invalid, receivedAt: t0 + .milliseconds(40 * i))) }
        #expect(capped.frames.map(\.width) == [12, 13, 14])
        var off = FrameRing()
        off.append(Frame(pixelBuffer: makePixelBuffer(), pts: .invalid))
        #expect(off.frames.isEmpty)
    }

    @Test func hubNearestUsesHistoryOrLatest() {
        let t0 = ContinuousClock.now
        let plain = FrameHub(name: "plain")
        let main = FrameHub(name: "main", history: .snapshots)
        for i in 0..<10 {
            let f = Frame(pixelBuffer: makePixelBuffer(width: 10 + i), pts: .invalid, receivedAt: t0 + .milliseconds(40 * i))
            plain.publish(f)
            main.publish(f)
        }
        #expect(plain.nearest(to: t0 + .milliseconds(120))?.width == 19) // no history: latest
        #expect(main.nearest(to: t0 + .milliseconds(120))?.width == 13)
        main.reset()
        #expect(main.nearest(to: t0) == nil)
    }
}

// MARK: - Retention + settings

@Suite("Retention")
struct RetentionTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    func items(_ ages: [Double]) -> [RetentionPolicy.Item] {
        ages.map { RetentionPolicy.Item(id: UUID(), date: now.addingTimeInterval(-$0 * 86_400)) }
    }

    @Test func deletesOlderThanDays() {
        let all = items([0, 1, 29.9, 30.1, 45])
        let gone = Set(RetentionPolicy(maxAgeDays: 30, maxCount: nil).expired(all, now: now))
        #expect(gone == Set([all[3].id, all[4].id]))
    }

    @Test func deletesOldestBeyondCount() {
        let all = items([5, 1, 3, 2, 4]).shuffled()
        let gone = RetentionPolicy(maxAgeDays: nil, maxCount: 3).expired(all, now: now)
        let ages = all.filter { gone.contains($0.id) }.map { now.timeIntervalSince($0.date) / 86_400 }.sorted()
        #expect(ages == [4, 5])
    }

    @Test func whicheverComesFirstAndNoLimit() {
        let all = items(Array(stride(from: 0.0, to: 50, by: 1))) // 50 snapshots, one a day
        #expect(RetentionPolicy(maxAgeDays: 30, maxCount: 2000).expired(all, now: now).count == 19) // ages 31…49 (30.0 is not older)
        #expect(RetentionPolicy(maxAgeDays: 30, maxCount: 10).expired(all, now: now).count == 40)
        #expect(RetentionPolicy(maxAgeDays: nil, maxCount: nil).expired(all, now: now).isEmpty)
    }

    @Test func librarySettingsDefaultsClampAndDecoding() throws {
        let d = LibrarySettings()
        #expect(d.policy == RetentionPolicy(maxAgeDays: 30, maxCount: 2000)) // QUESTIONS.md Q8
        var s = LibrarySettings()
        s.keepDays = 0; s.maxCount = 5
        s.keepDaysEnabled = false; s.maxCountEnabled = false
        let c = s.sanitized()
        #expect(c.keepDays == 1 && c.maxCount == 10 && c.maxCountEnabled) // never unlimited
        // a Phase 4 settings file (no "library", old false positives) loads with defaults
        let old = #"{"schemaVersion":1,"falsePositives":[{"id":"6F2C2B57-1B52-4B8E-9C55-1D7E0C5A0B11","rect":[[0.1,0.1],[0.1,0.2]],"added":0}]}"#
        let loaded = try SettingsStore.decode(Data(old.utf8))
        #expect(loaded.library == LibrarySettings())
        #expect(loaded.falsePositives.count == 1 && loaded.falsePositives[0].snapshotID == nil)
        var withLib = AppSettings()
        withLib.library.keepDays = 7
        withLib.falsePositives = [LearnedFalsePositive(rect: CGRect(x: 0.1, y: 0.2, width: 0.1, height: 0.2), added: Date(timeIntervalSince1970: 5),
                                                       snapshotID: UUID(), zoneName: "Gate", snapshotDate: Date(timeIntervalSince1970: 1))]
        let back = try SettingsStore.decode(try SettingsStore.encode(withLib))
        #expect(back.library.keepDays == 7 && back.falsePositives == withLib.falsePositives)
    }
}

// MARK: - Renderer

@Suite("Snapshot renderer")
struct SnapshotRendererTests {
    @Test func cropRectPadsAndStaysInside() {
        let r = SnapshotRenderer.cropRect(box: CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.2), width: 1920, height: 1080)
        #expect(r == CGRect(x: 912, y: 486, width: 288, height: 324)) // centre (1056, 648), 1.5 × the box
        let edge = SnapshotRenderer.cropRect(box: CGRect(x: 0.97, y: 0.9, width: 0.03, height: 0.1), width: 1920, height: 1080)
        #expect(edge.maxX <= 1920 && edge.maxY <= 1080 && edge.width >= 96 && edge.height >= 96)
    }

    @Test func annotatesBoxAndZoneAndEncodesJPEG() throws {
        let pb = solidBGRA(width: 640, height: 360, b: 40, g: 40, r: 40)
        let image = try #require(SnapshotRenderer.cgImage(from: pb))
        let box = CGRect(x: 0.5, y: 0.25, width: 0.1, height: 0.5)
        let zone = [CGPoint(x: 0, y: 0.5), CGPoint(x: 0.4, y: 0.5), CGPoint(x: 0.4, y: 1), CGPoint(x: 0, y: 1)]
        let a = try #require(SnapshotRenderer.annotate(image, box: box, zonePoints: zone, color: .blue, label: "person 87% · Gate · 12:00:00"))
        let px = rgba(a)
        // left edge of the box (x = 320, y = 180+) is the box green
        let edge = px(320, 250)
        #expect(edge.g > 200 && edge.r < 100 && edge.b < 120)
        // inside the zone: tinted blue; outside both: unchanged grey
        let inZone = px(100, 300)
        #expect(inZone.b > inZone.r + 20)
        let plain = px(600, 40)
        #expect(abs(Int(plain.r) - 40) <= 2 && abs(Int(plain.b) - 40) <= 2)

        let out = try SnapshotRenderer.render(image, box: box, zonePoints: zone, color: .blue, label: "x")
        #expect(out.width == 640 && out.height == 360)
        let src = try #require(CGImageSourceCreateWithData(out.annotated as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 640)
        #expect(props[kCGImagePropertyGPSDictionary] == nil)
        let cropSource = try #require(CGImageSourceCreateWithData(out.crop as CFData, nil))
        let crop = try #require(CGImageSourceCreateImageAtIndex(cropSource, 0, nil))
        #expect(crop.width == 96 && crop.height == 270) // 64 → min 96; 180 × 1.5
    }

    @Test func rendersAnNV12CameraFrame() throws {
        let nv12 = try toNV12(try loadBGRA("people_pigeons.jpg"))
        let out = try SnapshotRenderer.render(Frame(pixelBuffer: nv12, pts: .invalid), box: CGRect(x: 0.3, y: 0.4, width: 0.05, height: 0.2),
                                              zonePoints: [], color: .orange, label: SnapshotRenderer.label(score: 0.873, zoneName: "Square", date: Date()))
        #expect(out.width == CVPixelBufferGetWidth(nv12) && out.annotated.count > 20_000 && out.crop.count > 1_000)
        #expect(SnapshotRenderer.label(score: 0.873, zoneName: "Gate", date: Date(timeIntervalSince1970: 0)).hasPrefix("person 87% · Gate · "))
    }

    func rgba(_ image: CGImage) -> (Int, Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let w = image.width, h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // CGContext memory is top row first
        return { x, y in let i = (y * w + x) * 4; return (buf[i], buf[i + 1], buf[i + 2]) }
    }
}

// MARK: - Store

@Suite("Snapshot store", .serialized)
struct SnapshotStoreTests {
    let zone = rectZone("Gate", 0, 0.5, 0.5, 0.5)

    func request(_ date: Date, frame: Frame) -> SnapshotRequest {
        SnapshotRequest(event: event(zone: zone, date: date), zoneColor: .teal, zonePoints: zone.points, soundName: "Two-tone doorbell", frame: frame)
    }

    var smallFrame: Frame { Frame(pixelBuffer: solidBGRA(width: 320, height: 180, b: 60, g: 90, r: 30), pts: .invalid) }

    @Test func addListDeleteAndReopen() async throws {
        let root = tempDir()
        let store = try SnapshotStore(root: root)
        let now = Date()
        let dates = [now.addingTimeInterval(-86_400 * 2), now, now.addingTimeInterval(-60)]
        for d in dates { try await store.add(try SnapshotStore.prepare(request(d, frame: smallFrame))) }
        let all = try await store.all()
        #expect(all.map(\.date) == dates.sorted(by: >))
        let first = try #require(all.first)
        #expect(first.zoneName == "Gate" && first.zoneColor == .teal && first.soundName == "Two-tone doorbell")
        #expect(abs(first.score - 0.87) < 0.001 && first.secondLookScore.map { abs($0 - 0.91) < 0.001 } == true)
        #expect(first.day == SnapshotInfo.dayFolder(for: now) && first.width == 320 && first.bytes > 0)
        #expect(FileManager.default.fileExists(atPath: store.url(first.imagePath).path))
        #expect(FileManager.default.fileExists(atPath: store.url(first.cropPath).path))

        // delete the 2-day-old one: its files and (now empty) day folder go
        let old = try #require(all.last)
        try await store.delete([old.id])
        #expect(!FileManager.default.fileExists(atPath: store.url(old.imagePath).path))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: old.day).path))
        try await store.setNotPerson(first.id, true)

        // a new store on the same folder sees the index (the app restarted)
        let again = try SnapshotStore(root: root)
        let reloaded = try await again.all()
        #expect(reloaded.count == 2 && reloaded.first?.notPerson == true && reloaded.last?.notPerson == false)
    }

    @Test func retentionPrunesFilesAndIndex() async throws {
        let store = try SnapshotStore(root: tempDir())
        let now = Date()
        // 40 snapshots, one a day back from now
        for i in 0..<40 { try await store.add(try SnapshotStore.prepare(request(now.addingTimeInterval(-Double(i) * 86_400 - 1), frame: smallFrame))) }
        let byAge = try await store.prune(RetentionPolicy(maxAgeDays: 30, maxCount: 2000), now: now)
        #expect(byAge.count == 10) // days 30…39 (each 1 s older than a whole number of days)
        #expect(try await store.all().count == 30)
        let byCount = try await store.prune(RetentionPolicy(maxAgeDays: 30, maxCount: 25), now: now)
        #expect(byCount.count == 5)
        let left = try await store.all()
        #expect(left.count == 25 && left.allSatisfy { now.timeIntervalSince($0.date) < 25 * 86_400 })
        // every remaining file is there; no deleted file is
        let files = try FileManager.default.subpathsOfDirectory(atPath: store.root.path).filter { $0.hasSuffix(".jpg") }
        #expect(files.count == 50)
        #expect(try await store.prune(RetentionPolicy(maxAgeDays: 30, maxCount: 25), now: now).isEmpty)
    }

    @Test func reconcileRemovesOrphansBothWays() async throws {
        let root = tempDir()
        let store = try SnapshotStore(root: root)
        let a = try SnapshotStore.prepare(request(Date(), frame: smallFrame))
        let b = try SnapshotStore.prepare(request(Date().addingTimeInterval(-5), frame: smallFrame))
        try await store.add(a)
        try await store.add(b)
        try FileManager.default.removeItem(at: store.url(b.info.imagePath))      // index entry without its image
        let strayDay = root.appending(path: "2020-01-01", directoryHint: .isDirectory)  // files without index entries
        try FileManager.default.createDirectory(at: strayDay, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: strayDay.appending(path: "\(UUID().uuidString).jpg"))
        try Data([1]).write(to: root.appending(path: a.info.day).appending(path: "\(UUID().uuidString)_crop.jpg"))
        let fixed = try await store.reconcile()
        #expect(fixed.entries == 1 && fixed.files == 2)
        #expect(try await store.all().map(\.id) == [a.info.id])
        #expect(!FileManager.default.fileExists(atPath: strayDay.path))
        #expect(!FileManager.default.fileExists(atPath: store.url(b.info.cropPath).path))
        #expect(FileManager.default.fileExists(atPath: root.appending(path: SnapshotStore.indexFileName).path)) // index untouched
    }

    /// An entry whose crop is gone is dropped too (Export needs both files); its full image goes with it.
    @Test func reconcileDropsAnEntryWithoutItsCrop() async throws {
        let store = try SnapshotStore(root: tempDir())
        let a = try SnapshotStore.prepare(request(Date(), frame: smallFrame))
        let b = try SnapshotStore.prepare(request(Date().addingTimeInterval(-5), frame: smallFrame))
        try await store.add(a)
        try await store.add(b)
        try FileManager.default.removeItem(at: store.url(b.info.cropPath))
        let fixed = try await store.reconcile()
        #expect(fixed.entries == 1 && fixed.files == 0) // delete() removes the image with the entry
        #expect(try await store.all().map(\.id) == [a.info.id])
        #expect(!FileManager.default.fileExists(atPath: store.url(b.info.imagePath).path))
    }

    /// Phase 5 acceptance (part): 100 events at 1080p — save time, index load and grid thumbnails.
    @Test func hundredEventsStayFast() async throws {
        let store = try SnapshotStore(root: tempDir())
        let frame = Frame(pixelBuffer: try toNV12(try loadBGRA("people_pigeons.jpg")), pts: .invalid)
        let now = Date()
        let t0 = ContinuousClock.now
        for i in 0..<100 { try await store.add(try SnapshotStore.prepare(request(now.addingTimeInterval(-Double(i) * 3600), frame: frame))) }
        let save = (ContinuousClock.now - t0).seconds / 100
        let t1 = ContinuousClock.now
        let all = try await store.all()
        let load = (ContinuousClock.now - t1).seconds
        let t2 = ContinuousClock.now
        let cache = ThumbnailCache()
        for s in all { #expect(await cache.load(store.url(s.imagePath), key: s.id.uuidString) != nil) }
        let thumbs = (ContinuousClock.now - t2).seconds / 100
        let t3 = ContinuousClock.now
        for s in all { #expect(cache.cached(s.id.uuidString) != nil) }
        let cached = (ContinuousClock.now - t3).seconds
        print("100 snapshots: save \(Int(save * 1000)) ms each, index load \(Int(load * 1000)) ms, thumbnail \(String(format: "%.1f", thumbs * 1000)) ms each, cached lookups \(String(format: "%.2f", cached * 1000)) ms total")
        #expect(all.count == 100 && Set(all.map(\.day)).count >= 5)
        #expect(load < 0.5)
        #expect(thumbs < 0.05)
        #expect(cached < 0.01)
        #expect(save < 0.5)
    }
}

// MARK: - Wiring (main actor)

@Suite("Library wiring", .serialized)
@MainActor
struct LibraryWiringTests {
    struct Setup {
        let camera: CameraController
        let detection: DetectionController
        let library: LibraryController
    }

    func setup(zones: [Zone]) throws -> Setup {
        let dir = tempDir("wiring")
        let camera = CameraController(store: SettingsStore(fileURL: dir.appending(path: "settings.json")))
        camera.updateSettings { $0.zones = zones }
        let detection = DetectionController(camera: camera, runner: ModelRunner())
        let library = LibraryController(camera: camera, detection: detection, soundName: { _ in "Two-tone doorbell" },
                                        store: try SnapshotStore(root: dir.appending(path: "Snapshots")))
        detection.onSnapshot = { [weak library] e, f in library?.capture(e, frame: f) }
        return Setup(camera: camera, detection: detection, library: library)
    }

    func waitForSaves(_ lib: LibraryController, count: Int) async throws {
        for _ in 0..<300 where lib.snapshots.count < count || lib.saving > 0 { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// PRD §6: a snapshot only "each time a zone plays a sound" (Phase 4 known issue).
    @Test func snapshotOnlyWhenTheSoundPlays() async throws {
        let zone = rectZone("Gate", 0, 0.5, 0.5, 0.5)
        let s = try setup(zones: [zone])
        let frame = Frame(pixelBuffer: solidBGRA(width: 320, height: 180, b: 1, g: 2, r: 3), pts: .invalid)
        var decisions: [AlarmPolicy.Decision] = [.disarmed, .muted, .alreadyPlaying, .play]
        s.detection.onTrigger = { _ in decisions.removeFirst() }
        for _ in 0..<4 { s.detection.handle(event(zone: zone), snapshot: frame) }
        try await waitForSaves(s.library, count: 1)
        try await Task.sleep(for: .milliseconds(100))
        #expect(s.library.snapshots.count == 1)
        #expect(s.library.snapshots.first?.soundName == "Two-tone doorbell")
        #expect(s.detection.activity[zone.id]?.count == 4) // every trigger still counted
    }

    @Test func deleteRemovesFromListAndDisk() async throws {
        let zone = rectZone("Gate", 0, 0.5, 0.5, 0.5)
        let s = try setup(zones: [zone])
        let frame = Frame(pixelBuffer: solidBGRA(width: 320, height: 180, b: 1, g: 2, r: 3), pts: .invalid)
        for i in 0..<5 { s.library.capture(event(zone: zone, date: Date().addingTimeInterval(-Double(i))), frame: frame) }
        try await waitForSaves(s.library, count: 5)
        let doomed = Set(s.library.snapshots.prefix(3).map(\.id))
        let urls = s.library.snapshots.prefix(3).flatMap { [s.library.url($0)!, s.library.cropURL($0)!] }
        s.library.delete(doomed)
        for _ in 0..<200 where s.library.snapshots.count > 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(s.library.snapshots.count == 2 && s.library.snapshots.allSatisfy { !doomed.contains($0.id) })
        #expect(urls.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        #expect(s.library.totalBytes > 0)
    }

    /// Phase 5 acceptance: "Not a person" suppresses a repeated stationary false positive.
    /// The fixture photo (people standing still) plays the part of a statue that keeps firing.
    @Test func notAPersonSuppressesARepeatedStationaryFalsePositive() async throws {
        let zone = rectZone("Square", 0, 0.45, 0.55, 0.55)
        let s = try setup(zones: [zone])
        let runner = ModelRunner()
        try await runner.load(from: .main, computeUnits: .cpuAndNeuralEngine)
        let pb = try toNV12(try loadBGRA("people_pigeons.jpg"))
        var filters = FilterSettings.strict
        filters.cooldownSeconds = 5 // the statue re-fires every 5 s instead of 30 (shorter test)
        filters.rearmAfterSeconds = 1
        s.camera.updateSettings { $0.filters = filters }

        /// 20 s of a still scene at 5 fps through the real chain; returns the events.
        func run() async throws -> [TriggerEvent] {
            let p = FrameProcessor(runner: runner, config: EngineConfig(s.camera.settings))
            let t0 = ContinuousClock.now
            var events: [TriggerEvent] = []
            for i in 0..<100 {
                let frame = Frame(pixelBuffer: pb, pts: .invalid, receivedAt: t0 + .milliseconds(200 * i))
                let out = try await p.process(frame, fullRes: nil)
                for e in out.engine.events {
                    events.append(e)
                    s.detection.onTrigger = { _ in .play }
                    s.detection.handle(e, snapshot: frame)
                }
            }
            return events
        }

        let before = try await run()
        #expect(before.count >= 3) // fires again and again: the "repeated" false positive
        try await waitForSaves(s.library, count: before.count)
        #expect(s.library.snapshots.count == before.count)

        // the owner presses "Not a person" on each distinct box in the library (one per still "person" that fired)
        var marked = 0
        for snap in s.library.snapshots where !s.camera.settings.falsePositives.contains(where: { Geometry.iou($0.rect, snap.box) >= 0.6 }) {
            s.library.setNotPerson(snap, true)
            marked += 1
        }
        #expect(marked >= 1 && s.camera.settings.falsePositives.count == marked)
        #expect(s.camera.settings.falsePositives.allSatisfy { $0.snapshotID != nil && $0.zoneName == "Square" })
        #expect(EngineConfig(s.camera.settings).falsePositives.count == marked) // reaches the engine
        #expect(s.library.snapshots.filter(\.notPerson).count == marked)

        var after = try await run()
        // a still box elsewhere in the zone may fire once it is the best candidate left: mark it too, like the owner would
        var rounds = 0
        while !after.isEmpty && rounds < 10 {
            try await waitForSaves(s.library, count: s.library.snapshots.count)
            for e in after where !s.camera.settings.falsePositives.contains(where: { Geometry.iou($0.rect, e.rect) >= 0.6 }) {
                if let snap = s.library.snapshots.first(where: { $0.box == e.rect }) { s.library.setNotPerson(snap, true) }
            }
            after = try await run()
            rounds += 1
        }
        print("not a person: \(before.count) triggers before, \(s.camera.settings.falsePositives.count) boxes marked, \(after.count) after (\(rounds) extra rounds)")
        #expect(after.isEmpty)
        // none of the marked boxes ever fired again after being marked
        for fp in s.camera.settings.falsePositives { #expect(!after.contains { Geometry.iou($0.rect, fp.rect) >= 0.6 }) }

        // undo on one snapshot takes its box out of the list again
        let marked1 = s.library.snapshots.first { $0.notPerson }
        let one = try #require(marked1)
        s.library.setNotPerson(one, false)
        #expect(!s.camera.settings.falsePositives.contains { $0.snapshotID == one.id })
        s.library.clearFalsePositives()
        #expect(s.camera.settings.falsePositives.isEmpty && s.library.snapshots.allSatisfy { !$0.notPerson })
    }
}
