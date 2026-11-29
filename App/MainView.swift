// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Main window: live preview + side panel + status bar.
struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var camera = model.camera
        VStack(spacing: 0) {
            HSplitView {
                PreviewArea()
                    .frame(minWidth: 480, minHeight: 320)
                SidePanel()
                    .frame(minWidth: 260, idealWidth: 290, maxWidth: 360)
            }
            Divider()
            StatusBar()
        }
        .environment(model.camera)
        .environment(model.detection)
        .sheet(isPresented: $camera.showLogin) {
            LoginSheet().environment(model.camera)
        }
    }
}

// MARK: - Preview

private struct PreviewArea: View {
    @Environment(CameraController.self) private var camera

    var body: some View {
        ZStack {
            Color.black
            PreviewView(hub: camera.previewHub)
            if camera.state.isLive { DetectionOverlay() }
            StateOverlay()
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
                Button("Use webcam") { camera.useWebcam() }
            }
            .foregroundStyle(.secondary)
        case .connecting:
            banner(ProgressView().controlSize(.small), "Connecting to \(camera.sourceName)…")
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

// MARK: - Side panel

private struct SidePanel: View {
    @Environment(CameraController.self) private var camera

    var body: some View {
        Form {
            Section("Camera") {
                Picker("Source", selection: Binding(
                    get: { camera.settings.source },
                    set: { $0 == .rtsp ? camera.useIPCamera() : camera.useWebcam() }
                )) {
                    Text("IP camera").tag(AppSettings.SourceKind.rtsp)
                    Text("Webcam").tag(AppSettings.SourceKind.webcam)
                }
                .pickerStyle(.segmented)

                switch camera.settings.source {
                case .rtsp: IPCameraSection()
                case .webcam: WebcamSection()
                }
            }
            DetectionSection()
            Section("Zones") {
                Text("Zone editing arrives in Phase 3.").foregroundStyle(.secondary)
            }
            Section("Sound") {
                Text("Sounds and output devices arrive in Phase 4.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct DetectionSection: View {
    @Environment(AppModel.self) private var model
    @Environment(DetectionController.self) private var detection

    var body: some View {
        Section("Detection") {
            Stepper(value: Binding(get: { detection.settings.fps }, set: { detection.setFPS($0) }),
                    in: AppSettings.DetectionSettings.fpsRange) {
                LabeledContent("Detect rate", value: "\(detection.settings.fps) fps")
            }
            .help("How many frames per second the person detector looks at. 5 is plenty for people walking; more costs CPU/energy.")
            Toggle("Debug overlay", isOn: Binding(get: { detection.settings.showDebugOverlay }, set: { detection.setShowDebugOverlay($0) }))
                .help("Also show birds, low-score boxes and the detector's speed on the preview.")
            LabeledContent("Seeing") { Text(seeingText).foregroundStyle(.secondary) }
        }
    }

    private var seeingText: String {
        guard case .loaded = model.modelStatus else { return "model not loaded" }
        let persons = detection.personCount, birds = detection.birdCount
        return "\(persons) \(persons == 1 ? "person" : "people")" + (detection.settings.showDebugOverlay ? " · \(birds) \(birds == 1 ? "bird" : "birds")" : "")
    }
}

private struct IPCameraSection: View {
    @Environment(CameraController.self) private var camera

    var body: some View {
        LabeledContent("Camera", value: RTSPURL.host(of: camera.settings.rtsp.url) ?? "—")
        if camera.previewStats.width > 0 {
            LabeledContent("Main stream", value: "\(camera.previewStats.width)×\(camera.previewStats.height)")
        }
        Toggle("Use sub-stream for detection", isOn: Binding(
            get: { camera.settings.rtsp.useSubStreamForDetection },
            set: { camera.setUseSubStream($0) }
        ))
        .help("Detect on the camera's low-resolution stream (…/102) to save CPU. The preview stays on the main stream.")
        LabeledContent("Detect stream") { Text(detectText).foregroundStyle(.secondary) }
        Button("Log In Again…") { camera.showLoginSheet() }
    }

    private var detectText: String {
        switch camera.detectStream {
        case .sameAsPreview: "main stream"
        case .probing: "looking for sub-stream…"
        case .separate(_, let w, let h): "sub-stream \(w)×\(h)"
        case .availableButOff(let w, let h): "main (sub-stream \(w)×\(h) available)"
        case .notFound(let why): "main stream (\(why.lowercased()))"
        }
    }
}

private struct WebcamSection: View {
    @Environment(CameraController.self) private var camera

    var body: some View {
        if camera.webcams.isEmpty {
            Text("No webcam connected.").foregroundStyle(.secondary)
        } else {
            Picker("Device", selection: Binding(
                get: { camera.settings.webcam.deviceID ?? camera.webcams.first?.id ?? "" },
                set: { camera.selectWebcam($0) }
            )) {
                ForEach(camera.webcams) { Text($0.name).tag($0.id) }
            }
        }
        Picker("Anti-flicker", selection: Binding(
            get: { camera.settings.webcam.powerLineFrequency },
            set: { camera.setPowerLineFrequency($0) }
        )) {
            Text("50 Hz").tag(PowerLineFrequency.hz50)
            Text("60 Hz").tag(PowerLineFrequency.hz60)
            Text("Off").tag(PowerLineFrequency.off)
        }
        .pickerStyle(.segmented)
        .help("Match your mains frequency so lights don't flicker in the picture (50 Hz in India/Europe).")
        LabeledContent("Camera reports") {
            Text(antiFlickerText).foregroundStyle(antiFlickerOK ? Color.secondary : Color.orange)
        }
    }

    private var antiFlickerOK: Bool {
        if case .applied(let req, let back) = camera.antiFlicker { return req == back }
        return true
    }

    private var antiFlickerText: String {
        switch camera.antiFlicker {
        case .unknown: "—"
        case .notApplicable: "not a USB camera"
        case .unsupported(let why): why
        case .applied(let req, let back): req == back ? back.label : "\(back.label) (asked for \(req.label))"
        case .failed(let why): "failed: \(why)"
        }
    }
}

// MARK: - Status bar

private struct StatusBar: View {
    @Environment(AppModel.self) private var model
    @Environment(CameraController.self) private var camera

    var body: some View {
        HStack(spacing: 12) {
            Label(sourceText, systemImage: camera.settings.source == .rtsp ? "network" : "web.camera")
            Divider().frame(height: 12)
            stateLabel
            if camera.state.isLive {
                Divider().frame(height: 12)
                Text("\(camera.previewStats.width)×\(camera.previewStats.height) · \(String(format: "%.1f", camera.previewStats.fps)) fps")
                    .monospacedDigit()
                if case .separate = camera.detectStream {
                    Divider().frame(height: 12)
                    Text("detect \(camera.detectStats.width)×\(camera.detectStats.height) · \(String(format: "%.1f", camera.detectStats.fps)) fps")
                        .monospacedDigit()
                }
            }
            Divider().frame(height: 12)
            modelLabel
            if camera.state.isLive, model.detection.stats.processed > 0 {
                Divider().frame(height: 12)
                Text("detecting \(String(format: "%.1f", model.detection.stats.fps)) fps · \(Int(model.detection.stats.totalMS.rounded())) ms")
                    .monospacedDigit()
                    .help("Person detector rate and time per frame (letterbox + model + decode)")
            }
            Spacer()
            Label("Disarmed", systemImage: "shield.slash")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var sourceText: String {
        camera.state == .idle ? "Source: none" : camera.sourceName
    }

    @ViewBuilder private var stateLabel: some View {
        switch camera.state {
        case .idle: Label("Stopped", systemImage: "stop.circle")
        case .connecting: Label("Connecting…", systemImage: "arrow.triangle.2.circlepath")
        case .live: Label("Live", systemImage: "dot.radiowaves.left.and.right").foregroundStyle(.green)
        case .reconnecting: Label("Reconnecting…", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
        case .failed: Label("Stopped (error)", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
        }
    }

    @ViewBuilder private var modelLabel: some View {
        switch model.modelStatus {
        case .notLoaded, .loading:
            Label("Model: loading…", systemImage: "hourglass")
        case .loaded(let info):
            Label("Model: \(info.name) \(info.inputWidth)×\(info.inputHeight)", systemImage: "checkmark.circle")
        case .failed(let message):
            Label("Model failed: \(message)", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
        }
    }
}
