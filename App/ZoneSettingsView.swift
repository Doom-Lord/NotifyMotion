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
        .padding(.bottom, 10)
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
    @Environment(AppModel.self) private var model
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor

    var body: some View {
        let pageEditor = model.settingsSession.zones
        @Bindable var e = pageEditor
        SettingsPage(editor: pageEditor, help: Self.help) {
            EditorHeader(masks: false, canAdd: detection.zones.count < Zone.maxCount)
            SettingsForm {
                if let live = editor.selectedZone(in: detection.zones),
                   let i = e.draft.value.zones.firstIndex(where: { $0.id == live.id }) {
                    ZoneDetail(zone: $e.draft.value.zones[i], live: live)
                } else {
                    SettingsRow("Zones") {
                        SettingsNote("Draw up to two zones on the ground where people walk. A person counts when their feet are inside.")
                    }
                }
                SettingsRow("") { SourceShapesNote(what: "zones") }
            }
        }
    }

    static let help = """
        Add Zone… and Edit Shape draw on the main window's picture; a shape is kept as soon as you finish it, \
        and Delete removes a zone at once.

        Everything else on this page (name, colour, on/off, sound, rules) takes effect when you press Save. \
        The speaker button plays the sound as set here, before you save.
        """
}

/// The selected zone's settings (the page's draft of it; `live` is the zone as saved, for its shape).
private struct ZoneDetail: View {
    @Environment(DetectionController.self) private var detection
    @Environment(SoundController.self) private var sound
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(CameraController.self) private var camera
    @Environment(\.openWindow) private var openWindow
    @Binding var zone: Zone
    let live: Zone

