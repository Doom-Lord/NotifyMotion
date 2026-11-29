// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import NotifyMotion

/// Tests: nothing touches the real keychain.
final class MemoryPasswordStore: PasswordStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]

    func password(account: String) -> String? { lock.withLock { items[account] } }
    func save(_ password: String, account: String) throws { lock.withLock { items[account] = password } }
    func delete(account: String) { _ = lock.withLock { items.removeValue(forKey: account) } }
}
