// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Security

/// Where a password is remembered between launches when the user ticks "Remember" (owner-approved
/// exception to CLAUDE.md rule 2, docs/DECISIONS.md): the SecuritySpy API key.
protocol PasswordStore: Sendable {
    func password(account: String) -> String?
    func save(_ password: String, account: String) throws
    func delete(account: String)
}

/// A generic-password item in the login keychain: service `com.doomlord.NotifyMotion.camera` (account `login`,
/// data = the API key, `CameraLoginItem`). Visible in Keychain Access. The calls can block, so callers run
/// them off the main actor.
struct KeychainPasswordStore: PasswordStore {
    var service: String
    var label: String

    static let camera = KeychainPasswordStore(service: "com.doomlord.NotifyMotion.camera", label: "NotifyMotion camera login")

    /// The Tapo hub siren was removed (2026-11-30): its remembered password (service
    /// `com.doomlord.NotifyMotion.tapo`, any account) is deleted at launch, off the main actor. A no-op once gone.
    static func forgetTapoHub() {
        Task.detached(priority: .utility) {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "com.doomlord.NotifyMotion.tapo"]
            if SecItemDelete(q as CFDictionary) == errSecSuccess { Log.app.notice("removed the old Tapo hub password from the Keychain") }
        }
    }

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

/// The camera login as one Keychain item (username and password together), JSON `{"username","password"}`;
/// a SecuritySpy API key adds `"kind":"urlKey"` (empty username, the key as the password).
enum CameraLoginItem {
    static let account = "login"

    private struct Payload: Codable {
        var kind: String?
        var password: String
        var username: String
    }

    static func encode(_ c: RTSPCredentials) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let kind = c.kind == .login ? nil : c.kind.rawValue
        let data = (try? encoder.encode(Payload(kind: kind, password: c.password, username: c.username))) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ s: String) -> RTSPCredentials? {
        guard let p = try? JSONDecoder().decode(Payload.self, from: Data(s.utf8)) else { return nil }
        switch p.kind.flatMap(RTSPCredentials.Kind.init(rawValue:)) ?? .login {
        case .urlKey:
            guard !p.password.isEmpty else { return nil }
            return RTSPCredentials(username: "", password: p.password, kind: .urlKey)
        case .login:
            guard !p.username.isEmpty else { return nil }
            return RTSPCredentials(username: p.username, password: p.password)
        }
    }
}
