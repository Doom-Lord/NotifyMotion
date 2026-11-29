// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Global sound settings (PRD §5, §7).
struct SoundSettings: Codable, Equatable, Sendable {
    static let loopMaxRange: ClosedRange<Double> = 10...1800

    /// Arm/Disarm (⌘⇧A). Disarmed = detection and the overlay keep running, no sound.
    var armed = false
    /// Output for every zone without its own; nil = system default (QUESTIONS.md Q6).
    var outputDeviceUID: String?
    /// Last name seen for `outputDeviceUID`, to show "HomePod (not connected)".
    var outputDeviceName: String?
    /// A zone's trigger does not play while another zone's sound is still playing.
    var oneAlarmAtATime = false
    /// "Loop until Stop" safety auto-stop (default 2 min, Q4).
    var loopMaxSeconds: Double = 120
    /// Sounds the user imported; files live in `Application Support/NotifyMotion/Sounds/`.
    var imported: [ImportedSound] = []

    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self()
        armed = c.value(.armed, d.armed)
        outputDeviceUID = c.optional(.outputDeviceUID)
        outputDeviceName = c.optional(.outputDeviceName)
        oneAlarmAtATime = c.value(.oneAlarmAtATime, d.oneAlarmAtATime)
        loopMaxSeconds = c.value(.loopMaxSeconds, d.loopMaxSeconds)
        imported = c.value(.imported, d.imported)
    }

    func sanitized() -> SoundSettings {
        var s = self
        s.loopMaxSeconds = min(max(s.loopMaxSeconds, Self.loopMaxRange.lowerBound), Self.loopMaxRange.upperBound)
        if s.outputDeviceUID == nil { s.outputDeviceName = nil }
        // a file name is a bare "<uuid>.<ext>": never a path
        s.imported = s.imported.filter { !$0.fileName.isEmpty && !$0.fileName.contains("/") && !$0.fileName.hasPrefix(".") }
        return s
    }
}

struct ImportedSound: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    var name: String
    /// File name inside the container's Sounds folder.
    var fileName: String
    var duration: Double
}

enum PlaybackMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case once
    case repeatCount
    case loop
    var id: String { rawValue }
    var label: String {
        switch self {
        case .once: "Play once"
        case .repeatCount: "Repeat"
        case .loop: "Loop until Stop"
        }
    }
}

/// A zone's sound (PRD §5): what, how loud, how often, where.
struct ZoneSound: Codable, Equatable, Sendable {
    static let repeatRange = 2...10
    static let gapRange: ClosedRange<Double> = 0...5
    /// See `SoundLibrary` for the ids ("builtin:…", "spoken:…", "imported:<uuid>").
    static let defaultSoundID = "builtin:doorbell"

    var soundID = ZoneSound.defaultSoundID
    /// 0–1, applied to this zone's player only.
    var volume = 0.8
    var mode = PlaybackMode.once
    var repeatCount = 3
    /// Silence between plays for Repeat and Loop.
    var gapSeconds = 1.0
    /// Own output device; nil = the global choice.
    var outputDeviceUID: String?
    var outputDeviceName: String?
    /// Also ring the Tapo hub's siren (when the hub is set up in Settings → Tapo Hub).
    var ringsHub = true

    init(soundID: String = ZoneSound.defaultSoundID) {
        self.soundID = soundID
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self()
        soundID = c.value(.soundID, d.soundID)
        volume = c.value(.volume, d.volume)
        mode = c.value(.mode, d.mode)
        repeatCount = c.value(.repeatCount, d.repeatCount)
        gapSeconds = c.value(.gapSeconds, d.gapSeconds)
        outputDeviceUID = c.optional(.outputDeviceUID)
        outputDeviceName = c.optional(.outputDeviceName)
        ringsHub = c.value(.ringsHub, d.ringsHub)
    }

    func sanitized() -> ZoneSound {
        var s = self
        s.volume = min(max(s.volume.isFinite ? s.volume : d.volume, 0), 1)
        s.repeatCount = min(max(s.repeatCount, Self.repeatRange.lowerBound), Self.repeatRange.upperBound)
        s.gapSeconds = min(max(s.gapSeconds.isFinite ? s.gapSeconds : d.gapSeconds, Self.gapRange.lowerBound), Self.gapRange.upperBound)
        if s.outputDeviceUID == nil { s.outputDeviceName = nil }
        return s
    }

    private var d: ZoneSound { ZoneSound() }
}
