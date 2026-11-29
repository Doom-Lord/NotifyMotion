// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Asked at launch (unless "Remember" was ticked) and after a rejected login. The login is kept in memory,
/// and in the Keychain only with "Remember"; never in settings.json or the logs.
struct LoginSheet: View {
    @Environment(CameraController.self) private var camera
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var remember = false
    @FocusState private var focus: Field?

    private enum Field { case url, username, password }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "video.badge.ellipsis").font(.largeTitle).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect to your IP camera").font(.title3.bold())
                    Text(remember ? "The login is saved in your Keychain, so NotifyMotion reconnects by itself after a restart."
                                  : "The login is kept in memory only until you quit NotifyMotion.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Form {
                TextField("Stream URL", text: $url, prompt: Text(RTSPURL.defaultMain))
                    .focused($focus, equals: .url)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                TextField("Username", text: $username)
                    .focused($focus, equals: .username)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .focused($focus, equals: .password)
                    .onSubmit(connect)
                Toggle("Remember the login in the Keychain", isOn: $remember)
                    .help("Reconnect after a restart or power cut without asking. Anyone using your Mac account can see it in Keychain Access.")
            }
            .formStyle(.columns)

            if let error = camera.loginError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
            }

            HStack {
                Button("Use webcam instead") { camera.useWebcam() }
                Spacer()
                Button("Cancel", role: .cancel) { camera.showLogin = false }
                    .keyboardShortcut(.cancelAction)
                Button("Connect", action: connect)
                    .keyboardShortcut(.defaultAction)
                    .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            url = camera.settings.rtsp.url
            username = camera.lastUsername
            password = ""
            remember = camera.settings.rtsp.rememberLogin
            focus = username.isEmpty ? .username : .password
        }
    }

    private func connect() {
        camera.login(url: url, username: username, password: password, remember: remember)
        password = ""
    }
}
