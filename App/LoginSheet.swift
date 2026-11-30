// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Asked at launch (unless "Remember" was ticked) and after a rejected key. NotifyMotion connects only
/// through SecuritySpy's re-stream (its URL Generator link + an API key), so the camera keeps one
/// connection: SecuritySpy's. The key is kept in memory, and in the Keychain only with "Remember";
/// never in settings.json or the logs.
struct LoginSheet: View {
    @Environment(CameraController.self) private var camera
    @State private var url = ""
    @State private var apiKey = ""
    @State private var remember = false
    @FocusState private var focus: Field?

    private enum Field { case url, apiKey }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "server.rack").font(.largeTitle).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect through SecuritySpy").font(.title3.bold())
                    Text(remember ? "The API key is saved in your Keychain, so NotifyMotion reconnects by itself after a restart."
                                  : "The API key is kept in memory only until you quit NotifyMotion.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Form {
                    TextField("SecuritySpy URL", text: $url, prompt: Text(RTSPURL.defaultMain))
                        .focused($focus, equals: .url)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                    SecureField("API key", text: $apiKey)
                        .focused($focus, equals: .apiKey)
                        .onSubmit(connect)
                    Toggle("Remember the API key in the Keychain", isOn: $remember)
                        .help("Reconnect after a restart or power cut without asking. Anyone using your Mac account can see it in Keychain Access.")
                }
                .formStyle(.columns)
                Text("""
                    In SecuritySpy choose Window → URL Generator: Video “H.264 RTSP”, Audio “None”, a web account with \
                    Live permission, Authentication type “API key”. Copy the Result and paste it here: the key moves into \
                    the API key field and is never saved in the settings file. Leave Frame rate and Resolution at the \
                    camera's own values so SecuritySpy doesn't have to re-encode.
                    """)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error = camera.loginError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { camera.showLogin = false }
                    .keyboardShortcut(.cancelAction)
                Button("Connect", action: connect)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canConnect)
            }
        }
        .padding(20)
        .frame(width: 540)
        .onChange(of: url) { takeKeyOut() }
        .onAppear {
            url = camera.settings.rtsp.url
            apiKey = ""
            remember = camera.settings.rtsp.rememberLogin
            focus = url.isEmpty ? .url : .apiKey
        }
    }

    private var canConnect: Bool {
        !url.trimmingCharacters(in: .whitespaces).isEmpty && !apiKey.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// A pasted URL Generator link (`…&auth=<key>`): the key goes into the API key field and the URL field
    /// keeps the rest.
    private func takeKeyOut() {
        guard let (clean, key) = try? RTSPURL.sanitizeSecuritySpy(url), let key else { return }
        apiKey = key.password
        url = clean
        focus = .apiKey
    }

    private func connect() {
        guard canConnect else { return }
        camera.login(url: url, apiKey: apiKey, remember: remember)
        apiKey = ""
    }
}
