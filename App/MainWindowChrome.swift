// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

// MARK: - Aspect lock

enum MainWindowLayout {
    static let defaultRatio = CGSize(width: 16, height: 9)
}

/// Invisible view that keeps its window's content at the video's shape (`contentAspectRatio`).
struct WindowAspectLock: NSViewRepresentable {
    let ratio: CGSize

    func makeNSView(context: Context) -> AspectLockView { AspectLockView() }

    func updateNSView(_ view: AspectLockView, context: Context) {
        view.setRatio(ratio)
    }
}

final class AspectLockView: NSView {
    private var ratio: CGSize?
    private var applied: CGSize?

    func setRatio(_ new: CGSize) {
        guard new != ratio, new.width > 0, new.height > 0 else { return }
        ratio = new
        // never resize the window in the middle of a SwiftUI update
        DispatchQueue.main.async { [weak self] in self?.apply() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applied = nil
        DispatchQueue.main.async { [weak self] in self?.apply() }
    }

    private func apply() {
        guard let window, let ratio, ratio != applied else { return }
        applied = ratio
        // SwiftUI lays the content under the title bar; the aspect lock must cover the picture only.
        if window.styleMask.contains(.fullSizeContentView) { window.styleMask.remove(.fullSizeContentView) }
        window.contentAspectRatio = ratio
        guard !window.styleMask.contains(.fullScreen) else { return }
        fit(window, ratio: ratio)
    }

    /// Keeps the width (and the title bar's position) and sets the height to match the shape.
    private func fit(_ window: NSWindow, ratio: CGSize) {
        let content = window.contentRect(forFrameRect: window.frame)
        var size = content.size
        size.height = (size.width * ratio.height / ratio.width).rounded()
        guard size != content.size else { return }
        var frame = window.frameRect(forContentRect: NSRect(origin: content.origin, size: size))
        frame.origin.y = window.frame.maxY - frame.height
        if let visible = window.screen?.visibleFrame, frame.height > visible.height || frame.width > visible.width {
            // too big for the screen: shrink both sides, keeping the shape
            let chrome = frame.height - size.height
            let scale = min((visible.height - chrome) / size.height, visible.width / size.width)
            size = NSSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
            frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
            frame.origin = NSPoint(x: visible.minX, y: visible.maxY - frame.height)
        }
        if let visible = window.screen?.visibleFrame {
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        }
        window.setFrame(frame, display: true, animate: false)
    }
}

// MARK: - Title bar

/// Window title in the style of a camera viewer: "camera (25/5 fps)", or the connection state.
@MainActor
func mainWindowTitle(camera: CameraController, detection: DetectionController) -> String {
    let name = camera.state == .idle ? "NotifyMotion" : camera.displayName
    switch camera.state {
    case .idle:
        return name
    case .connecting:
        return "\(name) (connecting…)"
    case .reconnecting:
        return "\(name) (reconnecting…)"
    case .failed:
        return "\(name) (stopped)"
    case .live:
        let preview = Int(camera.previewStats.fps.rounded())
        guard detection.stats.processed > 0 else { return "\(name) (\(preview) fps)" }
        return "\(name) (\(preview)/\(Int(detection.stats.fps.rounded())) fps)"
    }
}

/// Small status badges on the right of the title bar, the details popover and Settings; while a
/// shape is being drawn on the picture, its hint and Undo / Cancel / Done instead.
struct MainToolbar: ToolbarContent {
    let editing: Bool

    var body: some ToolbarContent {
        if editing {
            ToolbarItemGroup(placement: .primaryAction) {
                EditHint()
                ZoneEditButtons()
            }
        } else {
            statusItems
        }
    }

    private var statusItems: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            StatusBadges()
            LibraryButton()
            StatusDetailsButton()
            SettingsLink { Label("Settings", systemImage: "gearshape") }
                .help("Camera, zone, line, sounds and detection (⌘,)")
        }
    }
}

private struct EditHint: View {
    @Environment(ZoneEditorModel.self) private var editor

    var body: some View {
        Text(editor.message ?? editor.shortHint)
            .font(.callout)
            .foregroundStyle(editor.message == nil ? Color.secondary : Color.orange)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .help(editor.hint)
    }
}

