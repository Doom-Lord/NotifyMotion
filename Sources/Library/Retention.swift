// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Which snapshots the retention job deletes: older than `maxAgeDays` (× 24 h before now) and/or
/// beyond the newest `maxCount`. Pure (unit-tested).
struct RetentionPolicy: Equatable, Sendable {
    var maxAgeDays: Int?
    var maxCount: Int?

    struct Item: Sendable, Equatable {
        var id: UUID
        var date: Date
    }

    func expired(_ items: [Item], now: Date) -> [UUID] {
        let newestFirst = items.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id.uuidString < $1.id.uuidString }
        let cutoff = maxAgeDays.map { now.addingTimeInterval(-Double($0) * 86_400) }
        var out: [UUID] = []
        for (i, item) in newestFirst.enumerated() {
            if let maxCount, i >= maxCount { out.append(item.id); continue }
            if let cutoff, item.date < cutoff { out.append(item.id) }
        }
        return out
    }
}

extension LibrarySettings {
    /// The retention job's policy for these settings (here, not in Settings, so Settings doesn't depend on Library).
    var policy: RetentionPolicy {
        RetentionPolicy(maxAgeDays: keepDaysEnabled ? keepDays : nil, maxCount: maxCountEnabled ? maxCount : nil)
    }
}
