// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Settings → Snapshots: retention (PRD §6, Q8) and the learned "Not a person" boxes (Layer 7).
struct LibrarySettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let lib = model.library
        let s = lib.settings
        Form {
            SnapshotsSummarySection()
            Section {
                Toggle(isOn: Binding(get: { s.keepDaysEnabled }, set: { v in lib.updateSettings { $0.keepDaysEnabled = v } })) {
                    Stepper(value: Binding(get: { s.keepDays }, set: { v in lib.updateSettings { $0.keepDays = v } }),
                            in: LibrarySettings.daysRange) {
                        Text("Keep the last \(s.keepDays) days")
                    }
                }
                .disabled(s.keepDaysEnabled && !s.maxCountEnabled)
                Toggle(isOn: Binding(get: { s.maxCountEnabled }, set: { v in lib.updateSettings { $0.maxCountEnabled = v } })) {
                    Stepper(value: Binding(get: { s.maxCount }, set: { v in lib.updateSettings { $0.maxCount = v } }),
                            in: LibrarySettings.countRange, step: s.maxCount >= 1000 ? 500 : 100) {
                        Text("Keep at most \(s.maxCount) snapshots")
                    }
                }
                .disabled(s.maxCountEnabled && !s.keepDaysEnabled)
                LabeledContent("Library") {
                    HStack {
                        Text("\(lib.snapshots.count) snapshots, \(LibraryController.megabytes(lib.totalBytes))")
                        Button("Show in Finder") { lib.revealInFinder([]) }
                    }
                }
            } header: {
                Text("Retention")
            } footer: {
                Text("A snapshot (full frame + crop) is saved each time a zone plays its sound. The oldest are deleted automatically at launch, every hour and after new ones, whichever limit is reached first. At least one limit stays on.")
                    .foregroundStyle(.secondary)
            }
            Section {
                let fps = model.camera.settings.falsePositives.sorted { $0.added > $1.added }
                if fps.isEmpty {
                    Text("None yet. Press “Not a Person” on a snapshot of a statue, plant or perch that set off an alarm.")
                        .foregroundStyle(.secondary)
                }
                ForEach(fps) { fp in
                    FalsePositiveRow(fp: fp)
                }
                if !fps.isEmpty {
                    HStack {
                        Spacer()
                        Button("Clear All", role: .destructive) { lib.clearFalsePositives() }
                    }
                }
            } header: {
                Text("“Not a person” boxes (Layer 7)")
            } footer: {
                Text("A person box at one of these spots that hasn’t moved is ignored. People walking through still count. Boxes only apply to the source they were learned on (IP camera or webcam). Matching rules are in Advanced.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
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
            Spacer()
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
