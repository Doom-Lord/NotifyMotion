// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import QuartzCore
import SwiftUI

/// Boxes over the live preview (PRD §3): `Human 87%` in green when it counts (in the zone by its rule, or
/// crossing the line this frame), grey when it is detected but ignored. The debug overlay adds the
/// reason next to each grey box, birds, low-score persons, the detect region (ROI crop) and a HUD.
///
/// The boxes are Core Animation layers in a plain NSView that the `DetectionController` feeds
/// directly. Drawing them through SwiftUI made every result (5–10 Hz) run a SwiftUI graph update and
/// an AppKit layout pass of the whole window, which cost more CPU than the inference itself.
struct DetectionOverlay: View {
    @Environment(DetectionController.self) private var detection
    @Environment(CameraController.self) private var camera

    var body: some View {
        let debug = detection.settings.showDebugOverlay
        BoxesView(detection: detection, hub: camera.previewHub, debug: debug)
            .overlay(alignment: .bottomLeading) {
                // small, in the corner (shapes are edited in Settings, not over this window)
                if debug { DebugHUD().padding(6) }
            }
            .allowsHitTesting(false)
    }

    /// Same maths as `AVLayerVideoGravity.resizeAspect`.
    static func videoRect(content: CGSize, in bounds: CGSize) -> CGRect {
        guard content.width > 0, content.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let s = min(bounds.width / content.width, bounds.height / content.height)
        let w = content.width * s, h = content.height * s
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    struct Style: Equatable {
        var color: NSColor
        var dashed = false
        var note: String?
    }

    /// Green = counts (zone or line crossing); grey = ignored. Low-score boxes and reasons only in the debug overlay.
    static func style(for a: PersonAnnotation, debug: Bool) -> Style? {
        let note = boxNote(a.note)
        guard let why = a.rejection else { return Style(color: .systemGreen, note: debug ? note : nil) }
        if why == .lowScore { return debug ? Style(color: .systemGray, dashed: true, note: why.label) : nil }
        guard debug else { return Style(color: .systemGray) }
        return Style(color: .systemGray, note: note.map { "\(why.label) (\($0))" } ?? why.label)
    }

    /// The engine's note without its cooldown parts: the title-bar badges show cooldowns (owner, 2026-11-30).
    static func boxNote(_ note: String?) -> String? {
        let parts = (note ?? "").components(separatedBy: " · ").filter { !$0.isEmpty && $0 != "cooldown" && $0 != "line cooldown" }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func birdStyle(debug: Bool) -> Style? {
        debug ? Style(color: .systemCyan, dashed: true) : nil
    }

    static func label(for d: Detection, style: Style) -> String {
        // "Human" on the preview (owner, 2026-11-30); other classes keep the model's name
        var text = "\(d.isPerson ? "Human" : d.label) \(Int((d.score * 100).rounded()))%"
        if let note = style.note { text += " · \(note)" }
        return text
    }
}

private struct BoxesView: NSViewRepresentable {
    let detection: DetectionController
    let hub: FrameHub
    let debug: Bool

    func makeCoordinator() -> DetectionController { detection }

    func makeNSView(context: Context) -> BoxesNSView {
        let view = BoxesNSView(hub: hub)
        view.debug = debug
        detection.overlaySink = { [weak view] frame in view?.show(frame) }
        view.show(detection.latest)
        return view
    }

    func updateNSView(_ view: BoxesNSView, context: Context) {
        view.hub = hub
        view.debug = debug
    }

    static func dismantleNSView(_ view: BoxesNSView, coordinator: DetectionController) {
        coordinator.overlaySink = nil
    }
}

/// Draws detections as reused shape/text layers (no per-frame allocations once warm).
final class BoxesNSView: NSView {
    var hub: FrameHub
    var debug = false { didSet { if debug != oldValue { redraw() } } }
    private var current: OverlayFrame?
    private var boxes: [BoxLayer] = []
    private let visibility = WindowVisibility()

    init(hub: FrameHub) {
        self.hub = hub
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ frame: OverlayFrame?) {
        current = frame
        if visibility.isVisible { redraw() }   // hidden window: catch up when it shows again
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        visibility.watch(window) { [weak self] visible in if visible { self?.redraw() } }
    }

    override func layout() {
        super.layout()
        redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        for b in boxes { b.setScale(scale) }
        redraw()
    }

    private func redraw() {
        guard let root = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        var used = 0
        if let frame = current {
            let result = frame.result
            let content = hub.latest?.size ?? CGSize(width: result.frameWidth, height: result.frameHeight)
            let video = DetectionOverlay.videoRect(content: content, in: bounds.size)
            let videoBox = CGRect(x: video.minX, y: bounds.height - video.maxY, width: video.width, height: video.height)
            func place(_ rect: CGRect, _ text: String, _ style: DetectionOverlay.Style) {
                if used == boxes.count {
                    let b = BoxLayer(scale: window?.backingScaleFactor ?? 2)
                    root.addSublayer(b.container)
                    boxes.append(b)
                }
                // view coordinates are bottom-up; detections are top-down
                let r = CGRect(x: video.minX + rect.minX * video.width,
                               y: bounds.height - (video.minY + rect.maxY * video.height),
                               width: rect.width * video.width, height: rect.height * video.height)
                boxes[used].configure(rect: r, video: videoBox, text: text, style: style)
                used += 1
            }
            if debug, let roi = frame.output.roi {
                place(roi, "detect region", DetectionOverlay.Style(color: .white.withAlphaComponent(0.6), dashed: true))
            }
            if let style = DetectionOverlay.birdStyle(debug: debug) {
                for d in frame.output.birds.reversed() { place(d.rect, DetectionOverlay.label(for: d, style: style), style) }
            }
            // lowest score first, so the best box ends on top
            for a in frame.output.persons.sorted(by: { $0.detection.score < $1.detection.score }) {
                guard let style = DetectionOverlay.style(for: a, debug: debug) else { continue }
                place(a.detection.rect, DetectionOverlay.label(for: a.detection, style: style), style)
            }
        }
        for b in boxes[used...] where !b.container.isHidden { b.container.isHidden = true }
    }
}

/// One box: outline + label pill. Kept and reused between frames.
@MainActor
private final class BoxLayer {
    let container = CALayer()
    private let outline = CAShapeLayer()
    private let pill = CALayer()
    private let text = CATextLayer()
    private var lastText = ""
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    private static let pad: CGFloat = 3

    init(scale: CGFloat) {
        outline.fillColor = nil
        outline.lineWidth = 2
        pill.cornerRadius = 3
        text.font = Self.font
        text.fontSize = Self.font.pointSize
        text.foregroundColor = NSColor.black.cgColor
        container.addSublayer(outline)
        container.addSublayer(pill)
        pill.addSublayer(text)
        setScale(scale)
    }

    func setScale(_ scale: CGFloat) {
        text.contentsScale = scale
        outline.contentsScale = scale
    }

    func configure(rect r: CGRect, video: CGRect, text string: String, style: DetectionOverlay.Style) {
        container.isHidden = false
        outline.path = CGPath(rect: r, transform: nil)
        outline.strokeColor = style.color.cgColor
        outline.lineDashPattern = style.dashed ? [5, 3] : nil
        if string != lastText {
            text.string = string
            lastText = string
        }
        let size = (string as NSString).size(withAttributes: [.font: Self.font])
        let w = ceil(size.width) + 2 * Self.pad, h = ceil(size.height) + 2 * Self.pad
        // Above the box, or just inside its top edge when the box touches the top of the picture.
        let y = r.maxY + h <= video.maxY ? r.maxY : r.maxY - h
        let x = max(video.minX, min(r.minX - 1, video.maxX - w))
        pill.frame = CGRect(x: x, y: y, width: w, height: h)
        pill.backgroundColor = style.color.withAlphaComponent(0.9).cgColor
        text.frame = CGRect(x: Self.pad, y: Self.pad - 1, width: ceil(size.width) + 1, height: ceil(size.height))
    }
}

/// Detector numbers for tuning (debug overlay), two compact lines in the bottom-left corner. Updated once a second.
private struct DebugHUD: View {
    @Environment(DetectionController.self) private var detection

    var body: some View {
        let s = detection.stats
        VStack(alignment: .leading, spacing: 1) {
            Text("\(f1(s.fps))/\(Int(s.targetFPS)) fps\(s.roiActive ? " · ROI" : "") · \(Int(s.latencyMS.rounded())) ms (\(f1(s.preprocessMS))+\(f1(s.inferenceMS))+\(f1(s.postprocessMS)))")
            Text("people \(detection.personCount) · counting \(detection.countingCount) · birds \(detection.birdCount) · 2nd looks \(s.secondLooks) · triggers \(s.events) · skipped \(s.skipped)\(s.errors > 0 ? " · errors \(s.errors)" : "")")
            if let e = s.lastError { Text(e).foregroundStyle(.red) }
        }
        .font(.system(size: 10).monospacedDigit())
        .lineLimit(1)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
        .foregroundStyle(.white.opacity(0.9))
        .help("Detect rate · frame → boxes latency (letterbox + model + decode ms)")
    }

    private func f1(_ x: Double) -> String { String(format: "%.1f", x) }
}
