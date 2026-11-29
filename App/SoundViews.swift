// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Side panel: global sound

/// Arm/Disarm, output device, mute/snooze, Stop (PRD §5, §7).
struct SoundSection: View {
    @Environment(SoundController.self) private var sound

    var body: some View {
        Section("Alarm") {
            Toggle(isOn: Binding(get: { sound.armed }, set: { sound.setArmed($0) })) {
                Label(sound.armed ? "Armed" : "Disarmed", systemImage: sound.armed ? "shield.fill" : "shield.slash")
                    .foregroundStyle(sound.armed ? Color.green : Color.secondary)
                    .font(.body.weight(.semibold))
            }
            .toggleStyle(.switch)
            .help("Armed: zones play their sounds. Disarmed: detection keeps running, no sound. ⌘⇧A")
            DevicePicker(title: "Output", selection: sound.settings.outputDeviceUID, defaultLabel: systemDefaultLabel) {
                sound.setGlobalDevice($0)
            }
            if let f = sound.globalFallback {
                FallbackWarning(fallback: f)
            }
            SnoozeMenu()
            if sound.isPlaying {
                Button(role: .destructive) { sound.stopAll() } label: {
                    Label("Stop Sound", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
            }
            if let m = sound.message {
                HStack(alignment: .firstTextBaseline) {
                    Text(m).font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button("Dismiss") { sound.message = nil }.controlSize(.mini)
                }
            }
        }
    }

    private var systemDefaultLabel: String {
        "System default" + (sound.systemDefault.map { " (\($0.name))" } ?? "")
    }
}

struct SnoozeMenu: View {
    @Environment(SoundController.self) private var sound

    var body: some View {
        LabeledContent("Sound") {
            Menu(sound.snoozeText ?? "On") {
                SnoozeMenuItems()
            }
            .fixedSize()
            .foregroundStyle(sound.isMuted ? Color.orange : Color.primary)
        }
        .help("Mute every zone for a while. Detection keeps running.")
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

struct ZoneSoundView: View {
    @Environment(SoundController.self) private var sound
    let zone: Zone
    @State private var expanded = false
    @State private var importing = false

    var body: some View {
        let s = zone.sound
        DisclosureGroup(isExpanded: $expanded) {
            Picker("Sound", selection: Binding(get: { s.soundID }, set: { id in
                if id == Self.importTag { importing = true } else { sound.updateSound(zone.id) { $0.soundID = id } }
            })) {
                ForEach(SoundLibrary.Kind.allCases, id: \.self) { kind in
                    let items = sound.entries.filter { $0.kind == kind }
                    if !items.isEmpty {
                        Section(kind.title) {
                            ForEach(items) { Text($0.name).tag($0.id) }
                        }
                    }
                }
                Divider()
                Text("Import…").tag(Self.importTag)
            }
            HStack {
                Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                Slider(value: Binding(get: { s.volume }, set: { v in sound.updateSound(zone.id) { $0.volume = (v * 100).rounded() / 100 } }), in: 0...1)
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                Text("\(Int((s.volume * 100).rounded())) %").monospacedDigit().frame(width: 38, alignment: .trailing)
            }
            Picker("Play", selection: Binding(get: { s.mode }, set: { m in sound.updateSound(zone.id) { $0.mode = m } })) {
                ForEach(PlaybackMode.allCases) { Text($0.label).tag($0) }
            }
            if s.mode == .repeatCount {
                Stepper(value: Binding(get: { s.repeatCount }, set: { n in sound.updateSound(zone.id) { $0.repeatCount = n } }),
                        in: ZoneSound.repeatRange) {
                    LabeledContent("Times", value: "\(s.repeatCount)")
                }
            }
            if s.mode != .once {
                Stepper(value: Binding(get: { s.gapSeconds }, set: { g in sound.updateSound(zone.id) { $0.gapSeconds = (g * 10).rounded() / 10 } }),
                        in: ZoneSound.gapRange, step: 0.5) {
                    LabeledContent("Gap between plays", value: String(format: "%.1f s", s.gapSeconds))
                }
            }
            if s.mode == .loop {
                Text("Plays until you press Stop (⌘.), or for at most \(LoopLimit.text(sound.settings.loopMaxSeconds)) (Settings → Sounds).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DevicePicker(title: "Output", selection: s.outputDeviceUID, defaultLabel: "Same as Alarm") { uid in
                sound.updateSound(zone.id) { $0.outputDeviceUID = uid }
            }
            if let f = sound.zoneFallback(zone), zone.sound.outputDeviceUID != sound.settings.outputDeviceUID {
                FallbackWarning(fallback: f)
            }
            if sound.tapo.settings.enabled {
                Toggle("Ring the Tapo hub", isOn: Binding(get: { s.ringsHub }, set: { on in sound.updateSound(zone.id) { $0.ringsHub = on } }))
                    .help("Also ring the Tapo hub's siren when this zone triggers (Settings → Tapo Hub).")
            }
            HStack {
                if sound.playing.contains(zone.id) {
                    Button("Stop") { sound.stop(zone.id) }
                    if let d = sound.playingOn[zone.id] {
                        Text("on \(d.name)").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Button("Test Sound") { sound.test(zone.id) }
                        .help("Plays this zone's sound now, the way a trigger would (also when disarmed).")
                }
            }
            .controlSize(.small)
        } label: {
            Label(summary, systemImage: sound.playing.contains(zone.id) ? "speaker.wave.3.fill" : "speaker.wave.2")
        }
        .font(.callout)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result, let imp = sound.importSound(from: url) {
                sound.updateSound(zone.id) { $0.soundID = SoundLibrary.importedID(imp) }
            }
        }
    }

    private static let importTag = "\u{0}import"

    private var summary: String {
        let name = sound.entries.first { $0.id == zone.sound.soundID }?.name ?? "Missing sound"
        let mode = switch zone.sound.mode {
        case .once: ""
        case .repeatCount: " ×\(zone.sound.repeatCount)"
        case .loop: " (loop)"
        }
        return "Sound: \(name)\(mode)"
    }
}

extension SoundLibrary.Kind: CaseIterable {
    static var allCases: [SoundLibrary.Kind] { [.builtin, .spoken, .imported] }
    var title: String {
        switch self {
        case .builtin: "Alerts"
        case .spoken: "Spoken"
        case .imported: "Imported"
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
    @State private var importing = false

    var body: some View {
        let sound = model.sound
        Form {
            SoundSection()
            Section {
                Stepper(value: Binding(get: { sound.settings.loopMaxSeconds }, set: { sound.setLoopMax($0) }),
                        in: SoundSettings.loopMaxRange, step: 30) {
                    LabeledContent("Loop safety stop", value: LoopLimit.text(sound.settings.loopMaxSeconds))
                }
                .help("“Loop until Stop” sounds stop by themselves after this long.")
                Toggle("One alarm at a time", isOn: Binding(get: { sound.settings.oneAlarmAtATime }, set: { sound.setOneAlarmAtATime($0) }))
                    .help("When on, a zone doesn't play while another zone's sound is still playing. When off, both play (mixed).")
            } header: {
                Text("Playback")
            } footer: {
                Text("A zone that triggers again while its own sound is still playing doesn't start a second copy.")
                    .foregroundStyle(.secondary)
            }
            Section {
                if sound.settings.imported.isEmpty {
                    Text("No imported sounds.").foregroundStyle(.secondary)
                }
                ForEach(sound.settings.imported) { imp in
                    HStack {
                        TextField("Name", text: Binding(get: { imp.name }, set: { sound.renameImported(imp.id, to: $0) }))
                            .labelsHidden()
                        Text(String(format: "%.1f s", imp.duration)).foregroundStyle(.secondary).monospacedDigit()
                        Button("Delete", role: .destructive) { sound.deleteImported(imp) }
                    }
                }
                HStack {
                    Button("Import Sound…") { importing = true }
                    if let m = sound.message { Text(m).font(.caption).foregroundStyle(.orange) }
                }
            } header: {
                Text("Imported sounds")
            } footer: {
                Text("WAV, AIFF, MP3, M4A or CAF, up to \(Int(SoundLibrary.maxImportSeconds)) s. NotifyMotion keeps its own copy, so you can move or delete the original. Spoken alerts are made with your Mac's voice the first time they're used.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .environment(sound)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result { _ = sound.importSound(from: url) }
        }
    }
}
