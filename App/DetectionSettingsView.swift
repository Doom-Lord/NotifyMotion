// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// Settings → Detection: tabs Zone | Detector. The zone's shape is drawn on the main window's picture
// (kept at once); everything else waits for Save. Its sound is on the Alarm page.

struct DetectionSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(DetectionController.self) private var detection

    var body: some View {
        @Bindable var model = model
        let pageEditor = model.settingsSession.detection
        @Bindable var e = pageEditor
        let d = e.draft
        SettingsPage(editor: pageEditor, help: Self.help) {
            EditingHeader()
            SettingsTabs(selection: $model.detectionTab, title: \.title) { tab in
                switch tab {
                case .zone: d.value.zone != d.base.zone
                case .detector: d.value.fps != d.base.fps || d.value.showDebugOverlay != d.base.showDebugOverlay || d.value.filters != d.base.filters
                }
            }
            SettingsForm {
                switch model.detectionTab {
                case .zone:
                    if let live = detection.zone, let zone = Binding($e.draft.value.zone), zone.wrappedValue.id == live.id {
                        ZoneDetail(zone: zone, live: live, filters: e.draft.value.filters)
                    } else {
                        NewShapeRow()
                    }
                case .detector:
                    DetectorRows(page: $e.draft.value, seeing: seeingText)
                }
            }
        }
    }

    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded())) %" }

    static let help = """
        Draw Zone… and Edit Shape draw on the main window's picture; the shape is kept as soon as you \
        finish it, and Delete Zone removes it at once.

        Everything else on this page takes effect when you press Save. The zone's sound is on the Alarm page.

        The debug overlay draws grey boxes for everything that didn't count and says why.
        """

    private var seeingText: String {
        guard case .loaded = model.modelStatus else { return "model not loaded" }
        let persons = detection.personCount, birds = detection.birdCount
        var text = "\(persons) \(persons == 1 ? "person" : "people")"
        if detection.zone != nil { text += ", \(detection.countingCount) counting" }
        if detection.settings.showDebugOverlay { text += " · \(birds) \(birds == 1 ? "bird" : "birds")" }
        return text
    }
}

/// The edit in progress on the main window, above the tabs.
private struct EditingHeader: View {
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if editor.isEditing {
            HStack {
                Image(systemName: "pencil.and.outline").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(editor.title(detection)) on the main window").font(.callout.weight(.semibold))
                    Text(editor.message ?? "Return finishes, Esc cancels.")
                        .font(.caption)
                        .foregroundStyle(editor.message == nil ? Color.secondary : Color.orange)
                }
                Spacer()
                Button("Show") { openWindow(id: WindowID.main) }
                    .help("Bring the main window forward")
                ZoneEditButtons()
            }
            .controlSize(.small)
            .frame(minHeight: 28)
            .padding(.bottom, 10)
        }
    }
}

/// No zone yet: what it is, and Draw Zone….
private struct NewShapeRow: View {
    @Environment(CameraController.self) private var camera
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        SettingsRow("Zone") {
            VStack(alignment: .leading, spacing: 6) {
                SettingsNote("Draw the zone on the ground where people walk. A person counts when their feet are inside.")
                if !camera.state.isLive {
                    SettingsNote(camera.state == .idle ? "No camera. Choose one in Settings → Camera." : "Waiting for the camera…")
                }
                Button("Draw Zone…") {
                    editor.begin(.zone(nil))
                    openWindow(id: WindowID.main)
                }
                .disabled(editor.isEditing || !camera.state.isLive)
                .help(camera.state.isLive ? "Draw it on the main window's picture" : "Connect to the camera first")
            }
        }
    }
}

/// Where the trigger's sound is set.
private struct SoundLinkRow: View {
    @Environment(AppModel.self) private var model
    @Environment(SoundController.self) private var sound
    let soundID: String
    let tab: AlarmTab

    var body: some View {
        SettingsRow("Sound") {
            HStack(spacing: 8) {
                Text(sound.library.name(of: soundID) ?? "—").foregroundStyle(.secondary)
                Button("Alarm Settings…") {
                    model.alarmTab = tab
                    model.goToSettings(.alarm)
                }
                .controlSize(.small)
                .help("The sound and speaker are on the Alarm page")
            }
        }
    }
}

/// Min confidence, second look, detect rate, debug overlay, counts, model facts.
private struct DetectorRows: View {
    @Binding var page: DetectionPage
    let seeing: String

    var body: some View {
        SettingsRow("Min confidence") {
            HStack(spacing: 6) {
                StepperValue($page.filters.minScore, in: FilterSettings.scoreRange, step: 0.05) { DetectionSettingsView.percent($0) }
                InfoButton("Score a person box needs to count (the zone can set its own).")
            }
        }
        SettingsRow("Second look") {
            HStack(spacing: 6) {
                StepperValue($page.filters.secondLookScore, in: FilterSettings.scoreRange, step: 0.05) { DetectionSettingsView.percent($0) }
                InfoButton("Before the zone fires, the person is checked again on a sharper crop of the full picture. It must score at least this and beat every other kind of object there (a pigeon, a dog). A failed check in the zone is retried after 3 s while someone is still inside.")
            }
        }
        SettingsRow("Detect rate") {
            HStack(spacing: 6) {
                StepperValue($page.fps, in: AppSettings.DetectionSettings.fpsRange, width: 44) { "\($0)" }
                Text("frames per second")
                InfoButton("How many frames per second the person detector looks at. 5 is plenty for people walking; more costs CPU and energy.")
            }
        }
        SettingsRow("Debug overlay") {
            Toggle("Show birds, rejected boxes, the detect region and speed", isOn: $page.showDebugOverlay)
        }
        SettingsRow("Seeing now") { Text(seeing).foregroundStyle(.secondary) }
        SettingsSectionHeader("Detection model")
        ModelInfoRows()
    }
}