private struct StatusBadges: View {
    @Environment(AppModel.self) private var model
    @Environment(SoundController.self) private var sound
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 10) {
            if case .failed(let message) = model.modelStatus {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    .help("Person detector failed to load: \(message)")
            }
            if sound.anyFallback {
                Image(systemName: "speaker.badge.exclamationmark.fill").foregroundStyle(.orange)
                    .help("A chosen speaker isn't connected; sounds play on the system default until it's back.")
            }
            if let muted = sound.snoozeText {
                Image(systemName: "speaker.slash.fill").foregroundStyle(.orange)
                    .help(muted)
            }
            if let e = model.detection.recentEvents.first {
                Button { openWindow(id: WindowID.library) } label: {
                    Label(e.date.formatted(date: .omitted, time: .shortened), systemImage: "bell.fill")
                        .labelStyle(.titleAndIcon)
                        .monospacedDigit()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Last trigger: \(e.zoneName) at \(e.date.formatted(date: .omitted, time: .standard)). Click for the Snapshot Library.")
            }
            CooldownBadges()
            if sound.isPlaying {
                Button { sound.stopAll() } label: {
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                .help("A sound is playing. Click to stop it (⌘.)")
            }
            Button { sound.toggleArmed() } label: {
                Label(sound.armed ? "Armed" : "Disarmed", systemImage: sound.armed ? "shield.fill" : "shield.slash")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(sound.armed ? Color.green : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(sound.armed ? "Armed: the zone and the line play their sounds. Click to disarm (⌘⇧A)" : "Disarmed: no sounds. Click to arm (⌘⇧A)")
        }
        .font(.callout)
        .padding(.horizontal, 6)
    }
}

/// "Zone 24 s" / "Line 8 s" in the zone's / the line's colour while it is in cooldown after firing. Ticks
/// once a second only while one is running (no title-bar redraws otherwise). The seconds are worked out
/// from `now` before the rows are built: a row whose inputs don't change is not redrawn.
private struct CooldownBadges: View {
    @Environment(DetectionController.self) private var detection
    @State private var now = ContinuousClock.now

    private struct Badge: Identifiable, Equatable {
        var id: String { kind }
        let kind: String, name: String, color: Color, left: Int
        /// The zone's re-arm-when-empty time (nil for the line, or when off).
        var rearm: Int?
    }

    var body: some View {
        let running = [detection.zone.flatMap { z in detection.cooldownUntil[z.id].map { ("Zone", z.name, Color(Zone.color), $0) } },
                       detection.line.flatMap { l in detection.cooldownUntil[l.id].map { ("Line", l.name, Color(CrossingLine.color), $0) } }]
            .compactMap { $0 }
        let badges = running.compactMap { kind, name, color, until in
            DetectionController.cooldownSecondsLeft(until: until, now: now).map {
                Badge(kind: kind, name: name, color: color, left: $0,
                      rearm: kind == "Zone" ? detection.zone.map { Int($0.rearmAfterSeconds) }.flatMap { $0 > 0 ? $0 : nil } : nil)
            }
        }
        HStack(spacing: 6) {
            ForEach(badges) { b in
                Label("\(b.kind) \(b.left) s", systemImage: "hourglass")
                    .labelStyle(.titleAndIcon)
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(b.color.opacity(0.85), in: Capsule())
                    .help("\(b.name) fired: quiet for \(b.left) more s (its cooldown)\(b.rearm.map { ", or until the zone has been empty for \($0) s" } ?? "")")
            }
        }
        // restarts whenever a cooldown starts or ends; idle (no task) while none runs
        .task(id: running.map(\.3)) {
            now = .now
            guard !running.isEmpty else { return }
            while !Task.isCancelled {
                // wake just after the next badge's number goes down (one redraw a second)
                let t = ContinuousClock.now
                let next = running.map(\.3).map { (u: ContinuousClock.Instant) -> Double in
                    let r = (u - t).seconds
                    let f = r - r.rounded(.down)
                    return f > 0 ? f : 1
                }.min() ?? 1
                try? await Task.sleep(for: .milliseconds(Int(next * 1000) + 20))
                now = .now
            }
        }
    }
}

/// Opens the Snapshot Library (also Window → Snapshot Library, ⌘L).
private struct LibraryButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { openWindow(id: WindowID.library) } label: {
            Label("Snapshot Library", systemImage: "photo.on.rectangle.angled")
        }
        .help("Snapshot Library: the pictures of detections that played a sound (⌘L)")
    }
}

/// ⓘ in the title bar: everything the old status bar showed, as a list.
private struct StatusDetailsButton: View {
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Label("Status", systemImage: "info.circle")
        }
        .help("Stream, detector and model details")
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            StatusDetails().padding(14)
        }
    }
}

private struct StatusDetails: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let camera = model.camera, detection = model.detection
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            row("Source", camera.state == .idle ? "none" : camera.sourceName)
            row("State", stateText)
            if camera.state.isLive {
                row("Preview", "\(camera.previewStats.width)×\(camera.previewStats.height) · \(String(format: "%.1f", camera.previewStats.fps)) fps")
            }
            row("Model", modelText)
            if camera.state.isLive, detection.stats.processed > 0 {
                row("Detecting", "\(String(format: "%.1f", detection.stats.fps)) fps · \(Int(detection.stats.totalMS.rounded())) ms per frame")
            }
            if let e = detection.recentEvents.first {
                row("Last trigger", "\(e.zoneName), \(e.date.formatted(date: .abbreviated, time: .standard))")
            }
        }
        .font(.callout)
        .monospacedDigit()
        .frame(minWidth: 280, alignment: .leading)
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled)
        }
    }

    private var stateText: String {
        switch model.camera.state {
        case .idle: "stopped"
        case .connecting: "connecting…"
        case .live: "live"
        case .reconnecting(let attempt, _, let reason): "reconnecting (\(reason), attempt \(attempt))"
        case .failed: "stopped (error)"
        }
    }

    private var modelText: String {
        switch model.modelStatus {
        case .notLoaded, .loading: "loading…"
        case .loaded(let info): "\(info.name) \(info.inputWidth)×\(info.inputHeight)"
        case .failed(let message): "failed: \(message)"
        }
    }
}
