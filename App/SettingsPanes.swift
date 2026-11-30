// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// Settings → Camera (a SecuritySpy-style page with a Save button).

/// Settings → Camera: name, SecuritySpy streams and API key.
struct CameraSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let camera = model.camera
        let editor = model.settingsSession.camera
        @Bindable var e = editor
        SettingsPage(editor: editor, help: Self.help) {
            SettingsForm {
                SettingsRow("Name") {
                    HStack(spacing: 6) {
                        TextField("", text: $e.draft.value.cameraName,
                                  prompt: Text(camera.sourceName == "none" ? "e.g. Front Gate" : camera.sourceName))
                            .frame(width: 300)
                        InfoButton("Shown in the window title and the menu bar. Leave it empty to show the server's address.")
                    }
                }
                SecuritySpyRows(editor: editor)
            }
        }
        .onChange(of: camera.showLogin) { _, show in
            if show { openWindow(id: WindowID.main) }   // the login sheet is on the main window
        }
    }

    static let help = """
        The camera NotifyMotion watches, through SecuritySpy's re-stream (RTSP over TCP), so the camera \
        keeps one connection: SecuritySpy's. Changes take effect when you press Save.
        """
}

private struct SecuritySpyRows: View {
    @Environment(CameraController.self) private var camera
    @Environment(\.openWindow) private var openWindow
    @Bindable var editor: SliceEditor<CameraPage>

    var body: some View {
        SettingsSectionHeader("SecuritySpy re-stream (RTSP over TCP)")
        SettingsRow("Server") { Text(server) }
        if camera.previewStats.width > 0 {
            SettingsRow("Stream") { Text("\(camera.previewStats.width)×\(camera.previewStats.height)") }
        }
        SettingsRow("API key") {
            HStack {
                Button("Enter Key Again…") {
                    camera.showLoginSheet()
                    openWindow(id: WindowID.main)   // the login sheet is on the main window
                }
                if camera.settings.rtsp.rememberLogin {
                    Button("Forget Saved Key", role: .destructive) { camera.forgetRememberedLogin() }
                    InfoButton("The API key is saved in the Keychain. Forgetting it keeps this session connected; the login sheet asks again at the next launch.")
                }
            }
        }
        SettingsRow("Stream URL") {
            HStack(spacing: 6) {
                TextField("", text: $editor.draft.value.mainURL, prompt: Text(RTSPURL.defaultMain))
                    .autocorrectionDisabled()
                    .frame(width: 360)
                InfoButton("From SecuritySpy's URL Generator. Preview, detection and snapshots all use this one stream; a pasted auth=<key> is taken out before saving.")
            }
        }
    }

    private var server: String {
        let url = camera.settings.rtsp.url
        guard let host = RTSPURL.host(of: url) else { return "—" }
        let port = URLComponents(string: url)?.port.map { ":\($0)" } ?? ""
        let number = URLComponents(string: url)?.queryItems?.first { $0.name.lowercased() == "cameranum" }?.value
        return "\(host)\(port)" + (number.map { ", camera \($0)" } ?? "")
    }
}

/// Latest snapshot + count, opens the Library window (⌘L).
struct SnapshotsSummaryRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let lib = model.library
        SettingsRow("Library") {
            HStack(spacing: 10) {
                if let s = lib.snapshots.first {
                    FileImage(url: lib.cropURL(s), maxPixels: 160)
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Last: \(s.zoneName)").font(.callout)
                        Text(s.date.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(lib.isLoaded ? "\(lib.snapshots.count) saved, \(LibraryController.megabytes(lib.totalBytes))" : "Loading…")
                    .foregroundStyle(.secondary)
            }
        }
        SettingsRow("") {
            HStack {
                OpenLibraryButton(title: "Open Library")
                Button("Show in Finder") { lib.revealInFinder([]) }
            }
        }
    }
}
