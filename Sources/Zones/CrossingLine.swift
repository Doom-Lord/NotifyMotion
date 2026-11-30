// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation

/// Something that plays a sound when it fires: the zone or the line (PRD §5).
protocol AlarmSource: Sendable {
    /// "zone" / "line", for help texts.
    static var kindName: String { get }
    var id: UUID { get }
    var name: String { get }
    var sound: ZoneSound { get set }
}

extension Zone: AlarmSource {
    static var kindName: String { "zone" }
}

/// The crossing line (PRD §4): a segment `start` (P1) → `end` (P2), normalised. A person fires
/// it when their feet point moves from one side to the other across the segment.
///
/// Sides: **A** is on the left of P1 → P2 as seen on the picture, **B** on the right. A line drawn left to
/// right therefore has A above it and B below it.
struct CrossingLine: Codable, Equatable, Sendable, Identifiable, AlarmSource {
    /// Which crossings fire.
    enum Direction: String, Codable, Sendable, CaseIterable, Identifiable {
        case both, aToB, bToA
        var id: String { rawValue }
        var label: String {
            switch self {
            case .both: "Both ways"
            case .aToB: "A → B"
            case .bToA: "B → A"
            }
        }

        func matches(_ c: Crossing) -> Bool {
            switch self {
            case .both: true
            case .aToB: c == .aToB
            case .bToA: c == .bToA
            }
        }
    }

    /// One crossing that happened.
    enum Crossing: String, Codable, Sendable, Hashable {
        case aToB, bToA
        var label: String { self == .aToB ? "A→B" : "B→A" }
    }

    enum Side: Sendable, Equatable { case a, b }

    /// Drawn in this colour on the preview and on snapshots.
    static let color = ZoneColor.blue
    static var kindName: String { "line" }
    static let cooldownRange: ClosedRange<Double> = 0...600
    static let defaultCooldown = 10.0
    /// Shortest line that is kept (fraction of the frame).
    static let minLength = 0.02

    var id = UUID()
    var name: String
    var enabled = true
    /// P1 and P2, normalised (0–1, top-left origin).
    var start: CGPoint
    var end: CGPoint
    var direction = Direction.both
    /// Own minimum person score; nil = the global one (`FilterSettings.minScore`).
    var minScore: Double?
    /// Quiet time after it fires.
    var cooldownSeconds = CrossingLine.defaultCooldown
    var sound = ZoneSound()

    init(id: UUID = UUID(), name: String = "Line", start: CGPoint, end: CGPoint, direction: Direction = .both) {
        self.id = id
        self.name = name
        self.start = start
        self.end = end
        self.direction = direction
    }

    var isValid: Bool { Self.isValid(start, end) }

    static func isValid(_ a: CGPoint, _ b: CGPoint) -> Bool {
        Geometry.distance(a, b) >= minLength
    }

    /// Cross product of P1→P2 with P1→p: < 0 on side A, > 0 on side B, 0 on the line (y points down).
    func cross(_ p: CGPoint) -> Double {
        Double((end.x - start.x) * (p.y - start.y) - (end.y - start.y) * (p.x - start.x))
    }

    /// Nil exactly on the (infinite) line.
    func side(of p: CGPoint) -> Side? {
        let c = cross(p)
        return c < 0 ? .a : c > 0 ? .b : nil
    }

    /// The crossing made by moving from `a` to `b`, if that move goes across the segment (touching an
    /// endpoint counts). Points exactly on the line have no side: no crossing (the tracker keeps the
    /// last point that had a side instead).
    func crossing(from a: CGPoint, to b: CGPoint) -> Crossing? {
        let ca = cross(a), cb = cross(b)
        guard (ca < 0 && cb > 0) || (ca > 0 && cb < 0) else { return nil }
        // where the move meets the line, as a position along P1 → P2 (0…1 = on the segment)
        let u = ca / (ca - cb)
        let x = Double(a.x) + u * Double(b.x - a.x), y = Double(a.y) + u * Double(b.y - a.y)
        let dx = Double(end.x - start.x), dy = Double(end.y - start.y)
        let t = ((x - Double(start.x)) * dx + (y - Double(start.y)) * dy) / (dx * dx + dy * dy)
        guard t >= -1e-9, t <= 1 + 1e-9 else { return nil }
        return ca < 0 ? .aToB : .bToA
    }

