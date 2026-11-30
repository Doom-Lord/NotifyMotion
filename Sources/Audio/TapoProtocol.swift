// SPDX-License-Identifier: GPL-3.0-or-later
import CommonCrypto
import CryptoKit
import Foundation

/// The pure parts of the Tapo hub protocol (H200, the "smartcam" protocol over HTTPS with AES): the login
/// hashes, the AES session and the request/response shapes. Ported from python-kasa
/// (`transports/sslaestransport.py`, `protocols/smartcamprotocol.py`, `smartcam/modules/alarm.py`,
/// GPL-3.0, see THIRD_PARTY_NOTICES.md). No I/O here, so every piece is unit-tested.
enum TapoProtocol {
    /// The username Tapo cameras and hubs log in with when the account email isn't accepted.
    static let defaultUsername = "admin"
    static let volumeRange = TapoSettings.volumeRange
    static let durationRange = 1...300

    // MARK: Hashes (uppercase hex, like the device)

    static func sha256Hex(_ s: String) -> String { hex(Data(SHA256.hash(data: Data(s.utf8)))) }
    static func md5Hex(_ s: String) -> String { hex(Data(Insecure.MD5.hash(data: Data(s.utf8)))) }

    static func hex(_ d: Data) -> String { d.map { String(format: "%02X", $0) }.joined() }

    /// What the hub must send back in handshake 1 (proves it knows the password).
    static func confirmHash(localNonce: String, serverNonce: String, pwdHash: String) -> String {
        sha256Hex(localNonce + pwdHash + serverNonce) + serverNonce + localNonce
    }

    /// What we send in handshake 2 (proves we know the password).
    static func digestPassword(localNonce: String, serverNonce: String, pwdHash: String) -> String {
        sha256Hex(pwdHash + localNonce + serverNonce) + localNonce + serverNonce
    }

    /// "lsk" = AES key, "ivb" = IV: the first 16 bytes of a SHA-256.
    static func encryptionToken(_ type: String, localNonce: String, serverNonce: String, pwdHash: String) -> Data {
        let hashedKey = sha256Hex(localNonce + pwdHash + serverNonce)
        return Data(SHA256.hash(data: Data((type + localNonce + serverNonce + hashedKey).utf8))).prefix(16)
    }

    /// `Tapo_tag` header of an encrypted request.
    static func tag(request: String, localNonce: String, pwdHash: String, seq: Int) -> String {
        let pwdNonceHash = sha256Hex(pwdHash + localNonce)
        return sha256Hex(pwdNonceHash + request + String(seq))
    }

    /// Which password hash the hub uses: it answers handshake 1 with a confirm hash made from the
    /// SHA-256 (newer firmware) or the MD5 of the password. nil = wrong password.
    static func matchingPwdHash(password: String, localNonce: String, serverNonce: String, deviceConfirm: String) -> String? {
        for pwdHash in [sha256Hex(password), md5Hex(password)]
        where confirmHash(localNonce: localNonce, serverNonce: serverNonce, pwdHash: pwdHash) == deviceConfirm {
            return pwdHash
        }
        return nil
    }