/// The zone's settings (the page's draft of it; `live` is the zone as saved, for its shape).
private struct ZoneDetail: View {
    @Environment(DetectionController.self) private var detection
    @Environment(SoundController.self) private var sound
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(CameraController.self) private var camera
    @Environment(\.openWindow) private var openWindow
    @Binding var zone: Zone
    let live: Zone
    /// The page's draft of the defaults.
    let filters: FilterSettings

    var body: some View {
        SettingsRow("Zone") {
            HStack(spacing: 8) {
                Image(systemName: "circle.fill").foregroundStyle(Color(Zone.color))
                TextField("", text: $zone.name, prompt: Text("Name"))
                    .frame(width: 220)
                Toggle("On", isOn: $zone.enabled)
            }
        }
        SettingsRow("Activity") {
            Text(activityText).foregroundStyle(detection.flashing.contains(zone.id) ? .red : .secondary)
        }
        SettingsRow("Shape") {
            HStack {
                Button("Edit Shape") {
                    editor.begin(.zone(zone.id), points: live.points)
                    openWindow(id: WindowID.main)
                }
                .disabled(editor.isEditing || !camera.state.isLive)
                .help("Change the shape on the main window's picture")
                Button("Delete Zone", role: .destructive) {
                    sound.stop(zone.id)
                    detection.updateZone { $0 = nil }
                }
                .disabled(editor.isEditing)
                .help("Deletes the zone at once")
            }
        }
        SoundLinkRow(soundID: live.sound.soundID, tab: .zone)
        SettingsSectionHeader("Rules")
        SettingsRow("Counts when") {
            HStack(spacing: 6) {
                Picker("", selection: $zone.rule) {
                    ForEach(ZoneRule.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                InfoButton("When a person counts as in the zone. Feet inside: the bottom-centre of their box (fewest false alarms; birds on a wall above don't count). Legs inside: the lower part of the box touches the zone (helps when the feet are hidden, e.g. behind gate bars). Any overlap: any part of the box touches the zone.")
            }
        }
        MinScoreRow(minScore: $zone.minScore, global: filters.minScore,
                    info: "Score a person in this zone needs. By default the Min confidence under Detection below.")
        SettingsRow("Cooldown") {
            HStack(spacing: 6) {
                StepperValue($zone.cooldownSeconds, in: Zone.cooldownRange, step: 5) { "\(Int($0)) s" }
                InfoButton("Quiet time after a trigger. It can end sooner: see Re-arm when empty.")
            }
        }
        SettingsRow("Re-arm when empty") {
            HStack(spacing: 6) {
                StepperValue($zone.rearmAfterSeconds, in: Zone.rearmRange, step: 1) { $0 == 0 ? "Off" : "\(Int($0)) s" }
                InfoButton("After a trigger, the zone can fire again once nobody has been in it for this long, even if the cooldown isn't over. Off: the whole cooldown always runs.")
            }
        }
    }

    private var activityText: String { activity(of: zone.id, enabled: live.enabled, detection: detection, sound: sound) }
}

/// "Last trigger 14:03:22 · 3 this session" for the zone.
@MainActor
private func activity(of id: UUID, enabled: Bool, detection: DetectionController, sound: SoundController) -> String {
    if detection.flashing.contains(id) { return "Triggered!" }
    guard let a = detection.activity[id], let last = a.lastEvent else {
        return enabled ? "No triggers yet" : "Off"
    }
    let outcome = sound.lastDecision[id].map { $0 == .play ? "" : " (\($0.label))" } ?? ""
    return "Last trigger \(last.formatted(date: .omitted, time: .standard))\(outcome) · \(a.count) this session"
}

/// The zone's own confidence, or the global one.
private struct MinScoreRow: View {
    @Binding var minScore: Double?
    let global: Double
    let info: String

    var body: some View {
        SettingsRow("Min confidence") {
            HStack(spacing: 6) {
                StepperValue(Binding(get: { minScore ?? global },
                                     set: { minScore = FilterSettings.clampScore($0) }),
                             in: FilterSettings.scoreRange, step: 0.05) { DetectionSettingsView.percent($0) }
                if minScore != nil {
                    Text("custom")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        .foregroundStyle(Color.accentColor)
                    Button("Use Default") { minScore = nil }
                        .controlSize(.small)
                }
                InfoButton(info)
            }
        }
    }
}

/// Facts about the bundled model.
private struct ModelInfoRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.modelStatus {
        case .loaded(let info):
            SettingsRow("Model") { Text(info.name) }
            SettingsRow("Input") { Text("\(info.inputName) \(info.inputWidth)×\(info.inputHeight)") }
            SettingsRow("Output") { Text("\(info.outputName) \(info.outputShape.map(String.init).joined(separator: "×"))") }
            SettingsRow("Compute units") { Text(info.computeUnits) }
            SettingsRow("Devices") { Text(info.availableDevices.joined(separator: ", ")) }
            SettingsRow("Labels") { Text("\(info.labelCount)") }
        case .failed(let message):
            SettingsRow("Model") { Text(message).foregroundStyle(.red) }
        default:
            SettingsRow("Model") { Text("Loading…").foregroundStyle(.secondary) }
        }
    }
}
