// SPDX-License-Identifier: GPL-3.0-or-later
import ServiceManagement
import SwiftUI

/// Settings → one page per category in a sidebar (System Settings / SecuritySpy style).
enum SettingsPane: String, CaseIterable, Identifiable {
    case gettingStarted, general, camera, zones, masks, detection, sounds, tapo, snapshots, advanced

    var id: Self { self }

    var title: String {
        switch self {
        case .gettingStarted: "Getting Started"
        case .general: "General"
        case .camera: "Camera"
        case .zones: "Zones"
        case .masks: "Ignore Masks"
        case .detection: "Detection"
        case .sounds: "Sounds"
        case .tapo: "Tapo Hub"
        case .snapshots: "Snapshots"
        case .advanced: "Advanced"
        }
    }

    var icon: String {
        switch self {
        case .gettingStarted: "sparkles"
        case .general: "gearshape"
        case .camera: "video"
        case .zones: "pentagon"
        case .masks: "eye.slash"
        case .detection: "person.fill.viewfinder"
        case .sounds: "speaker.wave.2"
        case .tapo: "light.beacon.max"
        case .snapshots: "photo.on.rectangle"
        case .advanced: "slider.horizontal.3"
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let session = model.settingsSession
        HStack(spacing: 0) {
            SettingsSidebar(panes: panes, selection: model.settingsPane,
                            unsaved: { session.hasUnsavedChanges($0) }) { pane in
                guard pane != model.settingsPane else { return }
                session.confirmLeaving(model.settingsPane) { model.settingsPane = pane }
            }
            Divider()
            page(model.settingsPane)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(SettingsColors.content)
        }
        .navigationTitle("Settings")
        .frame(width: 960, height: 800)
        .background(SettingsWindowHook(session: session))
        .onChange(of: session.unsavedPanes) { session.updateEditedMark() }
        .onChange(of: model.camera.settings.onboardingCompleted) { _, done in
            if done, model.settingsPane == .gettingStarted { model.settingsPane = .general }
        }
        .environment(model.camera)
        .environment(model.detection)
        .environment(model.sound)
        .environment(model.zoneEditor)
    }

    /// The guide only shows while setup is unfinished.
    private var panes: [SettingsPane] {
        model.camera.settings.onboardingCompleted ? SettingsPane.allCases.filter { $0 != .gettingStarted } : SettingsPane.allCases
    }

    @ViewBuilder private func page(_ pane: SettingsPane) -> some View {
        switch pane {
        case .gettingStarted: GettingStartedView()
        case .general: GeneralSettingsView()
        case .camera: CameraSettingsView()
        case .zones: ZonesSettingsView()
        case .masks: MasksSettingsView()
        case .detection: DetectionSettingsView()
        case .sounds: SoundSettingsView()
        case .tapo: TapoSettingsView()
        case .snapshots: LibrarySettingsView()
        case .advanced: FilterSettingsView()
        }
    }
}

private struct CameraSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var mainURL = ""
    @State private var detectURL = ""
    @State private var error: String?
    @State private var saved = false

