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
        Zone(name: name, points: [CGPoint(x: x, y: 0.1), CGPoint(x: x + 0.3, y: 0.1), CGPoint(x: x, y: 0.5)])
    }

    func settings(zone: Zone?) -> AppSettings {
        var s = AppSettings()
        s.zone = zone
        return s
    }

    @Test func detectionPageLeavesTheShapeOut() {
        var s = settings(zone: zone("Gate"))
        s.filters.minScore = 0.4
        s.detection.fps = 7
        let page = DetectionPage(s)
        #expect(page.zone?.points.isEmpty == true && page.zone?.name == "Gate")
        #expect(page.filters.minScore == 0.4 && page.fps == 7)
        #expect(DetectionPage(settings(zone: nil)).zone == nil)
    }

    @Test func savingKeepsTheShapeDrawnMeanwhile() {
        let gate = zone("Gate")
        var page = DetectionPage(settings(zone: gate))
        page.zone?.name = "Front Gate"
        page.zone?.minScore = 0.8
        var redrawn = gate
        redrawn.points = zone("x", x: 0.4).points // edited on the main window before Save
        let saved = page.mergedZone(into: redrawn)
        #expect(saved?.name == "Front Gate" && saved?.minScore == 0.8)
        #expect(saved?.points == redrawn.points)
    }

    @Test func theDetectionPageNeverWritesTheSound() {
        var gate = zone("Gate")
        gate.sound.volume = 0.3
        var page = DetectionPage(settings(zone: gate))
        #expect(page.zone?.sound == ZoneSound()) // not shown, not compared
        page.zone?.sound.volume = 0.9
        page.zone?.name = "Front"
        let saved = page.mergedZone(into: gate)
        #expect(saved?.sound == gate.sound && saved?.name == "Front")
    }

    @Test func alarmPageHoldsBothSoundsTheDefaultsAndTheHub() {
        var s = settings(zone: zone("Gate"))
        s.line = CrossingLine(name: "Path", start: CGPoint(x: 0.1, y: 0.5), end: CGPoint(x: 0.9, y: 0.5))
        s.line?.sound.mode = .loop
        s.sound.loopMaxSeconds = 300
        s.tapo.volume = 4
        let page = AlarmPage(s)
        #expect(page.zone?.name == "Gate" && page.zone?.kind == .zone && page.zone?.kindName == "zone")
        #expect(page.line?.sound.mode == .loop && page.line?.kindName == "line")
        #expect(page.loopMaxSeconds == 300 && page.hub.volume == 4)
    }

    @Test func alarmPageFollowsTriggersDrawnRenamedOrDeletedElsewhere() {
        let a = zone("A")
        var page = AlarmPage(settings(zone: a))
        page.zone?.sound.volume = 0.1
        // renamed on the Detection page: the name follows, the sound edit stays
        var renamed = a
        renamed.name = "A2"
        let r = page.reconciled(with: AlarmPage(settings(zone: renamed)))
        #expect(r.zone?.name == "A2" && r.zone?.sound.volume == 0.1)
        // deleted or replaced: the live one wins
        #expect(page.reconciled(with: AlarmPage(settings(zone: nil))).zone == nil)
        let c = zone("C")
        #expect(page.reconciled(with: AlarmPage(settings(zone: c))).zone?.id == c.id)
    }

    @Test func aZoneDeletedOrReplacedElsewhereFollowsTheLiveOne() {
        let a = zone("A")
        var page = DetectionPage(settings(zone: a))
        page.zone?.name = "A edited"
        // deleted on the page's watch: saving never brings it back
        #expect(page.mergedZone(into: nil) == nil)
        #expect(page.reconciled(with: DetectionPage(settings(zone: nil))).zone == nil)
        // replaced by a new drawing: the new one wins
        let c = zone("C")
        #expect(page.mergedZone(into: c) == c)
        #expect(page.reconciled(with: DetectionPage(settings(zone: c))).zone?.name == "C")
        // the same zone: the edits stay
        #expect(page.reconciled(with: DetectionPage(settings(zone: a))).zone?.name == "A edited")
    }

    @Test func draftWithReconcileKeepsEditsAndPicksUpANewZone() {
        var draft = SettingsDraft(DetectionPage(settings(zone: nil)))
        draft.value.filters.secondLookScore = 0.7
        let c = zone("C")
        draft.rebase(DetectionPage(settings(zone: c))) { $0.reconciled(with: $1) }
        #expect(draft.value.zone?.name == "C" && draft.value.filters.secondLookScore == 0.7 && draft.hasUnsavedChanges)
    }

    @Test func cameraPageShowsEmptyDetectURLWhenNone() {
        var s = AppSettings()
        s.rtsp.detectStreamURL = nil
        #expect(CameraPage(s).detectURL == "")
    }
}
