// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// MARK: - Settings → Sounds: Alarm rows

/// Arm/Disarm, mute, Stop, the last sound message (PRD §5, §7). These act at once: they are the
/// alarm's state (also in the menu bar), not settings.
private struct AlarmRows: View {
    @Environment(SoundController.self) private var sound

    var body: some View {
        SettingsRow("Alarm") {
            HStack(spacing: 10) {
                Label(sound.armed ? "Armed" : "Disarmed", systemImage: sound.armed ? "shield.fill" : "shield.slash")
                    .foregroundStyle(sound.armed ? Color.green : Color.secondary)
                    .font(.body.weight(.semibold))
                Button(sound.armed ? "Disarm" : "Arm") { sound.setArmed(!sound.armed) }
                    .help("Armed: zones play their sounds. Disarmed: detection keeps running, no sound. ⌘⇧A")
                if sound.isPlaying {
                    Button(role: .destructive) { sound.stopAll() } label: {
                        Label("Stop Sound", systemImage: "stop.fill")
                    }
                    .help("Stops every sound (⌘.)")
                }
            }
        }
        SettingsRow("Mute") {
            Menu(sound.snoozeText ?? "Not muted") {
                SnoozeMenuItems()
            }
            .fixedSize()
            .foregroundStyle(sound.isMuted ? Color.orange : Color.primary)
            .help("Mute every zone for a while. Detection keeps running.")
        }
        if let m = sound.message {
            SettingsRow("") {
                HStack(alignment: .firstTextBaseline) {
                    SettingsNote(m, color: .orange)
                    Button("Dismiss") { sound.message = nil }.controlSize(.small)
                }
            }
        }
    }
}

/// Shared by Settings → Sounds and the Alarm menu.
struct SnoozeMenuItems: View {
    @Environment(SoundController.self) private var sound

    var body: some View {
        Button("Mute for 15 Minutes") { sound.setSnooze(.until(Date().addingTimeInterval(15 * 60))) }
        Button("Mute for 1 Hour") { sound.setSnooze(.until(Date().addingTimeInterval(3600))) }
        Button("Mute Until Re-armed") { sound.setSnooze(.untilRearmed) }
        if sound.isMuted {
            Divider()
            Button("Unmute") { sound.setSnooze(.off) }
        }
    }
}

struct FallbackWarning: View {
    let fallback: SoundController.Fallback

    var body: some View {
        Label("\(fallback.wanted) isn't connected. Playing on \(fallback.using) until it's back.",
              systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
    }
}

/// Output picker: "System default"/"Same as Alarm", every output device, and the chosen one
/// marked "(not connected)" while it is missing.
struct DevicePicker: View {
    @Environment(SoundController.self) private var sound
    let title: String
    let selection: String?
    let defaultLabel: String
    let onChange: (String?) -> Void

    private static let none = "\u{0}default"

    var body: some View {
        Picker(title, selection: Binding(get: { selection ?? Self.none }, set: { onChange($0 == Self.none ? nil : $0) })) {
            Text(defaultLabel).tag(Self.none)
            Divider()
            ForEach(sound.devices) { d in
                Text("\(d.name) · \(d.transportLabel)").tag(d.uid)
            }
            if let selection, !sound.isConnected(selection) {
                Text("\(sound.deviceName(selection)) (not connected)").tag(selection)
            }
        }
    }
}

// MARK: - Per zone

/// The zone's or the line's sound controls as Settings rows, editing the Detection page's draft of it.
struct ZoneSoundRows<Source: AlarmSource>: View {
    @Environment(SoundController.self) private var sound
    @Binding var zone: Source

