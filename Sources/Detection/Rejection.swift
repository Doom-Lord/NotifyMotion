// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Why a person box doesn't count. Shown next to grey boxes in the debug overlay and counted by
/// `tools/replay`, in the order of the chain (DETECTION_AND_PIGEONS.md). A box in the zone during the
/// cooldown still counts (green, noted "cooldown").
enum Rejection: String, Sendable, Hashable, CaseIterable, Comparable {
    case lowScore, outsideZone, outsideLine, secondLookFailed

    var label: String {
        switch self {
        case .lowScore: "low score"
        case .outsideZone: "outside the zone"
        case .outsideLine: "not crossing the line"
        case .secondLookFailed: "second look failed"
        }
    }

    static func < (a: Rejection, b: Rejection) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}
