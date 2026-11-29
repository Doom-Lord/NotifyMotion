// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Camera", systemImage: "video") {
                CameraSettingsView()
            }
            Tab("Sounds", systemImage: "speaker.wave.2") {
                SoundSettingsView()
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
                Text("Don't put the username or password in these URLs: NotifyMotion asks for them at launch and keeps them in memory only. If you paste a URL with a login, the login is removed before the URL is saved.")
                    .foregroundStyle(.secondary)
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
