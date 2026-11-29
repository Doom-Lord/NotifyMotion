// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreGraphics
import CoreVideo
import Foundation
import Observation

/// Main-actor face of the snapshot library (PRD §6): saves a snapshot each time a zone plays a
/// sound, keeps the newest-first list for the Library window, deletes / exports, runs retention
/// (launch, hourly, after saves) and turns "Not a person" into a Layer 7 learned box.
/// Rendering, file I/O and SwiftData run off the main actor.
@MainActor
@Observable
final class LibraryController {
    static let retentionInterval: Duration = .seconds(3600)

    /// Newest first.
    private(set) var snapshots: [SnapshotInfo] = []
    private(set) var isLoaded = false
    private(set) var lastError: String?
    /// Snapshots being rendered/written right now.
    private(set) var saving = 0
    private(set) var lastPrune: (date: Date, deleted: Int)?

    @ObservationIgnored let thumbnails = ThumbnailCache()
    @ObservationIgnored private let store: SnapshotStore?
    @ObservationIgnored private let camera: CameraController
    @ObservationIgnored private let detection: DetectionController
    @ObservationIgnored private let soundName: (String) -> String
    @ObservationIgnored private var retentionTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    init(camera: CameraController, detection: DetectionController, soundName: @escaping (String) -> String,
         store: SnapshotStore? = nil) {
        self.camera = camera
        self.detection = detection
        self.soundName = soundName
        if let store {
            self.store = store
        } else {
            do {
                self.store = try SnapshotStore()
            } catch {
                Log.library.error("snapshot library unavailable: \(error.localizedDescription, privacy: .public)")
                self.store = nil
                lastError = "The snapshot library could not be opened: \(error.localizedDescription)"
            }
        }
    }

    var settings: LibrarySettings { camera.settings.library }
    var totalBytes: Int { snapshots.reduce(0) { $0 + $1.bytes } }

