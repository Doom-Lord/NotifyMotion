// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Observation
import SwiftUI

/// The zone or the line being drawn or edited on the preview.
@MainActor
@Observable
final class ZoneEditorModel {
    enum Target: Equatable {
        /// nil id = a new zone / line
        case zone(UUID?)
        case line(UUID?)

        var id: UUID? {
            switch self {
            case .zone(let id), .line(let id): id
            }
        }

        var isLine: Bool { if case .line = self { true } else { false } }
    }

    private(set) var target: Target?
    var editor = PolygonEditor()
    var lineEditor = LineEditor()
    private(set) var message: String?

    var isEditing: Bool { target != nil }
    var isEditingLine: Bool { target?.isLine ?? false }

    func begin(_ target: Target, points: [CGPoint] = []) {
        self.target = target
        editor = points.isEmpty ? PolygonEditor() : PolygonEditor(points: points)
        lineEditor = LineEditor()
        message = nil
    }

    func begin(line: CrossingLine?) {
        target = .line(line?.id)
        lineEditor = line.map { LineEditor(start: $0.start, end: $0.end) } ?? LineEditor()
        message = nil
    }

    /// The shape is complete enough for Done.
    var canFinish: Bool { isEditingLine ? lineEditor.canFinish : editor.canFinish }

    /// "Undo Point" applies (drawing, with a point placed).
    var canUndoPoint: Bool {
        isEditingLine ? lineEditor.phase == .drawing && lineEditor.start != nil
            : editor.phase == .drawing && !editor.points.isEmpty
    }

    func undoPoint() {
        if isEditingLine { lineEditor.undo() } else { editor.deleteSelected() }
    }

    func cancel() {
        target = nil
        message = nil
    }

    /// Saves the shape into the settings. False (with a message) when it isn't a valid polygon yet.
    @discardableResult
    func finish(_ detection: DetectionController) -> Bool {
        guard let target else { return false }
        if case .line(let id) = target { return finishLine(id, detection) }
        guard editor.canFinish else {
            message = editor.points.count < 3 ? "Add at least 3 points."
                : !Geometry.isValidPolygon(editor.points) ? "The shape is too small. Spread the points out."
                : "The edges cross. Move a point."
            return false
        }
        let points = editor.points
        switch target {
        case .zone(let id?):
            detection.updateZone { if $0?.id == id { $0?.points = points } }
        case .zone(nil):
            let zone = detection.newZone(points: points)
            detection.updateZone { $0 = zone }
            Log.zone.notice("zone added: \(points.count, privacy: .public) points")
        case .line:
            return false
        }
        self.target = nil
        message = nil
        return true
    }

    private func finishLine(_ id: UUID?, _ detection: DetectionController) -> Bool {
        guard lineEditor.canFinish, let a = lineEditor.start, let b = lineEditor.end else {
            message = lineEditor.end == nil ? "Click both ends of the line." : "The line is too short. Drag an end further."
            return false
        }
        if let id {
            detection.updateLine { if $0?.id == id { $0?.start = a; $0?.end = b } }
        } else {
            let line = detection.newLine(start: a, end: b)
            detection.updateLine { $0 = line }
            Log.zone.notice("line added")
        }
        target = nil
        message = nil
        return true
    }
}

/// The zone (semi-transparent, flashing when it fires) and the line (blue, with its direction arrow and
/// A / B sides) over the preview, each with a "Cooldown 27 s" countdown after it fires (no names: owner,
/// 2026-11-30), plus the interactive editor. Clicks pass through unless
/// something is being edited.
struct ZonesOverlay: NSViewRepresentable {
    let zone: Zone?
    let flashing: Bool
    let line: CrossingLine?
    let lineFlashing: Bool
    let zoneCooldownUntil: ContinuousClock.Instant?
    let lineCooldownUntil: ContinuousClock.Instant?
    let contentSize: CGSize
    let editorModel: ZoneEditorModel
    let detection: DetectionController

    func makeNSView(context: Context) -> ZonesNSView {
        let view = ZonesNSView()
        view.editorModel = editorModel
        view.detection = detection
        return view
    }

    func updateNSView(_ view: ZonesNSView, context: Context) {
        view.update(zone: zone, flashing: flashing, line: line, lineFlashing: lineFlashing,
                    cooldowns: (zoneCooldownUntil, lineCooldownUntil), contentSize: contentSize,
                    target: editorModel.target, editor: editorModel.editor, lineEditor: editorModel.lineEditor)
    }
}

