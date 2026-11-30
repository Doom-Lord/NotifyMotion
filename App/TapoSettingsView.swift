// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Settings → Tapo Hub: log in to a Tapo hub (H200) on the LAN (Connect, at once) and choose its siren
/// (Save).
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
        let editor = model.settingsSession.tapo
        @Bindable var e = editor
        SettingsPage(editor: editor, help: Self.help) {
            SettingsForm {
                SettingsRow("Siren") {
                    HStack(spacing: 6) {
                        Toggle("Ring the Tapo hub's siren when a zone triggers", isOn: $e.draft.value.enabled)
                            .disabled(!s.isConfigured)
                        InfoButton("Each zone can turn the hub off for itself under its sound settings. The siren rings with the zone's sound (armed and not muted), and Stop Sound, Disarm and Mute stop it.")
                    }
                }
                SettingsRow("Status") {
                    Text(statusText(tapo)).foregroundStyle(statusColor(tapo.status))
                }
                SettingsSectionHeader("Hub")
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
                SettingsSectionHeader("Siren")
                SettingsRow("Siren sound") {
                    Picker("", selection: $e.draft.value.sound) {
                        Text("The hub's current sound").tag("")
                        if let sounds = tapo.info?.sounds, !sounds.isEmpty {
                            Divider()
                            ForEach(sounds, id: \.self) { Text($0).tag($0) }
                        } else if !e.draft.value.sound.isEmpty {
                            Text(e.draft.value.sound).tag(e.draft.value.sound)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsRow("Volume") {
                    StepperValue($e.draft.value.volume, in: TapoProtocol.volumeRange) { "\($0) of 10" }
                }
                SettingsRow("Rings for") {
                    StepperValue($e.draft.value.durationSeconds, in: TapoSettings.durationRange, step: 5) { LoopLimit.text(Double($0)) }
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
        }
        .onAppear {
            host = s.host
            email = s.email
            remember = s.rememberPassword
        }
    }

    static let help = """
        Connect logs in to the hub at once. The siren settings (on/off, sound, volume, how long it rings) take \
        effect when you press Save.
        """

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
