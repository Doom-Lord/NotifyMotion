// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

// Settings → Zones and Settings → Ignore Masks: the shapes without a picture of their own (one tab
// per zone, one row per mask). Add / Edit Shape bring the main window forward to draw on its big
// picture; while one of these pages is on screen the main window emphasises its shapes.

/// Tabs (Zones) + "Add …" at the top of the Zones and Masks pages, or the edit in progress.
private struct EditorHeader: View {
    @Environment(CameraController.self) private var camera
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(\.openWindow) private var openWindow
    let masks: Bool
    let canAdd: Bool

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
            } else {
                if !masks, !detection.zones.isEmpty {
                    Picker("Zone", selection: Binding(get: { editor.selectedZone(in: detection.zones)?.id },
                                                      set: { editor.selectedZoneID = $0 })) {
                        ForEach(detection.zones) { z in
                            Text(z.name.isEmpty ? "Unnamed" : z.name).tag(Optional(z.id))
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("Pick the zone to set up, or click it on the main window's picture")
                } else {
                    Text(placeholder).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if canAdd {
                    Button(masks ? "Add Ignore Mask…" : "Add Zone…") {
                        editor.begin(masks ? .mask(nil) : .zone(nil))
                        openWindow(id: WindowID.main)
                    }
                    .disabled(!camera.state.isLive)
                    .help(camera.state.isLive ? "Draw a new shape on the main window's picture" : "Connect to the camera first")
                }
            }
        }
        .controlSize(editor.isEditing ? .small : .regular)
        .frame(minHeight: 28)
        .padding([.horizontal, .top], 20)
        .background(ShapesPageMarker(page: masks ? .masks : .zones, editor: editor))
    }

    private var placeholder: String {
        if !camera.state.isLive {
            return camera.state == .idle ? "No camera. Choose one in Settings → Camera." : "Waiting for the camera…"
        }
        return masks ? "Add a mask, then click around the ledge or perch on the main window."
                     : "Add a zone, then click points on the ground on the main window."
    }
}

/// Tells the main window which shapes page Settings shows, while the Settings window is on screen
/// (occlusion + close, since the Settings window may keep its views when it closes).
private struct ShapesPageMarker: NSViewRepresentable {
    let page: ZoneEditorModel.ShapesPage
    let editor: ZoneEditorModel

    func makeNSView(context: Context) -> VisibilityView {
        let view = VisibilityView()
        view.onChange = { [weak editor] visible in
            guard let editor else { return }
            if visible { editor.settingsPage = page } else if editor.settingsPage == page { editor.settingsPage = nil }
        }
        return view
    }

    func updateNSView(_ view: VisibilityView, context: Context) {}

    static func dismantleNSView(_ view: VisibilityView, coordinator: ()) {
        view.onChange?(false)
    }
}

/// Reports whether its window is on screen.
final class VisibilityView: NSView {
    var onChange: ((Bool) -> Void)?
    private var observers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { onChange?(false); return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.report() }
        })
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange?(false) }
        })
        report()
    }

    private func report() {
        onChange?(window?.occlusionState.contains(.visible) ?? false)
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
    }
}

/// The selected zone's settings as flat sections: the zone itself, its sound, its rules.
private struct ZoneDetail: View {
    @Environment(DetectionController.self) private var detection
    @Environment(SoundController.self) private var sound
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(CameraController.self) private var camera
    @Environment(\.openWindow) private var openWindow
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
                Button("Edit Shape") {
                    editor.begin(.zone(zone.id), points: zone.points)
                    openWindow(id: WindowID.main)
                }
                .disabled(editor.isEditing || !camera.state.isLive)
                .help("Change the shape on the main window's picture")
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
    @Environment(\.openWindow) private var openWindow
    let mask: IgnoreMask

    var body: some View {
        HStack {
            TextField("Name", text: Binding(get: { mask.name }, set: { name in
                detection.updateMasks { ms in if let i = ms.firstIndex(where: { $0.id == mask.id }) { ms[i].name = name } }
            }))
            .textFieldStyle(.plain)
            .labelsHidden()
            Button("Edit") {
                editor.begin(.mask(mask.id), points: mask.points)
                openWindow(id: WindowID.main)
            }
            .disabled(editor.isEditing || !camera.state.isLive)
            .help("Change the shape on the main window's picture")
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
