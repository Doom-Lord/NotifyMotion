// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Main window: just the live picture, locked to the video's shape (no black bars). Status sits in
/// the title bar; zones, masks and everything else are set up in Settings. Edit Shape / Add in
/// Settings draws on this big picture: the title bar then holds the hint and Cancel / Done, and
/// finishing goes back to Settings.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    /// The last live stream's shape, kept while (re)connecting so the window doesn't jump.
    @State private var lastRatio = MainWindowLayout.defaultRatio

    var body: some View {
        @Bindable var camera = model.camera
        let editor = model.zoneEditor
        PreviewArea()
            .frame(minWidth: 400, minHeight: 225)
            .contextMenu { PreviewContextMenu() }
            #if DEBUG
            // Debug only: drop a video file to play it instead of the camera (ClipSource).
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first(where: \.isVideoClip) else { return false }
                model.camera.playClip(url)
                return true
            }
            #endif
            .background(WindowAspectLock(ratio: liveRatio ?? lastRatio))
            .navigationTitle(editor.isEditing ? editor.title(model.detection)
                                              : mainWindowTitle(camera: model.camera, detection: model.detection))
            .toolbar { MainToolbar(editing: editor.isEditing) }
            .onChange(of: liveRatio) { _, r in if let r { lastRatio = r } }
            .onChange(of: editor.isEditing) { was, now in if was, !now { openSettings() } }
            // whatever started the edit, Settings comes back on the matching tab
            .onChange(of: editor.target) { _, t in if let t { model.detectionTab = t.isLine ? .line : .zone } }
            .environment(model.camera)
            .environment(model.detection)
            .environment(model.zoneEditor)
            .environment(model.sound)
            .sheet(isPresented: $camera.showLogin) {
                LoginSheet().environment(model.camera)
            }
    }

    private var liveRatio: CGSize? {
        let stats = model.camera.previewStats
        guard model.camera.state.isLive, stats.width > 0, stats.height > 0 else { return nil }
        return CGSize(width: stats.width, height: stats.height)
    }
}

/// Right-click on the picture.
private struct PreviewContextMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(model.sound.armed ? "Disarm" : "Arm") { model.sound.toggleArmed() }
        if model.sound.isPlaying { Button("Stop Sound") { model.sound.stopAll() } }
        Divider()
        Button("Zone and Line…") { open(.detection) }
        Button("Camera…") { open(.camera) }
        #if DEBUG
        if model.camera.clip != nil { Button("Back to Camera") { model.camera.retry() } }
        #endif
        Button("Settings…") { openSettings() }
        Divider()
        Button("Snapshot Library") { openWindow(id: WindowID.library) }
        Toggle("Debug Overlay", isOn: Binding(get: { model.detection.settings.showDebugOverlay },
                                                set: { model.detection.setShowDebugOverlay($0) }))
    }

    /// Opens Settings first so the "unsaved changes" sheet has a window, then asks before leaving an edited page.
    private func open(_ pane: SettingsPane) {
        openSettings()
        model.goToSettings(pane)
    }
}

// MARK: - Preview

private struct PreviewArea: View {
    @Environment(CameraController.self) private var camera

    var body: some View {
        ZStack {
            Color.black
            PreviewView(hub: camera.previewHub)
            ZonesLayer()
            if camera.state.isLive { DetectionOverlay() }
            StateOverlay()
            StopSoundOverlay()
        }
    }
}

/// Banner over the preview for every state except "live".
private struct StateOverlay: View {
    @Environment(CameraController.self) private var camera

    var body: some View {
        switch camera.state {
        case .live:
            EmptyView()
        case .idle:
            ContentUnavailableView {
                Label("No camera", systemImage: "video.slash")
            } description: {
                Text("Watch a camera SecuritySpy already has, through its re-stream.")
            } actions: {
                Button("Connect to SecuritySpy…") { camera.retry() }
            }
            .foregroundStyle(.secondary)
        case .connecting:
            banner(ProgressView().controlSize(.small), "Connecting to \(camera.displayName)…")
        case .reconnecting(let attempt, let retryIn, let reason):
            banner(ProgressView().controlSize(.small),
                   "Reconnecting… (\(reason). Attempt \(attempt), retrying in \(Int(retryIn)) s)")
        case .failed(let failure):
            FailureView(failure: failure)
        }
    }

    private func banner(_ icon: some View, _ text: String) -> some View {
        VStack {
            HStack(spacing: 8) {
                icon
                Text(text).font(.callout)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .padding(.top, 14)
            Spacer()
        }
    }
}

private struct FailureView: View {
    @Environment(CameraController.self) private var camera
    let failure: SourceFailure

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            Text(message)
        } actions: {
            switch failure {
            case .localNetworkDenied:
                Button("Open Local Network Settings") { NSWorkspace.shared.open(CameraController.localNetworkSettingsURL) }
                Button("Try Again") { camera.retry() }
            case .authenticationFailed:
                Button("Paste a New URL…") { camera.showLoginSheet() }
            #if DEBUG
            case .clipUnplayable:
                Button("Back to Camera") { camera.retry() }
            #endif
            }
        }
        .foregroundStyle(.secondary)
    }

    private var title: String {
        switch failure {
        case .authenticationFailed: "Token rejected"
        case .localNetworkDenied: "Local Network access is off"
        #if DEBUG
        case .clipUnplayable: "Can't play this clip"
        #endif
        }
    }

    private var icon: String {
        switch failure {
        case .localNetworkDenied: "network.slash"
        case .authenticationFailed: "lock"
        #if DEBUG
        case .clipUnplayable: "film"
        #endif
        }
    }

    private var message: String {
        switch failure {
        case .authenticationFailed:
            "SecuritySpy rejected the URL's token (auth=)."
        case .localNetworkDenied(let host):
            "macOS is blocking NotifyMotion from reaching \(host) on your network. Turn NotifyMotion on in System Settings → Privacy & Security → Local Network, then click Try Again."
        #if DEBUG
        case .clipUnplayable(let reason):
            "\(reason.prefix(1).uppercased() + reason.dropFirst()). Drop another video file on this window, or go back to the camera."
        #endif
        }
    }
}

/// The zone and the line over the main picture, with the shape editor (draws and takes clicks while editing).
private struct ZonesLayer: View {
    @Environment(CameraController.self) private var camera
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor

    var body: some View {
        let size = CGSize(width: camera.previewStats.width, height: camera.previewStats.height)
        ZonesOverlay(zone: detection.zone, flashing: detection.zone.map { detection.flashing.contains($0.id) } ?? false,
                     line: detection.line, lineFlashing: detection.line.map { detection.flashing.contains($0.id) } ?? false,
                     contentSize: camera.state.isLive ? size : .zero, editorModel: editor, detection: detection)
    }
}

#if DEBUG
private extension URL {
    /// A file a dropped-clip test can play (ClipSource).
    var isVideoClip: Bool {
        isFileURL && ["mp4", "m4v", "mov"].contains(pathExtension.lowercased())
    }
}
#endif
