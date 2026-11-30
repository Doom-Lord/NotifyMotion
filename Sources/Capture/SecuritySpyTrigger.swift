// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Opt-in "Also trigger SecuritySpy recording" (Settings → Alarm → General, PRD §5): when a trigger plays
/// its sound, one HTTP GET to SecuritySpy's `++triggermd` makes SecuritySpy treat it as motion on the same
/// camera (it records if that camera's Motion Capture is armed). Same server, port, `cameraNum` and `auth=`
/// token as the stream: nothing new is stored, no new entitlement (network client, LAN). The token's
/// SecuritySpy account needs the "trigger motion" permission, else SecuritySpy answers 401.
/// Fire and forget: off the main actor, short timeout, never retried; the URL is never logged.
final class SecuritySpyTrigger: Sendable {
    /// SecuritySpy's default web/RTSP port, for a stream URL without one.
    static let defaultPort = 8000
    static let timeout: TimeInterval = 3

    /// `http://<host>:<port>/++triggermd?cameraNum=<n>&auth=<key>` from the stream URL (without its key) and
    /// the key. nil when there is no key, host or `cameraNum`.
    static func url(streamURL: String, key: RTSPCredentials?) -> URL? {
        guard let key, key.kind == .urlKey, !key.password.isEmpty,
              let stream = URLComponents(string: streamURL), let host = stream.host, !host.isEmpty,
              let camera = stream.queryItems?.last(where: { $0.name.lowercased() == "cameranum" })?.value,
              !camera.isEmpty else { return nil }
        var c = URLComponents()
        c.scheme = "http"
        c.host = host
        c.port = stream.port ?? defaultPort
        c.percentEncodedPath = "/++triggermd"
        c.percentEncodedQuery = "cameraNum=\(encode(camera))&\(RTSPURL.keyParameter)=\(encode(key.password))"
        return c.url
    }

    enum Outcome: Equatable, Sendable {
        case ok
        /// SecuritySpy refused the token (no "trigger motion" permission, or a wrong token).
        case unauthorized
        case http(Int)
        case failed(String)

        var label: String {
            switch self {
            case .ok: "OK"
            case .unauthorized: "HTTP 401 (the token's SecuritySpy account may lack the trigger-motion permission)"
            case .http(let code): "HTTP \(code)"
            case .failed(let reason): reason
            }
        }
    }

    private let session: URLSession

    init(session: URLSession? = nil) {
        self.session = session ?? {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = Self.timeout
            config.timeoutIntervalForResource = Self.timeout
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            config.httpCookieStorage = nil
            return URLSession(configuration: config)
        }()
    }

    /// One GET; the result is logged (never the URL). Redirects count as failures: SecuritySpy sends an
    /// unknown command to its login page.
    @discardableResult
    func send(_ url: URL, label: String) async -> Outcome {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.timeout)
        request.httpMethod = "GET"
        let outcome: Outcome
        do {
            let (_, response) = try await session.data(for: request, delegate: NoRedirects.shared)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            outcome = code == 200 ? .ok : code == 401 ? .unauthorized : .http(code)
        } catch {
            outcome = .failed(LogRedaction.redactCredentials(in: (error as? URLError)?.shortReason ?? error.localizedDescription))
        }
        if outcome == .ok {
            Log.capture.notice("SecuritySpy recording trigger \(label, privacy: .public): OK")
        } else {
            Log.capture.error("SecuritySpy recording trigger \(label, privacy: .public) failed: \(outcome.label, privacy: .public)")
        }
        return outcome
    }

    private static func encode(_ s: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoRedirects()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

private extension URLError {
    /// The error without its URL (URLError's userInfo carries it).
    var shortReason: String {
        switch code {
        case .timedOut: "timed out"
        case .cannotConnectToHost: "can't connect to SecuritySpy"
        case .cannotFindHost: "server not found"
        case .notConnectedToInternet, .networkConnectionLost: "network connection lost"
        default: "network error \(code.rawValue)"
        }
    }
}
