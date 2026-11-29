// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// A detection zone (PRD §4): a polygon on the ground where people walk. Max 2.
/// Rules left nil use the global defaults in `FilterSettings` (Settings → Advanced).
struct Zone: Codable, Equatable, Sendable, Identifiable {
    static let maxCount = 2
    static let maxPoints = 12

    var id = UUID()
    var name: String
    var color: ZoneColor
    var enabled = true
    /// Normalised (0–1, top-left origin) so it survives resolution changes and maps between streams.
    var points: [CGPoint]
    /// Feet point (default, PRD §4) or any overlap of the box with the polygon.
    var rule: ZoneRule = .feet
    // Per-zone overrides (nil = default)
    var threshold: Double?
    var minHeight: Double?
    var persistenceFrames: Int?
    var minDwellSeconds: Double?
    var cooldownSeconds: Double?
    /// Sound, volume, playback mode and optional own output device (PRD §5).
    var sound = ZoneSound()

    var hasOverrides: Bool {
        threshold != nil || minHeight != nil || persistenceFrames != nil || minDwellSeconds != nil || cooldownSeconds != nil
    }

    mutating func clearOverrides() {
        threshold = nil; minHeight = nil; persistenceFrames = nil; minDwellSeconds = nil; cooldownSeconds = nil
    }

    var isValid: Bool { points.count >= 3 && Geometry.area(points) > 0.0001 }
}

enum ZoneRule: String, Codable, Sendable, CaseIterable, Identifiable {
    case feet
    case anyOverlap
    var id: String { rawValue }
    var label: String {
        switch self {
        case .feet: "Feet inside"
        case .anyOverlap: "Any overlap"
        }
    }
}

enum ZoneColor: String, Codable, Sendable, CaseIterable, Identifiable {
    case orange, blue, purple, yellow, pink, teal
    var id: String { rawValue }
    /// sRGB components.
    var rgb: (r: Double, g: Double, b: Double) {
        switch self {
        case .orange: (1.00, 0.58, 0.00)
        case .blue: (0.04, 0.52, 1.00)
        case .purple: (0.69, 0.32, 0.87)
        case .yellow: (1.00, 0.84, 0.04)
        case .pink: (1.00, 0.22, 0.37)
        case .teal: (0.19, 0.69, 0.78)
        }
    }
}

/// Where pigeons sit (ledges, wires, feeders): a detection whose feet point is inside is ignored
/// (DETECTION_AND_PIGEONS.md Layer 1). Max 4.
struct IgnoreMask: Codable, Equatable, Sendable, Identifiable {
    static let maxCount = 4

    var id = UUID()
    var name: String
    var enabled = true
    var points: [CGPoint]

    var isValid: Bool { points.count >= 3 && Geometry.area(points) > 0.0001 }
}

/// Layer 7: a box the user marked "Not a person" on a snapshot (normalised, top-left origin).
struct LearnedFalsePositive: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    var rect: CGRect
    var added: Date
    /// The snapshot it came from (it may have been deleted since) and its zone, for Settings → Library.
    var snapshotID: UUID?
    var zoneName: String?
    var snapshotDate: Date?
    /// The picture the box is in (v1.1). Older boxes were all learned on the IP camera.
    var source: AppSettings.SourceKind = .rtsp
}

extension Zone {
    /// Tolerant decoding: a bad field takes its default instead of dropping the zone.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        name = c.value(.name, "Zone")
        color = c.value(.color, .orange)
        enabled = c.value(.enabled, true)
        points = c.value(.points, [])
        rule = c.value(.rule, .feet)
        threshold = c.optional(.threshold)
        minHeight = c.optional(.minHeight)
        persistenceFrames = c.optional(.persistenceFrames)
        minDwellSeconds = c.optional(.minDwellSeconds)
        cooldownSeconds = c.optional(.cooldownSeconds)
        sound = c.value(.sound, ZoneSound())
    }
}

extension LearnedFalsePositive {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        rect = try c.decode(CGRect.self, forKey: .rect)
        added = c.value(.added, Date(timeIntervalSince1970: 0))
        snapshotID = c.optional(.snapshotID)
        zoneName = c.optional(.zoneName)
        snapshotDate = c.optional(.snapshotDate)
        source = c.value(.source, .rtsp)
    }
}

extension IgnoreMask {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        name = c.value(.name, "Mask")
        enabled = c.value(.enabled, true)
        points = c.value(.points, [])
    }
}

extension KeyedDecodingContainer {
    /// Decodes `key`, or returns `fallback` when it is missing or invalid (tolerant settings decoding).
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }

    func optional<T: Decodable>(_ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }
}
