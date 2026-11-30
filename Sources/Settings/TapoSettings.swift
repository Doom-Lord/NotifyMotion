// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The Tapo hub siren (H200): rung on the LAN when a zone triggers. The password is never a field here:
/// it is in memory, and in the macOS Keychain only when `rememberPassword` is on (owner-approved, docs/DECISIONS.md).
struct TapoSettings: Codable, Equatable, Sendable {
    static let durationRange = 5...300
    /// The hub's own volume steps.
    static let volumeRange = 1...10

    /// Ring the hub when a zone with "Ring the Tapo hub" triggers.
    var enabled = false
    /// The hub's IP address on the LAN, e.g. 192.168.1.50.
    var host = ""
    /// The Tapo app account email (the password is in the Keychain or in memory).
    var email = ""
    /// Save the password in the Keychain so the hub works after a restart.
    var rememberPassword = true
    /// One of the hub's own siren sounds; "" = keep the hub's current choice.
    var sound = ""
    /// The hub's own steps, 1–10.
    var volume = 8
    /// How long the siren rings (Stop ends it early).
    var durationSeconds = 30

    var isConfigured: Bool { !host.isEmpty && !email.isEmpty }

    init() {}

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self()
        enabled = c.value(.enabled, d.enabled)
        host = c.value(.host, d.host)
        email = c.value(.email, d.email)
        rememberPassword = c.value(.rememberPassword, d.rememberPassword)
        sound = c.value(.sound, d.sound)
        volume = c.value(.volume, d.volume)
        durationSeconds = c.value(.durationSeconds, d.durationSeconds)
    }

    func sanitized() -> TapoSettings {
        var s = self
        s.host = Self.normalizedHost(s.host)
        s.email = s.email.trimmingCharacters(in: .whitespacesAndNewlines)
        s.volume = min(max(s.volume, Self.volumeRange.lowerBound), Self.volumeRange.upperBound)
        s.durationSeconds = min(max(s.durationSeconds, Self.durationRange.lowerBound), Self.durationRange.upperBound)
        return s
    }

    /// What the user typed ("192.168.1.50", "https://192.168.1.50/", "127.0.0.1:8443") → address + optional port.
    static func endpoint(_ s: String) -> (host: String, port: Int?) {
        var h = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = h.range(of: "://") { h = String(h[r.upperBound...]) }
        if let slash = h.firstIndex(of: "/") { h = String(h[..<slash]) }
        if h.hasPrefix("["), let end = h.firstIndex(of: "]") {
            let rest = h[h.index(after: end)...]
            return (String(h[h.index(after: h.startIndex)..<end]), rest.hasPrefix(":") ? Int(rest.dropFirst()) : nil)
        }
        if h.filter({ $0 == ":" }).count == 1, let colon = h.firstIndex(of: ":") {
            return (String(h[..<colon]), Int(h[h.index(after: colon)...]))
        }
        return (h, nil)
    }

    /// Normalised form kept in the settings: "host" or "host:port" (port only when not 443).
    static func normalizedHost(_ s: String) -> String {
        let e = endpoint(s)
        guard let p = e.port, p != 443 else { return e.host }
        return (e.host.contains(":") ? "[\(e.host)]" : e.host) + ":\(p)"
    }
}
