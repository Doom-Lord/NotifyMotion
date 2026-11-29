// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Camera", systemImage: "video") {
                CameraSettingsView()
            }
            Tab("Advanced", systemImage: "slider.horizontal.3") {
                ModelSettingsView()
            }
        }
        .frame(width: 560, height: 400)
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

private struct ModelSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Detection model") {
                switch model.modelStatus {
                case .loaded(let info):
                    LabeledContent("Model", value: info.name)
                    LabeledContent("Input", value: "\(info.inputName) \(info.inputWidth)×\(info.inputHeight)")
                    LabeledContent("Output", value: "\(info.outputName) \(info.outputShape.map(String.init).joined(separator: "×"))")
                    LabeledContent("Compute units", value: info.computeUnits)
                    LabeledContent("Devices", value: info.availableDevices.joined(separator: ", "))
                    LabeledContent("Labels", value: "\(info.labelCount)")
                case .failed(let message):
                    Text(message).foregroundStyle(.red)
                default:
                    Text("Loading…").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}
