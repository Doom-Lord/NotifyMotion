// SPDX-License-Identifier: GPL-3.0-or-later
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
