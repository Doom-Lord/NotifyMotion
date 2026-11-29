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
            AlarmCommands(sound: model.sound)
            LibraryCommands(library: model.library)
        }

        // menu-bar Stop while a sound plays (PRD §5)
        MenuBarExtra("NotifyMotion alarm", systemImage: "bell.and.waves.left.and.right.fill",
                     isInserted: Binding(get: { model.sound.isPlaying }, set: { _ in })) {
            SoundMenuBarContent().environment(model.sound)
        }

        Window("Snapshot Library", id: WindowID.library) {
            LibraryView()
                .environment(model)
        }
        .defaultSize(width: 1100, height: 720)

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
    static let library = "library"
}

/// Window → Snapshot Library ⌘L (+ Debug-only simulated events for testing).
struct LibraryCommands: Commands {
    let library: LibraryController

    var body: some Commands {
        CommandGroup(before: .windowList) {
            OpenLibraryButton()
            #if DEBUG
            Button("Simulate 100 Snapshot Events (Debug)") { library.simulate() }
                .keyboardShortcut("e", modifiers: [.command, .option, .shift])
            #endif
            Divider()
        }
    }
}

struct OpenLibraryButton: View {
    @Environment(\.openWindow) private var openWindow
    var title = "Snapshot Library"
    var body: some View {
        Button(title) { openWindow(id: WindowID.library) }
            .keyboardShortcut("l", modifiers: .command)
    }
}

private struct AboutMenuItem: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("About NotifyMotion") { openWindow(id: WindowID.about) }
    }
}
