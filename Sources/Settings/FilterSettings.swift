// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The detection thresholds the user can change (Settings → Detection). Everything else in the chain is a
/// fixed constant next to the code that uses it (docs/DETECTION_AND_PIGEONS.md). Old files' other keys
/// (size filters, bird veto, persistence, night profile…) are ignored by the tolerant decoding.
struct FilterSettings: Codable, Equatable, Sendable {
    static let scoreRange = 0.25...0.99

    /// Person boxes below this score are ignored. The zone may set its own (`Zone.minScore`).
    var minScore = 0.50
    /// The second look on a full-resolution crop of the person must find a person at least this confident.
    var secondLookScore = 0.60

    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FilterSettings()
        minScore = c.value(.minScore, d.minScore)
        secondLookScore = c.value(.secondLookScore, d.secondLookScore)
    }

    /// Clamp to sane ranges (bad JSON, UI typos).
    func sanitized() -> FilterSettings {
        var s = self
        s.minScore = Self.clampScore(s.minScore)
        s.secondLookScore = Self.clampScore(s.secondLookScore)
        return s
    }

    static func clampScore(_ v: Double) -> Double {
        v.isFinite ? min(max(v, scoreRange.lowerBound), scoreRange.upperBound) : scoreRange.lowerBound
    }
}
