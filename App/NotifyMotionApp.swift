// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@main
struct NotifyMotionApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("NotifyMotion", id: WindowID.main) {
            MainView()
                .environment(model)
                .task { await model.start() }
        }
        .defaultSize(width: 1100, height: 700)
        .commands {
            CommandGroup(replacing: .appInfo) {
                AboutMenuItem()
            }
        }

        Window("About NotifyMotion", id: WindowID.about) {
            AboutView()
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

enum WindowID {
    static let main = "main"
    static let about = "about"
}

private struct AboutMenuItem: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("About NotifyMotion") { openWindow(id: WindowID.about) }
    }
}
