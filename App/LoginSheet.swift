// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Asked on every launch (and after a rejected login). The username and password are kept in
/// memory only for this app session; they are never written to disk or logged.
struct LoginSheet: View {
    @Environment(CameraController.self) private var camera
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @FocusState private var focus: Field?

    private enum Field { case url, username, password }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "video.badge.ellipsis").font(.largeTitle).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect to your IP camera").font(.title3.bold())
                    Text("The login is kept in memory only until you quit NotifyMotion.")
                        .font(.callout).foregroundStyle(.secondary)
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
            focus = username.isEmpty ? .username : .password
        }
    }

    private func connect() {
        camera.login(url: url, username: username, password: password)
        password = ""
    }
}
