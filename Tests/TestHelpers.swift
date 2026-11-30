// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import NotifyMotion

/// Stands in for the old Keychain item (`LegacyCameraKey`): tests never touch the real one.
final class FakeLegacyKey: @unchecked Sendable {
    private let lock = NSLock()
    private var item: String?
    private var reads = 0
    private var deletes = 0

    init(_ item: String? = nil) { self.item = item }

    var stored: String? { lock.withLock { item } }
    var readCount: Int { lock.withLock { reads } }
    var deleteCount: Int { lock.withLock { deletes } }

    var key: LegacyCameraKey {
        LegacyCameraKey(read: { self.lock.withLock { self.reads += 1; return self.item } },
                        delete: { self.lock.withLock { self.deletes += 1; self.item = nil } })
    }
}
