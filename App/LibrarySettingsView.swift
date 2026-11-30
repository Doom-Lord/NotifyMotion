// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Settings → Snapshots: retention (PRD §6, Q8) and the learned "Not a person" boxes (Layer 7).
struct LibrarySettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let lib = model.library
        let editor = model.settingsSession.snapshots
        @Bindable var e = editor
        let s = e.draft.value
        SettingsPage(editor: editor, help: Self.help) {
            SettingsForm {
                SnapshotsSummaryRow()
                SettingsSectionHeader("Retention")
                SettingsRow("Keep") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Toggle("the last", isOn: $e.draft.value.keepDaysEnabled)
                                .disabled(s.keepDaysEnabled && !s.maxCountEnabled)
                            StepperValue($e.draft.value.keepDays, in: LibrarySettings.daysRange) { "\($0) days" }
                                .disabled(!s.keepDaysEnabled)
                        }
                        HStack(spacing: 6) {
                            Toggle("at most", isOn: $e.draft.value.maxCountEnabled)
                                .disabled(s.maxCountEnabled && !s.keepDaysEnabled)
                            StepperValue($e.draft.value.maxCount, in: LibrarySettings.countRange,
                                         step: s.maxCount >= 1000 ? 500 : 100, width: 130) { "\($0) snapshots" }
                                .disabled(!s.maxCountEnabled)
                            InfoButton("A snapshot (full frame + crop) is saved each time a zone plays its sound. The oldest are deleted automatically at launch, every hour and after new ones, whichever limit is reached first. At least one limit stays on.")
                        }
                    }
                }
                SettingsSectionHeader("“Not a person” boxes (Layer 7)")
                let fps = model.camera.settings.falsePositives.sorted { $0.added > $1.added }
                if fps.isEmpty {
                    SettingsRow("Boxes") {
                        SettingsNote("None yet. Press “Not a Person” on a snapshot of a statue, plant or perch that set off an alarm.")
                    }
                }
                ForEach(Array(fps.enumerated()), id: \.element.id) { i, fp in
                    SettingsRow(i == 0 ? "Boxes" : "") { FalsePositiveRow(fp: fp) }
                }
                if !fps.isEmpty {
                    SettingsRow("") {
                        HStack(spacing: 6) {
                            Button("Clear All", role: .destructive) { lib.clearFalsePositives() }
                            InfoButton("A person box at one of these spots that hasn’t moved is ignored. People walking through still count. Boxes only apply to the source they were learned on (IP camera or webcam). Matching rules are in Advanced.")
                        }
                    }
                }
            }
        }
    }

    static let help = """
        NotifyMotion keeps a still snapshot of every detection that played a sound (never video). Retention \
        limits take effect when you press Save.

        Removing a “Not a person” box takes effect at once.
        """
}

private struct FalsePositiveRow: View {
    @Environment(AppModel.self) private var model
    let fp: LearnedFalsePositive

    var body: some View {
        let lib = model.library
        let snap = lib.snapshot(fp.snapshotID)
        HStack(spacing: 10) {
            Group {
                if let snap { FileImage(url: lib.cropURL(snap), maxPixels: 160) } else {
                    Image(systemName: "photo").foregroundStyle(.tertiary).frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 2) {
                Text(fp.zoneName ?? "Box").font(.callout)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 300, alignment: .leading)
            Button("Remove") { lib.removeFalsePositive(fp) }
        }
    }

    private var detail: String {
        let size = String(format: "%.0f × %.0f %% of the frame at %.0f, %.0f %%", fp.rect.width * 100, fp.rect.height * 100, fp.rect.minX * 100, fp.rect.minY * 100)
        let when = (fp.snapshotDate ?? fp.added).formatted(date: .abbreviated, time: .shortened)
        let where_ = fp.source == .webcam ? " · webcam" : ""
        return "\(when)\(where_) · \(size)\(fp.snapshotID != nil && model.library.snapshot(fp.snapshotID) == nil ? " · snapshot deleted" : "")"
    }
}
