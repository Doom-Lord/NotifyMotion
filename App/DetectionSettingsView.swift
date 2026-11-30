// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// Settings → Detection: the zone (its shape is drawn on the main window's picture, the rest waits for
// Save) and the detector.

struct DetectionSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(DetectionController.self) private var detection

    var body: some View {
        let pageEditor = model.settingsSession.detection
        @Bindable var e = pageEditor
        SettingsPage(editor: pageEditor, help: Self.help) {
            ZoneHeader()
            SettingsForm {
                if let live = detection.zone, let zone = Binding($e.draft.value.zone), zone.wrappedValue.id == live.id {
                    ZoneDetail(zone: zone, live: live, filters: e.draft.value.filters)
                } else {
                    SettingsRow("Zone") {
                        SettingsNote("Draw the zone on the ground where people walk. A person counts when their feet are inside.")
                    }
                }
                SettingsSectionHeader("Line")
                if let live = detection.line, let line = Binding($e.draft.value.line), line.wrappedValue.id == live.id {
                    LineDetail(line: line, live: live, filters: e.draft.value.filters)
                } else {
                    NewLineRow()
                }
                SettingsSectionHeader("Detection")
                SettingsRow("Min confidence") {
                    HStack(spacing: 6) {
                        StepperValue($e.draft.value.filters.minScore, in: FilterSettings.scoreRange, step: 0.05) { Self.percent($0) }
                        InfoButton("Score a person box needs to count (the zone and the line can set their own).")
                    }
                }
                SettingsRow("Second look") {
                    HStack(spacing: 6) {
                        StepperValue($e.draft.value.filters.secondLookScore, in: FilterSettings.scoreRange, step: 0.05) { Self.percent($0) }
                        InfoButton("Before the zone or the line fires, the person is checked again on a sharper crop of the full picture. It must score at least this and beat every other kind of object there (a pigeon, a dog). A failed check in the zone is retried after 3 s while someone is still inside; a failed crossing doesn't fire.")
                    }
                }
                SettingsRow("Detect rate") {
                    HStack(spacing: 6) {
                        StepperValue($e.draft.value.fps, in: AppSettings.DetectionSettings.fpsRange, width: 44) { "\($0)" }
                        Text("frames per second")
                        InfoButton("How many frames per second the person detector looks at. 5 is plenty for people walking; more costs CPU and energy.")
                    }
                }
                SettingsRow("Debug overlay") {
                    Toggle("Show birds, rejected boxes, the detect region and speed", isOn: $e.draft.value.showDebugOverlay)
                }
                SettingsRow("Seeing now") { Text(seeingText).foregroundStyle(.secondary) }
                SettingsSectionHeader("Detection model")
                ModelInfoRows()
            }
        }
    }

    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded())) %" }

    static let help = """
        Draw Zone…, Draw Line…, Edit Shape and Edit Line draw on the main window's picture; a shape is kept \
        as soon as you finish it, and Delete Zone / Delete Line remove it at once.

        The line fires when a person's feet cross it. Its two sides are labelled A and B on the picture; \
        Direction chooses which crossings count.

        Everything else on this page takes effect when you press Save. The speaker button plays the sound \
        as set here, before you save.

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

/// "Draw Zone…" at the top of the page, or the edit in progress.
private struct ZoneHeader: View {
    @Environment(CameraController.self) private var camera
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack {
            if editor.isEditing {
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
            } else if detection.zone == nil {
                Text(placeholder).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Draw Zone…") {
                    editor.begin(.zone(nil))
                    openWindow(id: WindowID.main)
                }
                .disabled(!camera.state.isLive)
                .help(camera.state.isLive ? "Draw the zone on the main window's picture" : "Connect to the camera first")
            }
        }
        .controlSize(editor.isEditing ? .small : .regular)
        .frame(minHeight: editor.isEditing || detection.zone == nil ? 28 : 0)
        .padding(.bottom, editor.isEditing || detection.zone == nil ? 10 : 0)
    }

    private var placeholder: String {
        if !camera.state.isLive {
            return camera.state == .idle ? "No camera. Choose one in Settings → Camera." : "Waiting for the camera…"
        }
        return "No zone yet. Draw one, then click points on the ground on the main window."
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
        SettingsSectionHeader("Zone sound")
        ZoneSoundRows(zone: $zone)
        SettingsSectionHeader("Zone rules")
        MinScoreRow(minScore: $zone.minScore, global: filters.minScore,
                    info: "Score a person in this zone needs. By default the Min confidence under Detection below.")
        SettingsRow("Cooldown") {
            HStack(spacing: 6) {
                StepperValue($zone.cooldownSeconds, in: Zone.cooldownRange, step: 5) { "\(Int($0)) s" }
                InfoButton("Quiet time after a trigger. The zone re-arms sooner once it has been empty for \(Int(ZoneState.rearmAfter.seconds)) s.")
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

/// No line yet: what it is, and Draw Line….
private struct NewLineRow: View {
    @Environment(CameraController.self) private var camera
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        SettingsRow("Line") {
            VStack(alignment: .leading, spacing: 6) {
                SettingsNote("Draw a line people cross, such as a gate or a path. It fires when a person's feet cross it, in the direction you choose.")
                Button("Draw Line…") {
                    editor.begin(line: nil)
                    openWindow(id: WindowID.main)
                }
                .disabled(editor.isEditing || !camera.state.isLive)
                .help(camera.state.isLive ? "Draw the line on the main window's picture" : "Connect to the camera first")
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
        SettingsSectionHeader("Line sound")
        ZoneSoundRows(zone: $line)
        SettingsSectionHeader("Line rules")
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
