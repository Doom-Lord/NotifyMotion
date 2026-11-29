// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Snapshot library retention (PRD §6, QUESTIONS.md Q8: 30 days or 2,000 snapshots, whichever
/// comes first). Either limit can be turned off; not both.
struct LibrarySettings: Codable, Equatable, Sendable {
    static let daysRange = 1...365
    static let countRange = 10...20_000

    var keepDaysEnabled = true
    var keepDays = 30
    var maxCountEnabled = true
    var maxCount = 2_000

    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self()
        keepDaysEnabled = c.value(.keepDaysEnabled, d.keepDaysEnabled)
        keepDays = c.value(.keepDays, d.keepDays)
        maxCountEnabled = c.value(.maxCountEnabled, d.maxCountEnabled)
        maxCount = c.value(.maxCount, d.maxCount)
    }

    func sanitized() -> LibrarySettings {
        var s = self
        s.keepDays = min(max(s.keepDays, Self.daysRange.lowerBound), Self.daysRange.upperBound)
        s.maxCount = min(max(s.maxCount, Self.countRange.lowerBound), Self.countRange.upperBound)
        // never unlimited: the disk would fill up
        if !s.keepDaysEnabled && !s.maxCountEnabled { s.maxCountEnabled = true }
        return s
    }

    var policy: RetentionPolicy {
        RetentionPolicy(maxAgeDays: keepDaysEnabled ? keepDays : nil, maxCount: maxCountEnabled ? maxCount : nil)
    }
}