    var body: some View {
        let s = zone.sound
        SettingsRow("Sound") {
            HStack(spacing: 8) {
                Picker("", selection: $zone.sound.soundID) {
                    ForEach(sound.entries) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .fixedSize()
                if sound.playing.contains(zone.id) {
                    Button { sound.stop(zone.id) } label: { Image(systemName: "stop.fill") }
                        .help("Stop")
                    if let d = sound.playingOn[zone.id] {
                        Text("on \(d.name)").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Button { sound.test(zone) } label: { Image(systemName: "speaker.wave.2.fill") }
                        .help("Plays this \(Source.kindName)'s sound now, as set here, the way a trigger would (also when disarmed).")
                        .accessibilityLabel("Test Sound")
                }
            }
        }
        SettingsRow("Volume") {
            HStack(spacing: 6) {
                Slider(value: Binding(get: { s.volume }, set: { v in zone.sound.volume = (v * 100).rounded() / 100 }), in: 0...1)
                    .frame(width: 220)
                Text("\(Int((s.volume * 100).rounded())) %").monospacedDigit().frame(width: 42, alignment: .trailing)
            }
        }
        SettingsRow("Play") {
            VStack(alignment: .leading, spacing: 6) {
                Picker("", selection: $zone.sound.mode) {
                    ForEach(PlaybackMode.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                if s.mode == .loop {
                    SettingsNote("Plays with a 1 s gap until you press Stop (⌘.), or for at most \(LoopLimit.text(sound.settings.loopMaxSeconds)).")
                }
            }
        }
        SettingsRow("Output device") {
            VStack(alignment: .leading, spacing: 4) {
                DevicePicker(title: "", selection: s.outputDeviceUID, defaultLabel: "Same as Sounds page") { uid in
                    zone.sound.outputDeviceUID = uid
                }
                .labelsHidden()
                .fixedSize()
                if let f = sound.zoneFallback(zone), zone.sound.outputDeviceUID != sound.settings.outputDeviceUID {
                    FallbackWarning(fallback: f)
                }
            }
        }
        if sound.tapo.settings.enabled {
            SettingsRow("Tapo hub") {
                Toggle("Also ring the hub's siren", isOn: $zone.sound.ringsHub)
                    .help("Also ring the Tapo hub's siren when this \(Source.kindName) triggers (Settings → Tapo Hub).")
            }
        }
    }
}

enum LoopLimit {
    static func text(_ seconds: Double) -> String {
        seconds >= 60 ? "\(Int(seconds / 60)) min\(Int(seconds) % 60 == 0 ? "" : " \(Int(seconds) % 60) s")" : "\(Int(seconds)) s"
    }
}

// MARK: - Over the preview

/// Big Stop button while any zone's sound plays (PRD §5).
struct StopSoundOverlay: View {
    @Environment(SoundController.self) private var sound

    var body: some View {
        if sound.isPlaying {
            VStack {
                Spacer()
                Button { sound.stopAll() } label: {
                    // drawn by hand: a prominent button turns grey when the window isn't focused,
                    // and the alarm usually sounds while the user is elsewhere
                    Label("Stop Sound", systemImage: "stop.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 28).padding(.vertical, 12)
                        .background(Color.red, in: Capsule())
                        .shadow(radius: 6)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Stops every sound (⌘.)")
                .padding(.bottom, 24)
            }
        }
    }
}

// MARK: - Menus

/// Alarm menu: Arm/Disarm ⌘⇧A, Stop Sound ⌘., mute.
struct AlarmCommands: Commands {
    let sound: SoundController

    var body: some Commands {
        CommandMenu("Alarm") {
            Button(sound.armed ? "Disarm" : "Arm") { sound.toggleArmed() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Stop Sound") { sound.stopAll() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!sound.isPlaying)
            Divider()
            SnoozeMenuItems().environment(sound)
        }
    }
}

// MARK: - Settings → Sounds

struct SoundSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sound = model.sound
        let editor = model.settingsSession.sounds
        @Bindable var e = editor
        SettingsPage(editor: editor, help: Self.help) {
            SettingsForm {
                AlarmRows()
                SettingsSectionHeader("Playback")
                SettingsRow("Output device") {
                    VStack(alignment: .leading, spacing: 4) {
                        DevicePicker(title: "", selection: e.draft.value.outputDeviceUID, defaultLabel: systemDefaultLabel(sound)) {
                            e.draft.value.outputDeviceUID = $0
                        }
                        .labelsHidden()
                        .fixedSize()
                        if let f = sound.globalFallback { FallbackWarning(fallback: f) }
                    }
                }
                SettingsRow("Loop safety stop") {
                    HStack(spacing: 6) {
                        StepperValue($e.draft.value.loopMaxSeconds, in: SoundSettings.loopMaxRange, step: 30) { LoopLimit.text($0) }
                        InfoButton("“Loop until Stop” sounds stop by themselves after this long.")
                    }
                }
                SettingsRow("Several zones") {
                    HStack(spacing: 6) {
                        Toggle("One alarm at a time", isOn: $e.draft.value.oneAlarmAtATime)
                        InfoButton("When on, a zone doesn't play while another zone's sound is still playing. When off, both play (mixed). A zone that triggers again while its own sound is still playing never starts a second copy.")
                    }
                }
            }
        }
    }

    static let help = """
        Each zone picks its own sound, volume and speaker on the Zones page. This page sets the speaker \
        zones use by default and the playback limits; they take effect when you press Save.

        Arm, Disarm, Mute and Stop act at once, like the menu-bar shield. Imported sounds are added, \
        renamed and deleted at once too.
        """

    private func systemDefaultLabel(_ sound: SoundController) -> String {
        "System default" + (sound.systemDefault.map { " (\($0.name))" } ?? "")
    }
}
