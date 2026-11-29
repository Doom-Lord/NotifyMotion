// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// Settings → Zones and Settings → Ignore Masks: a live picture to draw on (Enlarge for a big one),
// then the shapes: one tab per zone (Zones), one row per mask (Ignore Masks). Only these views
// edit shapes; the main window just shows them.

/// Zones + masks over a picture. `interactive` = the zone editor draws and takes clicks here.
struct ZonesLayer: View {
    @Environment(CameraController.self) private var camera
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor
    var interactive = true
    /// Zones page: emphasise the selected zone and let a click on a zone select it.
    var highlightSelected = false

    var body: some View {
        let size = CGSize(width: camera.previewStats.width, height: camera.previewStats.height)
        ZonesOverlay(zones: detection.zones, masks: detection.masks, flashing: detection.flashing,
                     contentSize: camera.state.isLive ? size : .zero, editorModel: editor, detection: detection,
                     interactive: interactive,
                     highlighted: highlightSelected ? editor.selectedZone(in: detection.zones)?.id : nil)
    }
}

/// The live picture with the shape editor and, below it, the edit bar (never over the picture:
/// the shape being drawn must stay visible).
struct ShapeEditorPicture: View {
    @Environment(CameraController.self) private var camera
    var highlightSelected = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                PreviewView(hub: camera.previewHub)
                ZonesLayer(highlightSelected: highlightSelected)
                if !camera.state.isLive {
                    Text(camera.state == .idle ? "No camera. Choose one in Settings → Camera." : "Waiting for the camera…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .aspectRatio(ratio, contentMode: .fit)
            ZoneEditBar()
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var ratio: CGSize {
        let s = camera.previewStats
        return s.width > 0 && s.height > 0 ? CGSize(width: s.width, height: s.height) : MainWindowLayout.defaultRatio
    }
}

/// Picture + (Zones: one tab per zone) + "Add …" + Enlarge, at the top of the Zones and Masks pages.
private struct EditorHeader: View {
    @Environment(CameraController.self) private var camera
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(\.openWindow) private var openWindow
    let masks: Bool
    let canAdd: Bool

    var body: some View {
        VStack(spacing: 8) {
            ShapeEditorPicture(highlightSelected: !masks)
                .frame(maxHeight: 300)
            HStack {
                if !masks, !detection.zones.isEmpty {
                    @Bindable var editor = editor
                    Picker("Zone", selection: Binding(get: { editor.selectedZone(in: detection.zones)?.id },
                                                      set: { editor.selectedZoneID = $0 })) {
                        ForEach(detection.zones) { z in
                            Text(z.name.isEmpty ? "Unnamed" : z.name).tag(Optional(z.id))
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .disabled(editor.isEditing)
                    .help("Pick the zone to set up, or click it on the picture")
                } else if !editor.isEditing {
                    Text(masks ? "Pick Add or Edit, then click around the ledge or perch on the picture."
                               : "Pick Add or Edit Shape, then click points on the ground on the picture.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if canAdd {
                    Button(masks ? "Add Ignore Mask…" : "Add Zone…") { editor.begin(masks ? .mask(nil) : .zone(nil)) }
                        .disabled(editor.isEditing || !camera.state.isLive)
                        .help(camera.state.isLive ? "Draw a new shape on the picture" : "Connect to the camera first")
                }
                Button("Enlarge") { openWindow(id: WindowID.shapeEditor) }
                    .help("Draw on a big picture in its own window")
            }
        }
        .padding([.horizontal, .top], 20)
    }
}

/// Enlarge: the same editor on a big picture, in its own resizable window. Draws zones or masks
/// depending on the Settings page it was opened from.
struct EnlargedEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        let editor = model.zoneEditor, detection = model.detection
        let masks = model.settingsPane == .masks
        let canAdd = masks ? detection.masks.count < IgnoreMask.maxCount : detection.zones.count < Zone.maxCount
        VStack(spacing: 10) {
            ShapeEditorPicture(highlightSelected: !masks)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                if canAdd {
                    Button(masks ? "Add Ignore Mask…" : "Add Zone…") { editor.begin(masks ? .mask(nil) : .zone(nil)) }
                        .disabled(editor.isEditing || !model.camera.state.isLive)
                }
                Text(masks ? "Edit on a row in Settings → Ignore Masks to change an existing one."
                           : "Edit Shape in Settings → Zones to change the selected zone.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Close") { dismissWindow(id: WindowID.shapeEditor) }
                    .disabled(editor.isEditing)
                    .help(editor.isEditing ? "Finish or cancel the shape first" : "")
            }
        }
        .padding(12)
        .frame(minWidth: 640, minHeight: 420)
        .navigationTitle(masks ? "Ignore Masks" : "Zones")
        .environment(model.camera)
        .environment(model.detection)
        .environment(model.zoneEditor)
    }
}

// MARK: - Zones

struct ZonesSettingsView: View {
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor

    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(masks: false, canAdd: detection.zones.count < Zone.maxCount)
            Form {
                if let zone = editor.selectedZone(in: detection.zones) {
                    ZoneDetail(zone: zone)
                } else {
                    Section {
                        Text("Draw up to two zones on the ground where people walk. A person counts when their feet are inside.")
                            .foregroundStyle(.secondary)
                    }
                }
                Section {} footer: { SourceShapesNote(what: "zones") }
            }
            .formStyle(.grouped)
        }
        .onDisappear { if editor.target?.isMask == false { editor.cancel() } }
    }
}