    /// Endpoints clamped into the picture, override and cooldown in range.
    func sanitized() -> CrossingLine {
        var l = self
        l.start = Geometry.clampUnit(l.start)
        l.end = Geometry.clampUnit(l.end)
        l.minScore = l.minScore.map(FilterSettings.clampScore)
        l.cooldownSeconds = l.cooldownSeconds.isFinite
            ? min(max(l.cooldownSeconds, Self.cooldownRange.lowerBound), Self.cooldownRange.upperBound) : Self.defaultCooldown
        l.sound = l.sound.sanitized()
        return l
    }
}

extension CrossingLine {
    /// Tolerant decoding: a bad field takes its default instead of dropping the line.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        name = c.value(.name, "Line")
        enabled = c.value(.enabled, true)
        start = c.value(.start, .zero)
        end = c.value(.end, .zero)
        direction = c.value(.direction, .both)
        minScore = c.optional(.minScore)
        cooldownSeconds = c.value(.cooldownSeconds, Self.defaultCooldown)
        sound = c.value(.sound, ZoneSound())
    }
}

/// Where to draw the direction arrow and the "A" / "B" labels, in any y-down space (view points or image
/// pixels): pass the endpoints already scaled to it.
struct LineMarks: Equatable {
    /// Arrows (tail → head) across the middle of the line: one for A→B or B→A, two for both ways.
    var arrows: [(tail: CGPoint, head: CGPoint)]
    var aLabel: CGPoint
    var bLabel: CGPoint

    static func == (l: LineMarks, r: LineMarks) -> Bool {
        l.aLabel == r.aLabel && l.bLabel == r.bLabel && l.arrows.map(\.tail) == r.arrows.map(\.tail) && l.arrows.map(\.head) == r.arrows.map(\.head)
    }

    /// `length`: arrow length; labels sit a bit further out.
    init(_ p1: CGPoint, _ p2: CGPoint, direction: CrossingLine.Direction, length: CGFloat) {
        let dx = p2.x - p1.x, dy = p2.y - p1.y
        let len = max(hypot(dx, dy), 0.0001)
        // unit normal pointing to side B (cross > 0 in a y-down space)
        let n = CGPoint(x: -dy / len, y: dx / len)
        let m = CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2)
        func at(_ k: CGFloat, along: CGFloat = 0) -> CGPoint {
            CGPoint(x: m.x + n.x * k + dx / len * along, y: m.y + n.y * k + dy / len * along)
        }
        switch direction {
        case .aToB: arrows = [(at(-length / 2), at(length / 2))]
        case .bToA: arrows = [(at(length / 2), at(-length / 2))]
        case .both:
            let gap = length * 0.35
            arrows = [(at(-length / 2, along: -gap), at(length / 2, along: -gap)),
                      (at(length / 2, along: gap), at(-length / 2, along: gap))]
        }
        aLabel = at(-length * 0.95)
        bLabel = at(length * 0.95)
    }

    /// The two short strokes of an arrow head at `head`, coming from `tail`.
    static func headStrokes(tail: CGPoint, head: CGPoint, size: CGFloat) -> (CGPoint, CGPoint) {
        let a = atan2(head.y - tail.y, head.x - tail.x)
        let s: CGFloat = .pi * 0.8
        return (CGPoint(x: head.x + size * cos(a + s), y: head.y + size * sin(a + s)),
                CGPoint(x: head.x + size * cos(a - s), y: head.y + size * sin(a - s)))
    }
}
