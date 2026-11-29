// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Observation
import SwiftUI

/// The zone/mask being drawn or edited on the preview (one at a time).
@MainActor
@Observable
final class ZoneEditorModel {
    enum Target: Equatable {
        /// nil id = a new zone / mask
        case zone(UUID?)
        case mask(UUID?)

        var isMask: Bool { if case .mask = self { true } else { false } }
        var id: UUID? {
            switch self {
            case .zone(let id), .mask(let id): id
            }
        }
    }

    private(set) var target: Target?
    var editor = PolygonEditor()
    private(set) var message: String?
    /// The zone whose tab is open in Settings → Zones (nil or stale = the first zone).
    var selectedZoneID: UUID?

    var isEditing: Bool { target != nil }

    func selectedZone(in zones: [Zone]) -> Zone? {
        zones.first { $0.id == selectedZoneID } ?? zones.first
    }

    func begin(_ target: Target, points: [CGPoint] = []) {
        self.target = target
        editor = points.isEmpty ? PolygonEditor() : PolygonEditor(points: points)
        message = nil
    }

    func cancel() {
        target = nil
        message = nil
    }

    /// Saves the shape into the settings. False (with a message) when it isn't a valid polygon yet.
    @discardableResult
    func finish(_ detection: DetectionController) -> Bool {
        guard let target else { return false }
        guard editor.canFinish else {
            message = editor.points.count < 3 ? "Add at least 3 points."
                : !Geometry.isValidPolygon(editor.points) ? "The shape is too small. Spread the points out."
                : "The edges cross. Move a point."
            return false
        }
        let points = editor.points
        switch target {
        case .zone(let id?):
            detection.updateZone(id) { $0.points = points }
        case .zone(nil):
            let zone = detection.newZone(points: points)
            detection.updateZones { if $0.count < Zone.maxCount { $0.append(zone) } }
            selectedZoneID = zone.id
            Log.zone.notice("zone added: \(zone.name, privacy: .public), \(points.count, privacy: .public) points")
        case .mask(let id?):
            detection.updateMasks { masks in
                if let i = masks.firstIndex(where: { $0.id == id }) { masks[i].points = points }
            }
        case .mask(nil):
            let mask = detection.newMask(points: points)
            detection.updateMasks { if $0.count < IgnoreMask.maxCount { $0.append(mask) } }
            Log.zone.notice("ignore mask added: \(mask.name, privacy: .public)")
        }
        self.target = nil
        message = nil
        return true
    }
}

/// Zones (semi-transparent, named, flashing when they fire) and ignore masks over the preview,
/// plus the interactive editor. Clicks pass through unless something is being edited.
struct ZonesOverlay: NSViewRepresentable {
    let zones: [Zone]
    let masks: [IgnoreMask]
    let flashing: Set<UUID>
    let contentSize: CGSize
    let editorModel: ZoneEditorModel
    let detection: DetectionController
    /// Zones page: this zone is drawn bold, the others faded, and clicking a zone selects it.
    var highlighted: UUID?

    func makeNSView(context: Context) -> ZonesNSView {
        let view = ZonesNSView()
        view.editorModel = editorModel
        view.detection = detection
        return view
    }

    func updateNSView(_ view: ZonesNSView, context: Context) {
        view.update(zones: zones, masks: masks, flashing: flashing, contentSize: contentSize,
                    target: editorModel.target, editor: editorModel.editor, highlighted: highlighted)
    }
}

final class ZonesNSView: NSView {
    weak var editorModel: ZoneEditorModel?
    weak var detection: DetectionController?
    private var zones: [Zone] = []
    private var masks: [IgnoreMask] = []
    private var flashing: Set<UUID> = []
    private var contentSize: CGSize = .zero
    private var target: ZoneEditorModel.Target?
    private var editor = PolygonEditor()
    private var highlighted: UUID?
    private var flashTimer: Timer?
    private var flashOn = false
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { target != nil }

    func update(zones: [Zone], masks: [IgnoreMask], flashing: Set<UUID>, contentSize: CGSize,
                target: ZoneEditorModel.Target?, editor: PolygonEditor, highlighted: UUID?) {
        let startedEditing = target != nil && self.target == nil
        guard zones != self.zones || masks != self.masks || flashing != self.flashing || contentSize != self.contentSize
                || target != self.target || editor != self.editor || highlighted != self.highlighted else { return }
        self.highlighted = highlighted
        self.zones = zones
        self.masks = masks
        self.contentSize = contentSize
        self.target = target
        self.editor = editor
        if flashing != self.flashing {
            self.flashing = flashing
            updateFlashTimer()
        }
        if startedEditing { window?.makeFirstResponder(self) }
        needsDisplay = true
    }

