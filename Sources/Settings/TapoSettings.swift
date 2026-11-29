// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The Tapo hub siren (H200): rung on the LAN when a zone triggers. The password is never a field here:
/// it is in memory, and in the macOS Keychain only when `rememberPassword` is on (owner-approved, PROGRESS.md).
struct TapoSettings: Codable, Equatable, Sendable {
    static let durationRange = 5...300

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
        s.host = TapoHubClient.normalizedHost(s.host)
        s.email = s.email.trimmingCharacters(in: .whitespacesAndNewlines)
        s.volume = min(max(s.volume, TapoProtocol.volumeRange.lowerBound), TapoProtocol.volumeRange.upperBound)
        s.durationSeconds = min(max(s.durationSeconds, Self.durationRange.lowerBound), Self.durationRange.upperBound)
        return s
    }
}
