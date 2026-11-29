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
            .background(WindowAspectLock(ratio: liveRatio ?? lastRatio))
            .navigationTitle(editor.isEditing ? editor.title(model.detection)
                                              : mainWindowTitle(camera: model.camera, detection: model.detection))
            .toolbar { MainToolbar(editing: editor.isEditing) }
            .onChange(of: liveRatio) { _, r in if let r { lastRatio = r } }
            .onChange(of: editor.isEditing) { was, now in if was, !now { openSettings() } }
            .task {
                // first run: the guide lives in Settings
                if !model.camera.settings.onboardingCompleted {
                    model.settingsPane = .gettingStarted
                    openSettings()
                }
            }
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
        Button("Zones…") { open(.zones) }
        Button("Ignore Masks…") { open(.masks) }
        Button("Camera…") { open(.camera) }
        Button("Settings…") { openSettings() }
        Divider()
        Button("Snapshot Library") { openWindow(id: WindowID.library) }
        Toggle("Debug Overlay", isOn: Binding(get: { model.detection.settings.showDebugOverlay },
                                                set: { model.detection.setShowDebugOverlay($0) }))
    }

    private func open(_ pane: SettingsPane) {
        model.settingsPane = pane
        openSettings()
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
                Text("Connect to your IP camera or use a webcam.")
            } actions: {
                Button("Connect to IP camera…") { camera.useIPCamera() }
                Button("Use SecuritySpy…") { camera.useSecuritySpy() }
                Button("Use webcam") { camera.useWebcam() }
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
                Button("Open Local Network Settings") { camera.openSystemSettings(CameraController.localNetworkSettingsURL) }
                Button("Try Again") { camera.retry() }
            case .cameraAccessDenied:
                Button("Open Camera Settings") { camera.openSystemSettings(CameraController.cameraSettingsURL) }
                Button("Try Again") { camera.retry() }
            case .authenticationFailed:
                Button("Log In…") { camera.showLoginSheet() }
            default:
                Button("Try Again") { camera.retry() }
            }
        }
        .foregroundStyle(.secondary)
    }

    private var title: String {
        switch failure {
        case .authenticationFailed: "Login rejected"
        case .localNetworkDenied: "Local Network access is off"
        case .cameraAccessDenied: "Camera access is off"
        case .deviceUnavailable: "Webcam not available"
        case .unreachable, .other: "Can't show the camera"
        }
    }

    private var icon: String {
        switch failure {
        case .localNetworkDenied: "network.slash"
        case .cameraAccessDenied: "video.slash"
        case .authenticationFailed: "lock"
        default: "exclamationmark.triangle"
        }
    }

    private var message: String {
        switch failure {
        case .authenticationFailed:
            "The camera rejected the username or password."
        case .localNetworkDenied(let host):
            "macOS is blocking NotifyMotion from reaching \(host) on your network. Turn NotifyMotion on in System Settings → Privacy & Security → Local Network, then click Try Again."
        case .cameraAccessDenied:
            "NotifyMotion needs camera access only for the webcam source. Turn it on in System Settings → Privacy & Security → Camera."
        case .deviceUnavailable(let text), .unreachable(let text), .other(let text):
            text
        }
    }
}

/// Zones + masks over the main picture, with the shape editor (draws and takes clicks while editing).
/// While Settings shows Zones, the selected zone is bold and a click on a zone selects its tab;
/// while it shows Ignore Masks, the masks stand out.
private struct ZonesLayer: View {
    @Environment(CameraController.self) private var camera
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor

    var body: some View {
        let size = CGSize(width: camera.previewStats.width, height: camera.previewStats.height)
        ZonesOverlay(zones: detection.zones, masks: detection.masks, flashing: detection.flashing,
                     contentSize: camera.state.isLive ? size : .zero, editorModel: editor, detection: detection,
                     highlighted: editor.settingsPage == .zones ? editor.selectedZone(in: detection.zones)?.id : nil,
                     emphasizeMasks: editor.settingsPage == .masks)
    }
}