    private func updateFlashTimer() {
        if flashing.isEmpty {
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

    /// Clicks pass through unless a shape is being edited, or (Zones page) they land on a zone to select.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if target != nil { return super.hitTest(point) }
        guard highlighted != nil, super.hitTest(point) != nil, zone(at: convert(point, from: superview)) != nil else { return nil }
        return self
    }

    /// Top-most (last drawn) zone under a view point.
    private func zone(at p: CGPoint) -> Zone? {
        let v = video
        guard v.width > 0, v.height > 0 else { return nil }
        let n = CGPoint(x: (p.x - v.minX) / v.width, y: (p.y - v.minY) / v.height)
        return zones.last { Geometry.contains(n, polygon: $0.points) }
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
        guard let model = editorModel else { return }
        guard target != nil else {
            if let z = zone(at: convert(event.locationInWindow, from: nil)) { model.selectedZoneID = z.id }
            return
        }
        window?.makeFirstResponder(self)
        model.editor.mouseDown(normalised(event), scale: video.size)
    }

    override func mouseDragged(with event: NSEvent) {
        editorModel?.editor.mouseDragged(normalised(event))
    }

    override func mouseUp(with event: NSEvent) {
        editorModel?.editor.mouseUp(normalised(event), scale: video.size)
    }

    override func mouseMoved(with event: NSEvent) {
        guard let model = editorModel, target != nil, model.editor.phase == .drawing, !model.editor.points.isEmpty else { return }
        model.editor.hover = Geometry.clampUnit(normalised(event))
    }

    override func keyDown(with event: NSEvent) {
        guard let model = editorModel, target != nil else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 36, 76: // Return, Enter
            if model.editor.phase == .drawing { model.editor.close() } else if let d = detection { model.finish(d) }
        case 51, 117: // Delete, Forward delete
            model.editor.deleteSelected()
        case 53: // Esc
            model.cancel()
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard contentSize.width > 0 else { return }
        for m in masks where target != .mask(m.id) {
            drawShape(m.points, color: .systemGray, fillAlpha: m.enabled ? 0.30 : 0.10, dashed: true,
                      label: m.enabled ? "\(m.name) · ignored" : "\(m.name) (off)")
        }
        // the highlighted zone last, so it sits on top where zones overlap
        let ordered = zones.filter { $0.id != highlighted } + zones.filter { $0.id == highlighted }
        for z in ordered where target != .zone(z.id) {
            let flash = flashing.contains(z.id)
            let faded = highlighted != nil && z.id != highlighted && zones.count > 1 && !flash
            let c = NSColor(z.color).withAlphaComponent(faded ? 0.45 : 1)
            let fill: CGFloat = flash ? (flashOn ? 0.55 : 0.2) : (z.enabled ? 0.18 : 0.06) * (faded ? 0.4 : 1)
            let width: CGFloat = flash ? 4 : (highlighted == z.id && zones.count > 1 ? 3 : (faded ? 1.5 : 2))
            drawShape(z.points, color: c, fillAlpha: fill, dashed: !z.enabled, lineWidth: width,
                      label: z.enabled ? (flash ? "\(z.name) · TRIGGERED" : z.name) : "\(z.name) (off)")
        }
        if let target { drawEditor(target) }
    }

    private func drawShape(_ points: [CGPoint], color: NSColor, fillAlpha: CGFloat, dashed: Bool,
                           lineWidth: CGFloat = 2, label: String) {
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
        // name at the top-most point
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

    private func drawEditor(_ target: ZoneEditorModel.Target) {
        let color: NSColor
        if target.isMask {
            color = .systemGray
        } else if let id = target.id, let z = zones.first(where: { $0.id == id }) {
            color = NSColor(z.color)
        } else {
            let used = Set(zones.map(\.color))
            color = NSColor(ZoneColor.allCases.first { !used.contains($0) } ?? .orange)
        }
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

/// What is being edited and how, shared by the bar under the Settings picture and the main
/// window's title bar (where the shape is drawn on the big picture).
extension ZoneEditorModel {
    func title(_ detection: DetectionController) -> String {
        switch target {
        case nil: ""
        case .zone(nil): "New zone"
        case .mask(nil): "New ignore mask"
        case .zone(let id?): "Edit \(detection.zones.first { $0.id == id }?.name ?? "zone")"
        case .mask(let id?): "Edit \(detection.masks.first { $0.id == id }?.name ?? "mask")"
        }
    }

    var hint: String {
        if editor.phase == .drawing {
            return target?.isMask == true
                ? "Click around the ledge or perch (or drag a rectangle). Click the first point or press Return to close."
                : "Click points on the ground (or drag a rectangle). Click the first point or press Return to close. Max 12 points."
        }
        return "Drag points · click an edge to add one · select one and press Delete to remove · Return saves · Esc cancels."
    }

    /// Fits the title bar; `hint` goes in its tooltip.
    var shortHint: String {
        if editor.phase == .drawing {
            return target?.isMask == true ? "Click around the ledge · Return closes" : "Click points on the ground · Return closes"
        }
        return "Drag points · click an edge to add · Return saves"
    }
}

/// Undo Point / Cancel / Done for the shape being edited.
struct ZoneEditButtons: View {
    @Environment(ZoneEditorModel.self) private var model
    @Environment(DetectionController.self) private var detection

    var body: some View {
        if model.editor.phase == .drawing, !model.editor.points.isEmpty {
            Button("Undo Point") { model.editor.deleteSelected() }
        }
        Button("Cancel", role: .cancel) { model.cancel() }
            .keyboardShortcut(.cancelAction)
        Button("Done") {
            if model.editor.phase == .drawing { model.editor.close() }
            model.finish(detection)
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!model.editor.canFinish)
    }
}

/// One-line instructions + Done/Cancel in a bar under the Settings picture while a shape is being edited.
struct ZoneEditBar: View {
    @Environment(ZoneEditorModel.self) private var model
    @Environment(DetectionController.self) private var detection

    var body: some View {
        if let target = model.target {
            HStack(spacing: 10) {
                Image(systemName: target.isMask ? "eye.slash" : "pencil.and.outline")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.title(detection)).font(.callout.weight(.semibold))
                    Text(model.message ?? model.hint)
                        .font(.caption)
                        .foregroundStyle(model.message == nil ? Color.secondary : Color.orange)
                        .lineLimit(2)
                        .help(model.hint)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ZoneEditButtons()
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }
}
