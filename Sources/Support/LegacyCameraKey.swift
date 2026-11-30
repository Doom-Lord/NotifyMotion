// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Security

/// The SecuritySpy key that builds before 2026-11-30 remembered in the login keychain (login sheet
/// "Remember"): service `com.doomlord.NotifyMotion.camera`, account `login`, data
/// `{"kind":"urlKey","password":"<key>","username":""}`. Read once and deleted by
/// `CameraController.migrateRememberedKey` (only when the old settings file said `rememberLogin: true`);
/// the key now lives in settings.json (DECISIONS.md). The calls can block: callers run them off the main actor.
/// Tests inject a fake (never the real item).
struct LegacyCameraKey: Sendable {
    var read: @Sendable () -> String?
    var delete: @Sendable () -> Void

    static let service = "com.doomlord.NotifyMotion.camera"
    static let account = "login"

    static let keychain = LegacyCameraKey(
        read: {
            var q = query
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        },
        delete: { _ = SecItemDelete(query as CFDictionary) })

    /// No Keychain at all (the app as unit-test host).
    static let none = LegacyCameraKey(read: { nil }, delete: {})

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private struct Payload: Decodable {
        var kind: String?
        var password: String
    }

    /// The SecuritySpy key in an item, or nil (unreadable, empty, or a camera's own login from before
    /// SecuritySpy-only).
    static func decode(_ item: String) -> RTSPCredentials? {
        guard let p = try? JSONDecoder().decode(Payload.self, from: Data(item.utf8)),
              p.kind == RTSPCredentials.Kind.urlKey.rawValue, !p.password.isEmpty else { return nil }
        return RTSPCredentials(username: "", password: p.password, kind: .urlKey)
    }
}
