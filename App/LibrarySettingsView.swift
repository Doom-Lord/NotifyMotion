// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Settings → Snapshots: retention (PRD §6, Q8).
struct LibrarySettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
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
                            InfoButton("A snapshot (full frame + crop) is saved each time the zone or the line plays its sound. The oldest are deleted automatically at launch, every hour and after new ones, whichever limit is reached first. At least one limit stays on.")
                        }
                    }
                }
            }
        }
    }

    static let help = """
        NotifyMotion keeps a still snapshot of every detection that played a sound (never video). Retention \
        limits take effect when you press Save.
        """
}
