// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The Sensitivity preset (Settings → Detection). A preset rewrites the knobs in Settings → Advanced.
struct SensitivitySection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let d = model.detection
        let f = d.filters
        Section("Sensitivity") {
            Picker("Detection", selection: Binding<FilterSettings.Sensitivity?>(
                get: { f.sensitivity },
                set: { p in if let p { d.updateFilters { $0 = $0.applying(p) } } })) {
                ForEach(FilterSettings.Sensitivity.allCases) { Text($0.label).tag(Optional($0)) }
                if f.sensitivity == nil { Text("Custom").tag(FilterSettings.Sensitivity?.none) }
            }
            .pickerStyle(.segmented)
            Text(f.sensitivity?.summary ?? "Changed by hand in Advanced. Pick a preset to reset those knobs (zones, masks, cooldown and learned boxes stay).")
                .foregroundStyle(.secondary)
        }
    }
}

/// Settings → Advanced: every pigeon-defence knob from DETECTION_AND_PIGEONS.md. Zones can
/// override a few of them (zone → Rules).
struct FilterSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let d = model.detection
        let f = d.filters
        Form {
            Section {
                LabeledContent("Sensitivity preset", value: f.sensitivity?.label ?? "Custom")
            } footer: {
                Text("A sound only plays when every layer below agrees; the debug overlay (Settings → Detection) shows which layer rejected each grey box. Changing anything here makes the preset Custom.")
                    .foregroundStyle(.secondary)
            }
            allSettings(d, f)
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func allSettings(_ d: DetectionController, _ f: FilterSettings) -> some View {
        Section("Confidence (Layer 3)") {
            row("Per-frame minimum score", f.minScore, \.minScore, 0.25...0.95, 0.05, pct,
                help: "Person boxes below this are dropped before tracking.")
            row("Confirmed person (median)", f.threshold, \.threshold, 0.3...0.95, 0.05, pct,
                help: "A track counts once the median of its last scores reaches this.")
            intRow("Median over last", f.scoreWindow, \.scoreWindow, 1...15, { "\($0) detections" })
        }
        Section("Persistence (Layer 4)") {
            intRow("Frames in zone", f.persistenceFrames, \.persistenceFrames, 1...30, { "\($0) consecutive" },
                   help: "1 = the first frame in the zone (with the second look on, that is the fastest). At 5 detect fps each extra frame adds 0.2 s.")
            row("Min time in zone", f.minDwellSeconds, \.minDwellSeconds, 0...120, 1, { "\(Int($0)) s" })
            row("Tracker match (IoU)", f.trackIoU, \.trackIoU, 0.1...0.9, 0.05, dec2)
            row("Forget a track after", f.trackMaxAgeSeconds, \.trackMaxAgeSeconds, 0.5...10, 0.5, { String(format: "%.1f s", $0) })
        }
        Section("Size & shape (Layer 2)") {
            row("Min box area", f.minArea, \.minArea, 0...0.05, 0.001, pct1)
            row("Max box area", f.maxArea, \.maxArea, 0.1...1, 0.05, pct)
            row("Min person height", f.minHeight, \.minHeight, 0...0.5, 0.01, pct,
                help: "Use Calibrate size in a zone's rules to measure yours.")
            row("Min height ÷ width", f.minAspect, \.minAspect, 0.1...3, 0.1, dec1,
                help: "Standing people are tall; pigeons are wide or square.")
            row("Max height ÷ width", f.maxAspect, \.maxAspect, 1...10, 0.1, dec1)
        }
        Section("Bird overlap veto (Layer 5)") {
            row("Overlap (IoU) at least", f.birdVetoIoU, \.birdVetoIoU, 0.1...1, 0.05, dec2)
            row("Bird score at least", f.birdVetoScore, \.birdVetoScore, 0.25...1, 0.05, pct)
        }
        Section("Second look (Layer 6)") {
            Toggle("Re-check on a full-resolution crop before triggering", isOn: bool(\.secondLook))
            row("Person score on re-check", f.secondLookScore, \.secondLookScore, 0.3...0.95, 0.05, pct)
            row("Crop padding", f.secondLookPadding, \.secondLookPadding, 0...1, 0.05, pct)
            intRow("Crop at least", f.secondLookMinPixels, \.secondLookMinPixels, 64...1024, { "\($0) px" }, step: 16)
        }
        Section("Learned false positives & stationary (Layer 7)") {
            row("Match a “Not a person” box (IoU)", f.falsePositiveIoU, \.falsePositiveIoU, 0.1...1, 0.05, dec2)
            row("“Hasn’t moved” means less than", f.stationaryDistance, \.stationaryDistance, 0.005...0.2, 0.005, pct1)
            row("…for", f.falsePositiveStationarySeconds, \.falsePositiveStationarySeconds, 0...120, 1, { "\(Int($0)) s" })
            row("Stop re-triggering a still person after", f.stationaryRetriggerSeconds, \.stationaryRetriggerSeconds, 60...3600, 60,
                { "\(Int($0 / 60)) min" })
            LabeledContent("Learned boxes") {
                HStack {
                    Text("\(model.camera.settings.falsePositives.count)").monospacedDigit()
                    Button("Clear") { model.library.clearFalsePositives() }
                        .disabled(model.camera.settings.falsePositives.isEmpty)
                }
            }
            .help("“Not a person” on a snapshot adds a box here; Settings → Snapshots lists them.")
        }
        Section("Cooldown (Layer 8)") {
            row("Cooldown after a trigger", f.cooldownSeconds, \.cooldownSeconds, 0...600, 5, { "\(Int($0)) s" })
            row("Re-arm once the zone is empty for", f.rearmAfterSeconds, \.rearmAfterSeconds, 0...120, 1, { "\(Int($0)) s" })
        }
        Section("Region of interest") {
            Toggle("Look only around the zones (more pixels for far people)", isOn: bool(\.roiCrop))
            row("Margin", f.roiMargin, \.roiMargin, 0...1, 0.05, pct)
            intRow("Crop at least", f.roiMinPixels, \.roiMinPixels, 320...1920, { "\($0) px" }, step: 32)
        }
        Section("Night / IR profile") {
            Picker("Use the night profile", selection: Binding(get: { f.night.mode }, set: { m in d.updateFilters { $0.night.mode = m } })) {
                ForEach(FilterSettings.NightMode.allCases) { Text($0.label).tag($0) }
            }
            Stepper(value: Binding(get: { f.night.thresholdDelta }, set: { v in d.updateFilters { $0.night.thresholdDelta = round3(v) } }),
                    in: 0...0.3, step: 0.01) {
                LabeledContent("Confirmed person at night", value: "+\(Int((f.night.thresholdDelta * 100).rounded())) points")
            }
            Stepper(value: Binding(get: { f.night.minHeight }, set: { v in d.updateFilters { $0.night.minHeight = round3(v) } }),
                    in: 0...0.5, step: 0.01) {
                LabeledContent("Min person height at night", value: pct(f.night.minHeight))
            }
            Stepper(value: Binding(get: { f.night.extraPersistenceFrames }, set: { v in d.updateFilters { $0.night.extraPersistenceFrames = v } }),
                    in: 0...10) {
                LabeledContent("Extra frames in zone at night", value: "+\(f.night.extraPersistenceFrames)")
            }
            LabeledContent("Now") {
                Text(nightText).foregroundStyle(.secondary)
            }
        }
        Section {
            HStack {
                Spacer()
                Button("Restore Defaults") { d.updateFilters { $0 = FilterSettings() } }
                    .disabled(f == FilterSettings())
            }
        }
    }

    private var nightText: String {
        let s = model.detection.stats
        let chroma = s.chromaRMS.map { String(format: "colour %.1f", $0) } ?? "no picture"
        return "\(s.isNight ? "night (grayscale picture)" : "day") · \(chroma) (IR below 1.5)"
    }

    // MARK: Rows

    private func row(_ title: String, _ value: Double, _ key: WritableKeyPath<FilterSettings, Double>, _ range: ClosedRange<Double>,
                     _ step: Double, _ format: @escaping (Double) -> String, help: String? = nil) -> some View {
        let d = model.detection
        return Stepper(value: Binding(get: { value }, set: { v in d.updateFilters { $0[keyPath: key] = round3(v) } }), in: range, step: step) {
            LabeledContent(title, value: format(value))
        }
        .help(help ?? "")
    }

    private func intRow(_ title: String, _ value: Int, _ key: WritableKeyPath<FilterSettings, Int>, _ range: ClosedRange<Int>,
                        _ format: @escaping (Int) -> String, step: Int = 1, help: String? = nil) -> some View {
        let d = model.detection
        return Stepper(value: Binding(get: { value }, set: { v in d.updateFilters { $0[keyPath: key] = v } }), in: range, step: step) {
            LabeledContent(title, value: format(value))
        }
        .help(help ?? "")
    }

    private func bool(_ key: WritableKeyPath<FilterSettings, Bool>) -> Binding<Bool> {
        let d = model.detection
        return Binding(get: { d.filters[keyPath: key] }, set: { v in d.updateFilters { $0[keyPath: key] = v } })
    }
}

private func round3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded())) %" }
private func pct1(_ v: Double) -> String { String(format: "%.1f %%", v * 100) }
private func dec1(_ v: Double) -> String { String(format: "%.1f", v) }
private func dec2(_ v: Double) -> String { String(format: "%.2f", v) }

/// Facts about the bundled model (was the whole Advanced tab in Phase 2).
struct ModelInfoSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section("Detection model") {
            switch model.modelStatus {
            case .loaded(let info):
                LabeledContent("Model", value: info.name)
                LabeledContent("Input", value: "\(info.inputName) \(info.inputWidth)×\(info.inputHeight)")
                LabeledContent("Output", value: "\(info.outputName) \(info.outputShape.map(String.init).joined(separator: "×"))")
                LabeledContent("Compute units", value: info.computeUnits)
                LabeledContent("Devices", value: info.availableDevices.joined(separator: ", "))
                LabeledContent("Labels", value: "\(info.labelCount)")
            case .failed(let message):
                Text(message).foregroundStyle(.red)
            default:
                Text("Loading…").foregroundStyle(.secondary)
            }
        }
    }
}