    static func newLocalNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 8)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return hex(Data(bytes))
    }

    // MARK: AES-128-CBC, PKCS#7, base64 (CryptoKit has no CBC)

    struct Cipher: Sendable {
        let key: Data
        let iv: Data

        func encrypt(_ plain: Data) throws -> String {
            try crypt(CCOperation(kCCEncrypt), plain).base64EncodedString()
        }

        func decrypt(_ base64: String) throws -> Data {
            guard let data = Data(base64Encoded: base64) else { throw TapoError.protocolError("response isn't base64") }
            return try crypt(CCOperation(kCCDecrypt), data)
        }

        private func crypt(_ op: CCOperation, _ input: Data) throws -> Data {
            guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128 else { throw TapoError.protocolError("bad AES key") }
            var out = Data(count: input.count + kCCBlockSizeAES128)
            var moved = 0
            let outCapacity = out.count
            let status = out.withUnsafeMutableBytes { o in
                input.withUnsafeBytes { i in
                    key.withUnsafeBytes { k in
                        iv.withUnsafeBytes { v in
                            CCCrypt(op, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                    k.baseAddress, key.count, v.baseAddress,
                                    i.baseAddress, input.count, o.baseAddress, outCapacity, &moved)
                        }
                    }
                }
            }
            guard status == kCCSuccess else { throw TapoError.protocolError("AES failed (\(status))") }
            return out.prefix(moved)
        }
    }

    // MARK: Requests

    /// One `{"method": …, "params": …}` inside a `multipleRequest`.
    struct Call: Sendable, Equatable {
        var method: String
        var params: JSONValue

        static let deviceInfo = Call(method: "getDeviceInfo", params: ["device_info": ["name": ["basic_info"]]])
        static let sirenTypes = Call(method: "getSirenTypeList", params: ["siren": [:]])
        static let sirenConfig = Call(method: "getSirenConfig", params: ["siren": [:]])
        static let sirenStatus = Call(method: "getSirenStatus", params: ["siren": [:]])
        static let sirenOn = Call(method: "setSirenStatus", params: ["siren": ["status": "on"]])
        static let sirenOff = Call(method: "setSirenStatus", params: ["siren": ["status": "off"]])

        /// Duration (s), volume (1–10, sent as a string like the Tapo app) and sound ("" = keep the hub's own).
        static func setSirenConfig(duration: Int, volume: Int, sound: String) -> Call {
            var siren: [String: JSONValue] = [
                "duration": .number(Double(min(max(duration, TapoProtocol.durationRange.lowerBound), TapoProtocol.durationRange.upperBound))),
                "volume": .string(String(min(max(volume, TapoProtocol.volumeRange.lowerBound), TapoProtocol.volumeRange.upperBound))),
            ]
            if !sound.isEmpty { siren["siren_type"] = .string(sound) }
            return Call(method: "setSirenConfig", params: ["siren": .object(siren)])
        }
    }

    static func multipleRequest(_ calls: [Call], terminalUUID: String, now: Date = Date()) -> JSONValue {
        [
            "method": "multipleRequest",
            "params": ["requests": .array(calls.map { ["method": .string($0.method), "params": $0.params] })],
            "request_time_milis": .number((now.timeIntervalSince1970 * 1000).rounded()),
            "terminal_uuid": .string(terminalUUID),
        ]
    }

    static func login(username: String, localNonce: String, digest: String? = nil) -> JSONValue {
        var params: [String: JSONValue] = ["cnonce": .string(localNonce), "encrypt_type": "3", "username": .string(username)]
        if let digest { params["digest_passwd"] = .string(digest) }
        return ["method": "login", "params": .object(params)]
    }

    static func passthrough(encrypted: String) -> JSONValue {
        ["method": "securePassthrough", "params": ["request": .string(encrypted)]]
    }

    // MARK: Responses

    /// Result of one call of a `multipleRequest`, in request order.
    struct CallResult: Sendable, Equatable {
        var method: String
        var errorCode: Int
        var result: JSONValue
    }

    static func results(of response: JSONValue) throws -> [CallResult] {
        let code = response["error_code"]?.int ?? 0
        guard code == 0 else { throw TapoError.device(code) }
        guard let list = response["result"]?["responses"]?.array else { throw TapoError.protocolError("no responses") }
        return list.map { r in
            CallResult(method: r["method"]?.string ?? "", errorCode: r["error_code"]?.int ?? 0, result: r["result"] ?? .null)
        }
    }

    /// What the settings page shows after Check Connection.
    struct HubInfo: Sendable, Equatable {
        var model = ""
        var name = ""
        var sounds: [String] = []
        var currentSound = ""
        var ringing = false
    }

    static func hubInfo(from results: [CallResult]) -> HubInfo {
        var info = HubInfo()
        for r in results where r.errorCode == 0 {
            switch r.method {
            case "getDeviceInfo":
                let basic = r.result["device_info"]?["basic_info"]
                info.model = basic?["device_model"]?.string ?? basic?["model"]?.string ?? ""
                info.name = basic?["device_alias"]?.string ?? basic?["alias"]?.string ?? ""
            case "getSirenTypeList":
                info.sounds = r.result["siren_type_list"]?.array?.compactMap(\.string) ?? []
            case "getSirenConfig":
                info.currentSound = r.result["siren_type"]?.string ?? ""
            case "getSirenStatus":
                info.ringing = (r.result["status"]?.string ?? "off") != "off"
            default: break
            }
        }
        return info
    }
}

