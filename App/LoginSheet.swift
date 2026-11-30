// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Asked when there is no saved token or SecuritySpy rejected it (401). NotifyMotion connects only
/// through SecuritySpy's re-stream (its URL Generator link with `auth=<token>`), so the camera keeps one
/// connection: SecuritySpy's. The whole URL is saved in settings.json; the token is never logged.
struct LoginSheet: View {
    @Environment(CameraController.self) private var camera
    @State private var url = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "server.rack").font(.largeTitle).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect through SecuritySpy").font(.title3.bold())
                    Text("The URL is saved with its token, so NotifyMotion reconnects by itself after a restart.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Form {
                    TextField("SecuritySpy URL", text: $url, prompt: Text(RTSPURL.defaultMain + "&auth=…"))
                        .focused($focused)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        .onSubmit(connect)
                }
                .formStyle(.columns)
                Text("""
                    In SecuritySpy choose Window → URL Generator: Video “H.264 RTSP”, Audio “None”, a web account with \
                    Live permission and an authentication type (a resource token for this stream, or an API key). Copy \
                    the whole Result, auth= included, and paste it here. Leave Frame rate and Resolution at the camera's \
                    own values so SecuritySpy doesn't have to re-encode.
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
        .onAppear {
            // the current URL with its token hidden (auth=***, typed back = keep the token)
            url = RTSPURL.redacted(camera.settings.rtsp.url, camera.settings.rtsp.key)
            focused = true
        }
    }

    private var canConnect: Bool {
        !url.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func connect() {
        guard canConnect else { return }
        camera.login(url: url)
        if !camera.showLogin { url = "" }
    }
}
