// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import QuartzCore
import SwiftUI

/// Boxes over the live preview (PRD §3): `person 87%` in green. The debug overlay adds birds,
/// low-score persons (with the reason) and the detector's fps/latency.
/// Phase 3 adds zones: then grey = detected but ignored, green = inside a zone and counts.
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
            .overlay(alignment: .topLeading) {
                if debug { DebugHUD().padding(10) }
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

    static func style(for d: Detection, debug: Bool) -> Style? {
        if d.isPerson {
            if d.score >= DetectionController.displayMinScore { return Style(color: .systemGreen) }
            return debug ? Style(color: .systemGray, dashed: true, note: "low score") : nil
        }
        if d.isBird { return debug ? Style(color: .systemCyan, dashed: true) : nil }
        return nil
    }

    static func label(for d: Detection, style: Style) -> String {
        var text = "\(d.label) \(Int((d.score * 100).rounded()))%"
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
        detection.overlaySink = { [weak view] result in view?.show(result) }
        view.show(detection.latestResult)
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
    private var result: DetectionResult?
    private var boxes: [BoxLayer] = []

    init(hub: FrameHub) {
        self.hub = hub
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ result: DetectionResult?) {
        self.result = result
        redraw()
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
        if let result {
            let content = hub.latest?.size ?? CGSize(width: result.frameWidth, height: result.frameHeight)
            let video = DetectionOverlay.videoRect(content: content, in: bounds.size)
            for d in result.detections.reversed() { // lowest score first, so the best box ends on top
                guard let style = DetectionOverlay.style(for: d, debug: debug) else { continue }
                if used == boxes.count {
                    let b = BoxLayer(scale: window?.backingScaleFactor ?? 2)
                    root.addSublayer(b.container)
                    boxes.append(b)
                }
                // view coordinates are bottom-up; detections are top-down
                let r = CGRect(x: video.minX + d.rect.minX * video.width,
                               y: bounds.height - (video.minY + d.rect.maxY * video.height),
                               width: d.rect.width * video.width, height: d.rect.height * video.height)
                boxes[used].configure(rect: r, video: CGRect(x: video.minX, y: bounds.height - video.maxY, width: video.width, height: video.height),
                                      text: DetectionOverlay.label(for: d, style: style), style: style)
                used += 1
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

/// Detector numbers for tuning (debug overlay). Updated once a second.
private struct DebugHUD: View {
    @Environment(DetectionController.self) private var detection
    @Environment(CameraController.self) private var camera

    var body: some View {
        let s = detection.stats
        VStack(alignment: .leading, spacing: 2) {
            Text("detect \(f1(s.fps)) / \(Int(s.targetFPS)) fps on \(camera.detectStats.width)×\(camera.detectStats.height)")
            Text("pre \(f1(s.preprocessMS)) · model \(f1(s.inferenceMS)) · post \(f1(s.postprocessMS)) ms")
            Text("latency \(Int(s.latencyMS.rounded())) ms (frame → boxes)")
            Text("persons ≥ \(Int(DetectionController.displayMinScore * 100))%: \(detection.personCount) · birds \(detection.birdCount)")
            Text("skipped \(s.skipped) · errors \(s.errors)")
            if let e = s.lastError { Text(e).foregroundStyle(.red) }
        }
        .font(.caption.monospacedDigit())
        .padding(8)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
        .foregroundStyle(.white)
    }

    private func f1(_ x: Double) -> String { String(format: "%.1f", x) }
}