/// A problem talking to the hub. `message` is written for the user.
enum TapoError: Error, Equatable, LocalizedError {
    case notSetUp
    case noPassword
    case unreachable(String)
    case wrongPassword
    case blocked(seconds: Int?)
    case device(Int)
    case http(Int)
    case protocolError(String)

    /// Error codes that mean "log in again and retry" (python-kasa SMART_RETRYABLE_ERRORS).
    static let sessionCodes: Set<Int> = [1002, 1112, -1001, 9999, -40401, -40413]
    /// python-kasa SMART_AUTHENTICATION_ERRORS: the login itself was refused.
    static let authCodes: Set<Int> = [-1501, 1111, -1005, 1100, 1003, -40412]
    /// A login answered with one of these means the password was wrong: the auth codes plus
    /// -40411 (bad credentials) and -40401 (session/hash refused at login).
    static let wrongPasswordCodes = authCodes.union([-40411, -40401])
    static let invalidNonce = -40413
    static let deviceBlocked = -40404

    var isSessionExpired: Bool {
        switch self {
        case .device(let c): Self.sessionCodes.contains(c)
        case .http(let s): s == 401 || s == 500
        default: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .notSetUp: "Enter the hub's IP address and your Tapo account first."
        case .noPassword: "Enter your Tapo account password in Settings → Alarm → General."
        case .unreachable(let host): "The Tapo hub at \(host) didn't answer. Check that it is on and that the IP address is right."
        case .wrongPassword: "The Tapo hub didn't accept the email or password. Use the account you sign in to the Tapo app with. If they are right, turn on Tapo app → Me → Tapo Lab → Third-Party Compatibility."
        case .blocked(let s): "The hub is refusing logins for a while after wrong passwords" + (s.map { " (\($0) s)" } ?? "") + ". Wait, then try again."
        case .device(let c): "The Tapo hub reported an error (\(c))."
        case .http(let s): "The Tapo hub answered with HTTP \(s)."
        case .protocolError(let m): "The Tapo hub's answer wasn't understood (\(m)). Its firmware may be newer than NotifyMotion supports."
        }
    }
}

/// A small JSON tree: Sendable, Equatable, and encodes to the exact bytes we hash for the tag.
enum JSONValue: Sendable, Equatable, ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral, ExpressibleByStringLiteral {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(dictionaryLiteral elements: (String, JSONValue)...) { self = .object(Dictionary(elements) { $1 }) }
    init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    init(stringLiteral value: String) { self = .string(value) }

    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    var string: String? { if case .string(let s) = self { s } else { nil } }
    var array: [JSONValue]? { if case .array(let a) = self { a } else { nil } }
    var int: Int? {
        switch self {
        case .number(let n): Int(exactly: n.rounded())
        case .string(let s): Int(s)
        default: nil
        }
    }

    init(parsing data: Data) throws {
        self = Self(any: try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }

    private init(any: Any) {
        switch any {
        case let b as Bool where type(of: any) == type(of: NSNumber(value: true)): self = .bool(b)
        case let n as NSNumber: self = .number(n.doubleValue)
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.map(JSONValue.init(any:)))
        case let o as [String: Any]: self = .object(o.mapValues(JSONValue.init(any:)))
        default: self = .null
        }
    }

    /// Compact JSON with sorted keys (deterministic, so tests can compare bytes).
    func encoded() -> String {
        switch self {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .number(let n):
            if n.rounded() == n, abs(n) < 1e15 { return String(Int64(n)) }
            return String(n)
        case .string(let s): return Self.quote(s)
        case .array(let a): return "[" + a.map { $0.encoded() }.joined(separator: ",") + "]"
        case .object(let o):
            return "{" + o.keys.sorted().map { Self.quote($0) + ":" + o[$0]!.encoded() }.joined(separator: ",") + "}"
        }
    }

    private static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case let c where c.value < 0x20: out += String(format: "\\u%04x", c.value)
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }
}
