// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@main
struct NotifyMotionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("NotifyMotion", id: WindowID.main) {
            MainView()
                .environment(model)
                .task { await model.start() }
        }
        .defaultSize(width: 1120, height: 630)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(replacing: .appInfo) {
                AboutMenuItem()
            }
            AlarmCommands(sound: model.sound)
            LibraryCommands(library: model.library)
            DiagnosticsCommands(camera: model.camera)
        }

        // Q5: always in the menu bar (armed state, Arm/Disarm, Stop); closing the window keeps the app running
        MenuBarExtra {
            MenuBarContent().environment(model)
        } label: {
            MenuBarLabel().environment(model.sound)
        }

        Window("Snapshot Library", id: WindowID.library) {
            LibraryView()
                .environment(model)
        }
        .defaultSize(width: 1100, height: 720)

        // Settings → Zones / Ignore Masks → Enlarge
        Window("Draw Shapes", id: WindowID.shapeEditor) {
            EnlargedEditor()
                .environment(model)
        }
        .defaultSize(width: 1120, height: 700)
        .commandsRemoved()
        .restorationBehavior(.disabled)   // only opened from Settings, never at launch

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
    static let shapeEditor = "shapeEditor"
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

/// Closing the last window doesn't quit (detection and alarms keep running, Q5); quit from the menu bar or ⌘Q.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