    var body: some View {
        let camera = model.camera
        Form {
            Section {
                Picker("Source", selection: Binding(
                    get: { camera.settings.source },
                    set: { source in
                        if source == .rtsp {
                            camera.useIPCamera()
                            if camera.showLogin { openWindow(id: WindowID.main) }   // the login sheet is on the main window
                        } else {
                            camera.useWebcam()
                        }
                    }
                )) {
                    Text("IP camera").tag(AppSettings.SourceKind.rtsp)
                    Text("Webcam").tag(AppSettings.SourceKind.webcam)
                }
                .pickerStyle(.segmented)
                TextField("Name", text: Binding(
                    get: { camera.settings.cameraName },
                    set: { name in camera.updateSettings { $0.cameraName = String(name.prefix(AppSettings.cameraNameMaxLength)) } }
                ), prompt: Text(camera.sourceName == "none" ? "e.g. Front Gate" : camera.sourceName))
                .help("Shown in the window title and the menu bar instead of the camera's address")
            } footer: {
                Text("The name is shown in the window title and the menu bar. Leave it empty to show the camera's address.")
                    .foregroundStyle(.secondary)
            }
            if camera.settings.source == .webcam {
                Section("Webcam") { WebcamSection() }
            } else {
                IPCameraStatusSection()
                Section {
                    TextField("Main stream URL", text: $mainURL, prompt: Text(RTSPURL.defaultMain))
                        .autocorrectionDisabled()
                    TextField("Detect stream URL", text: $detectURL, prompt: Text("automatic (…/102 if the camera has it)"))
                        .autocorrectionDisabled()
                    Toggle("Use sub-stream for detection", isOn: Binding(
                        get: { camera.settings.rtsp.useSubStreamForDetection },
                        set: { camera.setUseSubStream($0) }
                    ))
                } header: {
                    Text("IP camera (RTSP over TCP)")
                } footer: {
                    Text("Don't put the username or password in these URLs: NotifyMotion asks for them in the login sheet and keeps them in memory (and in the Keychain if you tick Remember there). If you paste a URL with a login, the login is removed before the URL is saved.")
                        .foregroundStyle(.secondary)
                }
                if camera.settings.rtsp.rememberLogin {
                    Section {
                        HStack {
                            Text("The camera login is saved in the Keychain.")
                            Spacer()
                            Button("Forget Saved Login", role: .destructive) { camera.forgetRememberedLogin() }
                        }
                    } footer: {
                        Text("Forgetting it keeps this session connected; the login sheet asks again at the next launch.")
                            .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    if let error { Text(error).foregroundStyle(.red).font(.callout) }
                    else if saved { Text("Saved.").foregroundStyle(.secondary).font(.callout) }
                    Spacer()
                    Button("Apply") {
                        do {
                            try camera.applyStreamURLs(main: mainURL, detect: detectURL)
                            mainURL = camera.settings.rtsp.url
                            detectURL = camera.settings.rtsp.detectStreamURL ?? ""
                            error = nil
                            saved = true
                        } catch let e {
                            error = e.localizedDescription
                            saved = false
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            mainURL = camera.settings.rtsp.url
            detectURL = camera.settings.rtsp.detectStreamURL ?? ""
        }
    }
}

/// Settings → General: start at login (Save), the guide, how the app runs in the background.
@MainActor
@Observable
final class GeneralSettingsEditor: SettingsPageEditor {
    var draft: SettingsDraft<Bool>
    private(set) var saveError: String?
    private let login: LoginItemController

    init(login: LoginItemController) {
        self.login = login
        draft = SettingsDraft(login.enabled)
    }

    var hasUnsavedChanges: Bool { draft.hasUnsavedChanges }

    /// The login item can change in System Settings while the page is open.
    func refresh() {
        login.refresh()
        draft.rebase(login.enabled)
    }

    func save() {
        login.set(draft.value)
        saveError = login.error
        draft.markSaved(login.enabled)
    }

    func revert() {
        draft.revert()
        saveError = nil
    }
}

private struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let login = model.loginItem
        let editor = model.settingsSession.general
        @Bindable var e = editor
        SettingsPage(editor: editor, help: Self.help) {
            SettingsForm {
                LabeledContent("Startup:") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Toggle("Start NotifyMotion at login", isOn: $e.draft.value)
                            InfoButton(model.camera.settings.rtsp.rememberLogin
                                       ? "At login NotifyMotion opens its window and reconnects to the camera with the login saved in the Keychain."
                                       : "At login NotifyMotion opens its window and asks for the camera login, unless you ticked “Remember the login” in the login sheet.")
                        }
                        if login.needsApproval {
                            Text("Turn NotifyMotion on in System Settings → General → Login Items.")
                                .font(.callout).foregroundStyle(.orange)
                            Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                        }
                    }
                }
                LabeledContent("Guide:") {
                    Button("Show the Getting Started Guide Again") {
                        model.camera.updateSettings { $0.onboardingCompleted = false }
                        model.settingsPane = .gettingStarted
                    }
                    .disabled(!model.camera.settings.onboardingCompleted)
                }
                SettingsSectionHeader("Running in the background")
                LabeledContent("Closing the window:") { Text("keeps NotifyMotion running") }
                LabeledContent("While armed:") { Text("the Mac doesn't idle-sleep (the display may)") }
                LabeledContent("Quit:") {
                    HStack(spacing: 6) {
                        Text("menu-bar icon → Quit, or ⌘Q")
                        InfoButton("The shield in the menu bar shows whether NotifyMotion is armed and lets you arm, disarm, stop a sound or open the window.")
                    }
                }
            }
            .toggleStyle(.checkbox)
        }
        .onAppear { editor.refresh() }
    }

    static let help = """
        Start at login takes effect when you press Save. macOS may ask you to allow NotifyMotion in \
        System Settings → General → Login Items.

        Closing the window keeps NotifyMotion running in the menu bar, so detection and alarms carry on. \
        Quit from the menu-bar icon or with ⌘Q.
        """
}

/// Gives the Settings session the window (sheets, close button dot) and lets it stop the window
/// closing while there are unsaved changes.
private struct SettingsWindowHook: NSViewRepresentable {
    let session: SettingsSession

    func makeNSView(context: Context) -> WindowReporter {
        let view = WindowReporter()
        view.onWindow = { [weak session] window in
            guard let session else { return }
            session.window = window
            if let window {
                SettingsWindowCloseGuard.install(on: window) { [weak session] w in session?.windowShouldClose(w) ?? true }
            }
        }
        return view
    }

    func updateNSView(_ view: WindowReporter, context: Context) {}
}

final class WindowReporter: NSView {
    var onWindow: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?(window)
    }
}
