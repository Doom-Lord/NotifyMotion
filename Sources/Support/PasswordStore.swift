// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Security

/// Where the Tapo account password is remembered between launches (owner-approved exception to
/// CLAUDE.md rule 2, PROGRESS.md 2026-11-29). The RTSP camera password is never stored.
protocol PasswordStore: Sendable {
    func password(account: String) -> String?
    func save(_ password: String, account: String) throws
    func delete(account: String)
}

/// A generic-password item in the login keychain, service `com.doomlord.NotifyMotion.tapo`, account =
/// the Tapo email. Visible in Keychain Access. The calls can block, so callers run them off the main actor.
struct KeychainPasswordStore: PasswordStore {
    var service = "com.doomlord.NotifyMotion.tapo"

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func password(account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ password: String, account: String) throws {
        let data = Data(password.utf8)
        let update = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        var add = query(account)
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "NotifyMotion Tapo hub"
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "The password couldn't be saved in the Keychain (\(status)).",
            ])
        }
    }

    func delete(account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}

/// Tests: nothing touches the real keychain.
final class MemoryPasswordStore: PasswordStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]

    func password(account: String) -> String? { lock.withLock { items[account] } }
    func save(_ password: String, account: String) throws { lock.withLock { items[account] = password } }
    func delete(account: String) { _ = lock.withLock { items.removeValue(forKey: account) } }
}