    var body: some View {
        let f = detection.filters
        SettingsRow("Zone") {
            HStack(spacing: 8) {
                Menu {
                    ForEach(ZoneColor.allCases) { c in
                        Button(c.rawValue.capitalized) { zone.color = c }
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
                    detection.updateZones { $0.removeAll { $0.id == zone.id } }
                }
                .disabled(editor.isEditing)
                .help("Deletes the zone at once")
            }
        }
        SettingsSectionHeader("Sound")
        ZoneSoundRows(zone: $zone)
        SettingsSectionHeader("Rules")
        SettingsRow("Person is in the zone when") {
            Picker("", selection: $zone.rule) {
                ForEach(ZoneRule.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
        SettingsRow("Min confidence") {
            rule(custom: zone.threshold != nil,
                 help: "Median score over the last \(f.scoreWindow) detections a person must reach (Layer 3).") {
                StepperValue(binding(\.threshold, f.threshold), in: 0.3...0.95, step: 0.05) { "\(Int(($0 * 100).rounded())) %" }
            }
        }
        SettingsRow("Min person height") {
            VStack(alignment: .leading, spacing: 6) {
                rule(custom: zone.minHeight != nil,
                     help: "Smaller boxes are ignored (pigeons far away look small). Use Calibrate Size.") {
                    StepperValue(binding(\.minHeight, f.minHeight), in: 0...0.5, step: 0.01, width: 130) {
                        "\(Int(($0 * 100).rounded())) % of picture"
                    }
                }
                CalibrateView(zone: $zone)
            }
        }
        SettingsRow("Persistence") {
            rule(custom: zone.persistenceFrames != nil,
                 help: "Consecutive detections inside the zone before it triggers (default \(f.persistenceFrames); 1 = the first frame, confirmed by the second look; at 5 fps each extra frame adds 0.2 s).") {
                StepperValue(intBinding(\.persistenceFrames, f.persistenceFrames), in: 1...30) { "\($0) frames" }
            }
        }
        SettingsRow("Min time in zone") {
            rule(custom: zone.minDwellSeconds != nil, help: nil) {
                StepperValue(binding(\.minDwellSeconds, f.minDwellSeconds), in: 0...120, step: 1) { "\(Int($0)) s" }
            }
        }
        SettingsRow("Cooldown") {
            rule(custom: zone.cooldownSeconds != nil,
                 help: "Quiet time after a trigger. The zone re-arms sooner once it has been empty for \(Int(f.rearmAfterSeconds)) s.") {
                StepperValue(binding(\.cooldownSeconds, f.cooldownSeconds), in: 0...600, step: 5) { "\(Int($0)) s" }
            }
        }
        SettingsRow("") {
            HStack(spacing: 6) {
                Button("Use Defaults") { zone.clearOverrides() }
                    .disabled(!zone.hasOverrides)
                InfoButton("Values marked custom differ from the defaults in Settings → Advanced. Use Defaults puts every rule of this zone back to them.")
            }
        }
    }

    /// A rule's control, its "custom" badge and an ⓘ.
    private func rule(custom: Bool, help: String?, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 6) {
            control()
            if custom {
                Text("custom")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                    .foregroundStyle(Color.accentColor)
            }
            if let help { InfoButton(help) }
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

    private func binding(_ key: WritableKeyPath<Zone, Double?>, _ fallback: Double) -> Binding<Double> {
        Binding(get: { zone[keyPath: key] ?? fallback },
                set: { v in zone[keyPath: key] = (v * 1000).rounded() / 1000 })
    }

    private func intBinding(_ key: WritableKeyPath<Zone, Int?>, _ fallback: Int) -> Binding<Int> {
        Binding(get: { zone[keyPath: key] ?? fallback }, set: { v in zone[keyPath: key] = v })
    }
}

/// "Calibrate size" (DETECTION_AND_PIGEONS.md Layer 2): stand in the zone for 5 s → suggested minimum height.
private struct CalibrateView: View {
    @Environment(DetectionController.self) private var detection
    @Binding var zone: Zone

    var body: some View {
        let mine = detection.calibration.zoneID == zone.id
        VStack(alignment: .leading, spacing: 4) {
            switch mine ? detection.calibration : .idle {
            case .idle:
                Button("Calibrate Size…") { detection.startCalibration(zoneID: zone.id) }
                    .help("Stand in the zone for 5 seconds. NotifyMotion measures your height in the picture and suggests half of it as the minimum.")
            case .measuring(_, let n):
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Stand in \(zone.name)… \(n) measurements").font(.callout)
                    Button("Cancel") { detection.cancelCalibration() }
                }
            case .done(_, let h, let suggested, let n):
                SettingsNote("You are \(pct(h)) of the picture (\(n) measurements). Suggested minimum: \(pct(suggested)).", color: .primary)
                HStack {
                    Button("Use \(pct(suggested))") {
                        zone.minHeight = suggested
                        detection.cancelCalibration()
                    }
                    .help("Puts it in the field above; press Save to keep it")
                    Button("Dismiss") { detection.cancelCalibration() }
                }
            case .failed(_, let why):
                SettingsNote(why, color: .orange)
                Button("Try Again") { detection.startCalibration(zoneID: zone.id) }
            }
        }
    }

    private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded())) %" }
}

// MARK: - Ignore masks

struct MasksSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(DetectionController.self) private var detection

    var body: some View {
        let pageEditor = model.settingsSession.masks
        @Bindable var e = pageEditor
        SettingsPage(editor: pageEditor, help: Self.help) {
            EditorHeader(masks: true, canAdd: detection.masks.count < IgnoreMask.maxCount)
            SettingsForm {
                if e.draft.value.masks.isEmpty {
                    SettingsRow("Masks") {
                        SettingsNote("Optional: cover ledges, wires or feeders where pigeons sit. Boxes whose feet are inside a mask are ignored.")
                    }
                }
                ForEach($e.draft.value.masks) { $mask in
                    let i = e.draft.value.masks.firstIndex { $0.id == mask.id } ?? 0
                    SettingsRow("Mask \(i + 1)") {
                        MaskRow(mask: $mask, live: detection.masks.first { $0.id == mask.id })
                    }
                }
                SettingsRow("") { SourceShapesNote(what: "ignore masks") }
            }
        }
    }

    static let help = """
        Add Ignore Mask… and Edit draw on the main window's picture; a shape is kept as soon as you finish it, \
        and Delete removes a mask at once. Names and on/off take effect when you press Save.
        """
}

/// Each source keeps its own shapes: say whose these are.
private struct SourceShapesNote: View {
    @Environment(CameraController.self) private var camera
    let what: String

    var body: some View {
        let webcam = camera.settings.source == .webcam
        SettingsNote("These \(what) are the \(webcam ? "webcam’s" : "IP camera’s"). The \(webcam ? "IP camera" : "webcam") keeps its own; switching in Settings → Camera swaps them.")
    }
}

private struct MaskRow: View {
    @Environment(CameraController.self) private var camera
    @Environment(DetectionController.self) private var detection
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(\.openWindow) private var openWindow
    @Binding var mask: IgnoreMask
    let live: IgnoreMask?

    var body: some View {
        HStack {
            TextField("", text: $mask.name, prompt: Text("Name"))
                .frame(width: 200)
            Toggle("On", isOn: $mask.enabled)
            Button("Edit Shape") {
                editor.begin(.mask(mask.id), points: live?.points ?? [])
                openWindow(id: WindowID.main)
            }
            .disabled(editor.isEditing || !camera.state.isLive || live == nil)
            .help("Change the shape on the main window's picture")
            Button("Delete", role: .destructive) { detection.updateMasks { $0.removeAll { $0.id == mask.id } } }
                .disabled(editor.isEditing)
                .help("Deletes the mask at once")
        }
    }
}
