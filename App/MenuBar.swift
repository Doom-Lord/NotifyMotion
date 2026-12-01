// SPDX-License-Identifier: GPL-3.0-or-later
import ServiceManagement
import SwiftUI

// MARK: - Menu-bar extra (Q5: always shown, armed state; closing the window keeps the app running)

/// The icon: armed shield, disarmed shield with a slash, a bell while a sound plays.
struct MenuBarLabel: View {
    @Environment(SoundController.self) private var sound

    var body: some View {
        Image(systemName: Self.symbol(armed: sound.armed, playing: sound.isPlaying, muted: sound.isMuted))
            .accessibilityLabel(Self.accessibilityLabel(armed: sound.armed, playing: sound.isPlaying, muted: sound.isMuted))
    }

    /// Says what the icon shows (same order as `symbol`).
    static func accessibilityLabel(armed: Bool, playing: Bool, muted: Bool) -> String {
        if playing { return "NotifyMotion, sound playing" }
        if !armed { return "NotifyMotion, disarmed" }
        return muted ? "NotifyMotion, armed, muted" : "NotifyMotion, armed"
    }

    static func symbol(armed: Bool, playing: Bool, muted: Bool) -> String {
        if playing { return "bell.and.waves.left.and.right.fill" }
        if !armed { return "shield.slash" }
        return muted ? "shield.lefthalf.filled.slash" : "shield.fill"
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let sound = model.sound
        Text(statusLine)
        Text(cameraLine)
        Divider()
        if sound.isPlaying {
            Button("Stop Sound") { sound.stopAll() }
                .keyboardShortcut(".", modifiers: .command)
        }
        Button(sound.armed ? "Disarm" : "Arm") { sound.toggleArmed() }
            .keyboardShortcut("a", modifiers: [.command, .shift])
        Menu(sound.snoozeText ?? "Mute") { SnoozeMenuItems().environment(sound) }
            .disabled(!sound.armed)
        Divider()
        Button("Open NotifyMotion") { show(WindowID.main) }
        Button("Snapshot Library") { show(WindowID.library) }
        SettingsLink { Text("Settings…") }
            .simultaneousGesture(TapGesture().onEnded { NSApp.activate() })
        Divider()
        Button("Quit NotifyMotion") { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }

    private func show(_ id: String) {
        openWindow(id: id)
        NSApp.activate()
    }

    private var statusLine: String {
        let sound = model.sound
        if sound.isPlaying { return "Sound playing" }
        guard sound.armed else { return "Disarmed — no sounds" }
        return sound.snoozeText.map { "Armed, \($0.lowercased())" } ?? "Armed"
    }

    private var cameraLine: String {
        let c = model.camera
        switch c.state {
        case .live: return "Camera: live (\(c.displayName))"
        case .connecting: return "Camera: connecting…"
        case .reconnecting: return "Camera: reconnecting…"
        case .failed: return c.showLogin ? "Camera: waiting for login" : "Camera: not connected"
        case .idle: return c.showLogin ? "Camera: waiting for login" : "Camera: off"
        }
    }
}

// MARK: - Start at login (SMAppService: a system notice in Login Items, no permission prompt)

@MainActor
@Observable
final class LoginItemController {
    private(set) var enabled = false
    private(set) var needsApproval = false
    private(set) var error: String?

    init() { refresh() }

    func refresh() {
        let s = SMAppService.mainApp.status
        enabled = s == .enabled
        needsApproval = s == .requiresApproval
    }

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
            Log.app.notice("start at login \(on ? "on" : "off", privacy: .public)")
        } catch {
            self.error = error.localizedDescription
            Log.app.error("start at login \(on ? "on" : "off", privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
        refresh()
    }
}
