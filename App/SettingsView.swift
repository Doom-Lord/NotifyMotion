// SPDX-License-Identifier: GPL-3.0-or-later
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                GeneralSettingsView()
            }
            Tab("Camera", systemImage: "video") {
                CameraSettingsView()
            }
            Tab("Sounds", systemImage: "speaker.wave.2") {
                SoundSettingsView()
            }
            Tab("Tapo Hub", systemImage: "light.beacon.max") {
                TapoSettingsView()
            }
            Tab("Library", systemImage: "photo.on.rectangle") {
                LibrarySettingsView()
            }
            Tab("Advanced", systemImage: "slider.horizontal.3") {
                FilterSettingsView()
            }
        }
        .frame(width: 620, height: 560)
    }
}

private struct CameraSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var mainURL = ""
    @State private var detectURL = ""
    @State private var error: String?
    @State private var saved = false

    var body: some View {
        let camera = model.camera
        Form {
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
                }
                .disabled(!model.camera.settings.onboardingCompleted)
            } footer: {
                Text("The guide at the top of the main window's side panel: camera, zones, sounds.")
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
