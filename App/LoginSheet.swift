// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Asked at launch (unless "Remember" was ticked) and after a rejected login. The login is kept in memory,
/// and in the Keychain only with "Remember"; never in settings.json or the logs.
/// Two forms: the camera's own login, or SecuritySpy (its re-stream URL + an API key, so the camera keeps
/// one connection: SecuritySpy's).
struct LoginSheet: View {
    @Environment(CameraController.self) private var camera
    @State private var style: CameraController.LoginStyle = .camera
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var apiKey = ""
    @State private var remember = false
    @FocusState private var focus: Field?

    private enum Field { case url, username, password, apiKey }

    private var isSecuritySpy: Bool { style == .securitySpy }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: isSecuritySpy ? "server.rack" : "video.badge.ellipsis").font(.largeTitle).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isSecuritySpy ? "Connect through SecuritySpy" : "Connect to your IP camera").font(.title3.bold())
                    Text(remember ? "The \(isSecuritySpy ? "API key" : "login") is saved in your Keychain, so NotifyMotion reconnects by itself after a restart."
                                  : "The \(isSecuritySpy ? "API key" : "login") is kept in memory only until you quit NotifyMotion.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if isSecuritySpy { securitySpyForm } else { cameraForm }

            if let error = camera.loginError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Use webcam instead") { camera.useWebcam() }
                Button(isSecuritySpy ? "Use camera login" : "Use SecuritySpy…") { switchStyle() }
                    .help(isSecuritySpy ? "Log in to the camera directly" : "Watch a camera SecuritySpy already has, using its URL Generator link")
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
            style = camera.requestedLoginStyle ?? camera.defaultLoginStyle
            camera.requestedLoginStyle = nil
            url = camera.settings.rtsp.url
            if isSecuritySpy, !RTSPURL.looksLikeSecuritySpy(url) { url = "" }
            username = camera.lastUsername
            password = ""
            apiKey = ""
            remember = camera.settings.rtsp.rememberLogin
            focus = isSecuritySpy ? (url.isEmpty ? .url : .apiKey) : (username.isEmpty ? .username : .password)
        }
    }

    private var cameraForm: some View {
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
    }

    private var securitySpyForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Form {
                TextField("SecuritySpy URL", text: $url, prompt: Text("rtsp://localhost:8000/stream?cameraNum=0&vcodec=h264&acodec=none"))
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
    }

    private var canConnect: Bool {
        let hasURL = !url.trimmingCharacters(in: .whitespaces).isEmpty
        return isSecuritySpy ? hasURL && !apiKey.trimmingCharacters(in: .whitespaces).isEmpty : hasURL
    }

    /// A pasted URL Generator link (`…&auth=<key>`): the key goes into the API key field (switching to the
    /// SecuritySpy form if needed) and the URL field keeps the rest.
    private func takeKeyOut() {
        guard let (clean, embedded) = try? RTSPURL.sanitize(url), let embedded, embedded.kind == .urlKey else { return }
        apiKey = embedded.password
        style = .securitySpy
        url = clean
        focus = .apiKey
    }

    private func switchStyle() {
        camera.clearLoginError()
        style = isSecuritySpy ? .camera : .securitySpy
        let saved = camera.settings.rtsp.url
        if isSecuritySpy {
            url = RTSPURL.looksLikeSecuritySpy(saved) ? saved : ""
            focus = url.isEmpty ? .url : .apiKey
        } else {
            url = RTSPURL.looksLikeSecuritySpy(saved) ? "" : saved
            focus = url.isEmpty ? .url : (username.isEmpty ? .username : .password)
        }
    }

    private func connect() {
        guard canConnect else { return }
        if isSecuritySpy {
            camera.loginSecuritySpy(url: url, apiKey: apiKey, remember: remember)
        } else {
            camera.login(url: url, username: username, password: password, remember: remember)
        }
        password = ""
        apiKey = ""
    }
}
