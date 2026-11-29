// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// How many times a sound plays and with what gap (PRD §5: once / repeat N / loop until Stop).
/// Pure: the player asks it after every play.
struct PlaybackSchedule: Equatable, Sendable {
    enum Next: Equatable, Sendable {
        case again(after: Double)
        case done
    }

    var mode: PlaybackMode
    /// Total plays for `.repeatCount` (2–10).
    var count: Int
    var gap: Double
    /// Safety auto-stop for `.loop`.
    var maxDuration: Double

    init(mode: PlaybackMode, count: Int = 1, gap: Double = 0, maxDuration: Double = 120) {
        self.mode = mode
        self.count = count
        self.gap = max(0, gap)
        self.maxDuration = max(0, maxDuration)
    }

    init(_ sound: ZoneSound, loopMax: Double) {
        self.init(mode: sound.mode, count: sound.repeatCount, gap: sound.gapSeconds, maxDuration: loopMax)
    }

    /// After `completed` plays, `elapsed` seconds since the first one started.
    func next(completed: Int, elapsed: Double) -> Next {
        switch mode {
        case .once:
            return .done
        case .repeatCount:
            return completed < max(1, count) ? .again(after: gap) : .done
        case .loop:
            // the next play would start after the safety limit: stop now (a timer also stops
            // a long sound mid-play at the limit)
            return elapsed + gap < maxDuration ? .again(after: gap) : .done
        }
    }

    /// Loop only: when the player must cut the sound off whatever it is doing.
    var hardStopAfter: Double? { mode == .loop ? maxDuration : nil }
}

/// Mute / snooze (PRD §5.1: 15 min, 1 h, until re-armed).
enum Snooze: Equatable, Sendable {
    case off
    case until(Date)
    case untilRearmed

    func isActive(at now: Date) -> Bool {
        switch self {
        case .off: false
        case .until(let d): now < d
        case .untilRearmed: true
        }
    }
}

/// Whether a zone trigger plays its sound (PRD §5, §7).
enum AlarmPolicy {
    enum Decision: Equatable, Sendable {
        case play
        case disarmed
        case muted
        /// Same zone is still sounding: triggers don't stack.
        case alreadyPlaying
        /// "One alarm at a time" and another zone is sounding.
        case otherZonePlaying
        case noSound

        var plays: Bool { self == .play }

        var label: String {
            switch self {
            case .play: "played"
            case .disarmed: "disarmed"
            case .muted: "muted"
            case .alreadyPlaying: "already playing"
            case .otherZonePlaying: "another zone is playing"
            case .noSound: "no sound"
            }
        }
    }

    static func decide(zoneID: UUID, armed: Bool, snooze: Snooze, now: Date, playing: Set<UUID>,
                       oneAlarmAtATime: Bool, hasSound: Bool = true) -> Decision {
        guard armed else { return .disarmed }
        guard !snooze.isActive(at: now) else { return .muted }
        guard !playing.contains(zoneID) else { return .alreadyPlaying }
        if oneAlarmAtATime, !playing.isEmpty { return .otherZonePlaying }
        guard hasSound else { return .noSound }
        return .play
    }
}
