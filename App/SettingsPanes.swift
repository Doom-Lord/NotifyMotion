// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// Settings → Camera and Settings → Detection (SecuritySpy-style pages with a Save button).

/// Settings → Camera: source, name, and the IP camera's streams or the webcam.
struct CameraSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let camera = model.camera
        let editor = model.settingsSession.camera
        @Bindable var e = editor
        let page = e.draft.value
        SettingsPage(editor: editor, help: Self.help) {
            SettingsForm {
                SettingsRow("Source") {
                    Picker("", selection: $e.draft.value.source) {
                        Text("IP camera").tag(AppSettings.SourceKind.rtsp)
                        Text("Webcam").tag(AppSettings.SourceKind.webcam)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsRow("Name") {
                    HStack(spacing: 6) {
                        TextField("", text: $e.draft.value.cameraName,
                                  prompt: Text(camera.sourceName == "none" ? "e.g. Front Gate" : camera.sourceName))
                            .frame(width: 300)
                        InfoButton("Shown in the window title and the menu bar. Leave it empty to show the camera's address.")
                    }
                }
                if page.source == .rtsp {
                    IPCameraRows(editor: editor, sourceIsLive: camera.settings.source == .rtsp)
                } else {
                    WebcamRows(editor: editor, sourceIsLive: camera.settings.source == .webcam)
                }
            }
        }
        .onChange(of: camera.showLogin) { _, show in
            if show { openWindow(id: WindowID.main) }   // the login sheet is on the main window
        }
    }

    static let help = """
        Choose the camera NotifyMotion watches: an IP camera on your network (RTSP over TCP) or a USB webcam. \
        Changes take effect when you press Save; switching to the IP camera asks for its login on the main window.

        Each source keeps its own zones and ignore masks.
        """
}

private struct IPCameraRows: View {
    @Environment(CameraController.self) private var camera
    @Environment(\.openWindow) private var openWindow
    @Bindable var editor: SliceEditor<CameraPage>
    let sourceIsLive: Bool

    var body: some View {
        SettingsSectionHeader("IP camera (RTSP over TCP)")
        if sourceIsLive {
            SettingsRow("Camera") { Text(RTSPURL.host(of: camera.settings.rtsp.url) ?? "—") }
            if camera.previewStats.width > 0 {
                SettingsRow("Main stream") { Text("\(camera.previewStats.width)×\(camera.previewStats.height)") }
            }
            SettingsRow("Detect stream") { Text(detectText).foregroundStyle(.secondary) }
            SettingsRow("Login") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Button("Log In Again…") {
                            camera.showLoginSheet()
                            openWindow(id: WindowID.main)   // the login sheet is on the main window
                        }
                        if camera.settings.rtsp.rememberLogin {
                            Button("Forget Saved Login", role: .destructive) { camera.forgetRememberedLogin() }
                            InfoButton("The camera login is saved in the Keychain. Forgetting it keeps this session connected; the login sheet asks again at the next launch.")
                        }
                    }
                }
            }
        } else {
            SettingsRow("") { SettingsNote("Press Save to switch to the IP camera. NotifyMotion then asks for its login on the main window.") }
        }
        SettingsRow("Main stream URL") {
            TextField("", text: $editor.draft.value.mainURL, prompt: Text(RTSPURL.defaultMain))
                .autocorrectionDisabled()
                .frame(width: 360)
        }
        SettingsRow("Detect stream URL") {
            TextField("", text: $editor.draft.value.detectURL, prompt: Text("automatic (…/102 if the camera has it)"))
                .autocorrectionDisabled()
                .frame(width: 360)
        }
        SettingsRow("Detection") {
            HStack(spacing: 6) {
                Toggle("Use the sub-stream for detection", isOn: $editor.draft.value.useSubStream)
                InfoButton("Don't put the username or password in these URLs: NotifyMotion asks for them in the login sheet and keeps them in memory (and in the Keychain if you tick Remember there). If you paste a URL with a login, the login is removed before the URL is saved.")
            }
        }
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

private struct WebcamRows: View {
    @Environment(CameraController.self) private var camera
    @Bindable var editor: SliceEditor<CameraPage>
    let sourceIsLive: Bool

