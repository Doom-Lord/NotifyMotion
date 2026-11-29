// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics

/// Mouse logic of the zone/mask editor (PRD §4), independent of AppKit so it can be unit-tested.
/// Points are normalised (0–1, top-left origin); `scale` is the size of the video on screen in
/// points, used to turn the 8-pt hit tolerance into normalised units.
///
/// - Drawing (new shape): click to add points (max 12); click the first point or press Return to
///   close (≥ 3). Dragging on an empty canvas draws a rectangle instead.
/// - Editing (closed shape): drag a point to move it, click an edge to insert a point there,
///   Delete removes the selected point (min 3 stay).
struct PolygonEditor: Equatable, Sendable {
    enum Phase: Equatable, Sendable { case drawing, editing }

    static let tolerance: CGFloat = 8
    static let minRectSize: CGFloat = 12

    private(set) var points: [CGPoint]
    private(set) var phase: Phase
    private(set) var selected: Int?
    /// Rubber band from the last point to the mouse while drawing.
    var hover: CGPoint?
    /// Rectangle being dragged out (normalised corners).
    private(set) var rect: (start: CGPoint, end: CGPoint)?
    private var dragging: Int?

    init() {
        points = []
        phase = .drawing
    }

    init(points: [CGPoint]) {
        self.points = points
        phase = points.count >= 3 ? .editing : .drawing
    }

    static func == (a: PolygonEditor, b: PolygonEditor) -> Bool {
        a.points == b.points && a.phase == b.phase && a.selected == b.selected && a.hover == b.hover
            && a.rect?.start == b.rect?.start && a.rect?.end == b.rect?.end && a.dragging == b.dragging
    }

    /// At least 3 points, not too small or flat (the rule saved zones/masks must meet, so a finished
    /// shape is never dropped on load), edges don't cross.
    var canFinish: Bool { Geometry.isValidPolygon(points) && Geometry.isSimple(points) }
    var isEmpty: Bool { points.isEmpty && rect == nil }

    mutating func mouseDown(_ p: CGPoint, scale: CGSize) {
        let p = Geometry.clampUnit(p)
        if let i = hitVertex(p, scale: scale) {
            selected = i
            if phase == .drawing, i == 0, points.count >= 3 {
                phase = .editing   // clicked the first point: close
                hover = nil
                return
            }
            dragging = i
            return
        }
        switch phase {
        case .drawing:
            if points.isEmpty {
                rect = (p, p)      // a click adds the first point on mouse-up; a drag makes a rectangle
            } else if points.count < Zone.maxPoints {
                points.append(p)
                selected = points.count - 1
            }
        case .editing:
            if points.count < Zone.maxPoints, let edge = hitEdge(p, scale: scale) {
                points.insert(p, at: edge + 1)
                selected = edge + 1
                dragging = edge + 1
            } else {
                selected = nil
            }
        }
    }

    mutating func mouseDragged(_ p: CGPoint) {
        let p = Geometry.clampUnit(p)
        if let i = dragging {
            points[i] = p
        } else if let r = rect {
            rect = (r.start, p)
        }
    }

    mutating func mouseUp(_ p: CGPoint, scale: CGSize) {
        let p = Geometry.clampUnit(p)
        dragging = nil
        guard let r = rect else { return }
        rect = nil
        let w = abs(p.x - r.start.x) * scale.width, h = abs(p.y - r.start.y) * scale.height
        if w >= Self.minRectSize, h >= Self.minRectSize {
            let x0 = min(r.start.x, p.x), x1 = max(r.start.x, p.x), y0 = min(r.start.y, p.y), y1 = max(r.start.y, p.y)
            points = [CGPoint(x: x0, y: y0), CGPoint(x: x1, y: y0), CGPoint(x: x1, y: y1), CGPoint(x: x0, y: y1)]
            phase = .editing
            selected = nil
        } else {
            points = [r.start]
            selected = 0
        }
    }

    /// Return key / Done: close the shape. False when it can't be closed yet.
    @discardableResult
    mutating func close() -> Bool {
        guard canFinish else { return false }
        phase = .editing
        hover = nil
        return true
    }

    /// Delete key: removes the selected point (drawing: the last point when nothing is selected).
    mutating func deleteSelected() {
        if let i = selected, phase == .drawing || points.count > 3 {
            points.remove(at: i)
            selected = nil
        } else if phase == .drawing, !points.isEmpty {
            points.removeLast()
        }
    }

    func hitVertex(_ p: CGPoint, scale: CGSize) -> Int? {
        var best: (Int, CGFloat)?
        for (i, v) in points.enumerated() {
            let d = hypot((v.x - p.x) * scale.width, (v.y - p.y) * scale.height)
            if d <= Self.tolerance, d < (best?.1 ?? .infinity) { best = (i, d) }
        }
        return best?.0
    }

    /// Index of the edge (i → i+1) under `p`, closed shapes only.
    func hitEdge(_ p: CGPoint, scale: CGSize) -> Int? {
        guard phase == .editing, points.count >= 2 else { return nil }
        func px(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x * scale.width, y: q.y * scale.height) }
        var best: (Int, Double)?
        for i in 0..<points.count {
            let d = Geometry.distance(px(p), segment: px(points[i]), px(points[(i + 1) % points.count]))
            if d <= Double(Self.tolerance), d < (best?.1 ?? .infinity) { best = (i, d) }
        }
        return best?.0
    }
}
