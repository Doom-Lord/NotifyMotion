// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// The detection zone (PRD §4): a polygon on the ground where people walk. A person counts when the
/// bottom-centre of their box (the feet point) is inside.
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

    /// The feet point is inside the polygon.
    func contains(_ d: Detection) -> Bool { Geometry.contains(d.feetPoint, polygon: points) }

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
        minScore = c.optional(.minScore)
        cooldownSeconds = c.value(.cooldownSeconds, 30)
        rearmAfterSeconds = c.value(.rearmAfterSeconds, Self.defaultRearm)
        sound = c.value(.sound, ZoneSound())
    }
}
