// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Talks to one Tapo hub (H200) on the LAN: HTTPS, two-step login, then AES-encrypted
/// `securePassthrough` requests. One request at a time (actor). Never logs the password or the email.
///
/// TLS: the hub has a self-signed certificate, so it is accepted for the hub's own address only. That is
/// safe enough because the login is mutual: in handshake 1 the hub has to prove that it knows the
/// password (`device_confirm`) before we send anything derived from it. The old unencrypted "less secure"
/// MD5 login that python-kasa also supports is deliberately not implemented: a fake hub could use it to
/// get an unsalted MD5 of the password.
actor TapoHubClient {
    struct Login: Sendable, Equatable {
        var host: String
        var email: String
        var password: String
    }

    private struct Session {
        var tokenURL: URL
        var cipher: TapoProtocol.Cipher
        var pwdHash: String
        var localNonce: String
        var seq: Int
    }

    let login: Login
    private let session: URLSession
    private let terminalUUID: String
    private var current: Session?
    /// Last siren config sent this session; skips a repeat `setSirenConfig`.
    private var appliedConfig: TapoProtocol.Call?

    init(login: Login, timeout: TimeInterval = 10, port: Int? = nil) {
        self.login = login
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 2
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.waitsForConnectivity = false
        let endpoint = Self.endpoint(login.host)
        session = URLSession(configuration: config, delegate: TrustHubCertificate(host: endpoint.host), delegateQueue: nil)
        var uuid = UUID().uuid
        terminalUUID = withUnsafeBytes(of: &uuid) { TapoProtocol.md5Hex(Data($0).base64EncodedString()) }
        let host = endpoint.host.contains(":") ? "[\(endpoint.host)]" : endpoint.host
        let p = (port ?? endpoint.port).map { ":\($0)" } ?? ""
        baseURL = URL(string: "https://\(host)\(p)") ?? URL(string: "https://invalid")!
    }

    private let baseURL: URL

    deinit { session.invalidateAndCancel() }

    // MARK: - Commands

    func info() async throws -> TapoProtocol.HubInfo {
        let results = try await call([.deviceInfo, .sirenTypes, .sirenConfig, .sirenStatus])
        return TapoProtocol.hubInfo(from: results)
    }

    /// Sets duration/volume/sound (only when they changed this session), then turns the siren on.
    func ring(duration: Int, volume: Int, sound: String) async throws {
        let config = TapoProtocol.Call.setSirenConfig(duration: duration, volume: volume, sound: sound)
        if config != appliedConfig {
            try await check(call([config]))
            appliedConfig = config
        }
        try await check(call([.sirenOn]))
    }

    func stop() async throws {
        try await check(call([.sirenOff]))
    }

    func close() {
        current = nil
        appliedConfig = nil
    }

    private func check(_ results: [TapoProtocol.CallResult]) throws {
        if let bad = results.first(where: { $0.errorCode != 0 }) { throw TapoError.device(bad.errorCode) }
    }

    // MARK: - Transport

    /// Sends `calls` as one `multipleRequest`; logs in first if needed, and once more if the session expired.
    func call(_ calls: [TapoProtocol.Call]) async throws -> [TapoProtocol.CallResult] {
        let request = TapoProtocol.multipleRequest(calls, terminalUUID: terminalUUID)
        do {
            return try TapoProtocol.results(of: try await send(request))
        } catch let e as TapoError where e.isSessionExpired {
            Log.hub.info("hub session expired (\(e.localizedDescription, privacy: .public)), logging in again")
            current = nil
            appliedConfig = nil
            return try TapoProtocol.results(of: try await send(request))
        }
    }

    private func send(_ request: JSONValue) async throws -> JSONValue {
        let s = try await established()
        let inner = Data(request.encoded().utf8)
        let body = TapoProtocol.passthrough(encrypted: try s.cipher.encrypt(inner)).encoded()
        let tag = TapoProtocol.tag(request: body, localNonce: s.localNonce, pwdHash: s.pwdHash, seq: s.seq)
        current?.seq += 1
        let (status, json) = try await post(s.tokenURL, body: body, extra: ["Seq": String(s.seq), "Tapo_tag": tag])
        guard status == 200 else {
            current = nil
            throw TapoError.http(status)
        }
        let code = json["error_code"]?.int ?? 0
        if code != 0 {
            if TapoError.sessionCodes.contains(code) || TapoError.authCodes.contains(code) { current = nil }
            throw TapoError.device(code)
        }
        guard let response = json["result"]?["response"]?.string else { return json } // some answer in clear
        let plain = try s.cipher.decrypt(response)
        return (try? JSONValue(parsing: plain)) ?? .null
    }

    private func established() async throws -> Session {
        if let current { return current }
        let s = try await handshake()
        current = s
        return s
    }

    private func handshake() async throws -> Session {
        guard !login.password.isEmpty else { throw TapoError.noPassword }
        // 1. Our nonce → the hub's nonce + proof that it knows the password. The account email first, then
        //    "admin" (what Tapo cameras and the H200 use), like python-kasa.
        var username = login.email
        var localNonce = TapoProtocol.newLocalNonce()
        var answer = try await loginStep(TapoProtocol.login(username: username, localNonce: localNonce))
        if !Self.isNonceAnswer(answer) {
            let first = answer
            localNonce = TapoProtocol.newLocalNonce()
            answer = try await loginStep(TapoProtocol.login(username: TapoProtocol.defaultUsername, localNonce: localNonce))
            if Self.isNonceAnswer(answer) {
                username = TapoProtocol.defaultUsername
            } else {
                throw Self.loginError(first, fallback: answer)
            }
        }
        let data = answer["result"]?["data"]
        guard let serverNonce = data?["nonce"]?.string, let confirm = data?["device_confirm"]?.string else {
            throw TapoError.protocolError("no nonce")
        }
        guard let pwdHash = TapoProtocol.matchingPwdHash(password: login.password, localNonce: localNonce,
                                                         serverNonce: serverNonce, deviceConfirm: confirm) else {
            throw TapoError.wrongPassword
        }
        // 2. Our proof → session token + start sequence number.
        let digest = TapoProtocol.digestPassword(localNonce: localNonce, serverNonce: serverNonce, pwdHash: pwdHash)
        let done = try await loginStep(TapoProtocol.login(username: username, localNonce: localNonce, digest: digest))
        let code = done["error_code"]?.int ?? 0
        if code == TapoError.invalidNonce { throw TapoError.wrongPassword }
        guard code == 0 else { throw Self.loginError(done, fallback: done) }
        guard let stok = done["result"]?["stok"]?.string, let seq = done["result"]?["start_seq"]?.int,
              let tokenURL = URL(string: baseURL.absoluteString + "/stok=\(stok)/ds") else {
            throw TapoError.protocolError("no session token")
        }
        let key = TapoProtocol.encryptionToken("lsk", localNonce: localNonce, serverNonce: serverNonce, pwdHash: pwdHash)
        let iv = TapoProtocol.encryptionToken("ivb", localNonce: localNonce, serverNonce: serverNonce, pwdHash: pwdHash)
        Log.hub.notice("logged in to the Tapo hub at \(self.login.host, privacy: .public)\(username == TapoProtocol.defaultUsername ? " (admin)" : "", privacy: .public)")
        return Session(tokenURL: tokenURL, cipher: TapoProtocol.Cipher(key: key, iv: iv), pwdHash: pwdHash, localNonce: localNonce, seq: seq)
    }

    private static func isNonceAnswer(_ a: JSONValue) -> Bool {
        a["error_code"]?.int == TapoError.invalidNonce && a["result"]?["data"]?["nonce"]?.string != nil
    }

    private static func loginError(_ a: JSONValue, fallback b: JSONValue) -> TapoError {
        for r in [a, b] {
            let inner = r["data"]?["code"]?.int ?? r["result"]?["data"]?["code"]?.int
            if inner == TapoError.deviceBlocked {
                return .blocked(seconds: r["data"]?["sec_left"]?.int ?? r["result"]?["data"]?["sec_left"]?.int)
            }
        }
        let code = a["error_code"]?.int ?? 0
        if TapoError.authCodes.contains(code) || code == -40411 || code == -40401 { return .wrongPassword }
        return code == 0 ? .protocolError("unexpected login answer") : .device(code)
    }

    private func loginStep(_ body: JSONValue) async throws -> JSONValue {
        let (status, json) = try await post(baseURL, body: body.encoded(), extra: [:])
        guard status == 200 else { throw TapoError.http(status) }
        return json
    }

    private func post(_ url: URL, body: String, extra: [String: String]) async throws -> (Int, JSONValue) {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.httpBody = Data(body.utf8)
        r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("true", forHTTPHeaderField: "requestByApp")
        r.setValue(baseURL.absoluteString, forHTTPHeaderField: "Referer")
        for (k, v) in extra { r.setValue(v, forHTTPHeaderField: k) }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: r)
        } catch {
            current = nil
            throw TapoError.unreachable(login.host)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (status, (try? JSONValue(parsing: data)) ?? .null)
    }

    /// What the user typed ("192.168.1.50", "https://192.168.1.50/", "127.0.0.1:8443") → address + optional port.
    nonisolated static func endpoint(_ s: String) -> (host: String, port: Int?) {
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
    nonisolated static func normalizedHost(_ s: String) -> String {
        let e = endpoint(s)
        guard let p = e.port, p != 443 else { return e.host }
        return (e.host.contains(":") ? "[\(e.host)]" : e.host) + ":\(p)"
    }
}

/// Accepts the hub's self-signed certificate, for the hub's address only.
private final class TrustHubCertificate: NSObject, URLSessionDelegate, Sendable {
    let host: String
    init(host: String) { self.host = host }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host == host, let trust = space.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }
}
