// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import SwiftData

/// The snapshot library on disk (ARCHITECTURE.md Library): JPEGs in
/// `Application Support/NotifyMotion/Snapshots/<yyyy-MM-dd>/` and a SwiftData index next to them.
/// An actor with its own SwiftData context; callers get `SnapshotInfo` value copies.
/// Rendering (the slow part) happens before `add`, outside the actor (`prepare`).
actor SnapshotStore: ModelActor {
    nonisolated let modelContainer: ModelContainer
    nonisolated let modelExecutor: any ModelExecutor
    nonisolated let root: URL

    static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "NotifyMotion", directoryHint: .isDirectory).appending(path: "Snapshots", directoryHint: .isDirectory)
    }

    static let indexFileName = "index.store"

    init(root: URL = SnapshotStore.defaultRoot) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let config = ModelConfiguration(url: root.appending(path: Self.indexFileName), cloudKitDatabase: .none)
        let container = try ModelContainer(for: SnapshotRecord.self, configurations: config)
        self.root = root
        modelContainer = container
        modelExecutor = DefaultSerialModelExecutor(modelContext: ModelContext(container))
    }

    /// A rendered snapshot, ready to be written.
    struct Prepared: Sendable {
        var info: SnapshotInfo
        var annotated: Data
        var crop: Data
    }

    /// Draws and encodes the JPEGs (30–60 ms for 1080p). Call off the main actor.
    nonisolated static func prepare(_ r: SnapshotRequest, id: UUID = UUID(), date: Date? = nil) throws -> Prepared {
        let date = date ?? r.event.date
        let score = Double(r.event.medianScore)
        let out = try SnapshotRenderer.render(r.frame, box: r.event.rect, zonePoints: r.zonePoints, color: r.zoneColor,
                                              label: SnapshotRenderer.label(score: score, zoneName: r.event.zoneName, date: date))
        let info = SnapshotInfo(id: id, date: date, day: SnapshotInfo.dayFolder(for: date), zoneID: r.event.zoneID,
                                zoneName: r.event.zoneName, zoneColor: r.zoneColor, score: score,
                                secondLookScore: r.event.secondLookScore.map(Double.init), box: r.event.rect,
                                soundName: r.soundName, isNight: r.event.isNight, width: out.width, height: out.height,
                                bytes: out.annotated.count + out.crop.count, notPerson: false)
        return Prepared(info: info, annotated: out.annotated, crop: out.crop)
    }

    nonisolated func url(_ relativePath: String) -> URL { root.appending(path: relativePath) }

    /// Writes the files, then the index entry (a crash in between leaves files that `reconcile` removes).
    func add(_ p: Prepared) throws {
        let dir = root.appending(path: p.info.day, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try p.annotated.write(to: url(p.info.imagePath), options: .atomic)
        try p.crop.write(to: url(p.info.cropPath), options: .atomic)
        modelContext.insert(SnapshotRecord(p.info))
        try modelContext.save()
    }

    /// Newest first.
    func all() throws -> [SnapshotInfo] {
        let d = FetchDescriptor<SnapshotRecord>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        return try modelContext.fetch(d).map(\.info)
    }

    func count() throws -> Int {
        try modelContext.fetchCount(FetchDescriptor<SnapshotRecord>())
    }

    /// Deletes index entries and their files. Returns the ids actually deleted.
    @discardableResult
    func delete(_ ids: [UUID]) throws -> [UUID] {
        guard !ids.isEmpty else { return [] }
        var deleted: [UUID] = []
        var days = Set<String>()
        // batches keep the predicate's IN list small
        for chunk in stride(from: 0, to: ids.count, by: 500).map({ Array(ids[$0..<min($0 + 500, ids.count)]) }) {
            let d = FetchDescriptor<SnapshotRecord>(predicate: #Predicate { chunk.contains($0.id) })
            for r in try modelContext.fetch(d) {
                let info = r.info
                try? FileManager.default.removeItem(at: url(info.imagePath))
                try? FileManager.default.removeItem(at: url(info.cropPath))
                days.insert(info.day)
                deleted.append(info.id)
                modelContext.delete(r)
            }
        }
        try modelContext.save()
        for day in days { removeIfEmpty(day) }
        return deleted
    }

    func setNotPerson(_ id: UUID, _ on: Bool) throws {
        let d = FetchDescriptor<SnapshotRecord>(predicate: #Predicate { $0.id == id })
        guard let r = try modelContext.fetch(d).first else { return }
        r.notPerson = on
        try modelContext.save()
    }

    /// Retention job: deletes what `policy` says is too old or too many. Returns the deleted ids.
    @discardableResult
    func prune(_ policy: RetentionPolicy, now: Date = Date()) throws -> [UUID] {
        var d = FetchDescriptor<SnapshotRecord>()
        d.propertiesToFetch = [\.id, \.date]
        let items = try modelContext.fetch(d).map { RetentionPolicy.Item(id: $0.id, date: $0.date) }
        return try delete(policy.expired(items, now: now))
    }

    /// Launch check: index entries whose image or crop is gone are dropped; JPEGs and day folders the index
    /// doesn't know (a crash between writing and indexing) are deleted. Returns (entries, files) removed.
    @discardableResult
    func reconcile() throws -> (entries: Int, files: Int) {
        let fm = FileManager.default
        let records = try modelContext.fetch(FetchDescriptor<SnapshotRecord>())
        var known = Set<String>()
        var missing: [UUID] = []
        for r in records {
            let info = r.info
            if fm.fileExists(atPath: url(info.imagePath).path), fm.fileExists(atPath: url(info.cropPath).path) {
                known.insert(info.imagePath)
                known.insert(info.cropPath)
            } else {
                missing.append(info.id)
            }
        }
        let dropped = try delete(missing).count
        var files = 0
        let dayDirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for dir in dayDirs where Self.isDayFolder(dir.lastPathComponent) {
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                let rel = "\(dir.lastPathComponent)/\(f.lastPathComponent)"
                if !known.contains(rel) {
                    try? fm.removeItem(at: f)
                    files += 1
                }
            }
            removeIfEmpty(dir.lastPathComponent)
        }
        return (dropped, files)
    }

    static func isDayFolder(_ name: String) -> Bool {
        name.count == 10 && name.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil
    }

    private func removeIfEmpty(_ day: String) {
        let dir = root.appending(path: day, directoryHint: .isDirectory)
        if let items = try? FileManager.default.contentsOfDirectory(atPath: dir.path), items.allSatisfy({ $0.hasPrefix(".") }) {
            try? FileManager.default.removeItem(at: dir)
        }
    }
}
