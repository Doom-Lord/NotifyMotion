// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The SecuritySpy `auth=` value (a resource token or an API key: the URL Generator puts it in the URL as
/// `auth=<token>`). Never Codable, and every textual representation hides it (CLAUDE.md rule 2: never in
/// logs, About or error text). It is kept apart from the URL in memory so the URL can be shown and logged as
/// it is; it goes back into the URL only to save settings.json (`RTSPSettings.encode`) and at connect time,
/// just before the URL is handed to FFmpeg.
struct RTSPKey: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var token: String

    init(_ token: String) { self.token = token }

    var description: String { "auth=***" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["token": "***"]) }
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

/// Helpers for camera URLs. Displayed and logged URLs never contain the key; the form with it is built
/// only for settings.json and at connect time (passed straight to FFmpeg). A `user:pass@` part is still
/// stripped on input and redacted in logs (defence in depth: FFmpeg may print a URL it was given).
enum RTSPURL {
    /// SecuritySpy on this Mac, its first camera (the URL Generator's H.264 RTSP form, no audio).
    static let defaultMain = "rtsp://localhost:8000/stream?cameraNum=0&vcodec=h264&acodec=none"

    /// The query parameter SecuritySpy's URL Generator uses for an API key / resource token.
    static let keyParameter = "auth"

    /// What a redacted URL shows instead of the key. A URL typed back with `auth=***` (the login sheet and
    /// Settings → Camera show it that way) means "keep the current key".
    static let hiddenKey = "***"

    /// Validates a user-typed URL for the only kind the app connects to, a SecuritySpy re-stream
    /// (`cameraNum=`), in one parse: removes any `user:pass@` part (never used, never stored) and the `auth=`
    /// parameter, which comes back as the key (the last non-empty one).
    static func sanitizeSecuritySpy(_ raw: String) throws(RTSPURLError) -> (url: String, key: RTSPKey?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .empty }
        guard var parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(), scheme == "rtsp" else { throw .notRTSP }
        guard let host = parts.host, !host.isEmpty else { throw .missingHost }
        var key: RTSPKey?
        let items = parts.percentEncodedQueryItems ?? []
        let isKey = { (item: URLQueryItem) in item.name.lowercased() == keyParameter }
        if let token = items.last(where: isKey)?.value?.removingPercentEncoding, !token.isEmpty {
            key = RTSPKey(token)
        }
        let rest = items.filter { !isKey($0) }
        guard rest.contains(where: { $0.name.lowercased() == "cameranum" }) else { throw .notSecuritySpy }
        parts.percentEncodedQueryItems = rest
        parts.user = nil
        parts.password = nil
        parts.scheme = "rtsp"
        guard let clean = parts.string else { throw .notRTSP }
        return (clean, key)
    }

    /// `url` + `auth=<key>` (percent-encoded): the form saved in settings.json and handed to FFmpeg.
    static func withKey(_ url: String, _ key: RTSPKey?) -> String {
        guard let key, !key.token.isEmpty else { return url }
        return appendingKey(url, encodeQueryValue(key.token))
    }

    /// What `redacted(withKey(url, key))` gives, without ever building a string that holds the token.
    static func redacted(_ url: String, _ key: RTSPKey?) -> String {
        guard let key, !key.token.isEmpty else { return redacted(url) }
        return redacted(appendingKey(url, hiddenKey))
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

    /// For logs and UI: `rtsp://user:***@host/...` (or the URL unchanged if it has no credentials).
    static func redacted(_ url: String) -> String {
        LogRedaction.redactCredentials(in: url)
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
