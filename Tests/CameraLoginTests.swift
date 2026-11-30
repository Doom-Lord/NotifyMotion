// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import NotifyMotion

/// The SecuritySpy URL is saved whole, `auth=<token>` included (2026-11-30): a launch with a token
/// connects, without one the login sheet asks.
@MainActor @Suite struct CameraLoginTests {
    func tempFile() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "login-\(UUID().uuidString)", directoryHint: .isDirectory).appending(path: "settings.json")
    }

    func makeCamera(_ legacy: FakeLegacyKey = FakeLegacyKey(), settings: URL? = nil, useSavedLogin: Bool = true) -> (CameraController, URL) {
        let file = settings ?? tempFile()
        return (CameraController(store: SettingsStore(fileURL: file), legacyKey: legacy.key, useSavedLogin: useSavedLogin), file)
    }

    func eventually(_ cond: () -> Bool) async throws {
        for _ in 0..<40 where !cond() { try await Task.sleep(for: .milliseconds(25)) }
    }

    func json(_ file: URL) -> String {
        (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    // 127.0.0.1:9 (discard): nothing answers, so nothing ever connects to a real camera here
    let ssURL = "rtsp://127.0.0.1:9/stream?cameraNum=0&vcodec=h264"
    let token = RTSPCredentials(username: "", password: "API_SeCrEt", kind: .urlKey)

    /// No Getting Started guide (simplification Batch 5): a first launch asks for the camera at once.
    @Test func aFirstLaunchShowsTheLoginSheet() {
        let (camera, _) = makeCamera()
        #expect(!camera.showLogin)
        camera.startAtLaunch()
        #expect(camera.showLogin && camera.state == .idle)
    }

    @Test func loginSavesTheWholeURLAndTheNextLaunchConnects() async throws {
        let (camera, file) = makeCamera()
        camera.login(url: " \(ssURL)&auth=API_SeCrEt ")
        #expect(camera.loginError == nil && !camera.showLogin)
        #expect(camera.settings.rtsp.url == ssURL && camera.settings.rtsp.key == token)
        #expect(camera.sourceName == "127.0.0.1")
        try await eventually { json(file).contains("auth=API_SeCrEt") }
        #expect(json(file).contains("cameraNum=0&vcodec=h264&auth=API_SeCrEt"))
        camera.stopSources()

        // next launch: straight to the stream, no sheet, no Keychain
        let legacy = FakeLegacyKey()
        let (again, _) = makeCamera(legacy, settings: file)
        #expect(again.settings.rtsp.key == token)
        again.startAtLaunch()
        #expect(!again.showLogin && again.sourceName == "127.0.0.1")
        #expect(legacy.readCount == 0)
        again.stopSources()
    }

    /// The app as unit-test host reads the owner's real settings.json: it never connects with it (and shows
    /// no sheet).
    @Test func theTestHostDoesntUseTheSavedURL() throws {
        let file = tempFile()
        var s = AppSettings()
        s.rtsp.url = ssURL; s.rtsp.key = token
        try SettingsStore(fileURL: file).save(s)
        let (camera, _) = makeCamera(settings: file, useSavedLogin: false)
        camera.startAtLaunch()
        #expect(!camera.showLogin && camera.sourceName == "none" && camera.state == .idle)
    }

    /// Only SecuritySpy re-streams, and only with a token.
    @Test func onlySecuritySpyWithAToken() async throws {
        let (camera, file) = makeCamera()
        camera.showLoginSheet()

        camera.login(url: ssURL)
        #expect(camera.loginError?.contains("auth=") == true && camera.showLogin)
        camera.login(url: "\(ssURL)&auth=\(RTSPURL.hiddenKey)")   // hidden, but no token to keep
        #expect(camera.loginError != nil && camera.showLogin)

        // a camera's own URL and login: not any more
        camera.login(url: "rtsp://admin:pw@127.0.0.1:9/Streaming/Channels/101")
        #expect(camera.loginError == RTSPURLError.notSecuritySpy.errorDescription && camera.showLogin)
        #expect(camera.settings.rtsp.url == RTSPURL.defaultMain && camera.settings.rtsp.key == nil)

        camera.login(url: "rtsp://admin:pw@127.0.0.1:9/stream?cameraNum=1&vcodec=h264&auth=API_one")
        #expect(camera.loginError == nil && !camera.showLogin)
        #expect(camera.settings.rtsp.url == "rtsp://127.0.0.1:9/stream?cameraNum=1&vcodec=h264")
        try await eventually { json(file).contains("API_one") }
        #expect(!json(file).contains("admin") && !json(file).contains("pw@"))
        camera.stopSources()
    }

    /// The login sheet and Settings → Camera show `auth=***`: typed back (or left out) it keeps the token,
    /// a pasted one replaces it.
    @Test func hiddenTokenKeepsPastedTokenReplaces() async throws {
        let (camera, file) = makeCamera()
        camera.login(url: "\(ssURL)&auth=API_SeCrEt")
        let shown = CameraPage(camera.settings).mainURL
        #expect(shown == "\(ssURL)&auth=***")

        camera.login(url: shown)
        #expect(camera.loginError == nil && camera.settings.rtsp.key == token)

        #expect(throws: RTSPURLError.notSecuritySpy) { try camera.applyStreamURL("rtsp://127.0.0.1:9/live") }
        try camera.applyStreamURL("rtsp://127.0.0.1:9/stream?cameraNum=2&width=640&auth=***")
        #expect(camera.settings.rtsp.url == "rtsp://127.0.0.1:9/stream?cameraNum=2&width=640")
        #expect(camera.settings.rtsp.key == token)
        try camera.applyStreamURL("rtsp://127.0.0.1:9/stream?cameraNum=2")
        #expect(camera.settings.rtsp.key == token)

        try camera.applyStreamURL("rtsp://127.0.0.1:9/stream?cameraNum=3&auth=NewToken42")
        #expect(camera.settings.rtsp.key?.password == "NewToken42")
        try await eventually { json(file).contains("cameraNum=3&auth=NewToken42") }
        #expect(!json(file).contains("SeCrEt"))
        camera.stopSources()
    }

    @Test func recognisesSecuritySpyURLs() {
        #expect(RTSPURL.looksLikeSecuritySpy("rtsp://localhost:8000/stream?cameraNum=0&vcodec=h264"))
        #expect(RTSPURL.looksLikeSecuritySpy("rtsp://h:8000/++stream?cameranum=3"))
        #expect(RTSPURL.looksLikeSecuritySpy(RTSPURL.defaultMain))
        #expect(!RTSPURL.looksLikeSecuritySpy("rtsp://192.168.31.65:554/Streaming/Channels/101"))
    }
}

/// One-time move of a key an older build remembered in the Keychain into settings.json (2026-11-30).
@MainActor @Suite struct RememberedKeyMigrationTests {
    private final class Token {}

    func fixtureFile(_ name: String) throws -> URL {
        let src = try #require(Bundle(for: Token.self).url(forResource: name, withExtension: "json"))
        let dir = FileManager.default.temporaryDirectory.appending(path: "migrate-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "settings.json")
        try FileManager.default.copyItem(at: src, to: file)
        return file
    }

    func camera(_ file: URL, _ legacy: FakeLegacyKey) -> CameraController {
        CameraController(store: SettingsStore(fileURL: file), legacyKey: legacy.key, useSavedLogin: true)
    }

    func eventually(_ cond: () -> Bool) async throws {
        for _ in 0..<80 where !cond() { try await Task.sleep(for: .milliseconds(25)) }
    }

    func json(_ file: URL) -> String {
        (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    @Test func aRememberedKeyMovesIntoSettings() async throws {
        let file = try fixtureFile("settings_v5_remembered")
        let legacy = FakeLegacyKey(#"{"kind":"urlKey","password":"API_FromKeychain","username":""}"#)
        let first = camera(file, legacy)
        #expect(first.settings.rtsp.legacyRememberLogin && first.settings.rtsp.key == nil)
        first.startAtLaunch()
        try await eventually { legacy.deleteCount == 1 }
        #expect(legacy.readCount == 1 && legacy.stored == nil)
        #expect(!first.showLogin && first.sourceName == "127.0.0.1")
        #expect(first.settings.rtsp.key == RTSPCredentials(username: "", password: "API_FromKeychain", kind: .urlKey))
        first.stopSources()

        // the file has the whole URL and no flag (deleted only after it was saved)
        let out = json(file)
        #expect(out.contains("cameraNum=0&vcodec=h264&acodec=none&auth=API_FromKeychain"))
        #expect(!out.contains("rememberLogin"))
        #expect(out.contains("Gate"))

        // next launch: never reads the Keychain again
        let again = FakeLegacyKey()
        let second = camera(file, again)
        second.startAtLaunch()
        #expect(!second.showLogin && again.readCount == 0)
        second.stopSources()
    }

    /// A camera's own login from before SecuritySpy-only, or nothing at all: deleted, flag gone, sheet asks.
    @Test(arguments: [#"{"password":"old","username":"admin"}"#, "garbage", nil])
    func anUnusableItemLeavesTheLoginSheet(_ item: String?) async throws {
        let file = try fixtureFile("settings_v5_remembered")
        let legacy = FakeLegacyKey(item)
        let c = camera(file, legacy)
        c.startAtLaunch()
        try await eventually { c.showLogin }
        #expect(c.showLogin && c.settings.rtsp.key == nil && !c.settings.rtsp.legacyRememberLogin)
        try await eventually { legacy.deleteCount == 1 }
        #expect(legacy.readCount == 1 && legacy.stored == nil)
        try await eventually { !json(file).contains("rememberLogin") }
        #expect(!json(file).contains("rememberLogin") && !json(file).contains("admin"))
    }

    /// Schema 4 (`rememberLogin: true`, a direct camera URL) with nothing in the Keychain: login sheet as today.
    @Test func aV4FileWithoutAKeyAsks() async throws {
        let file = try fixtureFile("settings_v4")
        let legacy = FakeLegacyKey()
        let c = camera(file, legacy)
        #expect(c.settings.rtsp.url == RTSPURL.defaultMain)
        c.startAtLaunch()
        try await eventually { c.showLogin }
        #expect(c.showLogin && legacy.readCount == 1)
    }

    /// A file that never remembered a key: the Keychain is never read.
    @Test func noFlagNoKeychain() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "nokey-\(UUID().uuidString).json")
        try Data(#"{"schemaVersion":5,"rtsp":{"url":"rtsp://localhost:8000/stream?cameraNum=0"}}"#.utf8).write(to: file)
        let legacy = FakeLegacyKey(#"{"kind":"urlKey","password":"API_x","username":""}"#)
        let c = camera(file, legacy)
        c.startAtLaunch()
        try await Task.sleep(for: .milliseconds(100))
        #expect(c.showLogin && legacy.readCount == 0 && legacy.deleteCount == 0)
    }

    @Test func decodesOnlySecuritySpyKeys() {
        #expect(LegacyCameraKey.decode(#"{"kind":"urlKey","password":"API_abc","username":""}"#)
            == RTSPCredentials(username: "", password: "API_abc", kind: .urlKey))
        #expect(LegacyCameraKey.decode(#"{"kind":"urlKey","password":"","username":""}"#) == nil)
        #expect(LegacyCameraKey.decode(#"{"password":"p","username":"admin"}"#) == nil)
        #expect(LegacyCameraKey.decode("garbage") == nil)
    }
}

/// NOTIFYMOTION_DEBUG_RTSP_URL must not replace the real camera in settings.json (it did once).
@MainActor @Suite struct DebugStreamTests {
    @Test func testURLStaysInMemory() async throws {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "debugurl-\(UUID().uuidString)", directoryHint: .isDirectory).appending(path: "settings.json")
        let real = "rtsp://192.0.2.10:8000/stream?cameraNum=3"
        let realKey = RTSPCredentials(username: "", password: "RealToken", kind: .urlKey)
        let first = CameraController(store: SettingsStore(fileURL: file), legacyKey: .none)
        first.updateSettings { $0.rtsp.url = real; $0.rtsp.key = realKey }
        try await waitForFile(file) { $0.rtsp.url == real }

        let camera = CameraController(store: SettingsStore(fileURL: file), legacyKey: .none)
        #expect(!camera.useDebugStream("rtsp://testuser:testpass@127.0.0.1:9/Streaming/Channels/101")) // SecuritySpy only
        #expect(camera.useDebugStream("rtsp://127.0.0.1:9/stream?cameraNum=0&auth=TESTKEY123"))
        #expect(camera.settings.rtsp.url == "rtsp://127.0.0.1:9/stream?cameraNum=0")
        // another change in the session saves the file, with the real camera in it
        camera.updateSettings { $0.detection.fps = 7 }
        try await waitForFile(file) { $0.detection.fps == 7 }
        let saved = SettingsStore(fileURL: file).load()
        #expect(saved.rtsp.url == real && saved.rtsp.key == realKey)
        #expect(saved.detection.fps == 7)
        let json = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        #expect(!json.contains("127.0.0.1"))
        #expect(!json.contains("TESTKEY123"))

        // picking a URL in Settings → Camera is the user's choice: that one is saved
        try camera.applyStreamURL("rtsp://192.0.2.20:8000/stream?cameraNum=1")
        camera.stopSources()   // it reconnects; don't leave a connection thread allocating during other suites
        try await waitForFile(file) { $0.rtsp.url == "rtsp://192.0.2.20:8000/stream?cameraNum=1" }
    }

    private func waitForFile(_ file: URL, _ cond: (AppSettings) -> Bool) async throws {
        for _ in 0..<40 where !cond(SettingsStore(fileURL: file).load()) { try await Task.sleep(for: .milliseconds(25)) }
        #expect(cond(SettingsStore(fileURL: file).load()))
    }
}
