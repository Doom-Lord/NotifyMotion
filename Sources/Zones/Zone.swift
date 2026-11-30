// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// Something that plays a sound when it fires: the zone, or its sound on the Alarm page (PRD §5).
protocol AlarmSource: Sendable {
    /// "zone", for help texts.
    var kindName: String { get }
    var id: UUID { get }
    var name: String { get }
    var sound: ZoneSound { get set }
}

extension Zone: AlarmSource {
    var kindName: String { "zone" }
}

/// The detection zone (PRD §4): a polygon on the ground where people walk. A person counts when the
/// bottom-centre of their box (the feet point) is inside, or by the zone's `rule` their legs or any part.
struct Zone: Codable, Equatable, Sendable, Identifiable {
    static let maxPoints = 12
    /// Drawn in this colour on the preview and on snapshots.
    static let color = ZoneColor.orange
    static let cooldownRange: ClosedRange<Double> = 0...600
    /// Re-arm when empty: 0 = off (the whole cooldown always runs).
    static let rearmRange: ClosedRange<Double> = 0...60
    static let defaultRearm = 5.0

    var id = UUID()
    var name: String
    var enabled = true
    /// Normalised (0–1, top-left origin) so it survives resolution changes.
    var points: [CGPoint]
    /// When a person counts as inside (owner, 2026-11-30: feet only before, still the default).
    var rule = ZoneRule.feet
    /// Own minimum person score; nil = the global one (`FilterSettings.minScore`).
    var minScore: Double?
    /// Quiet time after it fires; it re-arms sooner once it has been empty for `rearmAfterSeconds`.
    var cooldownSeconds = 30.0
    /// The cooldown ends early once nobody has counted in the zone for this long; 0 = never early
    /// (owner, 2026-11-30: was a fixed 5 s).
    var rearmAfterSeconds = Zone.defaultRearm
    /// Sound, volume, playback mode and optional own output device (PRD §5).
    var sound = ZoneSound()

    init(id: UUID = UUID(), name: String = "Zone", points: [CGPoint]) {
        self.id = id
        self.name = name
        self.points = points
    }

    var isValid: Bool { Geometry.isValidPolygon(points) }

    /// The person counts as inside by `rule`.
    func contains(_ d: Detection) -> Bool {
        switch rule {
        case .feet: Geometry.contains(d.feetPoint, polygon: points)
        case .legs: Geometry.intersects(rect: ZoneRule.legsRect(d.rect), polygon: points)
        case .anyOverlap: Geometry.intersects(rect: d.rect, polygon: points)
        }
    }

    /// Points clamped into the picture (max 12), override and cooldown in range.
    func sanitized() -> Zone {
        var z = self
        z.points = Array(z.points.prefix(Self.maxPoints)).map(Geometry.clampUnit)
        z.minScore = z.minScore.map(FilterSettings.clampScore)
        z.cooldownSeconds = z.cooldownSeconds.isFinite ? min(max(z.cooldownSeconds, Self.cooldownRange.lowerBound), Self.cooldownRange.upperBound) : 30
        z.rearmAfterSeconds = z.rearmAfterSeconds.isFinite
            ? min(max(z.rearmAfterSeconds, Self.rearmRange.lowerBound), Self.rearmRange.upperBound) : Self.defaultRearm
        z.sound = z.sound.sanitized()
        return z
    }
}

/// When a person counts as inside the zone.
enum ZoneRule: String, Codable, Sendable, CaseIterable, Identifiable {
    /// The bottom-centre of the box is inside (default).
    case feet
    /// The lower part of the box (`legsFraction` of its height) overlaps the zone.
    case legs
    /// Any part of the box overlaps the zone.
    case anyOverlap

    /// Share of the box height, from the bottom, taken as the legs.
    static let legsFraction = 0.4

    var id: String { rawValue }
    var label: String {
        switch self {
        case .feet: "Feet inside"
        case .legs: "Legs inside"
        case .anyOverlap: "Any overlap"
        }
    }

    /// The bottom `legsFraction` of a person box.
    static func legsRect(_ r: CGRect) -> CGRect {
        let h = r.height * legsFraction
        return CGRect(x: r.minX, y: r.maxY - h, width: r.width, height: h)
    }
}

/// Snapshot colours. Only orange is drawn today, but older snapshots in the library carry the others.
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

extension Zone {
    /// Tolerant decoding: a bad field takes its default instead of dropping the zone.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        name = c.value(.name, "Zone")
        enabled = c.value(.enabled, true)
        points = c.value(.points, [])
        rule = c.value(.rule, .feet)
        minScore = c.optional(.minScore)
        cooldownSeconds = c.value(.cooldownSeconds, 30)
        rearmAfterSeconds = c.value(.rearmAfterSeconds, Self.defaultRearm)
        sound = c.value(.sound, ZoneSound())
    }
}
