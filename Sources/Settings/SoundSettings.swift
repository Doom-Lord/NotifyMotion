// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Global sound settings (PRD §5, §7).
struct SoundSettings: Codable, Equatable, Sendable {
    static let loopMaxRange: ClosedRange<Double> = 10...1800

    /// Arm/Disarm (⌘⇧A). Disarmed = detection and the overlay keep running, no sound.
    var armed = false
    /// Output for the zone and the line unless they pick their own; nil = system default (PRD §5).
    var outputDeviceUID: String?
    /// Last name seen for `outputDeviceUID`, to show "HomePod (not connected)".
    var outputDeviceName: String?
    /// The zone's or the line's trigger does not play while the other one's sound is still playing.
    var oneAlarmAtATime = false
    /// "Loop until Stop" safety auto-stop (default 2 min, Q4).
    var loopMaxSeconds: Double = 120
    /// Opt-in: a trigger whose sound plays also sends SecuritySpy `++triggermd` for the same camera, so
    /// SecuritySpy records (`SecuritySpyTrigger`, PRD §5). Off by default; old files read as off.
    var triggerSecuritySpy = false
    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self()
        armed = c.value(.armed, d.armed)
        outputDeviceUID = c.optional(.outputDeviceUID)
        outputDeviceName = c.optional(.outputDeviceName)
        oneAlarmAtATime = c.value(.oneAlarmAtATime, d.oneAlarmAtATime)
        loopMaxSeconds = c.value(.loopMaxSeconds, d.loopMaxSeconds)
        triggerSecuritySpy = c.value(.triggerSecuritySpy, d.triggerSecuritySpy)
    }

    func sanitized() -> SoundSettings {
        var s = self
        s.loopMaxSeconds = min(max(s.loopMaxSeconds, Self.loopMaxRange.lowerBound), Self.loopMaxRange.upperBound)
        if s.outputDeviceUID == nil { s.outputDeviceName = nil }
        return s
    }
}

/// Play once, or loop with a fixed 1 s gap until Stop (or the safety stop). Old files' `repeatCount`
/// ("repeat N times", removed 2026-11-30) decodes as `once`.
enum PlaybackMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case once
    case loop
    var id: String { rawValue }
    var label: String {
        switch self {
        case .once: "Play once"
        case .loop: "Loop until Stop"
        }
    }
}

/// The zone's or the line's sound (PRD §5): what, how loud, how often, where.
struct ZoneSound: Codable, Equatable, Sendable {
    /// `builtin:<file>` (see `SoundLibrary`). Spoken alerts and imported sounds were removed on
    /// 2026-11-30: such an id falls back to this one.
    static let defaultSoundID = "builtin:doorbell"

    var soundID = ZoneSound.defaultSoundID
    /// 0–1, applied to this sound's player only.
    var volume = 0.8
    var mode = PlaybackMode.once
    /// Own output device; nil = the global choice.
    var outputDeviceUID: String?
    var outputDeviceName: String?

    init(soundID: String = ZoneSound.defaultSoundID) {
        self.soundID = soundID
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self()
        soundID = c.value(.soundID, d.soundID)
        volume = c.value(.volume, d.volume)
        mode = c.value(.mode, d.mode)
        outputDeviceUID = c.optional(.outputDeviceUID)
        outputDeviceName = c.optional(.outputDeviceName)
    }

    func sanitized() -> ZoneSound {
        var s = self
        if !s.soundID.hasPrefix("builtin:") { s.soundID = Self.defaultSoundID }
        s.volume = min(max(s.volume.isFinite ? s.volume : 0.8, 0), 1)
        if s.outputDeviceUID == nil { s.outputDeviceName = nil }
        return s
    }
}
