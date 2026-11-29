// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import NotifyMotion

/// Tapo hub protocol. Vectors computed independently with Python hashlib + `openssl enc` from the
/// formulas in python-kasa's sslaestransport.py (TEST password "testpass", fixed nonces).
@Suite struct TapoProtocolTests {
    let pw = "testpass"
    let local = "0123456789ABCDEF"
    let server = "FEDCBA9876543210"
    let pwdHash = "13D249F2CB4127B40CFA757866850278793F814DED3C587FE5889E889A7A9F6C"

    @Test func passwordHashes() {
        #expect(TapoProtocol.sha256Hex(pw) == pwdHash)
        #expect(TapoProtocol.md5Hex(pw) == "179AD45C6CE2CB97CF1029E212046E81")
    }

    @Test func handshakeHashes() {
        #expect(TapoProtocol.confirmHash(localNonce: local, serverNonce: server, pwdHash: pwdHash)
            == "6ABA4C5D878E905416A02D94795FA33716246870A7141FD2DAF90B9C1185FA28FEDCBA98765432100123456789ABCDEF")
        #expect(TapoProtocol.digestPassword(localNonce: local, serverNonce: server, pwdHash: pwdHash)
            == "8EEAF365DAB14AEA04BD104F3A1B7D360794F04E140A1C24FD16DCDCFD6B468F0123456789ABCDEFFEDCBA9876543210")
        #expect(TapoProtocol.hex(TapoProtocol.encryptionToken("lsk", localNonce: local, serverNonce: server, pwdHash: pwdHash))
            == "288B08FF3F3CD18BC5C3906616128C7F")
        #expect(TapoProtocol.hex(TapoProtocol.encryptionToken("ivb", localNonce: local, serverNonce: server, pwdHash: pwdHash))
            == "DED01F33000A524651461C9BC1861F9A")
        #expect(TapoProtocol.tag(request: #"{"method":"securePassthrough","params":{"request":"abc"}}"#,
                                 localNonce: local, pwdHash: pwdHash, seq: 1234)
            == "606B62BD3892D1A32AC8C22BB3767DA8402AFA4E0F582E9990642777F16095E3")
    }

    @Test func picksTheHashTheHubUses() {
        let sha = "6ABA4C5D878E905416A02D94795FA33716246870A7141FD2DAF90B9C1185FA28FEDCBA98765432100123456789ABCDEF"
        let md5 = "3E9EBAABC98B07A805439528F9F7B306204B9335DD1D5DDEBF09D54E5232684FFEDCBA98765432100123456789ABCDEF"
        #expect(TapoProtocol.matchingPwdHash(password: pw, localNonce: local, serverNonce: server, deviceConfirm: sha) == pwdHash)
        #expect(TapoProtocol.matchingPwdHash(password: pw, localNonce: local, serverNonce: server, deviceConfirm: md5) == TapoProtocol.md5Hex(pw))
        #expect(TapoProtocol.matchingPwdHash(password: "wrong", localNonce: local, serverNonce: server, deviceConfirm: sha) == nil)
    }

    @Test func aesMatchesOpenSSL() throws {
        let c = TapoProtocol.Cipher(
            key: TapoProtocol.encryptionToken("lsk", localNonce: local, serverNonce: server, pwdHash: pwdHash),
            iv: TapoProtocol.encryptionToken("ivb", localNonce: local, serverNonce: server, pwdHash: pwdHash))
        let plain = Data(#"{"method":"multipleRequest"}"#.utf8)
        #expect(try c.encrypt(plain) == "9FKsyzQKtZz+6pI99ejd+yjITa7xl4+d/9BOBMbdFpE=")
        #expect(try c.decrypt("9FKsyzQKtZz+6pI99ejd+yjITa7xl4+d/9BOBMbdFpE=") == plain)
        #expect(throws: TapoError.self) { try c.decrypt("not base64!") }
    }

    @Test func requestsEncodeDeterministically() {
        let r = TapoProtocol.multipleRequest([.sirenOn], terminalUUID: "T", now: Date(timeIntervalSince1970: 1.5))
        #expect(r.encoded() == #"{"method":"multipleRequest","params":{"requests":[{"method":"setSirenStatus","params":{"siren":{"status":"on"}}}]},"request_time_milis":1500,"terminal_uuid":"T"}"#)
        #expect(TapoProtocol.login(username: "admin", localNonce: "N").encoded()
            == #"{"method":"login","params":{"cnonce":"N","encrypt_type":"3","username":"admin"}}"#)
        #expect(JSONValue.string("a\"b\\\n").encoded() == #""a\"b\\\n""#)
    }

    @Test func sirenConfigIsClampedAndOmitsAnEmptySound() {
        let c = TapoProtocol.Call.setSirenConfig(duration: 999, volume: 0, sound: "")
        #expect(c.params.encoded() == #"{"siren":{"duration":300,"volume":"1"}}"#)
        #expect(TapoProtocol.Call.setSirenConfig(duration: 30, volume: 8, sound: "Alarm 1").params.encoded()
            == #"{"siren":{"duration":30,"siren_type":"Alarm 1","volume":"8"}}"#)
    }

    @Test func parsesHubInfo() throws {
        let json = try JSONValue(parsing: Data(#"""
        {"error_code":0,"result":{"responses":[
          {"method":"getDeviceInfo","result":{"device_info":{"basic_info":{"device_model":"H200","device_alias":"Hall"}}},"error_code":0},
          {"method":"getSirenTypeList","result":{"siren_type_list":["Alarm 1","Siren"]},"error_code":0},
          {"method":"getSirenConfig","result":{"siren_type":"Siren","volume":"5","duration":30},"error_code":0},
          {"method":"getSirenStatus","result":{"status":"on"},"error_code":0},
          {"method":"nope","result":{},"error_code":-40106}]}}
        """#.utf8))
        let results = try TapoProtocol.results(of: json)
        #expect(results.count == 5)
        #expect(results[4].errorCode == -40106)
        #expect(TapoProtocol.hubInfo(from: results)
            == .init(model: "H200", name: "Hall", sounds: ["Alarm 1", "Siren"], currentSound: "Siren", ringing: true))
        #expect(throws: TapoError.device(-40401)) { try TapoProtocol.results(of: ["error_code": .number(-40401)]) }
    }

    @Test func parsesTheHubAddress() {
        #expect(TapoHubClient.endpoint(" 192.168.1.50 ") == ("192.168.1.50", nil))
        #expect(TapoHubClient.endpoint("https://192.168.1.50/") == ("192.168.1.50", nil))
        #expect(TapoHubClient.endpoint("127.0.0.1:8443") == ("127.0.0.1", 8443))
        #expect(TapoHubClient.endpoint("[fe80::1]:444") == ("fe80::1", 444))
        #expect(TapoHubClient.endpoint("fe80::1") == ("fe80::1", nil))
        #expect(TapoHubClient.normalizedHost("https://10.0.0.2:443/x") == "10.0.0.2")
        #expect(TapoHubClient.normalizedHost("10.0.0.2:8443") == "10.0.0.2:8443")
    }

    @Test func sessionErrorsAreRetried() {
        #expect(TapoError.device(-40401).isSessionExpired)
        #expect(TapoError.http(401).isSessionExpired)
        #expect(!TapoError.wrongPassword.isSessionExpired)
        #expect(!TapoError.device(-40209).isSessionExpired)
    }
}

@Suite struct TapoSettingsTests {
    @Test func oldSettingsGetDefaults() throws {
        let s = try SettingsStore.decode(Data(#"{"schemaVersion":2,"zones":[]}"#.utf8))
        #expect(s.tapo == TapoSettings())
        #expect(!s.tapo.enabled)
        let z = try JSONDecoder().decode(ZoneSound.self, from: Data(#"{"soundID":"builtin:doorbell"}"#.utf8))
        #expect(z.ringsHub)
    }

    @Test func sanitizesAndNeverStoresAPassword() throws {
        var s = AppSettings()
        s.tapo = TapoSettings()
        s.tapo.host = " https://192.168.1.50/ "
        s.tapo.email = " me@example.com "
        s.tapo.volume = 42
        s.tapo.durationSeconds = 1
        let data = try SettingsStore.encode(s)
        let back = try SettingsStore.decode(data)
        #expect(back.tapo.host == "192.168.1.50")
        #expect(back.tapo.email == "me@example.com")
        #expect(back.tapo.volume == 10)
        #expect(back.tapo.durationSeconds == 5)
        let tapo = try #require(try JSONValue(parsing: data)["tapo"])
        guard case .object(let keys) = tapo else { Issue.record("tapo isn't an object"); return }
        #expect(Set(keys.keys) == ["enabled", "host", "email", "rememberPassword", "sound", "volume", "durationSeconds"])
    }
}

/// End to end against tools/tapo_test_hub/server.py (start: `python3 tools/tapo_test_hub/server.py`).
/// Skipped while it isn't running. TEST login of the fake hub only.
@Suite(.serialized) struct TapoHubIntegrationTests {
    static var isRunning: Bool { TestRTSPServer.tcpConnect(port: 8443, send: nil) }

    func client(_ password: String = "testpass", email: String = "someone@example.com") -> TapoHubClient {
        TapoHubClient(login: .init(host: "127.0.0.1:8443", email: email, password: password))
    }

    @Test(.enabled(if: isRunning)) func ringsAndStops() async throws {
        let c = client()
        let info = try await c.info()
        #expect(info.model == "H200")
        #expect(info.sounds.contains("Siren"))
        try await c.ring(duration: 7, volume: 6, sound: "Siren")
        let on = try await c.info()
        #expect(on.ringing)
        #expect(on.currentSound == "Siren")
        try await c.ring(duration: 7, volume: 6, sound: "Siren") // second ring: same config, siren on again
        try await c.stop()
        #expect(try await c.info().ringing == false)
    }

    @Test(.enabled(if: isRunning)) func wrongPasswordIsReported() async {
        await #expect(throws: TapoError.wrongPassword) { try await client("nope").info() }
    }

    @Test(.enabled(if: isRunning)) func logsInAgainAfterTheSessionIsGone() async throws {
        let a = client()
        _ = try await a.info()
        _ = try await client().info() // another login replaces a's session on the hub
        #expect(try await a.info().model == "H200")
    }

    @Test(.enabled(if: isRunning)) func unknownSoundIsAnError() async {
        await #expect(throws: TapoError.device(-40209)) { try await client().ring(duration: 5, volume: 5, sound: "Nope") }
    }

    @Test func nothingListeningIsUnreachable() async {
        let c = TapoHubClient(login: .init(host: "127.0.0.1:9", email: "a@b.c", password: "x"), timeout: 2)
        await #expect(throws: TapoError.unreachable("127.0.0.1:9")) { try await c.info() }
    }
}

/// TapoController (what the app uses) against the fake hub: connect, Keychain stand-in, ring, stop, relaunch.
@MainActor @Suite(.serialized) struct TapoControllerIntegrationTests {
    let hub = TapoHubClient(login: .init(host: "127.0.0.1:8443", email: "probe@example.com", password: "testpass"))

    func makeCamera() -> CameraController {
        let dir = FileManager.default.temporaryDirectory.appending(path: "tapo-\(UUID().uuidString)", directoryHint: .isDirectory)
        return CameraController(store: SettingsStore(fileURL: dir.appending(path: "settings.json")))
    }

    func eventually(_ what: String, _ cond: () async throws -> Bool) async throws {
        for _ in 0..<60 {
            if try await cond() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("timed out waiting for \(what)")
    }

    /// Already enabled, configured and holding a password: a failed Connect must show the error,
    /// not stay on "Connecting…" (no hub needed: nothing listens on port 9).
    @Test func failedReconnectShowsTheError() async throws {
        let camera = makeCamera()
        camera.updateSettings {
            $0.tapo.host = "127.0.0.1:9"
            $0.tapo.email = "me@example.com"
            $0.tapo.enabled = true
            $0.tapo.rememberPassword = true
        }
        let store = MemoryPasswordStore()
        try store.save("x", account: "me@example.com")
        let tapo = TapoController(camera: camera, store: store)
        tapo.start()
        try await eventually("first login failed") {
            if case .error = tapo.status { true } else { false }
        }
        #expect(tapo.hasPassword)
        let text = await tapo.connect(host: "127.0.0.1:9", email: "me@example.com", password: "x", remember: true)
        #expect(text != nil)
        #expect(tapo.status == .error(text ?? ""))
    }

    @Test(.enabled(if: TapoHubIntegrationTests.isRunning)) func connectRingStopRelaunch() async throws {
        let camera = makeCamera()
        let store = MemoryPasswordStore()
        let tapo = TapoController(camera: camera, store: store)

        // wrong password: nothing is kept
        let bad = await tapo.connect(host: "127.0.0.1:8443", email: "me@example.com", password: "nope", remember: true)
        #expect(bad == TapoError.wrongPassword.localizedDescription)
        #expect(!camera.settings.tapo.enabled)
        #expect(store.password(account: "me@example.com") == nil)
        tapo.ring(reason: "should not ring")
        #expect(!tapo.isRinging)

        // right password: settings saved, password remembered, hub found
        #expect(await tapo.connect(host: " 127.0.0.1:8443 ", email: "me@example.com", password: "testpass", remember: true) == nil)
        #expect(camera.settings.tapo.enabled)
        #expect(camera.settings.tapo.host == "127.0.0.1:8443")
        #expect(store.password(account: "me@example.com") == "testpass")
        #expect(tapo.status == .ready)
        #expect(tapo.info?.model == "H200")

        tapo.update { $0.sound = "Alarm 2"; $0.volume = 3; $0.durationSeconds = 20 }
        tapo.ring(reason: "test zone")
        #expect(tapo.isRinging)
        try await eventually("siren on") { try await hub.info().ringing }
        #expect(try await hub.info().currentSound == "Alarm 2")
        tapo.stop()
        #expect(!tapo.isRinging)
        try await eventually("siren off") { try await !hub.info().ringing }

        // relaunch: the remembered password is read back and the hub rings again
        let again = TapoController(camera: camera, store: store)
        #expect(!again.hasPassword)
        again.start()
        try await eventually("password loaded") { again.hasPassword }
        try await eventually("ready") { again.status == .ready }
        again.ring(reason: "after relaunch")
        try await eventually("siren on again") { try await hub.info().ringing }
        again.stop()
        try await eventually("siren off again") { try await !hub.info().ringing }

        // Remember off: the stored password is removed; Forget clears everything
        #expect(await again.connect(host: "127.0.0.1:8443", email: "me@example.com", password: "", remember: false) == nil)
        #expect(store.password(account: "me@example.com") == nil)
        again.forget()
        #expect(camera.settings.tapo == TapoSettings())
        #expect(!again.hasPassword)
        #expect(again.status == .off)
    }
}