final class ZonesNSView: NSView {
    weak var editorModel: ZoneEditorModel?
    weak var detection: DetectionController?
    private var zone: Zone?
    private var flashing = false
    private var line: CrossingLine?
    private var lineFlashing = false
    private var contentSize: CGSize = .zero
    private var target: ZoneEditorModel.Target?
    private var editor = PolygonEditor()
    private var lineEditor = LineEditor()
    private var flashTimer: Timer?
    private var flashOn = false
    /// When the zone's / the line's cooldown ends; redrawn twice a second while one is running.
    private var cooldowns: (zone: ContinuousClock.Instant?, line: ContinuousClock.Instant?) = (nil, nil)
    private var cooldownTimer: Timer?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { target != nil }

    func update(zone: Zone?, flashing: Bool, line: CrossingLine?, lineFlashing: Bool,
                cooldowns: (zone: ContinuousClock.Instant?, line: ContinuousClock.Instant?), contentSize: CGSize,
                target: ZoneEditorModel.Target?, editor: PolygonEditor, lineEditor: LineEditor) {
        let startedEditing = target != nil && self.target == nil
        if cooldowns != self.cooldowns {
            self.cooldowns = cooldowns
            updateCooldownTimer()
            needsDisplay = true
        }
        guard zone != self.zone || flashing != self.flashing || line != self.line || lineFlashing != self.lineFlashing
                || contentSize != self.contentSize || target != self.target || editor != self.editor
                || lineEditor != self.lineEditor else { return }
        self.zone = zone
        self.line = line
        self.contentSize = contentSize
        self.target = target
        self.editor = editor
        self.lineEditor = lineEditor
        if flashing != self.flashing || lineFlashing != self.lineFlashing {
            self.flashing = flashing
            self.lineFlashing = lineFlashing
            updateFlashTimer()
        }
        if startedEditing { window?.makeFirstResponder(self) }
        needsDisplay = true
    }

