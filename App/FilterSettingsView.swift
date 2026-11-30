// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Settings → Advanced: every pigeon-defence knob from DETECTION_AND_PIGEONS.md, in tabs. Zones can
/// override a few of them (Zones → Rules).
struct FilterSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var tab: AdvancedTab = .score

    enum AdvancedTab: String, CaseIterable, Identifiable {
        case score, size, secondLook, still, region
        var id: Self { self }
        var title: String {
            switch self {
            case .score: "Score & Tracking"
            case .size: "Size & Birds"
            case .secondLook: "Second Look"
            case .still: "Still & Cooldown"
            case .region: "Region & Night"
            }
        }
    }

    var body: some View {
        let editor = model.settingsSession.advanced
        @Bindable var e = editor
        SettingsPage(editor: editor, help: Self.help) {
            SettingsTabs(selection: $tab, tabs: AdvancedTab.allCases) { $0.title }
            SettingsForm {
                SettingsRow("Sensitivity preset") {
                    HStack(spacing: 6) {
                        Text(e.draft.value.sensitivity?.label ?? "Custom").foregroundStyle(.secondary)
                        InfoButton("Changing anything here makes the preset Custom. Pick a preset again in Settings → Detection.")
                    }
                }
                switch tab {
                case .score: scoreRows($e.draft.value)
                case .size: sizeRows($e.draft.value)
                case .secondLook: secondLookRows($e.draft.value)
                case .still: stillRows($e.draft.value)
                case .region: regionRows($e.draft.value)
                }
                SettingsRow("") {
                    Button("Restore Defaults") { e.draft.value = FilterSettings() }
                        .disabled(e.draft.value == FilterSettings())
                        .help("Puts every knob on every tab back to the defaults; press Save to keep them")
                }
            }
        }
    }

    static let help = """
        A sound only plays when every layer agrees; the debug overlay (Settings → Detection) shows which layer \
        rejected each grey box. Changes on every tab take effect together when you press Save.
        """

    @ViewBuilder
    private func scoreRows(_ f: Binding<FilterSettings>) -> some View {
        SettingsSectionHeader("Confidence (Layer 3)")
        row("Per-frame minimum score", f.minScore, 0.25...0.95, 0.05, pct, help: "Person boxes below this are dropped before tracking.")
        row("Confirmed person (median)", f.threshold, 0.3...0.95, 0.05, pct, help: "A track counts once the median of its last scores reaches this.")
        intRow("Median over last", f.scoreWindow, 1...15, width: 120) { "\($0) detections" }
        SettingsSectionHeader("Persistence (Layer 4)")
        intRow("Frames in zone", f.persistenceFrames, 1...30, width: 130,
               help: "1 = the first frame in the zone (with the second look on, that is the fastest). At 5 detect fps each extra frame adds 0.2 s.") {
            "\($0) consecutive"
        }
        row("Min time in zone", f.minDwellSeconds, 0...120, 1) { "\(Int($0)) s" }
        row("Tracker match (IoU)", f.trackIoU, 0.1...0.9, 0.05, dec2)
        row("Forget a track after", f.trackMaxAgeSeconds, 0.5...10, 0.5) { String(format: "%.1f s", $0) }
    }

    @ViewBuilder
    private func sizeRows(_ f: Binding<FilterSettings>) -> some View {
        SettingsSectionHeader("Size & shape (Layer 2)")
        row("Min box area", f.minArea, 0...0.05, 0.001, pct1)
        row("Max box area", f.maxArea, 0.1...1, 0.05, pct)
        row("Min person height", f.minHeight, 0...0.5, 0.01, pct, help: "Use Calibrate Size in a zone's rules to measure yours.")
        row("Min height ÷ width", f.minAspect, 0.1...3, 0.1, dec1, help: "Standing people are tall; pigeons are wide or square.")
        row("Max height ÷ width", f.maxAspect, 1...10, 0.1, dec1)
        SettingsSectionHeader("Bird overlap veto (Layer 5)")
        row("Overlap (IoU) at least", f.birdVetoIoU, 0.1...1, 0.05, dec2)
        row("Bird score at least", f.birdVetoScore, 0.25...1, 0.05, pct)
    }

    @ViewBuilder
    private func secondLookRows(_ f: Binding<FilterSettings>) -> some View {
        SettingsSectionHeader("Second look (Layer 6)")
        SettingsRow("Second look") {
            Toggle("Re-check on a full-resolution crop before triggering", isOn: f.secondLook)
        }
        row("Person score on re-check", f.secondLookScore, 0.3...0.95, 0.05, pct)
        row("Crop padding", f.secondLookPadding, 0...1, 0.05, pct)
        intRow("Crop at least", f.secondLookMinPixels, 64...1024, step: 16) { "\($0) px" }
    }

    @ViewBuilder
    private func stillRows(_ f: Binding<FilterSettings>) -> some View {
        SettingsSectionHeader("Learned false positives & stationary (Layer 7)")
        row("Match a “Not a person” box (IoU)", f.falsePositiveIoU, 0.1...1, 0.05, dec2)
        row("“Hasn’t moved” means less than", f.stationaryDistance, 0.005...0.2, 0.005, pct1)
        row("…for", f.falsePositiveStationarySeconds, 0...120, 1) { "\(Int($0)) s" }
        row("Stop re-triggering a still person after", f.stationaryRetriggerSeconds, 60...3600, 60) { "\(Int($0 / 60)) min" }
        SettingsRow("Learned boxes") {
            HStack(spacing: 6) {
                Text("\(model.camera.settings.falsePositives.count)").monospacedDigit()
                Button("Clear") { model.library.clearFalsePositives() }
                    .disabled(model.camera.settings.falsePositives.isEmpty)
                InfoButton("“Not a person” on a snapshot adds a box here; Settings → Snapshots lists them. Clear removes them at once.")
            }
        }
        SettingsSectionHeader("Cooldown (Layer 8)")
        row("Cooldown after a trigger", f.cooldownSeconds, 0...600, 5) { "\(Int($0)) s" }
        row("Re-arm once the zone is empty for", f.rearmAfterSeconds, 0...120, 1) { "\(Int($0)) s" }
    }

    @ViewBuilder
    private func regionRows(_ f: Binding<FilterSettings>) -> some View {
        SettingsSectionHeader("Region of interest")
        SettingsRow("Region") {
            Toggle("Look only around the zones (more pixels for far people)", isOn: f.roiCrop)
        }
        row("Margin", f.roiMargin, 0...1, 0.05, pct)
        intRow("Crop at least", f.roiMinPixels, 320...1920, step: 32) { "\($0) px" }
        SettingsSectionHeader("Night / IR profile")
        SettingsRow("Use the night profile") {
            Picker("", selection: f.night.mode) {
                ForEach(FilterSettings.NightMode.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
        row("Confirmed person at night", f.night.thresholdDelta, 0...0.3, 0.01) { "+\(Int(($0 * 100).rounded())) points" }
        row("Min person height at night", f.night.minHeight, 0...0.5, 0.01, pct)
        intRow("Extra frames in zone at night", f.night.extraPersistenceFrames, 0...10) { "+\($0)" }
        SettingsRow("Now") { Text(nightText).foregroundStyle(.secondary) }
    }

    private var nightText: String {
        let s = model.detection.stats
        let chroma = s.chromaRMS.map { String(format: "colour %.1f", $0) } ?? "no picture"
        return "\(s.isNight ? "night (grayscale picture)" : "day") · \(chroma) (IR below 1.5)"
    }

    // MARK: Rows

    private func row(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double,
                     _ format: @escaping (Double) -> String, help: String? = nil) -> some View {
        SettingsRow(title) {
            HStack(spacing: 6) {
                StepperValue(value, in: range, step: step, format: format)
                if let help { InfoButton(help) }
            }
        }
    }

    private func intRow(_ title: String, _ value: Binding<Int>, _ range: ClosedRange<Int>, step: Int = 1, width: CGFloat = 96,
                        help: String? = nil, _ format: @escaping (Int) -> String) -> some View {
        SettingsRow(title) {
            HStack(spacing: 6) {
                StepperValue(value, in: range, step: step, width: width, format: format)
                if let help { InfoButton(help) }
            }
        }
    }
}

private func round3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded())) %" }
private func pct1(_ v: Double) -> String { String(format: "%.1f %%", v * 100) }
private func dec1(_ v: Double) -> String { String(format: "%.1f", v) }
private func dec2(_ v: Double) -> String { String(format: "%.2f", v) }

