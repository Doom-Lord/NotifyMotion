// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// Settings → Alarm: tabs Zone | Line | General. The zone's and the line's sounds, the default output and
// limits. One draft and one Save for the whole page; Arm, Mute and Stop act at once.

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
                case .line: d.value.line != d.base.line
                case .general:
                    d.value.outputDeviceUID != d.base.outputDeviceUID || d.value.loopMaxSeconds != d.base.loopMaxSeconds
                        || d.value.oneAlarmAtATime != d.base.oneAlarmAtATime
                }
            }
            SettingsForm {
                switch model.alarmTab {
                case .zone:
                    if let zone = Binding($e.draft.value.zone) {
                        TriggerSoundRows(trigger: zone, color: Zone.color, page: e.draft.value)
                    } else {
                        MissingTriggerRow(what: "zone", tab: .zone)
                    }
                case .line:
                    if let line = Binding($e.draft.value.line) {
                        TriggerSoundRows(trigger: line, color: CrossingLine.color, page: e.draft.value)
                    } else {
                        MissingTriggerRow(what: "line", tab: .line)
                    }
                case .general:
                    GeneralAlarmRows(page: $e.draft.value)
                }
            }
        }
    }

    static let help = """
        Zone and Line: the sound each one plays when it triggers. \
        General: the speaker they use unless they pick their own, and the loop safety stop.

        Everything on these tabs takes effect when you press Save; the speaker button plays a sound as \
        set here, before you save. Arm, Disarm, Mute and Stop act at once.
        """
}

/// The zone's or the line's sound (its name and shape are on the Detection page).
private struct TriggerSoundRows: View {
    @Binding var trigger: TriggerSound
    let color: ZoneColor
    /// The page's draft: its General tab's output and loop limit, before Save.
    let page: AlarmPage

    var body: some View {
        SettingsRow(trigger.kind == .zone ? "Zone" : "Line") {
            HStack(spacing: 6) {
                Image(systemName: trigger.kind == .zone ? "circle.fill" : "line.diagonal").foregroundStyle(Color(color))
                Text(trigger.name)
            }
        }
        ZoneSoundRows(zone: $trigger, globalOutputUID: page.outputDeviceUID, loopMaxSeconds: page.loopMaxSeconds)
    }
}

/// No zone / line yet: where to draw it.
private struct MissingTriggerRow: View {
    @Environment(AppModel.self) private var model
    let what: String
    let tab: DetectionTab

    var body: some View {
        SettingsRow(what == "zone" ? "Zone" : "Line") {
            VStack(alignment: .leading, spacing: 6) {
                SettingsNote("No \(what) yet. Draw one on the Detection page, then pick its sound here.")
                Button("Go to Detection") {
                    model.detectionTab = tab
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
                if let f = sound.fallback(for: page.outputDeviceUID) { FallbackWarning(fallback: f) }
            }
        }
        SettingsRow("Loop safety stop") {
            HStack(spacing: 6) {
                StepperValue($page.loopMaxSeconds, in: SoundSettings.loopMaxRange, step: 30) { LoopLimit.text($0) }
                InfoButton("“Loop until Stop” sounds stop by themselves after this long.")
            }
        }
        SettingsRow("Zone and line") {
            HStack(spacing: 6) {
                Toggle("One alarm at a time", isOn: $page.oneAlarmAtATime)
                InfoButton("When on, the zone doesn't play while the line's sound is still playing, and the other way round. When off, both play (mixed). A trigger whose own sound is still playing never starts a second copy.")
            }
        }
    }

    private var systemDefaultLabel: String {
        "System default" + (sound.systemDefault.map { " (\($0.name))" } ?? "")
    }
}
