// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics

/// Mouse logic of the line editor (PRD §4), independent of AppKit so it can be unit-tested. Points are
/// normalised (0–1, top-left origin); `scale` is the size of the video on screen in points.
///
/// - Drawing: click P1, then click P2 (or press at P1 and drag to P2).
/// - Editing (both points set): drag either endpoint.
struct LineEditor: Equatable, Sendable {
    enum Phase: Equatable, Sendable { case drawing, editing }

    static let tolerance = PolygonEditor.tolerance
    /// A press-and-drag shorter than this (screen points) is a click.
    static let minDrag: CGFloat = 12

    private(set) var start: CGPoint?
    private(set) var end: CGPoint?
    /// Rubber band from P1 to the mouse while drawing.
    var hover: CGPoint?
    /// The endpoint being dragged (0 = P1, 1 = P2).
    private(set) var dragging: Int?
    /// P1 was set by this press (a drag from it draws the line in one go).
    private var placedStart = false

    init() {}

    init(start: CGPoint, end: CGPoint) {
        self.start = start
        self.end = end
    }

    var phase: Phase { start != nil && end != nil ? .editing : .drawing }

    /// Both points set and far enough apart (the rule a saved line must meet).
    var canFinish: Bool {
        guard let start, let end else { return false }
        return CrossingLine.isValid(start, end)
    }

    mutating func mouseDown(_ p: CGPoint, scale: CGSize) {
        let p = Geometry.clampUnit(p)
        placedStart = false
        if let i = hitEndpoint(p, scale: scale) {
            dragging = i
            return
        }
        guard phase == .drawing else { return }
        if start == nil {
            start = p
            placedStart = true
        } else {
            end = p
            hover = nil
        }
    }

    mutating func mouseDragged(_ p: CGPoint) {
        let p = Geometry.clampUnit(p)
        switch dragging {
        case 0: start = p
        case 1: end = p
        default: if phase == .drawing, start != nil { hover = p }
        }
    }

    mutating func mouseUp(_ p: CGPoint, scale: CGSize) {
        let p = Geometry.clampUnit(p)
        dragging = nil
        if placedStart, let s = start, end == nil,
           hypot((p.x - s.x) * scale.width, (p.y - s.y) * scale.height) >= Self.minDrag {
            end = p
            hover = nil
        }
        placedStart = false
    }

    /// Undo: drawing removes P1; a finished line goes back to its P1 only.
    mutating func undo() {
        if end != nil { end = nil } else { start = nil }
        hover = nil
        dragging = nil
    }

    func hitEndpoint(_ p: CGPoint, scale: CGSize) -> Int? {
        var best: (Int, CGFloat)?
        for (i, v) in [start, end].enumerated() {
            guard let v else { continue }
            let d = hypot((v.x - p.x) * scale.width, (v.y - p.y) * scale.height)
            if d <= Self.tolerance, d < (best?.1 ?? .infinity) { best = (i, d) }
        }
        return best?.0
    }
}
