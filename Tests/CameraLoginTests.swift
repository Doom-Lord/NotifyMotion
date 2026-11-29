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

    @Test func rememberSavesForgetDeletes() async throws {
        let logins = MemoryPasswordStore()
        let (camera, file) = makeCamera(logins)
        camera.login(url: "rtsp://127.0.0.1:9/Streaming/Channels/101", username: "camuser", password: "secret", remember: true)
        try await eventually { logins.password(account: CameraLoginItem.account) != nil }
        #expect(camera.settings.rtsp.rememberLogin)
        #expect(CameraLoginItem.decode(logins.password(account: CameraLoginItem.account) ?? "")
            == RTSPCredentials(username: "camuser", password: "secret"))

        // settings.json holds the flag, never the login
        try await eventually { (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self).contains("rememberLogin") } ?? false }
        let json = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        #expect(!json.contains("secret"))
        #expect(!json.contains("camuser"))

        // next launch: read back
        let (again, _) = makeCamera(logins, settings: file)
        #expect(await again.loadRememberedLogin())
        #expect(again.lastUsername == "camuser")

        // Forget: item gone, next launch asks
        again.forgetRememberedLogin()
        try await eventually { logins.password(account: CameraLoginItem.account) == nil }
        #expect(logins.password(account: CameraLoginItem.account) == nil)
        #expect(!again.settings.rtsp.rememberLogin)
        #expect(await !again.loadRememberedLogin())
        camera.stopSources(); again.stopSources() // stop the RTSP attempts (never start a real webcam here)
    }

    @Test func loggingInWithoutRememberDeletesAnOldItem() async throws {
        let logins = MemoryPasswordStore()
        let (camera, _) = makeCamera(logins)
        camera.login(url: "rtsp://127.0.0.1:9/x", username: "camuser", password: "one", remember: true)
        try await eventually { logins.password(account: CameraLoginItem.account) != nil }
        camera.login(url: "rtsp://127.0.0.1:9/x", username: "camuser", password: "two", remember: false)
        try await eventually { logins.password(account: CameraLoginItem.account) == nil }
        #expect(logins.password(account: CameraLoginItem.account) == nil)
        #expect(!camera.settings.rtsp.rememberLogin)
        camera.stopSources()
    }

    @Test func oldSettingsDontRemember() throws {
        let s = try SettingsStore.decode(Data(#"{"schemaVersion":2,"rtsp":{"url":"rtsp://10.0.0.2:554/Streaming/Channels/101"}}"#.utf8))
        #expect(!s.rtsp.rememberLogin)
    }

    @Test func testHostDoesNotStartTheWebcam() {
        // the owner's settings may say webcam; the app as test host must not open it
        let (camera, _) = makeCamera(MemoryPasswordStore())
        camera.updateSettings { $0.source = .webcam; $0.onboardingCompleted = true }
        camera.startAtLaunch()
        #expect(camera.sourceName == "none")
        #expect(camera.state == .idle)
    }
}

/// NOTIFYMOTION_DEBUG_RTSP_URL must not replace the real camera in settings.json (it did once).
@MainActor @Suite struct DebugStreamTests {
    @Test func testURLStaysInMemory() async throws {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "debugurl-\(UUID().uuidString)", directoryHint: .isDirectory).appending(path: "settings.json")
        let real = "rtsp://192.0.2.10:554/Streaming/Channels/101"
        let first = CameraController(store: SettingsStore(fileURL: file), logins: MemoryPasswordStore())
        first.updateSettings { $0.source = .rtsp; $0.rtsp.url = real }
        try await waitForFile(file) { $0.rtsp.url == real }

        let camera = CameraController(store: SettingsStore(fileURL: file), logins: MemoryPasswordStore())
        #expect(camera.useDebugStream("rtsp://testuser:testpass@127.0.0.1:9/Streaming/Channels/101"))
        #expect(camera.settings.rtsp.url == "rtsp://127.0.0.1:9/Streaming/Channels/101")
        // another change in the session saves the file, with the real camera in it
        camera.updateSettings { $0.detection.fps = 7 }
        try await waitForFile(file) { $0.detection.fps == 7 }
        let saved = SettingsStore(fileURL: file).load()
        #expect(saved.rtsp.url == real)
        #expect(saved.detection.fps == 7)
        let json = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        #expect(!json.contains("127.0.0.1"))
        #expect(!json.contains("testpass"))

        // picking URLs in Settings → Camera is the user's choice: that one is saved
        try camera.applyStreamURLs(main: "rtsp://192.0.2.20/Streaming/Channels/101", detect: "")
        camera.stopSources()   // it reconnects; don't leave a connection thread allocating during other suites
        try await waitForFile(file) { $0.rtsp.url == "rtsp://192.0.2.20/Streaming/Channels/101" }
    }

    private func waitForFile(_ file: URL, _ cond: (AppSettings) -> Bool) async throws {
        for _ in 0..<40 where !cond(SettingsStore(fileURL: file).load()) { try await Task.sleep(for: .milliseconds(25)) }
        #expect(cond(SettingsStore(fileURL: file).load()))
    }
}
