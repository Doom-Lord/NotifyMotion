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
                SettingsSectionHeader("Detection")
                SettingsRow("Min confidence") {
                    HStack(spacing: 6) {
                        StepperValue($e.draft.value.filters.minScore, in: FilterSettings.scoreRange, step: 0.05) { Self.percent($0) }
                        InfoButton("Score a person box needs to count (the zone can set its own).")
                    }
                }
                SettingsRow("Second look") {
                    HStack(spacing: 6) {
                        StepperValue($e.draft.value.filters.secondLookScore, in: FilterSettings.scoreRange, step: 0.05) { Self.percent($0) }
                        InfoButton("Before the zone fires, the person is checked again on a sharper crop of the full picture. It must score at least this and beat every other kind of object there (a pigeon, a dog). A failed check is retried after 3 s while someone is still inside.")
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
        Draw Zone… and Edit Shape draw on the main window's picture; a shape is kept as soon as you finish \
        it, and Delete Zone removes the zone at once.

        Everything else on this page takes effect when you press Save. The speaker button plays the sound \
        as set here, before you save.

        The debug overlay draws grey boxes for everything that didn't count and says why.
        """

    private var seeingText: String {
        guard case .loaded = model.modelStatus else { return "model not loaded" }
        let persons = detection.personCount, birds = detection.birdCount
        var text = "\(persons) \(persons == 1 ? "person" : "people")"
        if detection.zone != nil { text += ", \(detection.countingCount) in the zone" }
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
        SettingsSectionHeader("Sound")
        ZoneSoundRows(zone: $zone)
        SettingsSectionHeader("Rules")
        SettingsRow("Min confidence") {
            HStack(spacing: 6) {
                StepperValue(Binding(get: { zone.minScore ?? filters.minScore },
                                     set: { zone.minScore = FilterSettings.clampScore($0) }),
                             in: FilterSettings.scoreRange, step: 0.05) { DetectionSettingsView.percent($0) }
                if zone.minScore != nil {
                    Text("custom")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        .foregroundStyle(Color.accentColor)
                    Button("Use Default") { zone.minScore = nil }
                        .controlSize(.small)
                }
                InfoButton("Score a person in this zone needs. By default the Min confidence under Detection below.")
            }
        }
        SettingsRow("Cooldown") {
            HStack(spacing: 6) {
                StepperValue($zone.cooldownSeconds, in: Zone.cooldownRange, step: 5) { "\(Int($0)) s" }
                InfoButton("Quiet time after a trigger. The zone re-arms sooner once it has been empty for \(Int(ZoneState.rearmAfter.seconds)) s.")
            }
        }
    }

    private var activityText: String {
        if detection.flashing.contains(zone.id) { return "Triggered!" }
        guard let a = detection.activity[zone.id], let last = a.lastEvent else {
            return live.enabled ? "No triggers yet" : "Off"
        }
        let outcome = sound.lastDecision[zone.id].map { $0 == .play ? "" : " (\($0.label))" } ?? ""
        return "Last trigger \(last.formatted(date: .omitted, time: .standard))\(outcome) · \(a.count) this session"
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
