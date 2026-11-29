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
        .environment(model.zoneEditor)
        .environment(model.sound)
        .sheet(isPresented: $camera.showLogin) {
            LoginSheet().environment(model.camera)
        }
    }
}

// MARK: - Preview

private struct PreviewArea: View {
    @Environment(CameraController.self) private var camera

    var body: some View {
        // The edit bar sits below the picture, never over it (the shape being drawn must stay visible).
        VStack(spacing: 0) {
            ZStack {
                Color.black
                PreviewView(hub: camera.previewHub)
                ZonesLayer()
                if camera.state.isLive { DetectionOverlay() }
                StateOverlay()
                StopSoundOverlay()
            }
            ZoneEditBar()
        }
    }
}

/// Zones + masks (and the editor) over the picture. Its own view so the 2 Hz stats only re-evaluate this.
private struct ZonesLayer: View {
    @Environment(CameraController.self) private var camera
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor

    var body: some View {
        let size = CGSize(width: camera.previewStats.width, height: camera.previewStats.height)
        ZonesOverlay(zones: detection.zones, masks: detection.masks, flashing: detection.flashing,
                     contentSize: camera.state.isLive ? size : .zero, editorModel: editor, detection: detection)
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
            if !camera.settings.onboardingCompleted {
                GettingStartedSection()
            }
            SoundSection()
            SnapshotsSection()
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
            ZonesSection()
            MasksSection()
        }
        .formStyle(.grouped)
    }
}

