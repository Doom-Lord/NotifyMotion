// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// First-run guide (Phase 6): 1. camera source → 2. draw a zone → 3. pick sounds and arm.
/// Not modal: it is the first Settings page while setup is unfinished (opened at launch) and drives
/// the real controls, ticking each step off as it becomes true. Skip or Done hides it for good;
/// Settings → General brings it back.
struct OnboardingSteps: Equatable {
    var cameraLive: Bool
    var zoneCount: Int
    var armed: Bool

    enum Step: Int, CaseIterable { case camera = 1, zones, sounds }

    func isDone(_ s: Step) -> Bool {
        switch s {
        case .camera: cameraLive
        case .zones: zoneCount > 0
        case .sounds: armed && zoneCount > 0
        }
    }

    /// The first step that isn't done (the one whose buttons are shown); nil = all done.
    var current: Step? { Step.allCases.first { !isDone($0) } }
    var allDone: Bool { current == nil }
}

/// Settings → Getting Started.
struct GettingStartedView: View {
    var body: some View {
        SettingsPage(help: "The guide ticks each step off as it becomes true. Skip Guide hides it; Settings → General brings it back.") {
            GettingStartedSection()
                .frame(maxWidth: 560, alignment: .leading)
        }
    }
}

struct GettingStartedSection: View {
    @Environment(AppModel.self) private var model
    @Environment(ZoneEditorModel.self) private var editor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let camera = model.camera
        let steps = OnboardingSteps(cameraLive: camera.state.isLive, zoneCount: model.detection.zones.count,
                                    armed: model.sound.armed)
        VStack(alignment: .leading, spacing: 16) {
            Label("Getting started", systemImage: "sparkles").font(.headline)
            step(.camera, steps, title: "Choose your camera",
                 detail: "An IP camera on your network (RTSP), a camera SecuritySpy already has, or a USB webcam to try things out.") {
                HStack {
                    Button("IP Camera…") {
                        camera.useIPCamera()
                        if camera.showLogin { openWindow(id: WindowID.main) }   // the login sheet is on the main window
                    }
                    Button("SecuritySpy…") {
                        camera.useSecuritySpy()
                        openWindow(id: WindowID.main)
                    }
                    Button("Webcam") { camera.useWebcam() }
                }
            }
            step(.zones, steps, title: "Draw a zone",
                 detail: "On the Zones page, click points on the ground where people walk, then click the first point (or press Return). A person counts when their feet are inside. Up to two zones.") {
                Button("Draw Zone…") {
                    model.settingsPane = .zones
                    editor.begin(.zone(nil))
                }
                .disabled(editor.isEditing)
            }
            step(.sounds, steps, title: "Pick a sound and arm",
                 detail: "Each zone plays its own sound. Try it, then arm NotifyMotion. More options (volume, repeat, speaker) are in each zone's Sound row.") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.detection.zones) { zone in
                        ZoneQuickSound(zone: zone)
                    }
                    Button("Arm") { model.sound.setArmed(true) }
                }
            }
            HStack {
                Button("Skip Guide") { finish(skipped: true) }
                    .buttonStyle(.link)
                Spacer()
                Button("Done") { finish(skipped: false) }
                    .disabled(!steps.allDone)
                    .keyboardShortcut(steps.allDone ? .defaultAction : nil)
            }
        }
    }

    @ViewBuilder
    private func step(_ s: OnboardingSteps.Step, _ steps: OnboardingSteps, title: String, detail: String,
                      @ViewBuilder actions: () -> some View) -> some View {
        let done = steps.isDone(s)
        let current = steps.current == s
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(s.rawValue).circle")
                .font(.title3)
                .foregroundStyle(done ? Color.green : current ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(current ? .semibold : .regular))
                    .foregroundStyle(done || current ? .primary : .secondary)
                if current {
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    actions()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(s.rawValue): \(title)\(done ? ", done" : "")")
    }

    private func finish(skipped: Bool) {
        model.camera.updateSettings { $0.onboardingCompleted = true }
        Log.app.notice("getting started guide \(skipped ? "skipped" : "done", privacy: .public)")
    }
}

/// Step 3: the zone's sound (built-in and spoken alerts) + Test.
private struct ZoneQuickSound: View {
    @Environment(SoundController.self) private var sound
    let zone: Zone

    var body: some View {
        HStack {
            Circle().fill(Color(zone.color)).frame(width: 10, height: 10)
            Text(zone.name).lineLimit(1).layoutPriority(1)
            Spacer()
            Picker("Sound", selection: Binding(get: { zone.sound.soundID },
                                               set: { id in sound.updateSound(zone.id) { $0.soundID = id } })) {
                ForEach(sound.entries) { Text($0.name).tag($0.id) }
            }
            .labelsHidden()
            .fixedSize()
            Button("Test") { sound.test(zone.id) }
        }
    }
}