    private func updateFlashTimer() {
        if !flashing && !lineFlashing {
            flashTimer?.invalidate()
            flashTimer = nil
            flashOn = false
        } else if flashTimer == nil {
            flashOn = true
            flashTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.flashOn.toggle()
                    self.needsDisplay = true
                }
            }
        }
    }

    private func updateCooldownTimer() {
        if cooldowns.zone == nil && cooldowns.line == nil {
            cooldownTimer?.invalidate()
            cooldownTimer = nil
        } else if cooldownTimer == nil {
            cooldownTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsDisplay = true }
            }
        }
    }

    /// "Cooldown 27 s" while `until` is in the future, else nil.
    static func cooldownText(until: ContinuousClock.Instant?, now: ContinuousClock.Instant = .now) -> String? {
        guard let until else { return nil }
        let left = (until - now).seconds
        guard left > 0 else { return nil }
        return "Cooldown \(Int(left.rounded(.up))) s"
    }

    /// Clicks pass through unless the zone is being edited.
    override func hitTest(_ point: NSPoint) -> NSView? {
        target != nil ? super.hitTest(point) : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: Geometry

    private var video: CGRect { DetectionOverlay.videoRect(content: contentSize, in: bounds.size) }

    private func normalised(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        let v = video
        guard v.width > 0, v.height > 0 else { return .zero }
        return CGPoint(x: (p.x - v.minX) / v.width, y: (p.y - v.minY) / v.height)
    }

    private func view(_ p: CGPoint) -> CGPoint {
        let v = video
        return CGPoint(x: v.minX + p.x * v.width, y: v.minY + p.y * v.height)
    }

    // MARK: Mouse & keys (editing only)

    override func mouseDown(with event: NSEvent) {
        guard let model = editorModel, let target else { return }
        window?.makeFirstResponder(self)
        if target.isLine {
            model.lineEditor.mouseDown(normalised(event), scale: video.size)
        } else {
            model.editor.mouseDown(normalised(event), scale: video.size)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if target?.isLine == true {
            editorModel?.lineEditor.mouseDragged(normalised(event))
        } else {
            editorModel?.editor.mouseDragged(normalised(event))
        }
    }

    override func mouseUp(with event: NSEvent) {
        if target?.isLine == true {
            editorModel?.lineEditor.mouseUp(normalised(event), scale: video.size)
        } else {
            editorModel?.editor.mouseUp(normalised(event), scale: video.size)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard let model = editorModel, let target else { return }
        if target.isLine {
            guard model.lineEditor.phase == .drawing, model.lineEditor.start != nil else { return }
            model.lineEditor.hover = Geometry.clampUnit(normalised(event))
        } else {
            guard model.editor.phase == .drawing, !model.editor.points.isEmpty else { return }
            model.editor.hover = Geometry.clampUnit(normalised(event))
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let model = editorModel, let target else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 36, 76: // Return, Enter
            if !target.isLine, model.editor.phase == .drawing { model.editor.close() } else if let d = detection { model.finish(d) }
        case 51, 117: // Delete, Forward delete
            if target.isLine { model.lineEditor.undo() } else { model.editor.deleteSelected() }
        case 53: // Esc
            model.cancel()
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard contentSize.width > 0 else { return }
        if let z = zone, target != .zone(z.id) {
            let c = NSColor(Zone.color)
            let fill: CGFloat = flashing ? (flashOn ? 0.55 : 0.2) : (z.enabled ? 0.18 : 0.06)
            drawShape(z.points, color: c, fillAlpha: fill, dashed: !z.enabled, lineWidth: flashing ? 4 : 2,
                      label: z.enabled ? Self.cooldownText(until: cooldowns.zone) : nil)
        }
        if let l = line, target != .line(l.id) {
            drawLine(l.start, l.end, direction: l.direction, dashed: !l.enabled,
                     lineWidth: lineFlashing ? (flashOn ? 5 : 3) : 3,
                     label: l.enabled ? Self.cooldownText(until: cooldowns.line) : nil)
        }
        if let target {
            if target.isLine { drawLineEditor() } else { drawEditor(target) }
        }
    }

    /// The line with its arrow across the middle and "A" / "B" on the two sides.
    private func drawLine(_ a: CGPoint, _ b: CGPoint, direction: CrossingLine.Direction, dashed: Bool,
                          lineWidth: CGFloat, label: String?) {
        let color = NSColor(CrossingLine.color)
        let p1 = view(a), p2 = view(b)
        let path = NSBezierPath()
        path.move(to: p1)
        path.line(to: p2)
        path.lineCapStyle = .round
        NSColor.white.withAlphaComponent(0.8).setStroke()
        path.lineWidth = lineWidth + 2
        path.stroke()
        color.setStroke()
        path.lineWidth = lineWidth
        if dashed { path.setLineDash([6, 4], count: 2, phase: 0) }
        path.stroke()

        let marks = LineMarks(p1, p2, direction: direction, length: 34)
        for arrow in marks.arrows {
            let (h1, h2) = LineMarks.headStrokes(tail: arrow.tail, head: arrow.head, size: 9)
            let ap = NSBezierPath()
            ap.move(to: arrow.tail); ap.line(to: arrow.head)
            ap.move(to: h1); ap.line(to: arrow.head); ap.line(to: h2)
            ap.lineCapStyle = .round
            ap.lineJoinStyle = .round
            NSColor.white.setStroke()
            ap.lineWidth = 5
            ap.stroke()
            color.setStroke()
            ap.lineWidth = 2.5
            ap.stroke()
        }
        drawSideLabel("A", at: marks.aLabel, color: color)
        drawSideLabel("B", at: marks.bLabel, color: color)
        if let label {
            drawLabel(label, at: p1.y <= p2.y ? p1 : p2, color: color)
        }
    }

    private func drawSideLabel(_ text: String, at c: CGPoint, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attrs)
        let d = max(size.width, size.height) + 6
        let r = CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
        color.withAlphaComponent(0.9).setFill()
        NSBezierPath(ovalIn: r).fill()
        (text as NSString).draw(at: CGPoint(x: c.x - size.width / 2, y: c.y - size.height / 2), withAttributes: attrs)
    }

    private func drawLineEditor() {
        let e = lineEditor
        let direction = line?.direction ?? .both
        if let a = e.start, let b = e.end ?? e.hover {
            drawLine(a, b, direction: direction, dashed: e.end == nil, lineWidth: 3, label: nil)
        }
        let color = NSColor(CrossingLine.color)
        for p in [e.start, e.end].compactMap({ $0 }).map(view) {
            let r = CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: r).fill()
            color.setStroke()
            let o = NSBezierPath(ovalIn: r)
            o.lineWidth = 2
            o.stroke()
        }
    }

    private func drawShape(_ points: [CGPoint], color: NSColor, fillAlpha: CGFloat, dashed: Bool,
                           lineWidth: CGFloat = 2, label: String?) {
        guard points.count >= 3 else { return }
        let path = NSBezierPath()
        path.move(to: view(points[0]))
        for p in points.dropFirst() { path.line(to: view(p)) }
        path.close()
        color.withAlphaComponent(fillAlpha).setFill()
        path.fill()
        color.setStroke()
        path.lineWidth = lineWidth
        if dashed { path.setLineDash([6, 4], count: 2, phase: 0) }
        path.stroke()
        // cooldown at the top-most point
        guard let label else { return }
        let top = points.min { $0.y < $1.y || ($0.y == $1.y && $0.x < $1.x) }!
        drawLabel(label, at: view(top), color: color)
    }

    private func drawLabel(_ text: String, at p: CGPoint, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attrs)
        let v = video
        let x = min(max(p.x - 2, v.minX), v.maxX - size.width - 8)
        let y = max(p.y - size.height - 6, v.minY)
        let r = CGRect(x: x, y: y, width: size.width + 8, height: size.height + 4)
        color.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
        (text as NSString).draw(at: CGPoint(x: r.minX + 4, y: r.minY + 2), withAttributes: attrs)
    }

    private func drawEditor(_: ZoneEditorModel.Target) {
        let color = NSColor(Zone.color)
        // dim everything outside the picture area? No: just draw the shape clearly.
        if let r = editor.rect {
            let a = view(r.start), b = view(r.end)
            let rr = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            color.withAlphaComponent(0.25).setFill()
            NSBezierPath(rect: rr).fill()
            color.setStroke()
            let p = NSBezierPath(rect: rr)
            p.lineWidth = 2
            p.stroke()
        }
        let pts = editor.points.map(view)
        if let first = pts.first {
            let path = NSBezierPath()
            path.move(to: first)
            for p in pts.dropFirst() { path.line(to: p) }
            if editor.phase == .editing {
                path.close()
                color.withAlphaComponent(0.25).setFill()
                path.fill()
            } else if let h = editor.hover {
                path.line(to: view(h))
            }
            NSColor.white.setStroke()
            path.lineWidth = 3
            path.stroke()
            color.setStroke()
            path.lineWidth = 2
            path.stroke()
        }
        for (i, p) in pts.enumerated() {
            let s: CGFloat = (i == 0 && editor.phase == .drawing && pts.count >= 3) ? 12 : 9
            let r = CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)
            (editor.selected == i ? color : NSColor.white).setFill()
            NSBezierPath(rect: r).fill()
            NSColor.black.setStroke()
            NSBezierPath(rect: r).stroke()
        }
    }
}