/// Latest snapshot + count, opens the Library window (⌘L).
private struct SnapshotsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let lib = model.library
        Section("Snapshots") {
            if let s = lib.snapshots.first {
                HStack(spacing: 8) {
                    FileImage(url: lib.cropURL(s), maxPixels: 160)
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Last: \(s.zoneName)").font(.callout)
                        Text(s.date.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Text(lib.isLoaded ? "\(lib.snapshots.count) saved" : "Loading…").foregroundStyle(.secondary)
                Spacer()
                OpenLibraryButton(title: "Open Library")
            }
        }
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
                .help("Also show birds, low-score boxes, why each grey box doesn't count, the detect region and the detector's speed.")
            LabeledContent("Seeing") { Text(seeingText).foregroundStyle(.secondary) }
        }
    }

    private var seeingText: String {
        guard case .loaded = model.modelStatus else { return "model not loaded" }
        let persons = detection.personCount, birds = detection.birdCount
        var text = "\(persons) \(persons == 1 ? "person" : "people")"
        if !detection.zones.isEmpty { text += ", \(detection.countingCount) in zones" }
        if detection.settings.showDebugOverlay { text += " · \(birds) \(birds == 1 ? "bird" : "birds")" }
        return text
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
    @Environment(SoundController.self) private var sound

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
            if camera.state.isLive, model.detection.isNight {
                Divider().frame(height: 12)
                Label("Night mode", systemImage: "moon.fill")
                    .help("The picture is grayscale (IR), so the stricter night profile is used (Settings → Advanced).")
            }
            if let e = model.detection.recentEvents.first {
                Divider().frame(height: 12)
                Label("\(e.zoneName) \(e.date.formatted(date: .omitted, time: .standard))", systemImage: "bell.fill")
                    .help("Last zone trigger")
            }
            Spacer()
            if sound.isPlaying {
                Label("Playing", systemImage: "speaker.wave.3.fill").foregroundStyle(.red)
                Divider().frame(height: 12)
            }
            if sound.anyFallback {
                Label("Output missing", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .help("A chosen speaker isn't connected; sounds play on the system default until it's back.")
                Divider().frame(height: 12)
            }
            if let muted = sound.snoozeText {
                Label(muted, systemImage: "speaker.slash.fill").foregroundStyle(.orange)
                Divider().frame(height: 12)
            }
            Button { sound.toggleArmed() } label: {
                Label(sound.armed ? "Armed" : "Disarmed", systemImage: sound.armed ? "shield.fill" : "shield.slash")
                    .foregroundStyle(sound.armed ? Color.green : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(sound.armed ? "Click to disarm (⌘⇧A)" : "Click to arm (⌘⇧A)")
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

// MARK: - Zones & masks

private struct ZonesSection: View {
    @Environment(CameraController.self) private var camera
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor

    var body: some View {
        Section {
            if detection.zones.isEmpty {
                Text("Draw up to two zones on the ground where people walk. A person counts when their feet are inside.")
                    .foregroundStyle(.secondary)
            }
            ForEach(detection.zones) { zone in
                ZoneRow(zone: zone)
            }
            if detection.zones.count < Zone.maxCount {
                Button("Add Zone…") { editor.begin(.zone(nil)) }
                    .disabled(editor.isEditing || !camera.state.isLive)
                    .help(camera.state.isLive ? "Draw a new zone on the picture" : "Connect to the camera first")
            }
        } header: {
            Text("Zones")
        }
    }
}

private struct ZoneRow: View {
    @Environment(DetectionController.self) private var detection
    @Environment(SoundController.self) private var sound
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(CameraController.self) private var camera
    let zone: Zone
    @State private var showRules = false

    var body: some View {
        let f = detection.filters
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Menu {
                    ForEach(ZoneColor.allCases) { c in
                        Button(c.rawValue.capitalized) { detection.updateZone(zone.id) { $0.color = c } }
                    }
                } label: {
                    Circle().fill(Color(zone.color)).frame(width: 12, height: 12)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Colour")
                TextField("Name", text: Binding(get: { zone.name }, set: { name in detection.updateZone(zone.id) { $0.name = name } }))
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    .font(.body.weight(.medium))
                Toggle("On", isOn: Binding(get: { zone.enabled }, set: { on in detection.updateZone(zone.id) { $0.enabled = on } }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .help(zone.enabled ? "Zone is on" : "Zone is off")
            }
            Text(activityText).font(.caption).foregroundStyle(detection.flashing.contains(zone.id) ? .red : .secondary)
            HStack {
                Button("Edit Shape") { editor.begin(.zone(zone.id), points: zone.points) }
                    .disabled(editor.isEditing || !camera.state.isLive)
                Button("Delete", role: .destructive) {
                    sound.stop(zone.id)
                    detection.updateZones { $0.removeAll { $0.id == zone.id } }
                }
                .disabled(editor.isEditing)
            }
            .controlSize(.small)
            ZoneSoundView(zone: zone)
            DisclosureGroup("Rules\(zone.hasOverrides ? " (custom)" : "")", isExpanded: $showRules) {
                Picker("Person is in the zone when", selection: Binding(get: { zone.rule }, set: { r in detection.updateZone(zone.id) { $0.rule = r } })) {
                    ForEach(ZoneRule.allCases) { Text($0.label).tag($0) }
                }
                Stepper(value: binding(\.threshold, f.threshold), in: 0.3...0.95, step: 0.05) {
                    LabeledContent("Min confidence", value: "\(Int((zone.threshold ?? f.threshold) * 100)) %")
                }
                .help("Median score over the last \(f.scoreWindow) detections a person must reach (Layer 3).")
                Stepper(value: binding(\.minHeight, f.minHeight), in: 0.01...0.8, step: 0.01) {
                    LabeledContent("Min person height", value: "\(Int(((zone.minHeight ?? f.minHeight) * 100).rounded())) % of picture")
                }
                .help("Smaller boxes are ignored (pigeons far away look small). Use Calibrate size.")
                CalibrateView(zone: zone)
                Stepper(value: intBinding(\.persistenceFrames, f.persistenceFrames), in: 1...20) {
                    LabeledContent("Persistence", value: "\(zone.persistenceFrames ?? f.persistenceFrames) frames")
                }
                .help("Consecutive detections inside the zone before it triggers (default \(f.persistenceFrames); 1 = the first frame, confirmed by the second look; at 5 fps each extra frame adds 0.2 s).")
                Stepper(value: binding(\.minDwellSeconds, f.minDwellSeconds), in: 0...120, step: 1) {
                    LabeledContent("Min time in zone", value: "\(Int(zone.minDwellSeconds ?? f.minDwellSeconds)) s")
                }
                Stepper(value: binding(\.cooldownSeconds, f.cooldownSeconds), in: 0...600, step: 5) {
                    LabeledContent("Cooldown", value: "\(Int(zone.cooldownSeconds ?? f.cooldownSeconds)) s")
                }
                .help("Quiet time after a trigger. The zone re-arms sooner once it has been empty for \(Int(f.rearmAfterSeconds)) s.")
                if zone.hasOverrides {
                    Button("Use Defaults") { detection.updateZone(zone.id) { $0.clearOverrides() } }
                        .controlSize(.small)
                }
            }
            .font(.callout)
        }
        .padding(.vertical, 2)
    }

    private var activityText: String {
        if detection.flashing.contains(zone.id) { return "Triggered!" }
        guard let a = detection.activity[zone.id], let last = a.lastEvent else {
            return zone.enabled ? "No triggers yet" : "Off"
        }
        let outcome = sound.lastDecision[zone.id].map { $0 == .play ? "" : " (\($0.label))" } ?? ""
        return "Last trigger \(last.formatted(date: .omitted, time: .standard))\(outcome) · \(a.count) this session"
    }

    private func binding(_ key: WritableKeyPath<Zone, Double?>, _ fallback: Double) -> Binding<Double> {
        Binding(get: { zone[keyPath: key] ?? fallback },
                set: { v in detection.updateZone(zone.id) { $0[keyPath: key] = (v * 1000).rounded() / 1000 } })
    }

    private func intBinding(_ key: WritableKeyPath<Zone, Int?>, _ fallback: Int) -> Binding<Int> {
        Binding(get: { zone[keyPath: key] ?? fallback }, set: { v in detection.updateZone(zone.id) { $0[keyPath: key] = v } })
    }
}

/// "Calibrate size" (DETECTION_AND_PIGEONS.md Layer 2): stand in the zone for 5 s → suggested minimum height.
private struct CalibrateView: View {
    @Environment(DetectionController.self) private var detection
    let zone: Zone

    var body: some View {
        let mine = detection.calibration.zoneID == zone.id
        VStack(alignment: .leading, spacing: 4) {
            switch mine ? detection.calibration : .idle {
            case .idle:
                Button("Calibrate Size…") { detection.startCalibration(zoneID: zone.id) }
                    .controlSize(.small)
                    .help("Stand in the zone for 5 seconds. NotifyMotion measures your height in the picture and suggests half of it as the minimum.")
            case .measuring(_, let n):
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Stand in \(zone.name)… \(n) measurements").font(.caption)
                    Button("Cancel") { detection.cancelCalibration() }.controlSize(.small)
                }
            case .done(_, let h, let suggested, let n):
                Text("You are \(pct(h)) of the picture (\(n) measurements). Suggested minimum: \(pct(suggested)).")
                    .font(.caption)
                HStack {
                    Button("Apply \(pct(suggested))") {
                        detection.updateZone(zone.id) { $0.minHeight = suggested }
                        detection.cancelCalibration()
                    }
                    Button("Dismiss") { detection.cancelCalibration() }
                }
                .controlSize(.small)
            case .failed(_, let why):
                Text(why).font(.caption).foregroundStyle(.orange)
                Button("Try Again") { detection.startCalibration(zoneID: zone.id) }.controlSize(.small)
            }
        }
    }

    private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded())) %" }
}

private struct MasksSection: View {
    @Environment(CameraController.self) private var camera
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor

    var body: some View {
        Section {
            if detection.masks.isEmpty {
                Text("Optional: cover ledges, wires or feeders where pigeons sit. Boxes whose feet are inside a mask are ignored.")
                    .foregroundStyle(.secondary)
            }
            ForEach(detection.masks) { mask in
                HStack {
                    TextField("Name", text: Binding(get: { mask.name }, set: { name in
                        detection.updateMasks { ms in if let i = ms.firstIndex(where: { $0.id == mask.id }) { ms[i].name = name } }
                    }))
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    Button("Edit") { editor.begin(.mask(mask.id), points: mask.points) }
                        .disabled(editor.isEditing || !camera.state.isLive)
                    Button("Delete", role: .destructive) { detection.updateMasks { $0.removeAll { $0.id == mask.id } } }
                        .disabled(editor.isEditing)
                    Toggle("On", isOn: Binding(get: { mask.enabled }, set: { on in
                        detection.updateMasks { ms in if let i = ms.firstIndex(where: { $0.id == mask.id }) { ms[i].enabled = on } }
                    }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                }
                .controlSize(.small)
            }
            if detection.masks.count < IgnoreMask.maxCount {
                Button("Add Ignore Mask…") { editor.begin(.mask(nil)) }
                    .disabled(editor.isEditing || !camera.state.isLive)
            }
        } header: {
            Text("Ignore masks")
        }
    }
}
