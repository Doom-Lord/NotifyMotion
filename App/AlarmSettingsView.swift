// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// Settings → Alarm: tabs Zone | General. The zone's sound, the default output and limits. One draft and one Save for the whole page; Arm, Mute and Stop act at once.

struct AlarmSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let editor = model.settingsSession.alarm
        @Bindable var e = editor
        let d = e.draft
        SettingsPage(editor: editor, help: Self.help) {
            SettingsTabs(selection: $model.alarmTab, title: \.title) { tab in
                switch tab {
                case .zone: d.value.zone != d.base.zone
                case .general:
                    d.value.outputDeviceUID != d.base.outputDeviceUID || d.value.loopMaxSeconds != d.base.loopMaxSeconds
                }
            }
            SettingsForm {
                switch model.alarmTab {
                case .zone:
                    if let zone = Binding($e.draft.value.zone) {
                        TriggerSoundRows(trigger: zone)
                    } else {
                        MissingTriggerRow()
                    }
                case .general:
                    GeneralAlarmRows(page: $e.draft.value)
                }
            }
        }
    }

    static let help = """
        Zone: the sound it plays when it triggers. \
        General: the speaker it uses unless it picks its own, and the loop safety stop.

        Everything on these tabs takes effect when you press Save; the speaker button plays a sound as \
        set here, before you save. Arm, Disarm, Mute and Stop act at once.
        """
}

/// The zone's sound (its name and shape are on the Detection page).
private struct TriggerSoundRows: View {
    @Binding var trigger: TriggerSound

    var body: some View {
        SettingsRow("Zone") {
            HStack(spacing: 6) {
                Image(systemName: "circle.fill").foregroundStyle(Color(Zone.color))
                Text(trigger.name)
            }
        }
        ZoneSoundRows(zone: $trigger)
    }
}

/// No zone yet: where to draw it.
private struct MissingTriggerRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingsRow("Zone") {
            VStack(alignment: .leading, spacing: 6) {
                SettingsNote("No zone yet. Draw one on the Detection page, then pick its sound here.")
                Button("Go to Detection") {
                    model.detectionTab = .zone
                    model.goToSettings(.detection)
                }
            }
        }
    }
}

/// Arm / Mute / Stop, the default output and limits.
private struct GeneralAlarmRows: View {
    @Environment(SoundController.self) private var sound
    @Binding var page: AlarmPage

    var body: some View {
        AlarmRows()
        SettingsSectionHeader("Playback")
        SettingsRow("Output device") {
            VStack(alignment: .leading, spacing: 4) {
                DevicePicker(title: "", selection: page.outputDeviceUID, defaultLabel: systemDefaultLabel) {
                    page.outputDeviceUID = $0
                }
                .labelsHidden()
                .fixedSize()
                if let f = sound.globalFallback { FallbackWarning(fallback: f) }
            }
        }
        SettingsRow("Loop safety stop") {
            HStack(spacing: 6) {
                StepperValue($page.loopMaxSeconds, in: SoundSettings.loopMaxRange, step: 30) { LoopLimit.text($0) }
                InfoButton("“Loop until Stop” sounds stop by themselves after this long.")
            }
        }
    }

    private var systemDefaultLabel: String {
        "System default" + (sound.systemDefault.map { " (\($0.name))" } ?? "")
    }
}
