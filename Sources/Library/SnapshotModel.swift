// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation
import SwiftData

/// One saved snapshot in the SwiftData index (ARCHITECTURE.md Library). Files live next to the
/// index: `Snapshots/<day>/<id>.jpg` (annotated full frame) and `<id>_crop.jpg` (clean crop).
@Model
final class SnapshotRecord {
    #Index<SnapshotRecord>([\.date])

    @Attribute(.unique) var id: UUID
    var date: Date
    /// Folder name, "yyyy-MM-dd" in local time.
    var day: String
    var zoneID: UUID
    var zoneName: String
    var zoneColor: String
    /// Track median score (Layer 3) when it fired (the second look's score is `secondLookScore`).
    var score: Double
    var secondLookScore: Double?
    var boxX: Double
    var boxY: Double
    var boxW: Double
    var boxH: Double
    var soundName: String
    var isNight: Bool
    var width: Int
    var height: Int
    /// Bytes of both JPEGs.
    var bytes: Int
    /// "Not a person" pressed (the box is in `AppSettings.falsePositives`).
    var notPerson: Bool

    init(_ s: SnapshotInfo) {
        id = s.id
        date = s.date
        day = s.day
        zoneID = s.zoneID
        zoneName = s.zoneName
        zoneColor = s.zoneColor.rawValue
        score = s.score
        secondLookScore = s.secondLookScore
        boxX = s.box.minX
        boxY = s.box.minY
        boxW = s.box.width
        boxH = s.box.height
        soundName = s.soundName
        isNight = s.isNight
        width = s.width
        height = s.height
        bytes = s.bytes
        notPerson = s.notPerson
    }

    var info: SnapshotInfo {
        SnapshotInfo(id: id, date: date, day: day, zoneID: zoneID, zoneName: zoneName,
                     zoneColor: ZoneColor(rawValue: zoneColor) ?? .orange, score: score, secondLookScore: secondLookScore,
                     box: CGRect(x: boxX, y: boxY, width: boxW, height: boxH), soundName: soundName, isNight: isNight,
                     width: width, height: height, bytes: bytes, notPerson: notPerson)
    }
}

/// Value copy of a snapshot for the UI and other actors.
struct SnapshotInfo: Sendable, Identifiable, Hashable {
    var id: UUID
    var date: Date
    var day: String
    var zoneID: UUID
    var zoneName: String
    var zoneColor: ZoneColor
    var score: Double
    var secondLookScore: Double?
    /// Normalised person box (top-left origin).
    var box: CGRect
    var soundName: String
    var isNight: Bool
    var width: Int
    var height: Int
    var bytes: Int
    var notPerson: Bool

    var imagePath: String { "\(day)/\(id.uuidString).jpg" }
    var cropPath: String { "\(day)/\(id.uuidString)_crop.jpg" }

    static func dayFolder(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// What the zone looked like when it fired, for drawing (not stored).
    struct Annotation: Sendable {
        var zonePoints: [CGPoint]
        var label: String
    }
}

/// Everything needed to save one snapshot (built on the main actor when a sound plays).
struct SnapshotRequest: Sendable {
    var event: TriggerEvent
    var zoneColor: ZoneColor
    var zonePoints: [CGPoint]
    var soundName: String
    var frame: Frame
}
