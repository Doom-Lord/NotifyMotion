// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// RTSP login. Lives in memory for the app session (CLAUDE.md rule 2; saved only in the Keychain when the
/// user ticks "Remember", `CameraLoginItem`): never Codable, and every textual representation hides the password.
/// `.urlKey` is a SecuritySpy API key (or resource token): the URL Generator puts it in the URL as `auth=<key>`.
/// It is a secret like a password, so it is taken out of the URL and handled as one (username empty); it goes
/// back into the URL only at connect time, just before the URL is handed to FFmpeg.
struct RTSPCredentials: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    enum Kind: String, Sendable, Equatable { case login, urlKey }

    var username: String
    var password: String
    var kind: Kind = .login

    var description: String { kind == .urlKey ? "auth=***" : "\(username):***" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["username": username, "password": "***", "kind": kind.rawValue]) }
}

enum RTSPURLError: Error, Equatable, LocalizedError {
    case empty
    case notRTSP
    case missingHost

    var errorDescription: String? {
        switch self {
        case .empty: "Enter the camera's RTSP URL."
        case .notRTSP: "The URL must start with rtsp://"
        case .missingHost: "The URL has no camera address."
        }
    }
}

/// Helpers for camera URLs. Stored/displayed URLs never contain credentials; the credentialed
/// form is built only at connect time and passed straight to FFmpeg.
enum RTSPURL {
    static let defaultMain = "rtsp://192.168.31.65:554/Streaming/Channels/101"

    /// The query parameter SecuritySpy's URL Generator uses for an API key / resource token.
    static let keyParameter = "auth"

