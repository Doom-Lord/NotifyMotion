// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Security

/// Where a password is remembered between launches when the user ticks "Remember" (owner-approved
/// exception to CLAUDE.md rule 2, PROGRESS.md 2026-11-29): the Tapo account password and the camera login.
protocol PasswordStore: Sendable {
    func password(account: String) -> String?
    func save(_ password: String, account: String) throws
    func delete(account: String)
}

/// A generic-password item in the login keychain: service `com.doomlord.NotifyMotion.tapo` (account = the
/// Tapo email) or `com.doomlord.NotifyMotion.camera` (account `login`, data = username + password).
/// Visible in Keychain Access. The calls can block, so callers run them off the main actor.
struct KeychainPasswordStore: PasswordStore {
    var service = "com.doomlord.NotifyMotion.tapo"
    var label = "NotifyMotion Tapo hub"

    static let camera = KeychainPasswordStore(service: "com.doomlord.NotifyMotion.camera", label: "NotifyMotion camera login")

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
        add[kSecAttrLabel as String] = label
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

/// The camera login as one Keychain item (username and password together).
enum CameraLoginItem {
    static let account = "login"

    static func encode(_ c: RTSPCredentials) -> String {
        JSONValue.object(["username": .string(c.username), "password": .string(c.password)]).encoded()
    }

    static func decode(_ s: String) -> RTSPCredentials? {
        guard let v = try? JSONValue(parsing: Data(s.utf8)), let u = v["username"]?.string, let p = v["password"]?.string,
              !u.isEmpty else { return nil }
        return RTSPCredentials(username: u, password: p)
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
