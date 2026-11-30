// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import NotifyMotion

/// "Remember the login in the Keychain" for the camera (a memory store stands in for the Keychain).
@MainActor @Suite struct CameraLoginTests {
    func makeCamera(_ logins: PasswordStore, settings: URL? = nil) -> (CameraController, URL) {
        let file = settings ?? FileManager.default.temporaryDirectory
            .appending(path: "login-\(UUID().uuidString)", directoryHint: .isDirectory).appending(path: "settings.json")
        return (CameraController(store: SettingsStore(fileURL: file), logins: logins), file)
    }

    func eventually(_ cond: () -> Bool) async throws {
        for _ in 0..<40 where !cond() { try await Task.sleep(for: .milliseconds(25)) }
    }

    @Test func itemRoundTrips() {
        let c = RTSPCredentials(username: "admin", password: "p\"a:s@s/w\\ord")
        #expect(CameraLoginItem.decode(CameraLoginItem.encode(c)) == c)
        #expect(CameraLoginItem.decode("garbage") == nil)
        #expect(CameraLoginItem.decode(#"{"username":"","password":"x"}"#) == nil)
        // an item saved by an earlier build (JSONValue encoding) still reads
        #expect(CameraLoginItem.decode(#"{"password":"p\"w","username":"admin"}"#) == RTSPCredentials(username: "admin", password: "p\"w"))
    }

    let ssURL = "rtsp://127.0.0.1:9/stream?cameraNum=0&vcodec=h264"

    /// No Getting Started guide any more (simplification Batch 5): a first launch asks for the camera at once.
    @Test func aFirstLaunchShowsTheLoginSheet() {
        let (camera, _) = makeCamera(MemoryPasswordStore())
        #expect(!camera.showLogin)
        camera.startAtLaunch()
        #expect(camera.showLogin && camera.state == .idle)
    }

    @Test func rememberSavesForgetDeletes() async throws {
        let logins = MemoryPasswordStore()
        let (camera, file) = makeCamera(logins)
        camera.login(url: ssURL, apiKey: " API_SeCrEt ", remember: true)
        #expect(camera.loginError == nil && !camera.showLogin)
        try await eventually { logins.password(account: CameraLoginItem.account) != nil }
        #expect(camera.settings.rtsp.rememberLogin)
        #expect(CameraLoginItem.decode(logins.password(account: CameraLoginItem.account) ?? "")
            == RTSPCredentials(username: "", password: "API_SeCrEt", kind: .urlKey))

