// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Settings → Alarm → General, Tapo hub section: log in to a Tapo hub (H200) on the LAN (Connect, at
/// once) and choose its siren (the page's draft, Save).
struct TapoHubRows: View {
    @Environment(AppModel.self) private var model
    @Binding var hub: TapoPage
    @State private var host = ""
    @State private var email = ""
    @State private var password = ""
    @State private var remember = true
    @State private var working = false
    @State private var error: String?

    var body: some View {
        let tapo = model.sound.tapo
        let s = tapo.settings
        Group {
            SettingsRow("Siren") {
                HStack(spacing: 6) {
                    Toggle("Ring the Tapo hub's siren when the zone or the line triggers", isOn: $hub.enabled)
                        .disabled(!s.isConfigured)
                    InfoButton("The Zone and Line tabs can each turn the hub off for themselves. The siren rings with their sound (armed and not muted), and Stop Sound, Disarm and Mute stop it.")
                }
            }
            SettingsRow("Status") {
                Text(statusText(tapo)).foregroundStyle(statusColor(tapo.status))
            }
            SettingsRow("Hub IP address") {
                TextField("", text: $host, prompt: Text("192.168.1.50"))
                    .autocorrectionDisabled()
                    .frame(width: 280)
            }
            SettingsRow("Tapo account email") {
                TextField("", text: $email, prompt: Text("the email you sign in to the Tapo app with"))
                    .autocorrectionDisabled()
                    .textContentType(.username)
                    .frame(width: 280)
            }
            SettingsRow("Password") {
                SecureField("", text: $password, prompt: Text(tapo.hasPassword ? "unchanged" : "Tapo account password"))
                    .textContentType(.password)
                    .frame(width: 280)
            }
            SettingsRow("") {
                Toggle("Remember the password in the Keychain", isOn: $remember)
            }
            SettingsRow("") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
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
                        if working { ProgressView().controlSize(.small) }
                        if s.isConfigured {
                            Button("Forget Hub", role: .destructive) {
                                tapo.forget()
                                host = ""
                                email = ""
                                password = ""
                            }
                        }
                        InfoButton("NotifyMotion talks to the hub directly on your network (HTTPS, no cloud). Give the hub a fixed IP address in your router. If the login is refused although the password is right, turn on Tapo app → Me → Tapo Lab → Third-Party Compatibility. Without “Remember”, the password is kept in memory only and you enter it again after each launch.")
                    }
                    if let error { SettingsNote(error, color: .red) }
                }
            }
            SettingsRow("Siren sound") {
                Picker("", selection: $hub.sound) {
                    Text("The hub's current sound").tag("")
                    if let sounds = tapo.info?.sounds, !sounds.isEmpty {
                        Divider()
                        ForEach(sounds, id: \.self) { Text($0).tag($0) }
                    } else if !hub.sound.isEmpty {
                        Text(hub.sound).tag(hub.sound)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsRow("Volume") {
                StepperValue($hub.volume, in: TapoProtocol.volumeRange) { "\($0) of 10" }
            }
            SettingsRow("Rings for") {
                StepperValue($hub.durationSeconds, in: TapoSettings.durationRange, step: 5) { LoopLimit.text(Double($0)) }
            }
            SettingsRow("Test") {
                if tapo.isRinging {
                    Button("Stop") { tapo.stop() }
                } else {
                    Button("Test Hub Alarm") { tapo.test() }
                        .disabled(!s.isConfigured || !tapo.hasPassword)
                        .help("Rings the hub's siren for 5 seconds now (also when disarmed), with the saved sound and volume.")
                }
            }
        }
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