/// The selected zone's settings as flat sections: the zone itself, its sound, its rules.
private struct ZoneDetail: View {
    @Environment(DetectionController.self) private var detection
    @Environment(SoundController.self) private var sound
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(CameraController.self) private var camera
    let zone: Zone

    var body: some View {
        let f = detection.filters
        Section {
            HStack {
                Menu {
                    ForEach(ZoneColor.allCases) { c in
                        Button(c.rawValue.capitalized) { detection.updateZone(zone.id) { $0.color = c } }
                    }
                } label: {
                    Image(systemName: "circle.fill")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .tint(Color(zone.color))
                .foregroundStyle(Color(zone.color))
                .fixedSize()
                .help("Colour")
                TextField("Name", text: Binding(get: { zone.name }, set: { name in detection.updateZone(zone.id) { $0.name = name } }))
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    .font(.body.weight(.medium))
                Toggle("On", isOn: Binding(get: { zone.enabled }, set: { on in detection.updateZone(zone.id) { $0.enabled = on } }))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .help(zone.enabled ? "Zone is on" : "Zone is off")
            }
            HStack {
                Text(activityText).font(.caption).foregroundStyle(detection.flashing.contains(zone.id) ? .red : .secondary)
                Spacer()
                Button("Edit Shape") { editor.begin(.zone(zone.id), points: zone.points) }
                    .disabled(editor.isEditing || !camera.state.isLive)
                Button("Delete", role: .destructive) {
                    sound.stop(zone.id)
                    detection.updateZones { $0.removeAll { $0.id == zone.id } }
                }
                .disabled(editor.isEditing)
            }
            .controlSize(.small)
        }
        Section("Sound") {
            ZoneSoundView(zone: zone)
        }
        Section {
            Picker("Person is in the zone when", selection: Binding(get: { zone.rule }, set: { r in detection.updateZone(zone.id) { $0.rule = r } })) {
                ForEach(ZoneRule.allCases) { Text($0.label).tag($0) }
            }
            Stepper(value: binding(\.threshold, f.threshold), in: 0.3...0.95, step: 0.05) {
                row("Min confidence", "\(Int(((zone.threshold ?? f.threshold) * 100).rounded())) %", custom: zone.threshold != nil)
            }
            .help("Median score over the last \(f.scoreWindow) detections a person must reach (Layer 3).")
            Stepper(value: binding(\.minHeight, f.minHeight), in: 0...0.5, step: 0.01) {
                row("Min person height", "\(Int(((zone.minHeight ?? f.minHeight) * 100).rounded())) % of picture", custom: zone.minHeight != nil)
            }
            .help("Smaller boxes are ignored (pigeons far away look small). Use Calibrate size.")
            CalibrateView(zone: zone)
            Stepper(value: intBinding(\.persistenceFrames, f.persistenceFrames), in: 1...30) {
                row("Persistence", "\(zone.persistenceFrames ?? f.persistenceFrames) frames", custom: zone.persistenceFrames != nil)
            }
            .help("Consecutive detections inside the zone before it triggers (default \(f.persistenceFrames); 1 = the first frame, confirmed by the second look; at 5 fps each extra frame adds 0.2 s).")
            Stepper(value: binding(\.minDwellSeconds, f.minDwellSeconds), in: 0...120, step: 1) {
                row("Min time in zone", "\(Int(zone.minDwellSeconds ?? f.minDwellSeconds)) s", custom: zone.minDwellSeconds != nil)
            }
            Stepper(value: binding(\.cooldownSeconds, f.cooldownSeconds), in: 0...600, step: 5) {
                row("Cooldown", "\(Int(zone.cooldownSeconds ?? f.cooldownSeconds)) s", custom: zone.cooldownSeconds != nil)
            }
            .help("Quiet time after a trigger. The zone re-arms sooner once it has been empty for \(Int(f.rearmAfterSeconds)) s.")
        } header: {
            HStack {
                Text("Rules")
                Spacer()
                if zone.hasOverrides {
                    Button("Use Defaults") { detection.updateZone(zone.id) { $0.clearOverrides() } }
                        .controlSize(.small)
                        .help("Use the Settings → Advanced defaults for every rule of this zone")
                }
            }
        } footer: {
            Text("Values marked custom differ from the defaults in Settings → Advanced.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func row(_ title: String, _ value: String, custom: Bool) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                if custom {
                    Text("custom")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        .foregroundStyle(Color.accentColor)
                }
                Text(value).monospacedDigit()
            }
        }
    }