        // settings.json holds the flag, never the key
        try await eventually { (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self).contains("rememberLogin") } ?? false }
        let json = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        #expect(!json.contains("SeCrEt") && !json.contains("auth"))

        // next launch: read back
        let (again, _) = makeCamera(logins, settings: file)
        #expect(await again.loadRememberedLogin())

        // Forget: item gone, next launch asks
        again.forgetRememberedLogin()
        try await eventually { logins.password(account: CameraLoginItem.account) == nil }
        #expect(logins.password(account: CameraLoginItem.account) == nil)
        #expect(!again.settings.rtsp.rememberLogin)
        #expect(await !again.loadRememberedLogin())
        camera.stopSources(); again.stopSources() // stop the RTSP attempts (never connect to a real camera here)
    }

    @Test func securitySpyKeyItemRoundTrips() {
        let key = RTSPCredentials(username: "", password: "API_abc", kind: .urlKey)
        #expect(CameraLoginItem.encode(key) == #"{"kind":"urlKey","password":"API_abc","username":""}"#)
        #expect(CameraLoginItem.decode(CameraLoginItem.encode(key)) == key)
        #expect(CameraLoginItem.decode(#"{"kind":"urlKey","password":"","username":""}"#) == nil)
    }

    /// Pasting the URL Generator's whole URL: the key is used, remembered only in the (memory) Keychain,
    /// and never reaches settings.json.
    @Test func pastedSecuritySpyURLKeepsTheKeyOutOfSettings() async throws {
        let logins = MemoryPasswordStore()
        let (camera, file) = makeCamera(logins)
        camera.login(url: "rtsp://127.0.0.1:9/stream?cameraNum=0&vcodec=h264&auth=API_SeCrEtKeY", apiKey: "", remember: true)
        #expect(camera.loginError == nil)
        #expect(camera.settings.rtsp.url == "rtsp://127.0.0.1:9/stream?cameraNum=0&vcodec=h264")
        try await eventually { logins.password(account: CameraLoginItem.account) != nil }
        #expect(CameraLoginItem.decode(logins.password(account: CameraLoginItem.account) ?? "")
            == RTSPCredentials(username: "", password: "API_SeCrEtKeY", kind: .urlKey))

        try await eventually { (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self).contains("cameraNum") } ?? false }
        let json = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        #expect(!json.contains("SeCrEtKeY"))
        #expect(!json.contains("auth"))

        let (again, _) = makeCamera(logins, settings: file)
        #expect(await again.loadRememberedLogin())
        camera.stopSources(); again.stopSources()
    }

    /// Only SecuritySpy re-streams, and only with a key (in the field or left in the pasted URL).
    @Test func onlySecuritySpyWithAKey() async throws {
        let logins = MemoryPasswordStore()
        let (camera, file) = makeCamera(logins)
        camera.showLoginSheet()

        camera.login(url: ssURL, apiKey: "  ")
        #expect(camera.loginError != nil && camera.showLogin)

        // a camera's own URL and login: not any more
        camera.login(url: "rtsp://admin:pw@127.0.0.1:9/Streaming/Channels/101", apiKey: "API_x")
        #expect(camera.loginError == RTSPURLError.notSecuritySpy.errorDescription && camera.showLogin)
        #expect(camera.settings.rtsp.url == RTSPURL.defaultMain)

        camera.login(url: "rtsp://127.0.0.1:9/stream?cameraNum=1&vcodec=h264", apiKey: " API_FieldKey ", remember: true)
        #expect(camera.loginError == nil && !camera.showLogin)
        #expect(camera.settings.rtsp.url == "rtsp://127.0.0.1:9/stream?cameraNum=1&vcodec=h264")
        try await eventually { logins.password(account: CameraLoginItem.account) != nil }

        // key left in the pasted URL, field empty
        camera.login(url: "rtsp://127.0.0.1:9/stream?cameraNum=2&auth=API_InURL", apiKey: "")
        #expect(camera.loginError == nil)
        #expect(camera.settings.rtsp.url == "rtsp://127.0.0.1:9/stream?cameraNum=2")
        try await eventually { logins.password(account: CameraLoginItem.account) == nil }   // Remember off this time

        // Settings → Camera: the same rule for the stream URL
        #expect(throws: RTSPURLError.notSecuritySpy) { try camera.applyStreamURL("rtsp://127.0.0.1:9/live") }
        try camera.applyStreamURL("rtsp://127.0.0.1:9/stream?cameraNum=2&width=640")
        #expect(camera.settings.rtsp.url == "rtsp://127.0.0.1:9/stream?cameraNum=2&width=640")

        try await eventually { (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self).contains("width=640") } ?? false }
        let json = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        #expect(!json.contains("API_"))
        camera.stopSources()
    }

    /// A camera login remembered before SecuritySpy-only can't be used: it is deleted and the sheet asks.
    @Test func anOldRememberedCameraLoginIsDeleted() async throws {
        let logins = MemoryPasswordStore()
        try logins.save(CameraLoginItem.encode(RTSPCredentials(username: "admin", password: "old")), account: CameraLoginItem.account)
        let (camera, _) = makeCamera(logins)
        camera.updateSettings { $0.rtsp.rememberLogin = true }
        #expect(await !camera.loadRememberedLogin())
        #expect(!camera.settings.rtsp.rememberLogin)
        try await eventually { logins.password(account: CameraLoginItem.account) == nil }
        #expect(logins.password(account: CameraLoginItem.account) == nil)
    }

    @Test func recognisesSecuritySpyURLs() {
        #expect(RTSPURL.looksLikeSecuritySpy("rtsp://localhost:8000/stream?cameraNum=0&vcodec=h264"))
        #expect(RTSPURL.looksLikeSecuritySpy("rtsp://h:8000/++stream?cameranum=3"))
        #expect(RTSPURL.looksLikeSecuritySpy(RTSPURL.defaultMain))
        #expect(!RTSPURL.looksLikeSecuritySpy("rtsp://192.168.31.65:554/Streaming/Channels/101"))
    }

    @Test func loggingInWithoutRememberDeletesAnOldItem() async throws {
        let logins = MemoryPasswordStore()
        let (camera, _) = makeCamera(logins)
        camera.login(url: ssURL, apiKey: "one", remember: true)
        try await eventually { logins.password(account: CameraLoginItem.account) != nil }
        camera.login(url: ssURL, apiKey: "two", remember: false)
        try await eventually { logins.password(account: CameraLoginItem.account) == nil }
        #expect(logins.password(account: CameraLoginItem.account) == nil)
        #expect(!camera.settings.rtsp.rememberLogin)
        camera.stopSources()
    }

    @Test func oldSettingsDontRemember() throws {
        let s = try SettingsStore.decode(Data(#"{"schemaVersion":2,"rtsp":{"url":"rtsp://10.0.0.2:8000/stream?cameraNum=0"}}"#.utf8))
        #expect(!s.rtsp.rememberLogin)
    }
}

/// NOTIFYMOTION_DEBUG_RTSP_URL must not replace the real camera in settings.json (it did once).
@MainActor @Suite struct DebugStreamTests {
    @Test func testURLStaysInMemory() async throws {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "debugurl-\(UUID().uuidString)", directoryHint: .isDirectory).appending(path: "settings.json")
        let real = "rtsp://192.0.2.10:8000/stream?cameraNum=3"
        let first = CameraController(store: SettingsStore(fileURL: file), logins: MemoryPasswordStore())
        first.updateSettings { $0.rtsp.url = real }
        try await waitForFile(file) { $0.rtsp.url == real }

        let camera = CameraController(store: SettingsStore(fileURL: file), logins: MemoryPasswordStore())
        #expect(!camera.useDebugStream("rtsp://testuser:testpass@127.0.0.1:9/Streaming/Channels/101")) // SecuritySpy only
        #expect(camera.useDebugStream("rtsp://127.0.0.1:9/stream?cameraNum=0&auth=TESTKEY123"))
        #expect(camera.settings.rtsp.url == "rtsp://127.0.0.1:9/stream?cameraNum=0")
        // another change in the session saves the file, with the real camera in it
        camera.updateSettings { $0.detection.fps = 7 }
        try await waitForFile(file) { $0.detection.fps == 7 }
        let saved = SettingsStore(fileURL: file).load()
        #expect(saved.rtsp.url == real)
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