    func start() {
        guard !started, let store else { return }
        started = true
        Task {
            do {
                let start = ContinuousClock.now
                let fixed = try await store.reconcile()
                if fixed.entries + fixed.files > 0 {
                    Log.library.notice("library check: dropped \(fixed.entries, privacy: .public) entries without files, deleted \(fixed.files, privacy: .public) unindexed files")
                }
                await prune()
                snapshots = try await store.all()
                isLoaded = true
                Log.library.notice("library: \(self.snapshots.count, privacy: .public) snapshots, \(Self.megabytes(self.totalBytes), privacy: .public), loaded in \(Self.ms(ContinuousClock.now - start), privacy: .public)")
            } catch {
                fail("load", error)
            }
        }
        retentionTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.retentionInterval)
                await self?.prune()
            }
        }
    }

    func url(_ s: SnapshotInfo) -> URL? { store?.url(s.imagePath) }
    func cropURL(_ s: SnapshotInfo) -> URL? { store?.url(s.cropPath) }
    var folderURL: URL? { store?.root }

    // MARK: - Saving (PRD §6: each time a zone plays a sound)

    /// Called by `DetectionController` right after the zone's sound started (decision `.play`).
    func capture(_ e: TriggerEvent, frame: Frame) {
        guard let store else { return }
        let zone = camera.settings.allZones.first { $0.id == e.zoneID }
        let req = SnapshotRequest(event: e, zoneColor: zone?.color ?? .orange, zonePoints: zone?.points ?? [],
                                  soundName: zone.map { soundName($0.sound.soundID) } ?? "", frame: frame)
        saving += 1
        Task.detached(priority: .utility) { [weak self] in
            let start = ContinuousClock.now
            do {
                let p = try SnapshotStore.prepare(req)
                try await store.add(p)
                let ms = Self.ms(ContinuousClock.now - start)
                Log.library.notice("snapshot \(e.zoneName, privacy: .public) \(p.info.width, privacy: .public)x\(p.info.height, privacy: .public), \(p.info.bytes / 1024, privacy: .public) KB, saved in \(ms, privacy: .public) (\(String(format: "%.0f", (start - e.at).seconds * 1000), privacy: .public) ms after the trigger)")
                await self?.added(p.info)
            } catch {
                await self?.fail("save", error)
                await self?.doneSaving()
            }
        }
    }

    private func added(_ s: SnapshotInfo) async {
        saving -= 1
        let i = snapshots.firstIndex { $0.date < s.date } ?? snapshots.count
        snapshots.insert(s, at: i)
        if let max = settings.policy.maxCount, snapshots.count > max { await prune() }
    }

    private func doneSaving() { saving -= 1 }

    // MARK: - Retention

    func prune() async {
        guard let store else { return }
        do {
            let deleted = try await store.prune(settings.policy)
            lastPrune = (Date(), deleted.count)
            if !deleted.isEmpty {
                let gone = Set(deleted)
                snapshots.removeAll { gone.contains($0.id) }
                Log.library.notice("retention (\(self.policyLabel, privacy: .public)): deleted \(deleted.count, privacy: .public) snapshots, \(self.snapshots.count, privacy: .public) left")
            }
        } catch {
            fail("retention", error)
        }
    }

    var policyLabel: String {
        let p = settings.policy
        return [p.maxAgeDays.map { "\($0) days" }, p.maxCount.map { "\($0) snapshots" }].compactMap { $0 }.joined(separator: " / ")
    }

    func updateSettings(_ change: (inout LibrarySettings) -> Void) {
        camera.updateSettings { s in
            change(&s.library)
            s.library = s.library.sanitized()
        }
        Task { await prune() }
    }

    // MARK: - Delete / export

    func delete(_ ids: Set<UUID>) {
        guard let store, !ids.isEmpty else { return }
        Task {
            do {
                let deleted = Set(try await store.delete(Array(ids)))
                snapshots.removeAll { deleted.contains($0.id) }
                Log.library.notice("deleted \(deleted.count, privacy: .public) snapshots")
            } catch {
                fail("delete", error)
            }
        }
    }

    /// Asks for a folder (save panel = consent, `files.user-selected.read-write`) and copies the
    /// annotated JPEG + crop of each snapshot there with readable names.
    func export(_ items: [SnapshotInfo]) {
        guard let store, !items.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export"
        panel.message = "Choose a folder for \(items.count == 1 ? "the snapshot" : "\(items.count) snapshots") (full frame + crop)."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let root = store.root
        Task.detached(priority: .userInitiated) { [weak self] in
            var copied = 0
            var failure: (any Error)?
            for s in items {
                let base = Self.exportName(s)
                for (rel, suffix) in [(s.imagePath, ""), (s.cropPath, " crop")] {
                    do {
                        try FileManager.default.copyItem(at: root.appending(path: rel), to: Self.free(folder, base + suffix, "jpg"))
                        copied += 1
                    } catch {
                        failure = error
                    }
                }
            }
            Log.library.notice("exported \(copied, privacy: .public) files")
            if let failure { await self?.fail("export", failure) }
        }
    }

    func revealInFinder(_ items: [SnapshotInfo]) {
        let urls = items.compactMap(url)
        if urls.isEmpty, let folderURL { NSWorkspace.shared.activateFileViewerSelecting([folderURL]) } else {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    }

    nonisolated static func exportName(_ s: SnapshotInfo) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let zone = s.zoneName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(f.string(from: s.date)) \(zone)"
    }

    /// `folder/name.ext`, or `name 2.ext`… if that exists.
    nonisolated static func free(_ folder: URL, _ name: String, _ ext: String) -> URL {
        var url = folder.appending(path: "\(name).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(name) \(n).\(ext)")
            n += 1
        }
        return url
    }

    // MARK: - "Not a person" (DETECTION_AND_PIGEONS.md Layer 7)

    func setNotPerson(_ s: SnapshotInfo, _ on: Bool) {
        if on {
            guard !camera.settings.falsePositives.contains(where: { $0.snapshotID == s.id }) else { return }
            detection.addFalsePositive(LearnedFalsePositive(rect: s.box, added: Date(), snapshotID: s.id,
                                                            zoneName: s.zoneName, snapshotDate: s.date,
                                                            source: camera.settings.sourceKind(ofZone: s.zoneID) ?? camera.settings.source))
            Log.library.notice("not a person: \(s.zoneName, privacy: .public) box \(String(format: "%.3f,%.3f %.3fx%.3f", s.box.minX, s.box.minY, s.box.width, s.box.height), privacy: .public) → learned false positives \(self.camera.settings.falsePositives.count, privacy: .public)")
        } else {
            detection.removeFalsePositives { $0.snapshotID == s.id }
        }
        mark([s.id], on)
    }

    /// Settings → Library: forget one learned box (and unmark its snapshot).
    func removeFalsePositive(_ fp: LearnedFalsePositive) {
        detection.removeFalsePositives { $0.id == fp.id }
        if let id = fp.snapshotID { mark([id], false) }
    }

    func clearFalsePositives() {
        let ids = camera.settings.falsePositives.compactMap(\.snapshotID)
        detection.clearFalsePositives()
        mark(ids, false)
    }

    func snapshot(_ id: UUID?) -> SnapshotInfo? {
        guard let id else { return nil }
        return snapshots.first { $0.id == id }
    }

    private func mark(_ ids: [UUID], _ on: Bool) {
        for id in ids {
            if let i = snapshots.firstIndex(where: { $0.id == id }) { snapshots[i].notPerson = on }
        }
        guard let store else { return }
        Task {
            do {
                for id in ids { try await store.setNotPerson(id, on) }
            } catch {
                fail("mark", error)
            }
        }
    }

    // MARK: - Helpers

    private func fail(_ what: String, _ error: any Error) {
        Log.library.error("library \(what, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        lastError = "Snapshot \(what) failed: \(error.localizedDescription)"
    }

    func dismissError() { lastError = nil }

    nonisolated static func ms(_ d: Duration) -> String { String(format: "%.0f ms", d.seconds * 1000) }

    nonisolated static func megabytes(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    #if DEBUG
    // MARK: - Debug: simulated events (Phase 5 acceptance: 100 events → library stays smooth)

    /// Saves `count` snapshots from the current preview frame (or a test pattern) with random
    /// boxes, spread over the last `days` days, then runs retention. Debug builds only.
    func simulate(count: Int = 100, days: Double = 40) {
        guard let store else { return }
        let frame = camera.previewHub.latest ?? Self.testPattern()
        guard let frame else { return }
        var zones = camera.settings.zones.map { ($0.id, $0.name, $0.color, $0.points) }
        if zones.isEmpty {
            zones = [(UUID(), "Zone 1", .orange, [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.5, y: 0.95), CGPoint(x: 0.1, y: 0.95)])]
        }
        let now = Date()
        saving += count
        Log.library.notice("simulating \(count, privacy: .public) events over \(Int(days), privacy: .public) days on a \(frame.width, privacy: .public)x\(frame.height, privacy: .public) frame")
        Task.detached(priority: .utility) { [weak self] in
            let start = ContinuousClock.now
            var rng = SystemRandomNumberGenerator()
            for i in 0..<count {
                let z = zones[i % zones.count]
                let h = Double.random(in: 0.12...0.4, using: &rng)
                let box = CGRect(x: Double.random(in: 0...(1 - h * 0.4), using: &rng), y: Double.random(in: 0...(1 - h), using: &rng),
                                 width: h * 0.4, height: h)
                let date = now.addingTimeInterval(-days * 86_400 * Double(i) / Double(count))
                let e = TriggerEvent(zoneID: z.0, zoneName: z.1, trackID: 1000 + i, at: .now, date: date, rect: box,
                                     medianScore: Float.random(in: 0.7...0.97, using: &rng), secondLookScore: 0.9, isNight: false)
                let req = SnapshotRequest(event: e, zoneColor: z.2, zonePoints: z.3, soundName: "Simulated", frame: frame)
                do {
                    let p = try SnapshotStore.prepare(req)
                    try await store.add(p)
                    await self?.added(p.info)
                } catch {
                    await self?.fail("simulate", error)
                    await self?.doneSaving()
                }
            }
            Log.library.notice("simulated \(count, privacy: .public) events in \(Self.ms(ContinuousClock.now - start), privacy: .public)")
            await self?.prune()
        }
    }

    private static func testPattern() -> Frame? {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        if let base = CVPixelBufferGetBaseAddress(pb) {
            let row = CVPixelBufferGetBytesPerRow(pb)
            let p = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<1080 {
                for x in stride(from: 0, to: 1920 * 4, by: 4) {
                    p[y * row + x] = UInt8(y * 255 / 1080); p[y * row + x + 1] = 90; p[y * row + x + 2] = UInt8(x * 255 / 7680); p[y * row + x + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        return Frame(pixelBuffer: pb, pts: .invalid)
    }
    #endif
}

/// Grid thumbnails: decoded at reduced size off the main actor, kept in an `NSCache`.
final class ThumbnailCache: @unchecked Sendable {
    final class Box: @unchecked Sendable {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    static let maxPixels = 480
    private let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 600
        return c
    }()

    func cached(_ key: String) -> CGImage? { cache.object(forKey: key as NSString)?.image }

    func load(_ url: URL, key: String, maxPixels: Int = ThumbnailCache.maxPixels) async -> CGImage? {
        if let hit = cached(key) { return hit }
        let box = await Task.detached(priority: .userInitiated) {
            SnapshotRenderer.thumbnail(of: url, maxPixels: maxPixels).map(Box.init)
        }.value
        if let box { cache.setObject(box, forKey: key as NSString) }
        return box?.image
    }
}
