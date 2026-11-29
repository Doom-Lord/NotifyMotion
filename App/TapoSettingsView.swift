// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Settings → Tapo Hub: log in to a Tapo hub (H200) on the LAN and choose its siren.
struct TapoSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var host = ""
    @State private var email = ""
    @State private var password = ""
    @State private var remember = true
    @State private var working = false
    @State private var error: String?

    var body: some View {
        let tapo = model.sound.tapo
        let s = tapo.settings
        Form {
            Section {
                Toggle("Ring the Tapo hub's siren when a zone triggers", isOn: Binding(get: { s.enabled }, set: { tapo.setEnabled($0) }))
                    .disabled(!s.isConfigured)
                LabeledContent("Status") {
                    Text(statusText(tapo)).foregroundStyle(statusColor(tapo.status))
                }
            } footer: {
                Text("Each zone can turn the hub off for itself under its sound settings. The siren rings with the zone's sound (armed and not muted), and Stop Sound, Disarm and Mute stop it.")
                    .foregroundStyle(.secondary)
            }
            Section {
                TextField("Hub IP address", text: $host, prompt: Text("192.168.1.50"))
                    .autocorrectionDisabled()
                TextField("Tapo account email", text: $email, prompt: Text("the email you sign in to the Tapo app with"))
                    .autocorrectionDisabled()
                    .textContentType(.username)
                SecureField("Password", text: $password, prompt: Text(tapo.hasPassword ? "unchanged" : "Tapo account password"))
                    .textContentType(.password)
                Toggle("Remember the password in the Keychain", isOn: $remember)
                HStack {
                    if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                    Spacer()
                    if working { ProgressView().controlSize(.small) }
                    Button(s.isConfigured ? "Reconnect" : "Connect") {
                        working = true
                        error = nil
                        Task {
                            error = await tapo.connect(host: host, email: email, password: password, remember: remember)
                            if error == nil { password = "" }
                            working = false
                        }
                    }
                    .disabled(working || host.isEmpty || email.isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
            } header: {
                Text("Hub")
            } footer: {
                Text("NotifyMotion talks to the hub directly on your network (HTTPS, no cloud). Give the hub a fixed IP address in your router. If the login is refused although the password is right, turn on Tapo app → Me → Tapo Lab → Third-Party Compatibility. Without “Remember”, the password is kept in memory only and you enter it again after each launch.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Siren sound", selection: Binding(get: { s.sound }, set: { v in tapo.update { $0.sound = v } })) {
                    Text("The hub's current sound").tag("")
                    if let sounds = tapo.info?.sounds, !sounds.isEmpty {
                        Divider()
                        ForEach(sounds, id: \.self) { Text($0).tag($0) }
                    } else if !s.sound.isEmpty {
                        Text(s.sound).tag(s.sound)
                    }
                }
                Stepper(value: Binding(get: { s.volume }, set: { v in tapo.update { $0.volume = v } }), in: TapoProtocol.volumeRange) {
                    LabeledContent("Volume", value: "\(s.volume) of 10")
                }
                Stepper(value: Binding(get: { s.durationSeconds }, set: { v in tapo.update { $0.durationSeconds = v } }),
                        in: TapoSettings.durationRange, step: 5) {
                    LabeledContent("Rings for", value: LoopLimit.text(Double(s.durationSeconds)))
                }
                HStack {
                    if tapo.isRinging {
                        Button("Stop") { tapo.stop() }
                    } else {
                        Button("Test Hub Alarm") { tapo.test() }
                            .disabled(!s.isConfigured || !tapo.hasPassword)
                            .help("Rings the hub's siren for 5 seconds now (also when disarmed).")
                    }
                    Spacer()
                    if s.isConfigured {
                        Button("Forget Hub", role: .destructive) {
                            tapo.forget()
                            host = ""
                            email = ""
                            password = ""
                        }
                    }
                }
            } header: {
                Text("Siren")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            host = s.host
            email = s.email
            remember = s.rememberPassword
        }
    }

    private func statusText(_ tapo: TapoController) -> String {
        var text = tapo.isRinging ? "Ringing" : tapo.status.text
        if tapo.status == .ready, let info = tapo.info {
            let what = [info.name, info.model].filter { !$0.isEmpty }.joined(separator: " · ")
            if !what.isEmpty { text += " (\(what))" }
        }
        return text
    }

    private func statusColor(_ status: TapoController.Status) -> Color {
        switch status {
        case .ready: .green
        case .error, .needsPassword: .orange
        default: .secondary
        }
    }
}
