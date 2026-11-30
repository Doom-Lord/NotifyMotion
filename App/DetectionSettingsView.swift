// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// Settings → Detection: tabs Zone | Line | Detector. The zone's and the line's shapes are drawn on the
// main window's picture (kept at once); everything else waits for Save. Their sounds are on the Alarm page.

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
                case .line: d.value.line != d.base.line
                case .detector: d.value.fps != d.base.fps || d.value.showDebugOverlay != d.base.showDebugOverlay || d.value.filters != d.base.filters
                }
            }
            SettingsForm {
                switch model.detectionTab {
                case .zone:
                    if let live = detection.zone, let zone = Binding($e.draft.value.zone), zone.wrappedValue.id == live.id {
                        ZoneDetail(zone: zone, live: live, filters: e.draft.value.filters)
                    } else {
                        NewShapeRow(line: false)
                    }
                case .line:
                    if let live = detection.line, let line = Binding($e.draft.value.line), line.wrappedValue.id == live.id {
                        LineDetail(line: line, live: live, filters: e.draft.value.filters)
                    } else {
                        NewShapeRow(line: true)
                    }
                case .detector:
                    DetectorRows(page: $e.draft.value, seeing: seeingText)
                }
            }
        }
    }

    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded())) %" }

    static let help = """
        Draw Zone…, Draw Line…, Edit Shape and Edit Line draw on the main window's picture; a shape is kept \
        as soon as you finish it, and Delete Zone / Delete Line remove it at once.

        The line fires when a person's feet cross it. Its two sides are labelled A and B on the picture; \
        Direction chooses which crossings count.

        Everything else on this page takes effect when you press Save. The zone's and the line's sounds \
        are on the Alarm page.

        The debug overlay draws grey boxes for everything that didn't count and says why.
        """

    private var seeingText: String {
        guard case .loaded = model.modelStatus else { return "model not loaded" }
        let persons = detection.personCount, birds = detection.birdCount
        var text = "\(persons) \(persons == 1 ? "person" : "people")"
        if detection.zone != nil || detection.line != nil { text += ", \(detection.countingCount) counting" }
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

/// No zone / line yet: what it is, and Draw Zone… / Draw Line….
private struct NewShapeRow: View {
    @Environment(CameraController.self) private var camera
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(\.openWindow) private var openWindow
    let line: Bool

    var body: some View {
        SettingsRow(line ? "Line" : "Zone") {
            VStack(alignment: .leading, spacing: 6) {
                SettingsNote(line
                    ? "Draw a line people cross, such as a gate or a path. It fires when a person's feet cross it, in the direction you choose."
                    : "Draw the zone on the ground where people walk. A person counts when their feet are inside.")
                if !camera.state.isLive {
                    SettingsNote(camera.state == .idle ? "No camera. Choose one in Settings → Camera." : "Waiting for the camera…")
                }
                Button(line ? "Draw Line…" : "Draw Zone…") {
                    if line { editor.begin(line: nil) } else { editor.begin(.zone(nil)) }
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
                InfoButton("Score a person box needs to count (the zone and the line can set their own).")
            }
        }
        SettingsRow("Second look") {
            HStack(spacing: 6) {
                StepperValue($page.filters.secondLookScore, in: FilterSettings.scoreRange, step: 0.05) { DetectionSettingsView.percent($0) }
                InfoButton("Before the zone or the line fires, the person is checked again on a sharper crop of the full picture. It must score at least this and beat every other kind of object there (a pigeon, a dog). A failed check in the zone is retried after 3 s while someone is still inside; a failed crossing doesn't fire.")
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

/// "Last trigger 14:03:22 · 3 this session" for the zone or the line.
@MainActor
private func activity(of id: UUID, enabled: Bool, detection: DetectionController, sound: SoundController) -> String {
    if detection.flashing.contains(id) { return "Triggered!" }
    guard let a = detection.activity[id], let last = a.lastEvent else {
        return enabled ? "No triggers yet" : "Off"
    }
    let outcome = sound.lastDecision[id].map { $0 == .play ? "" : " (\($0.label))" } ?? ""
    return "Last trigger \(last.formatted(date: .omitted, time: .standard))\(outcome) · \(a.count) this session"
}

/// The zone's or the line's own confidence, or the global one.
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

/// The line's settings (the page's draft of it; `live` is the line as saved, for its endpoints).
private struct LineDetail: View {
    @Environment(DetectionController.self) private var detection
    @Environment(SoundController.self) private var sound
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(CameraController.self) private var camera
    @Environment(\.openWindow) private var openWindow
    @Binding var line: CrossingLine
    let live: CrossingLine
    let filters: FilterSettings

    var body: some View {
        SettingsRow("Line") {
            HStack(spacing: 8) {
                Image(systemName: "line.diagonal").foregroundStyle(Color(CrossingLine.color))
                TextField("", text: $line.name, prompt: Text("Name"))
                    .frame(width: 220)
                Toggle("On", isOn: $line.enabled)
            }
        }
        SettingsRow("Direction") {
            HStack(spacing: 6) {
                Picker("", selection: $line.direction) {
                    ForEach(CrossingLine.Direction.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                InfoButton("Which crossings fire. The picture shows the line's two sides as A and B, with an arrow for the direction that counts. Each person fires at most once per direction.")
            }
        }
        SettingsRow("Activity") {
            Text(activity(of: line.id, enabled: live.enabled, detection: detection, sound: sound))
                .foregroundStyle(detection.flashing.contains(line.id) ? .red : .secondary)
        }
        SettingsRow("Shape") {
            HStack {
                Button("Edit Line") {
                    editor.begin(line: live)
                    openWindow(id: WindowID.main)
                }
                .disabled(editor.isEditing || !camera.state.isLive)
                .help("Move the line's ends on the main window's picture")
                Button("Delete Line", role: .destructive) {
                    sound.stop(line.id)
                    detection.updateLine { $0 = nil }
                }
                .disabled(editor.isEditing)
                .help("Deletes the line at once")
            }
        }
        SoundLinkRow(soundID: live.sound.soundID, tab: .line)
        SettingsSectionHeader("Rules")
        MinScoreRow(minScore: $line.minScore, global: filters.minScore,
                    info: "Score a person crossing the line needs. By default the Min confidence under Detection below.")
        SettingsRow("Cooldown") {
            HStack(spacing: 6) {
                StepperValue($line.cooldownSeconds, in: CrossingLine.cooldownRange, step: 5) { "\(Int($0)) s" }
                InfoButton("Quiet time after the line fires: nobody else's crossing fires it until then.")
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
