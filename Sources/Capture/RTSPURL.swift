// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// RTSP login. Never Codable, and every textual representation hides the password (CLAUDE.md rule 2: never
/// in logs, About or error text).
/// `.urlKey` is a SecuritySpy resource token or API key: the URL Generator puts it in the URL as `auth=<key>`.
/// It is kept apart from the URL in memory (username empty) so the URL can be shown and logged as it is; it
/// goes back into the URL only to save settings.json (`RTSPSettings.encode`) and at connect time, just before
/// the URL is handed to FFmpeg.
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
    case notSecuritySpy

    var errorDescription: String? {
        switch self {
        case .empty: "Enter the SecuritySpy URL."
        case .notRTSP: "The URL must start with rtsp://"
        case .missingHost: "The URL has no server address."
        case .notSecuritySpy: "This isn't a SecuritySpy stream URL (it has no cameraNum=). In SecuritySpy choose Window → URL Generator, Video “H.264 RTSP”, and copy the Result."
        }
    }
}

/// Helpers for camera URLs. Displayed and logged URLs never contain credentials; the form with the key
/// is built only for settings.json and at connect time (passed straight to FFmpeg).
enum RTSPURL {
    /// SecuritySpy on this Mac, its first camera (the URL Generator's H.264 RTSP form, no audio).
    static let defaultMain = "rtsp://localhost:8000/stream?cameraNum=0&vcodec=h264&acodec=none"

    /// The query parameter SecuritySpy's URL Generator uses for an API key / resource token.
    static let keyParameter = "auth"

    /// What a redacted URL shows instead of the key. A URL typed back with `auth=***` (the login sheet and
    /// Settings → Camera show it that way) means "keep the current key".
    static let hiddenKey = "***"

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
            return redacted(appendingKey(url, hiddenKey))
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

    /// SecuritySpy's re-stream URLs carry `cameraNum=` (`/stream?cameraNum=0…`, `/++stream?cameraNum=0…`).
    static func looksLikeSecuritySpy(_ url: String) -> Bool {
        URLComponents(string: url)?.queryItems?.contains { $0.name.lowercased() == "cameranum" } ?? false
    }

    /// `sanitize`, for the only kind of URL the app connects to: a SecuritySpy re-stream (`cameraNum=`).
    /// The embedded secret, if any, is the `auth=` key; a `user:pass@` part is removed and ignored.
    static func sanitizeSecuritySpy(_ raw: String) throws(RTSPURLError) -> (url: String, key: RTSPCredentials?) {
        let (clean, embedded) = try sanitize(raw)
        guard looksLikeSecuritySpy(clean) else { throw .notSecuritySpy }
        let key = keyParameterValue(raw).map { RTSPCredentials(username: "", password: $0, kind: .urlKey) }
        return (clean, key ?? (embedded?.kind == .urlKey ? embedded : nil))
    }

    private static func keyParameterValue(_ raw: String) -> String? {
        URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))?.percentEncodedQueryItems?
            .last { $0.name.lowercased() == keyParameter }?.value?.removingPercentEncoding.flatMap { $0.isEmpty ? nil : $0 }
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