extension NSColor {
    convenience init(_ c: ZoneColor) {
        let v = c.rgb
        self.init(srgbRed: v.r, green: v.g, blue: v.b, alpha: 1)
    }
}

extension Color {
    init(_ c: ZoneColor) {
        let v = c.rgb
        self.init(.sRGB, red: v.r, green: v.g, blue: v.b)
    }
}

/// What is being edited and how, for the main window's title bar (where the shape is drawn) and the
/// Detection page.
extension ZoneEditorModel {
    func title(_ detection: DetectionController) -> String {
        switch target {
        case nil: ""
        case .zone(nil): "New zone"
        case .zone(_?): "Edit \(detection.zone?.name ?? "zone")"
        case .line(nil): "New line"
        case .line(_?): "Edit \(detection.line?.name ?? "line")"
        }
    }

    var hint: String {
        if isEditingLine {
            return lineEditor.phase == .drawing
                ? "Click one end of the line, then the other (or drag from one end to the other). People fire it when their feet cross it."
                : "Drag either end · Return saves · Esc cancels. The direction is set on the Detection page."
        }
        if editor.phase == .drawing {
            return "Click points on the ground (or drag a rectangle). Click the first point or press Return to close. Max 12 points."
        }
        return "Drag points · click an edge to add one · select one and press Delete to remove · Return saves · Esc cancels."
    }

    /// Fits the title bar; `hint` goes in its tooltip.
    var shortHint: String {
        if isEditingLine {
            return lineEditor.phase == .drawing ? "Click both ends of the line" : "Drag the ends · Return saves"
        }
        if editor.phase == .drawing {
            return "Click points on the ground · Return closes"
        }
        return "Drag points · click an edge to add · Return saves"
    }
}

/// Undo Point / Cancel / Done for the shape or line being edited.
struct ZoneEditButtons: View {
    @Environment(ZoneEditorModel.self) private var model
    @Environment(DetectionController.self) private var detection

    var body: some View {
        if model.canUndoPoint {
            Button("Undo Point") { model.undoPoint() }
        }
        Button("Cancel", role: .cancel) { model.cancel() }
            .keyboardShortcut(.cancelAction)
        Button("Done") {
            if !model.isEditingLine, model.editor.phase == .drawing { model.editor.close() }
            model.finish(detection)
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!model.canFinish)
    }
}
