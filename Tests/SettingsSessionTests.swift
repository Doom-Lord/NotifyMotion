// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation
import Testing
@testable import NotifyMotion

/// A page editor over a plain value: `commit` records calls and may fail or change the live value.
@MainActor @Suite("Settings page editor (SliceEditor)")
struct SliceEditorTests {
    struct Page: Equatable, Sendable {
        var a = 1
        var b = 1
    }

    @MainActor final class Live {
        var value = Page()
        var commits = 0
        /// Returned by `commit` (nil = saved).
        var error: String?
        /// Applied to the live value on commit instead of the edits (e.g. a clamp or a partial apply).
        var apply: ((Page) -> Page)?
    }

    func editor(_ live: Live, reconcile: ((Page, Page) -> Page)? = nil) -> SliceEditor<Page> {
        SliceEditor(read: { live.value }, reconcile: reconcile) { new, _ in
            live.commits += 1
            live.value = live.apply?(new) ?? new
            return live.error
        }
    }

    @Test func saveWithoutEditsDoesNothing() {
        let live = Live()
        let e = editor(live)
        e.save()
        #expect(live.commits == 0 && e.saveError == nil)
    }

    @Test func saveShowsWhatTookEffect() {
        let live = Live()
        live.apply = { var p = $0; p.a = min(p.a, 10); return p } // clamped when applied
        let e = editor(live)
        e.draft.value.a = 99
        #expect(e.hasUnsavedChanges)
        e.save()
        #expect(live.commits == 1 && e.saveError == nil)
        #expect(!e.hasUnsavedChanges && e.draft.value.a == 10)
    }

    @Test func failedSaveKeepsTheEditsAndRebasesWithReconcile() {
        let live = Live()
        live.error = "nope"
        live.apply = { var p = live.value; p.b = 7; _ = $0; return p } // only part of it took effect
        let e = editor(live) { edits, now in var p = edits; p.b = now.b; return p }
        e.draft.value.a = 5
        e.save()
        #expect(e.saveError == "nope")
        #expect(e.draft.base == Page(a: 1, b: 7))
        #expect(e.draft.value == Page(a: 5, b: 7)) // edit kept, the live change picked up
        #expect(e.hasUnsavedChanges)
    }

    @Test func revertDropsEditsAndTheError() {
        let live = Live()
        live.error = "nope"
        live.apply = { _ in live.value }
        let e = editor(live)
        e.draft.value.a = 5
        e.save()
        #expect(e.saveError != nil)
        e.revert()
        #expect(e.saveError == nil && !e.hasUnsavedChanges && e.draft.value == Page())
    }

    @Test func refreshFollowsLiveOnlyWithoutEdits() {
        let live = Live()
        let e = editor(live)
        live.value.b = 3
        e.refresh()
        #expect(e.draft.value.b == 3 && !e.hasUnsavedChanges)

        e.draft.value.a = 5
        live.value.b = 4
        e.refresh()
        #expect(e.draft.value == Page(a: 5, b: 3)) // no reconcile: the edits stay as they were
        #expect(e.draft.base.b == 4 && e.hasUnsavedChanges)
    }
}

/// The Settings window's editors wired to real controllers on a temp settings file. The "Save changes?"
/// alert and the login item's Save are not exercised.
@MainActor @Suite("Settings session")
struct SettingsSessionTests {
    struct Setup {
        let session: SettingsSession
        let camera: CameraController
        let detection: DetectionController
    }

    @MainActor final class Flag { var on = false }

    func setup() throws -> Setup {
        let dir = tempDir("session")
        let camera = CameraController(store: SettingsStore(fileURL: dir.appending(path: "settings.json")))
        let detection = DetectionController(camera: camera, runner: ModelRunner())
        let sound = SoundController(camera: camera, sendPlay: { _ in })
        let library = LibraryController(camera: camera, soundName: { $0 },
                                        store: try SnapshotStore(root: dir.appending(path: "Snapshots")))
        let session = SettingsSession(loginItem: LoginItemController(), camera: camera, detection: detection,
                                      sound: sound, library: library)
        return Setup(session: session, camera: camera, detection: detection)
    }

    @Test func listJoinsPageNames() {
        #expect(SettingsSession.list([]) == "")
        #expect(SettingsSession.list(["Camera"]) == "Camera")
        #expect(SettingsSession.list(["Camera", "Alarm"]) == "Camera and Alarm")
        #expect(SettingsSession.list(["Camera", "Detection", "Alarm"]) == "Camera, Detection and Alarm")
    }

    @Test func unsavedPanesFollowTheEdits() throws {
        let s = try setup().session
        #expect(s.unsavedPanes.isEmpty)
        s.detection.draft.value.fps += 1
        s.snapshots.draft.value.keepDays += 1
        #expect(s.unsavedPanes == [.detection, .snapshots])
        #expect(s.hasUnsavedChanges(.detection) && !s.hasUnsavedChanges(.alarm))
        s.detection.revert()
        #expect(s.unsavedPanes == [.snapshots])
    }

    @Test func leavingACleanPageGoesStraightOn() throws {
        let s = try setup().session
        let left = Flag()
        s.confirmLeaving(.detection) { left.on = true }
        #expect(left.on)
    }

    @Test func detectionSaveWritesThroughAndKeepsTheLiveShape() throws {
        let t = try setup()
        t.detection.updateLine { $0 = midLine() }
        t.session.refreshAll()
        let page = t.session.detection
        page.draft.value.fps = 99
        page.draft.value.line?.direction = .aToB
        let moved = CGPoint(x: 0.9, y: 0.6)
        t.detection.updateLine { $0?.end = moved } // dragged on the main window before Save
        page.save()
        #expect(page.saveError == nil && !page.hasUnsavedChanges)
        #expect(t.camera.settings.detection.fps == AppSettings.DetectionSettings.fpsRange.upperBound)
        #expect(page.draft.value.fps == AppSettings.DetectionSettings.fpsRange.upperBound) // shows the clamp
        #expect(t.camera.settings.line?.direction == .aToB)
        #expect(t.camera.settings.line?.end == moved)
    }

    @Test func cameraSaveWithABadURLKeepsTheEdit() throws {
        let t = try setup()
        let before = t.camera.settings.rtsp.url
        let page = t.session.camera
        page.draft.value.mainURL = "http://example.invalid/stream"
        page.save()
        #expect(page.saveError != nil)
        #expect(page.hasUnsavedChanges && page.draft.value.mainURL == "http://example.invalid/stream")
        #expect(t.camera.settings.rtsp.url == before)
    }
}
