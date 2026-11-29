// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

// MARK: - Aspect lock

/// How the main window may be resized.
enum MainWindowLayout: Equatable {
    /// Content locked to the video's shape (width × height of the stream): no black bars.
    case video(CGSize)
    /// The controls side panel is showing next to the picture: free resizing.
    case sidePanel
    /// Something sits below the picture (zone edit bar): free resizing.
    case free

    static let defaultRatio = CGSize(width: 16, height: 9)
    /// Width added to the window when the side panel opens, so the picture keeps its size.
    static let sidePanelWidth: CGFloat = 300
}

/// Invisible view that applies `MainWindowLayout` to its window (`contentAspectRatio`).
struct WindowAspectLock: NSViewRepresentable {
    let layout: MainWindowLayout

    func makeNSView(context: Context) -> AspectLockView { AspectLockView() }

    func updateNSView(_ view: AspectLockView, context: Context) {
        view.setLayout(layout)
    }
}

final class AspectLockView: NSView {
    private var layout: MainWindowLayout?
    private var applied: MainWindowLayout?

    func setLayout(_ new: MainWindowLayout) {
        guard new != layout else { return }
        layout = new
        // never resize the window in the middle of a SwiftUI update
        DispatchQueue.main.async { [weak self] in self?.apply() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in self?.apply() }
    }

    private func apply() {
        guard let window, let layout, layout != applied else { return }
        let previous = applied
        applied = layout
        let fullScreen = window.styleMask.contains(.fullScreen)
        switch layout {
        case .video(let ratio):
            // SwiftUI lays the content under the title bar; the aspect lock must cover the picture only.
            if window.styleMask.contains(.fullSizeContentView) { window.styleMask.remove(.fullSizeContentView) }
            window.contentAspectRatio = ratio
            guard !fullScreen else { return }
            // Closing the side panel: keep the height (the picture's size), drop the panel's width.
            // First show or a new stream shape: keep the width.
            fit(window, ratio: ratio, keepHeight: previous == .sidePanel)
        case .sidePanel:
            window.resizeIncrements = NSSize(width: 1, height: 1)   // clears the aspect ratio
            if case .video = previous, !fullScreen {
                var frame = window.frame
                frame.size.width += MainWindowLayout.sidePanelWidth
                window.setFrame(clamped(frame, on: window.screen), display: true, animate: true)
            }
        case .free:
            window.resizeIncrements = NSSize(width: 1, height: 1)
        }
    }

    private func fit(_ window: NSWindow, ratio: CGSize, keepHeight: Bool) {
        let content = window.contentRect(forFrameRect: window.frame)
        var size = content.size
        if keepHeight {
            size.width = (size.height * ratio.width / ratio.height).rounded()
        } else {
            size.height = (size.width * ratio.height / ratio.width).rounded()
        }
        guard size != content.size else { return }
        var frame = window.frameRect(forContentRect: NSRect(origin: content.origin, size: size))
        frame.origin.y = window.frame.maxY - frame.height   // keep the title bar where it is
        if let visible = window.screen?.visibleFrame, frame.height > visible.height || frame.width > visible.width {
            // too big for the screen: shrink both sides, keeping the shape
            let chrome = frame.height - size.height
            let scale = min((visible.height - chrome) / size.height, visible.width / size.width)
            size = NSSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
            frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
            frame.origin = NSPoint(x: visible.minX, y: visible.maxY - frame.height)
        }
        window.setFrame(clamped(frame, on: window.screen), display: true, animate: false)
    }

    private func clamped(_ frame: NSRect, on screen: NSScreen?) -> NSRect {
        guard let visible = screen?.visibleFrame else { return frame }
        var f = frame
        f.size.width = min(f.width, visible.width)
        f.size.height = min(f.height, visible.height)
        f.origin.x = min(max(f.minX, visible.minX), visible.maxX - f.width)
        f.origin.y = min(max(f.minY, visible.minY), visible.maxY - f.height)
        return f
    }
}

// MARK: - Title bar

/// Window title in the style of a camera viewer: "camera (25/5 fps)", or the connection state.
@MainActor
func mainWindowTitle(camera: CameraController, detection: DetectionController) -> String {
    let name = camera.state == .idle ? "NotifyMotion" : camera.sourceName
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

/// Small status badges on the right of the title bar, plus the details popover and the panel toggle.
struct MainToolbar: ToolbarContent {
    @Binding var showSidePanel: Bool
    let sidePanelForced: Bool

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            StatusBadges()
            StatusDetailsButton()
            Button {
                showSidePanel.toggle()
            } label: {
                Label(showSidePanel ? "Hide Controls" : "Show Controls", systemImage: "sidebar.right")
            }
            .help(sidePanelForced ? "Shown until setup is finished" : "Show or hide the controls panel (⌃⌘S)")
            .disabled(sidePanelForced)
        }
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
            if model.camera.state.isLive, model.detection.isNight {
                Image(systemName: "moon.fill").foregroundStyle(.secondary)
                    .help("The picture is grayscale (IR), so the stricter night profile is used (Settings → Advanced).")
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
            .help(sound.armed ? "Armed: zones play their sounds. Click to disarm (⌘⇧A)" : "Disarmed: no sounds. Click to arm (⌘⇧A)")
        }
        .font(.callout)
        .padding(.horizontal, 6)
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
                if case .separate = camera.detectStream {
                    row("Detect stream", "\(camera.detectStats.width)×\(camera.detectStats.height) · \(String(format: "%.1f", camera.detectStats.fps)) fps")
                }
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

// MARK: - View → Show Controls

extension FocusedValues {
    @Entry var sidePanelVisible: Binding<Bool>?
}

struct MainViewCommands: Commands {
    @FocusedValue(\.sidePanelVisible) private var sidePanel

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button(sidePanel?.wrappedValue == true ? "Hide Controls" : "Show Controls") {
                sidePanel?.wrappedValue.toggle()
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
            .disabled(sidePanel == nil)
        }
    }
}