    /// Validates a user-typed URL and removes any `user:pass@` part and any `auth=<key>` query
    /// parameter (so it can be saved). Returns the clean URL and, if the user typed them, the
    /// credentials it contained (`user:pass@` wins when both are present).
    static func sanitize(_ raw: String) throws(RTSPURLError) -> (url: String, embedded: RTSPCredentials?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .empty }
        guard var parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(), scheme == "rtsp" else { throw .notRTSP }
        guard let host = parts.host, !host.isEmpty else { throw .missingHost }
        var embedded: RTSPCredentials?
        if let items = parts.percentEncodedQueryItems {
            let isKey = { (item: URLQueryItem) in item.name.lowercased() == keyParameter }
            if let key = items.last(where: isKey)?.value?.removingPercentEncoding, !key.isEmpty {
                embedded = RTSPCredentials(username: "", password: key, kind: .urlKey)
            }
            let rest = items.filter { !isKey($0) }
            parts.percentEncodedQueryItems = rest.isEmpty ? nil : rest
        }
        if let user = parts.user, !user.isEmpty {
            embedded = RTSPCredentials(username: user, password: parts.password ?? "")
        }
        parts.user = nil
        parts.password = nil
        parts.scheme = "rtsp"
        guard let clean = parts.string else { throw .notRTSP }
        return (clean, embedded)
    }

    /// `rtsp://user:pass@host/...` with user and password percent-encoded (FFmpeg URL-decodes them).
    /// A `.urlKey` is appended as `auth=<key>` instead.
    static func withCredentials(_ url: String, _ credentials: RTSPCredentials?) -> String {
        guard let credentials else { return url }
        switch credentials.kind {
        case .urlKey:
            guard !credentials.password.isEmpty else { return url }
            return appendingKey(url, encodeQueryValue(credentials.password))
        case .login:
            guard !credentials.username.isEmpty else { return url }
            return replacingUserInfo(url, user: encodeUserInfo(credentials.username), pass: encodeUserInfo(credentials.password))
        }
    }

    /// What `redacted(withCredentials(url, credentials))` gives, without ever building a string that
    /// holds the password.
    static func redacted(_ url: String, _ credentials: RTSPCredentials?) -> String {
        guard let credentials else { return redacted(url) }
        switch credentials.kind {
        case .urlKey:
            guard !credentials.password.isEmpty else { return redacted(url) }
            return redacted(appendingKey(url, "***"))
        case .login:
            guard !credentials.username.isEmpty else { return redacted(url) }
            return replacingUserInfo(url, user: encodeUserInfo(credentials.username), pass: "***")
        }
    }

    /// `url` + `?auth=` or `&auth=` + `encodedKey` (inserted as given, before any `#fragment`).
    private static func appendingKey(_ url: String, _ encodedKey: String) -> String {
        let hashIndex = url.firstIndex(of: "#") ?? url.endIndex
        let base = url[..<hashIndex]
        let separator = base.contains("?") ? (base.hasSuffix("?") || base.hasSuffix("&") ? "" : "&") : "?"
        return base + separator + "\(keyParameter)=\(encodedKey)" + url[hashIndex...]
    }

    private static func encodeQueryValue(_ s: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// `scheme://user:pass@authority/rest`, any userinfo already in `url` dropped. `user` and `pass` are
    /// inserted as given (already encoded).
    private static func replacingUserInfo(_ url: String, user: String, pass: String) -> String {
        guard let schemeEnd = url.range(of: "://") else { return url }
        let afterScheme = url[schemeEnd.upperBound...]
        // Drop any userinfo already present.
        let hostPart = afterScheme.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        var authority = String(hostPart.first ?? "")
        if let at = authority.lastIndex(of: "@") { authority = String(authority[authority.index(after: at)...]) }
        let rest = hostPart.count > 1 ? "/" + hostPart[1] : ""
        return url[..<schemeEnd.upperBound] + "\(user):\(pass)@" + authority + rest
    }

    /// For logs and UI: `rtsp://user:***@host/...` (or the URL unchanged if it has no credentials).
    static func redacted(_ url: String) -> String {
        LogRedaction.redactCredentials(in: url)
    }

    /// Hikvision-style sub-stream: `.../Streaming/Channels/101` → `.../Streaming/Channels/102`.
    static func subStream(of url: String) -> String? {
        guard let regex = try? Regex(#"(?i)(/Streaming/Channels/\d+)01(/|\?|$)"#),
              let match = url.firstMatch(of: regex) else { return nil }
        var out = url
        let prefix = match.output[1].substring.map(String.init) ?? ""
        let tail = match.output[2].substring.map(String.init) ?? ""
        out.replaceSubrange(match.range, with: prefix + "02" + tail)
        return out == url ? nil : out
    }

    /// SecuritySpy's re-stream URLs carry `cameraNum=` (`/stream?cameraNum=0…`, `/++stream?cameraNum=0…`).
    static func looksLikeSecuritySpy(_ url: String) -> Bool {
        URLComponents(string: url)?.queryItems?.contains { $0.name.lowercased() == "cameranum" } ?? false
    }

    static func host(of url: String) -> String? {
        URLComponents(string: url)?.host
    }

    /// True for RFC 1918 / link-local / .local hosts: the ones macOS Local Network privacy covers.
    static func isLocalNetworkHost(_ host: String) -> Bool {
        if host.hasSuffix(".local") { return true }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (10, _), (192, 168), (169, 254): return true
        case (172, let b) where (16...31).contains(b): return true
        default: return false
        }
    }

    private static func encodeUserInfo(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}

enum LogRedaction {
    // scheme://user:password@  →  scheme://user:***@
    // Compiled once (this runs for every FFmpeg log line). Regex isn't Sendable, but it is immutable.
    nonisolated(unsafe) private static let userInfo = try! Regex(#"([A-Za-z][A-Za-z0-9+.\-]*://)([^:/@\s]*):([^@\s/]*)@"#)

    // ?auth=KEY / &auth=KEY  →  ?auth=*** (SecuritySpy API key / resource token)
    nonisolated(unsafe) private static let keyParameter = try! Regex(#"([?&][Aa][Uu][Tt][Hh]=)[^&#\s"']*"#)

    static func redactCredentials(in text: String) -> String {
        text.replacing(userInfo) { match in
            let scheme = match.output[1].substring ?? ""
            let user = match.output[2].substring ?? ""
            return "\(scheme)\(user):***@"
        }
        .replacing(keyParameter) { match in
            "\(match.output[1].substring ?? "")***"
        }
    }
}

/// Reconnect delays from PRD §2.1: 1 s, 2 s, 5 s, 10 s, then 30 s forever.
enum Backoff {
    static let delays: [Double] = [1, 2, 5, 10, 30]

    /// `attempt` is 1-based (first retry = 1).
    static func delay(forAttempt attempt: Int) -> Double {
        delays[min(max(attempt, 1), delays.count) - 1]
    }
}
