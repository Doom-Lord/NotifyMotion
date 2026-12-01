// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation
import Testing
@testable import NotifyMotion

/// Arm / disarm and the trigger decisions. Play requests go to a recorder, so nothing sounds; tests
/// that arm disarm again at the end (arming holds a no-idle-sleep power assertion).
@MainActor @Suite("Sound controller")
struct SoundControllerTests {
    @MainActor final class Sent { var requests: [SoundPlayer.Request] = [] }

    @MainActor struct Setup {
        let sound: SoundController
        let camera: CameraController
        let sent: Sent
        var zone: Zone { camera.settings.zone! }
        var line: CrossingLine { camera.settings.line! }
    }

    func setup(line: Bool = false) -> Setup {
        let camera = CameraController(store: SettingsStore(fileURL: tempSettingsFile("sound")))
        camera.updateSettings {
            $0.zone = rectZone("Drive", 0, 0, 0.5, 1)
            if line { $0.line = midLine() }
            $0.sound.oneAlarmAtATime = false
        }
        let sent = Sent()
        let sound = SoundController(camera: camera, sendPlay: { sent.requests.append($0) })
        return Setup(sound: sound, camera: camera, sent: sent)
    }

    func fired(_ id: UUID) -> TriggerEvent {
        TriggerEvent(zoneID: id, zoneName: "x", at: .now, date: Date(), rect: CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.3),
                     score: 0.9, secondLookScore: 0.9)
    }

    @Test func setArmedSavesItAndReArmingEndsASnooze() {
        let t = setup()
        #expect(!t.sound.armed)
        t.sound.setArmed(true)
        #expect(t.camera.settings.sound.armed && t.sound.armed)
        t.sound.setSnooze(.untilRearmed)
        t.sound.setArmed(true) // already armed: nothing happens
        #expect(t.sound.snooze == .untilRearmed)
        t.sound.setArmed(false)
        #expect(!t.camera.settings.sound.armed && t.sound.snooze == .untilRearmed)
        t.sound.setArmed(true)
        #expect(t.sound.snooze == .off)
        t.sound.setArmed(false)
    }

    @Test func triggersThatDontPlay() {
        let t = setup()
        #expect(t.sound.trigger(fired(UUID())) == .noSound) // not the zone or the line
        #expect(t.sound.lastDecision.isEmpty)

        #expect(t.sound.trigger(fired(t.zone.id)) == .disarmed)
        #expect(t.sound.lastDecision[t.zone.id] == .disarmed)

        t.sound.setArmed(true)
        t.sound.setSnooze(.untilRearmed)
        #expect(t.sound.trigger(fired(t.zone.id)) == .muted)
        #expect(t.sound.lastDecision[t.zone.id] == .muted)
        #expect(t.sent.requests.isEmpty && !t.sound.isPlaying)
        t.sound.setArmed(false)
    }

    @Test func armedTriggerPlaysOnceUntilStopped() throws {
        let t = setup()
        t.sound.setArmed(true)
        #expect(t.sound.trigger(fired(t.zone.id)) == .play)
        let r = try #require(t.sent.requests.first)
        #expect(r.key == t.zone.id && r.volume == Float(t.zone.sound.volume))
        #expect(t.sound.isPlaying && t.sound.playing == [t.zone.id])

        #expect(t.sound.trigger(fired(t.zone.id)) == .alreadyPlaying) // triggers don't stack
        #expect(t.sent.requests.count == 1)

        t.sound.stop(t.zone.id)
        #expect(!t.sound.isPlaying)
        #expect(t.sound.trigger(fired(t.zone.id)) == .play)
        #expect(t.sent.requests.count == 2 && t.sent.requests[1].token > r.token)
        t.sound.setArmed(false) // disarming stops it
        #expect(!t.sound.isPlaying)
    }

    @Test func oneAlarmAtATimeHoldsTheLineWhileTheZonePlays() {
        let t = setup(line: true)
        t.sound.setArmed(true)
        t.sound.setOneAlarmAtATime(true)
        #expect(t.sound.trigger(fired(t.zone.id)) == .play)
        #expect(t.sound.trigger(fired(t.line.id)) == .otherZonePlaying)
        t.sound.setOneAlarmAtATime(false)
        #expect(t.sound.trigger(fired(t.line.id)) == .play)
        #expect(t.sent.requests.map(\.key) == [t.zone.id, t.line.id])
        t.sound.setArmed(false)
    }
}