    var body: some View {
        SettingsSectionHeader("Webcam")
        SettingsRow("Device") {
            if camera.webcams.isEmpty {
                Text("No webcam connected.").foregroundStyle(.secondary)
            } else {
                Picker("", selection: Binding(
                    get: { editor.draft.value.webcamID ?? camera.webcams.first?.id ?? "" },
                    set: { editor.draft.value.webcamID = $0 }
                )) {
                    ForEach(camera.webcams) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        SettingsRow("Anti-flicker") {
            HStack(spacing: 6) {
                Picker("", selection: $editor.draft.value.powerLineFrequency) {
                    Text("50 Hz").tag(PowerLineFrequency.hz50)
                    Text("60 Hz").tag(PowerLineFrequency.hz60)
                    Text("Off").tag(PowerLineFrequency.off)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                InfoButton("Match your mains frequency so lights don't flicker in the picture (50 Hz in India and Europe).")
            }
        }
        if sourceIsLive {
            SettingsRow("Camera reports") {
                Text(antiFlickerText).foregroundStyle(antiFlickerOK ? Color.secondary : Color.orange)
            }
        } else {
            SettingsRow("") { SettingsNote("Press Save to switch to the webcam.") }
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

/// Settings → Detection: sensitivity preset, detect rate, debug overlay, live counts, model facts.
struct DetectionSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(DetectionController.self) private var detection

    var body: some View {
        let editor = model.settingsSession.detection
        @Bindable var e = editor
        SettingsPage(editor: editor, help: Self.help) {
            SettingsForm {
                SettingsRow("Sensitivity") {
                    VStack(alignment: .leading, spacing: 6) {
                        Picker("", selection: $e.draft.value.sensitivity) {
                            ForEach(FilterSettings.Sensitivity.allCases) { Text($0.label).tag(Optional($0)) }
                            if e.draft.value.sensitivity == nil { Text("Custom").tag(FilterSettings.Sensitivity?.none) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        SettingsNote(e.draft.value.sensitivity?.summary
                                     ?? "Changed by hand in Advanced. Pick a preset to reset those knobs (zones, masks, cooldown and learned boxes stay).")
                    }
                }
                SettingsRow("Detect rate") {
                    HStack(spacing: 6) {
                        StepperValue($e.draft.value.fps, in: AppSettings.DetectionSettings.fpsRange, width: 44) { "\($0)" }
                        Text("frames per second")
                        InfoButton("How many frames per second the person detector looks at. 5 is plenty for people walking; more costs CPU and energy.")
                    }
                }
                SettingsRow("Debug overlay") {
                    Toggle("Show birds, rejected boxes, the detect region and speed", isOn: $e.draft.value.showDebugOverlay)
                }
                SettingsRow("Seeing now") { Text(seeingText).foregroundStyle(.secondary) }
                SettingsSectionHeader("Detection model")
                ModelInfoRows()
            }
        }
    }

    static let help = """
        Sensitivity picks a tested set of the pigeon-defence knobs in Advanced (zones, masks, cooldown, \
        bird veto, region of interest and learned boxes stay as they are). Balanced is the default; High \
        also catches far or partly hidden people; Strict waits for 3 confident frames in a row.

        The debug overlay draws grey boxes for everything that didn't count and says which layer rejected it.
        """

    private var seeingText: String {
        guard case .loaded = model.modelStatus else { return "model not loaded" }
        let persons = detection.personCount, birds = detection.birdCount
        var text = "\(persons) \(persons == 1 ? "person" : "people")"
        if !detection.zones.isEmpty { text += ", \(detection.countingCount) in zones" }
        if detection.settings.showDebugOverlay { text += " · \(birds) \(birds == 1 ? "bird" : "birds")" }
        return text
    }
}

/// Facts about the bundled model.
private struct ModelInfoRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.modelStatus {
        case .loaded(let info):
            SettingsRow("Model") { Text(info.name) }
            SettingsRow("Input") { Text("\(info.inputName) \(info.inputWidth)×\(info.inputHeight)") }
            SettingsRow("Output") { Text("\(info.outputName) \(info.outputShape.map(String.init).joined(separator: "×"))") }
            SettingsRow("Compute units") { Text(info.computeUnits) }
            SettingsRow("Devices") { Text(info.availableDevices.joined(separator: ", ")) }
            SettingsRow("Labels") { Text("\(info.labelCount)") }
        case .failed(let message):
            SettingsRow("Model") { Text(message).foregroundStyle(.red) }
        default:
            SettingsRow("Model") { Text("Loading…").foregroundStyle(.secondary) }
        }
    }
}

/// Latest snapshot + count, opens the Library window (⌘L).
struct SnapshotsSummaryRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let lib = model.library
        SettingsRow("Library") {
            HStack(spacing: 10) {
                if let s = lib.snapshots.first {
                    FileImage(url: lib.cropURL(s), maxPixels: 160)
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Last: \(s.zoneName)").font(.callout)
                        Text(s.date.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(lib.isLoaded ? "\(lib.snapshots.count) saved, \(LibraryController.megabytes(lib.totalBytes))" : "Loading…")
                    .foregroundStyle(.secondary)
            }
        }
        SettingsRow("") {
            HStack {
                OpenLibraryButton(title: "Open Library")
                Button("Show in Finder") { lib.revealInFinder([]) }
            }
        }
    }
}
