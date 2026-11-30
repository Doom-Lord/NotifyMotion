// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The zone's cooldown and second-look retry (DETECTION_AND_PIGEONS.md). Pure value type; time comes
/// from the frames, so it replays deterministically.
struct ZoneState: Sendable, Equatable {
    /// The cooldown ends early once nobody has counted in the zone for this long.
    static let rearmAfter: Duration = .seconds(5)
    /// A failed second look is tried again after this, while someone is still in the zone (a pigeon
    /// shouldn't cost an extra inference every frame).
    static let secondLookRetry: Duration = .seconds(3)

    private(set) var cooldownUntil: ContinuousClock.Instant?
    private(set) var emptySince: ContinuousClock.Instant?
    private(set) var retryAt: ContinuousClock.Instant?
    private(set) var lastFailedScore: Float = 0

    var isArmed: Bool { cooldownUntil == nil }

    /// Call once per detect frame: whether someone counts in the zone.
    mutating func update(occupied: Bool, at now: ContinuousClock.Instant) {
        if occupied {
            emptySince = nil
        } else {
            emptySince = emptySince ?? now
            retryAt = nil // the next person gets a second look at once
        }
        if let until = cooldownUntil {
            let emptyLongEnough = emptySince.map { now - $0 >= Self.rearmAfter } ?? false
            if now >= until || emptyLongEnough { cooldownUntil = nil }
        }
    }

    /// A failed second look is still blocking re-checks.
    func isRetrying(at now: ContinuousClock.Instant) -> Bool { retryAt.map { now < $0 } ?? false }

    /// Armed and not waiting to retry a failed second look.
    func mayCheck(at now: ContinuousClock.Instant) -> Bool { isArmed && !isRetrying(at: now) }

    mutating func secondLookFailed(score: Float, at now: ContinuousClock.Instant) {
        retryAt = now + Self.secondLookRetry
        lastFailedScore = score
    }

    /// The zone played its sound: the cooldown starts.
    mutating func fire(at now: ContinuousClock.Instant, cooldownSeconds: Double) {
        cooldownUntil = now + .milliseconds(Int64(cooldownSeconds * 1000))
        emptySince = nil
        retryAt = nil
    }
}
