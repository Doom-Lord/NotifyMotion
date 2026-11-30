// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// Settings → Camera and Settings → Detection (SecuritySpy-style pages with a Save button).

/// Settings → Camera: name, SecuritySpy streams and API key.
struct CameraSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let camera = model.camera
        let editor = model.settingsSession.camera
        @Bindable var e = editor
        SettingsPage(editor: editor, help: Self.help) {
            SettingsForm {
                SettingsRow("Name") {
                    HStack(spacing: 6) {
                        TextField("", text: $e.draft.value.cameraName,
                                  prompt: Text(camera.sourceName == "none" ? "e.g. Front Gate" : camera.sourceName))
                            .frame(width: 300)
                        InfoButton("Shown in the window title and the menu bar. Leave it empty to show the server's address.")
                    }
                }
                SecuritySpyRows(editor: editor)
            }
        }
        .onChange(of: camera.showLogin) { _, show in
            if show { openWindow(id: WindowID.main) }   // the login sheet is on the main window
        }
    }

    static let help = """
        The camera NotifyMotion watches, through SecuritySpy's re-stream (RTSP over TCP), so the camera \
        keeps one connection: SecuritySpy's. Changes take effect when you press Save.
        """
}

private struct SecuritySpyRows: View {
    @Environment(CameraController.self) private var camera
    @Environment(\.openWindow) private var openWindow
    @Bindable var editor: SliceEditor<CameraPage>

    var body: some View {
        SettingsSectionHeader("SecuritySpy re-stream (RTSP over TCP)")
        SettingsRow("Server") { Text(server) }
        if camera.previewStats.width > 0 {
            SettingsRow("Main stream") { Text("\(camera.previewStats.width)×\(camera.previewStats.height)") }
        }
        SettingsRow("Detect stream") { Text(detectText).foregroundStyle(.secondary) }
        SettingsRow("API key") {
            HStack {
                Button("Enter Key Again…") {
                    camera.showLoginSheet()
                    openWindow(id: WindowID.main)   // the login sheet is on the main window
                }
                if camera.settings.rtsp.rememberLogin {
                    Button("Forget Saved Key", role: .destructive) { camera.forgetRememberedLogin() }
                    InfoButton("The API key is saved in the Keychain. Forgetting it keeps this session connected; the login sheet asks again at the next launch.")
                }
            }
        }
        SettingsRow("Main stream URL") {
            TextField("", text: $editor.draft.value.mainURL, prompt: Text(RTSPURL.defaultMain))
                .autocorrectionDisabled()
                .frame(width: 360)
        }
        SettingsRow("Detect stream URL") {
            HStack(spacing: 6) {
                TextField("", text: $editor.draft.value.detectURL, prompt: Text("none: detect on the main stream"))
                    .autocorrectionDisabled()
                    .frame(width: 360)
                InfoButton("""
                    Usually leave this empty. Optional: a second SecuritySpy URL for the same camera at a smaller size \
                    (e.g. width=640). It only sets the detection rhythm (the detector still looks at the main stream \
                    around your zones), and SecuritySpy has to re-encode it, which costs CPU on the SecuritySpy Mac. \
                    Both URLs come from SecuritySpy's URL Generator; a pasted auth=<key> is taken out before saving.
                    """)
            }
        }
    }

    private var server: String {
        let url = camera.settings.rtsp.url
        guard let host = RTSPURL.host(of: url) else { return "—" }
        let port = URLComponents(string: url)?.port.map { ":\($0)" } ?? ""
        let number = URLComponents(string: url)?.queryItems?.first { $0.name.lowercased() == "cameranum" }?.value
        return "\(host)\(port)" + (number.map { ", camera \($0)" } ?? "")
    }

    private var detectText: String {
        switch camera.detectStream {
        case .sameAsPreview: "main stream"
        case .probing: "connecting…"
        case .separate(_, let w, let h): "detect stream \(w)×\(h)"
        case .notFound(let why): "main stream (\(why.lowercased()))"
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
