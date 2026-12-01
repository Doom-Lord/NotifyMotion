// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics

/// Polygon and box maths for the zone. Coordinates are normalised (0–1, top-left origin),
/// the same space as `Detection.rect`. Pure functions, unit-tested.
enum Geometry {
    /// Even-odd ray casting. Points exactly on an edge may land either way (doesn't matter for feet points).
    static func contains(_ p: CGPoint, polygon: [CGPoint]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let a = polygon[i], b = polygon[j]
            if (a.y > p.y) != (b.y > p.y) {
                let x = a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x)
                if p.x < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    static func boundingRect(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Shoelace formula, absolute value.
    static func area(_ points: [CGPoint]) -> Double {
        guard points.count >= 3 else { return 0 }
        var s = 0.0
        var j = points.count - 1
        for i in 0..<points.count {
            s += Double(points[j].x * points[i].y - points[i].x * points[j].y)
            j = i
        }
        return abs(s) / 2
    }

    /// True when the box and the polygon share any area (the "Legs inside" and "Any overlap" zone rules).
    static func intersects(rect: CGRect, polygon: [CGPoint]) -> Bool {
        guard polygon.count >= 3, !rect.isEmpty else { return false }
        guard rect.intersects(boundingRect(polygon)) else { return false }
        if polygon.contains(where: { rect.contains($0) }) { return true }
        let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
        if corners.contains(where: { contains($0, polygon: polygon) }) { return true }
        for i in 0..<polygon.count {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            for k in 0..<4 where segmentsIntersect(a, b, corners[k], corners[(k + 1) % 4]) { return true }
        }
        return false
    }

    static func segmentsIntersect(_ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ p4: CGPoint) -> Bool {
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        let d1 = cross(p3, p4, p1), d2 = cross(p3, p4, p2), d3 = cross(p1, p2, p3), d4 = cross(p1, p2, p4)
        return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))
    }

    /// Smallest area (fraction of the frame) a zone may have; smaller ones are dropped on load.
    static let minPolygonArea = 0.0001

    /// What a saved zone needs: 3+ points enclosing more than `minPolygonArea`.
    static func isValidPolygon(_ points: [CGPoint]) -> Bool {
        points.count >= 3 && area(points) > minPolygonArea
    }

    /// True when no two non-adjacent edges cross (a drawable, sensible zone).
    static func isSimple(_ points: [CGPoint]) -> Bool {
        let n = points.count
        guard n >= 4 else { return n == 3 ? area(points) > 0 : false }
        for i in 0..<n {
            for j in (i + 1)..<n {
                if j == i + 1 || (i == 0 && j == n - 1) { continue } // adjacent edges share a vertex
                if segmentsIntersect(points[i], points[(i + 1) % n], points[j], points[(j + 1) % n]) { return false }
            }
        }
        return true
    }

    static func iou(_ a: CGRect, _ b: CGRect) -> Double {
        let i = a.intersection(b)
        guard !i.isNull, !i.isEmpty else { return 0 }
        let inter = Double(i.width * i.height)
        let union = Double(a.width * a.height + b.width * b.height) - inter
        return union > 0 ? inter / union : 0
    }

    /// Index of the point nearest `p` within `tolerance` (distances measured after scaling x and y by
    /// `scale`, e.g. view points per normalised unit); nil points are skipped. Editors' hit tests.
    static func nearestIndex(of points: [CGPoint?], to p: CGPoint, scale: CGSize, tolerance: CGFloat) -> Int? {
        var best: (Int, CGFloat)?
        for (i, v) in points.enumerated() {
            guard let v else { continue }
            let d = hypot((v.x - p.x) * scale.width, (v.y - p.y) * scale.height)
            if d <= tolerance, d < (best?.1 ?? .infinity) { best = (i, d) }
        }
        return best?.0
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        Double(hypot(a.x - b.x, a.y - b.y))
    }

    /// Distance from `p` to the segment a–b.
    static func distance(_ p: CGPoint, segment a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return distance(p, a) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return distance(p, CGPoint(x: a.x + t * dx, y: a.y + t * dy))
    }

    static func clampUnit(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1))
    }
}
