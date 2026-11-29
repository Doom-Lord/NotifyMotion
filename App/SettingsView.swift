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
        @Bindable var model = model
        NavigationSplitView {
            List(panes, selection: Binding(get: { model.settingsPane }, set: { if let p = $0 { model.settingsPane = p } })) { pane in
                Label(pane.title, systemImage: pane.icon).tag(pane)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 180, max: 220)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            page(model.settingsPane)
                .navigationTitle(model.settingsPane.title)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, idealWidth: 840, minHeight: 600, idealHeight: 720)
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

private struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let login = model.loginItem
        Form {
            Section {
                Toggle("Start NotifyMotion at login", isOn: Binding(get: { login.enabled }, set: { login.set($0) }))
                if login.needsApproval {
                    HStack {
                        Text("Turn NotifyMotion on in System Settings → General → Login Items.")
                            .font(.callout).foregroundStyle(.orange)
                        Spacer()
                        Button("Open Login Items") {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                    }
                }
                if let e = login.error {
                    Text(e).font(.callout).foregroundStyle(.red)
                }
            } header: {
                Text("Startup")
            } footer: {
                Text(model.camera.settings.rtsp.rememberLogin
                     ? "At login NotifyMotion opens its window and reconnects to the camera with the login saved in the Keychain."
                     : "At login NotifyMotion opens its window and asks for the camera login, unless you ticked “Remember the login” in the login sheet.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("Show the Getting Started Guide Again") {
                    model.camera.updateSettings { $0.onboardingCompleted = false }
                    model.settingsPane = .gettingStarted
                }
                .disabled(!model.camera.settings.onboardingCompleted)
            } footer: {
                Text("Settings → Getting Started: camera, zones, sounds.")
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Closing the window", value: "keeps NotifyMotion running")
                LabeledContent("While armed", value: "the Mac doesn't idle-sleep (the display may)")
                LabeledContent("Quit", value: "menu-bar icon → Quit, or ⌘Q")
            } header: {
                Text("Running in the background")
            } footer: {
                Text("The shield in the menu bar shows whether NotifyMotion is armed and lets you arm, disarm, stop a sound or open the window.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { login.refresh() }
    }
}
