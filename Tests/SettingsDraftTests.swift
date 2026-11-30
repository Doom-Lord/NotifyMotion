// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import NotifyMotion

@Suite("Settings draft (Save button)")
struct SettingsDraftTests {
    struct Page: Equatable, Sendable {
        var fps = 5
        var overlay = false
    }

    @Test func startsClean() {
        let d = SettingsDraft(Page())
        #expect(!d.hasUnsavedChanges)
        #expect(d.value == d.base)
    }

    @Test func editingMarksUnsavedAndRevertGoesBack() {
        var d = SettingsDraft(Page())
        d.value.fps = 8
        #expect(d.hasUnsavedChanges)
        #expect(d.base.fps == 5) // nothing takes effect before Save
        d.revert()
        #expect(!d.hasUnsavedChanges && d.value.fps == 5)
    }

    @Test func editingBackToTheSavedValueIsClean() {
        var d = SettingsDraft(Page())
        d.value.fps = 8
        d.value.fps = 5
        #expect(!d.hasUnsavedChanges)
    }

    @Test func saveShowsWhatTookEffect() {
        var d = SettingsDraft(Page())
        d.value.fps = 99
        d.markSaved(Page(fps: 30)) // clamped when applied
        #expect(!d.hasUnsavedChanges && d.value.fps == 30 && d.base.fps == 30)
    }

    @Test func outsideChangeIsFollowedWhenNothingIsUnsaved() {
        var d = SettingsDraft(Page())
        d.rebase(Page(fps: 10))
        #expect(d.value.fps == 10 && !d.hasUnsavedChanges)
    }

    @Test func outsideChangeKeepsUnsavedEdits() {
        var d = SettingsDraft(Page())
        d.value.overlay = true
        d.rebase(Page(fps: 10))
        #expect(d.value == Page(fps: 5, overlay: true)) // the edits stay
        #expect(d.base.fps == 10 && d.hasUnsavedChanges)
        d.revert()
        #expect(d.value == Page(fps: 10)) // Revert goes to what is now in effect
    }

    @Test func outsideChangeMatchingTheEditsClearsTheUnsavedMark() {
        var d = SettingsDraft(Page())
        d.value.overlay = true
        d.rebase(Page(overlay: true))
        #expect(!d.hasUnsavedChanges)
    }
}

@Suite("Settings pages (what Save writes)")
struct SettingsPagesTests {
    func zone(_ name: String, x: CGFloat = 0.1) -> Zone {
        Zone(name: name, color: .orange, points: [CGPoint(x: x, y: 0.1), CGPoint(x: x + 0.3, y: 0.1), CGPoint(x: x, y: 0.5)])
    }

    func settings(zones: [Zone], masks: [IgnoreMask] = []) -> AppSettings {
        var s = AppSettings()
        s.source = .rtsp
        s.zones = zones
        s.masks = masks
        return s
    }

    @Test func zonesPageLeavesShapesOut() {
        let page = ZonesPage(settings(zones: [zone("Gate")]))
        #expect(page.zones.count == 1 && page.zones[0].points.isEmpty && page.zones[0].name == "Gate")
    }

    @Test func savingZonesKeepsTheShapeDrawnMeanwhile() {
        let gate = zone("Gate")
        var page = ZonesPage(settings(zones: [gate]))
        page.zones[0].name = "Front Gate"
        page.zones[0].threshold = 0.8
        var redrawn = gate
        redrawn.points = zone("x", x: 0.4).points // edited on the main window before Save
        let saved = page.merged(into: [redrawn])
        #expect(saved[0].name == "Front Gate" && saved[0].threshold == 0.8)
        #expect(saved[0].points == redrawn.points)
    }

    @Test func savingZonesCanLeaveTheSoundToTheSoundController() {
        let gate = zone("Gate")
        var page = ZonesPage(settings(zones: [gate]))
        page.zones[0].sound.volume = 0.2
        #expect(page.merged(into: [gate], keepSound: true)[0].sound == gate.sound)
        #expect(page.merged(into: [gate])[0].sound.volume == 0.2)
    }

    @Test func zonesDeletedOrAddedElsewhereFollowTheLiveList() {
        let a = zone("A"), b = zone("B")
        var page = ZonesPage(settings(zones: [a, b]))
        page.zones[0].name = "A edited"
        let c = zone("C")
        let live = ZonesPage(settings(zones: [a, c])) // B deleted, C drawn
        let r = page.reconciled(with: live)
        #expect(r.zones.map(\.name) == ["A edited", "C"])
        // and saving never brings a deleted zone back
        #expect(page.merged(into: [a, c].map { $0 }).map(\.name) == ["A edited", "C"])
    }

    @Test func draftWithReconcileKeepsEditsAndPicksUpNewZones() {
        let a = zone("A")
        var draft = SettingsDraft(ZonesPage(settings(zones: [a])))
        draft.value.zones[0].enabled = false
        let c = zone("C")
        draft.rebase(ZonesPage(settings(zones: [a, c]))) { $0.reconciled(with: $1) }
        #expect(draft.value.zones.map(\.name) == ["A", "C"])
        #expect(draft.value.zones[0].enabled == false && draft.hasUnsavedChanges)
    }

    @Test func masksPageKeepsShapesOnSave() {
        let m = IgnoreMask(name: "Ledge", points: zone("x").points)
        var page = MasksPage(settings(zones: [], masks: [m]))
        #expect(page.masks[0].points.isEmpty)
        page.masks[0].enabled = false
        let saved = page.merged(into: [m])
        #expect(saved[0].enabled == false && saved[0].points == m.points)
    }

    @Test func detectionPageReadsThePreset() {
        var s = AppSettings()
        s.filters = FilterSettings().applying(.strict)
        #expect(DetectionPage(s).sensitivity == .strict)
        s.filters.minScore = 0.42
        #expect(DetectionPage(s).sensitivity == nil) // Custom
    }

    @Test func cameraPageShowsEmptyDetectURLWhenAutomatic() {
        var s = AppSettings()
        s.rtsp.detectStreamURL = nil
        #expect(CameraPage(s).detectURL == "")
    }
}