    private var activityText: String {
        if detection.flashing.contains(zone.id) { return "Triggered!" }
        guard let a = detection.activity[zone.id], let last = a.lastEvent else {
            return zone.enabled ? "No triggers yet" : "Off"
        }
        let outcome = sound.lastDecision[zone.id].map { $0 == .play ? "" : " (\($0.label))" } ?? ""
        return "Last trigger \(last.formatted(date: .omitted, time: .standard))\(outcome) · \(a.count) this session"
    }

    private func binding(_ key: WritableKeyPath<Zone, Double?>, _ fallback: Double) -> Binding<Double> {
        Binding(get: { zone[keyPath: key] ?? fallback },
                set: { v in detection.updateZone(zone.id) { $0[keyPath: key] = (v * 1000).rounded() / 1000 } })
    }

    private func intBinding(_ key: WritableKeyPath<Zone, Int?>, _ fallback: Int) -> Binding<Int> {
        Binding(get: { zone[keyPath: key] ?? fallback }, set: { v in detection.updateZone(zone.id) { $0[keyPath: key] = v } })
    }
}

/// "Calibrate size" (DETECTION_AND_PIGEONS.md Layer 2): stand in the zone for 5 s → suggested minimum height.
private struct CalibrateView: View {
    @Environment(DetectionController.self) private var detection
    let zone: Zone

    var body: some View {
        let mine = detection.calibration.zoneID == zone.id
        VStack(alignment: .leading, spacing: 4) {
            switch mine ? detection.calibration : .idle {
            case .idle:
                Button("Calibrate Size…") { detection.startCalibration(zoneID: zone.id) }
                    .controlSize(.small)
                    .help("Stand in the zone for 5 seconds. NotifyMotion measures your height in the picture and suggests half of it as the minimum.")
            case .measuring(_, let n):
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Stand in \(zone.name)… \(n) measurements").font(.caption)
                    Button("Cancel") { detection.cancelCalibration() }.controlSize(.small)
                }
            case .done(_, let h, let suggested, let n):
                Text("You are \(pct(h)) of the picture (\(n) measurements). Suggested minimum: \(pct(suggested)).")
                    .font(.caption)
                HStack {
                    Button("Apply \(pct(suggested))") {
                        detection.updateZone(zone.id) { $0.minHeight = suggested }
                        detection.cancelCalibration()
                    }
                    Button("Dismiss") { detection.cancelCalibration() }
                }
                .controlSize(.small)
            case .failed(_, let why):
                Text(why).font(.caption).foregroundStyle(.orange)
                Button("Try Again") { detection.startCalibration(zoneID: zone.id) }.controlSize(.small)
            }
        }
    }

    private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded())) %" }
}

// MARK: - Ignore masks

struct MasksSettingsView: View {
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor

    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(masks: true, canAdd: detection.masks.count < IgnoreMask.maxCount)
            Form {
                Section {
                    if detection.masks.isEmpty {
                        Text("Optional: cover ledges, wires or feeders where pigeons sit. Boxes whose feet are inside a mask are ignored.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(detection.masks) { mask in
                        MaskRow(mask: mask)
                    }
                } footer: { SourceShapesNote(what: "ignore masks") }
            }
            .formStyle(.grouped)
        }
        .onDisappear { if editor.target?.isMask == true { editor.cancel() } }
    }
}

/// Each source keeps its own shapes: say whose these are.
private struct SourceShapesNote: View {
    @Environment(CameraController.self) private var camera
    let what: String

    var body: some View {
        let webcam = camera.settings.source == .webcam
        Text("These \(what) are the \(webcam ? "webcam’s" : "IP camera’s"). The \(webcam ? "IP camera" : "webcam") keeps its own; switching in Settings → Camera swaps them.")
            .foregroundStyle(.secondary)
    }
}

private struct MaskRow: View {
    @Environment(CameraController.self) private var camera
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor
    let mask: IgnoreMask

    var body: some View {
        HStack {
            TextField("Name", text: Binding(get: { mask.name }, set: { name in
                detection.updateMasks { ms in if let i = ms.firstIndex(where: { $0.id == mask.id }) { ms[i].name = name } }
            }))
            .textFieldStyle(.plain)
            .labelsHidden()
            Button("Edit") { editor.begin(.mask(mask.id), points: mask.points) }
                .disabled(editor.isEditing || !camera.state.isLive)
            Button("Delete", role: .destructive) { detection.updateMasks { $0.removeAll { $0.id == mask.id } } }
                .disabled(editor.isEditing)
            Toggle("On", isOn: Binding(get: { mask.enabled }, set: { on in
                detection.updateMasks { ms in if let i = ms.firstIndex(where: { $0.id == mask.id }) { ms[i].enabled = on } }
            }))
            .toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
        .controlSize(.small)
    }
}
