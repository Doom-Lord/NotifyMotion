// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import NotifyMotion

func makePixelBuffer(width: Int = 64, height: Int = 36) -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pb)
    return pb!
}

@Suite("FrameHub")
struct FrameHubTests {
    @Test func keepsOnlyLatestFrameAndCounts() {
        let hub = FrameHub(name: "t")
        #expect(hub.latest == nil)
        let t0 = ContinuousClock.now
        for i in 0..<5 {
            hub.publish(Frame(pixelBuffer: makePixelBuffer(width: 10 + i), receivedAt: t0 + .milliseconds(40 * i)))
        }
        #expect(hub.latest?.width == 14)
        let stats = hub.stats(now: t0 + .milliseconds(170))
        #expect(hub.publishedCount == 5)
        #expect(stats.fps == 25)
        #expect(stats.width == 14 && stats.height == 36)
    }

    /// The 2 Hz stats loop republishes only when something shown changes: fps is rounded to 0.1, so a
    /// steady stream with a little jitter gives equal stats.
    @Test func statsRoundFPSSoSteadyStreamsCompareEqual() {
        let hub = FrameHub(name: "t")
        let t0 = ContinuousClock.now
        for i in 0..<20 { hub.publish(Frame(pixelBuffer: makePixelBuffer(width: 20), receivedAt: t0 + .milliseconds(67 * i))) }
        let a = hub.stats(now: t0 + .milliseconds(67 * 19 + 10))
        #expect(a.fps == 14.9) // 1 / 0.067 s = 14.925…
        hub.publish(Frame(pixelBuffer: makePixelBuffer(width: 20), receivedAt: t0 + .milliseconds(67 * 20 + 1)))
        let b = hub.stats(now: t0 + .milliseconds(67 * 20 + 10))
        #expect(a == b)
    }

    @Test func streamDropsOlderFramesWhenConsumerIsBusy() async {
        let hub = FrameHub(name: "t")
        let stream = hub.frames()
        for i in 0..<10 { hub.publish(Frame(pixelBuffer: makePixelBuffer(width: 100 + i))) }
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        #expect(first?.width == 109) // the 9 older frames were dropped, not queued
        hub.publish(Frame(pixelBuffer: makePixelBuffer(width: 200)))
        #expect(await iterator.next()?.width == 200)
    }

    @Test func observersRunPerFrameAndCanBeRemoved() {
        let hub = FrameHub(name: "t")
        let count = Counter()
        let id = hub.observe { _ in count.increment() }
        hub.publish(Frame(pixelBuffer: makePixelBuffer()))
        hub.publish(Frame(pixelBuffer: makePixelBuffer()))
        hub.removeObserver(id)
        hub.publish(Frame(pixelBuffer: makePixelBuffer()))
        #expect(count.value == 2)
    }

    @Test func resetClearsLatest() {
        let hub = FrameHub(name: "t")
        hub.publish(Frame(pixelBuffer: makePixelBuffer()))
        hub.reset()
        #expect(hub.latest == nil)
        #expect(hub.stats().fps == 0)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func increment() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

@Suite("RateMeter")
struct RateMeterTests {
    @Test func steadyRate() {
        var m = RateMeter()
        let t0 = ContinuousClock.now
        for i in 0..<100 { m.record(t0 + .milliseconds(33 * i)) }
        let r = m.rate(now: t0 + .milliseconds(33 * 99))
        #expect(abs(r - 1000.0 / 33.0) < 0.1)
    }

    @Test func zeroWhenStalledOrTooFew() {
        var m = RateMeter()
        let t0 = ContinuousClock.now
        #expect(m.rate(now: t0) == 0)
        m.record(t0)
        #expect(m.rate(now: t0) == 0)
        m.record(t0 + .milliseconds(100))
        #expect(m.rate(now: t0 + .seconds(5)) == 0)
    }
}

@Suite("RTSP URLs and credentials")
struct RTSPURLTests {
    /// A plain RTSP URL (capture layer; the app itself connects only to SecuritySpy re-streams).
    let plain = "rtsp://192.168.31.65:554/Streaming/Channels/101"

    @Test func injectsPercentEncodedCredentials() {
        let url = RTSPURL.withCredentials(plain, RTSPCredentials(username: "admin", password: "p@ss:w/rd%1"))
        #expect(url == "rtsp://admin:p%40ss%3Aw%2Frd%251@192.168.31.65:554/Streaming/Channels/101")
    }

    @Test func replacesExistingUserInfo() {
        let url = RTSPURL.withCredentials("rtsp://old:secret@cam.local/live", RTSPCredentials(username: "u", password: "p"))
        #expect(url == "rtsp://u:p@cam.local/live")
    }

    @Test func noCredentialsLeavesURLUnchanged() {
        #expect(RTSPURL.withCredentials(plain, nil) == plain)
    }

    @Test func redactsPasswordButKeepsUser() {
        let url = RTSPURL.withCredentials(plain, RTSPCredentials(username: "admin", password: "hunter2!"))
        let red = RTSPURL.redacted(url)
        #expect(red == "rtsp://admin:***@192.168.31.65:554/Streaming/Channels/101")
        #expect(!red.contains("hunter2"))
    }

    /// The redacted log form straight from URL + login matches redacting the full URL.
    @Test func redactsWithoutBuildingThePasswordURL() {
        let c = RTSPCredentials(username: "ad min", password: "p@ss:w/rd%1")
        for url in [plain, "rtsp://old:secret@cam.local/live"] {
            #expect(RTSPURL.redacted(url, c) == RTSPURL.redacted(RTSPURL.withCredentials(url, c)))
        }
        #expect(RTSPURL.redacted("rtsp://old:secret@cam.local/live", nil) == "rtsp://old:***@cam.local/live")
    }

    @Test func redactsInsideFreeText() {
        let text = "Could not open rtsp://admin:Secr3t@10.0.0.2/x and http://a:b@host"
        let red = LogRedaction.redactCredentials(in: text)
        #expect(red == "Could not open rtsp://admin:***@10.0.0.2/x and http://a:***@host")
    }

    @Test func credentialsNeverPrintPassword() {
        let c = RTSPCredentials(username: "admin", password: "topsecret")
        #expect(!"\(c)".contains("topsecret"))
        #expect(!String(reflecting: c).contains("topsecret"))
        var dumped = ""
        dump(c, to: &dumped)
        #expect(!dumped.contains("topsecret"))
    }

    @Test func sanitizeStripsCredentials() throws {
        let (url, embedded) = try RTSPURL.sanitize("  rtsp://admin:pw@192.168.31.65:554/Streaming/Channels/101 ")
        #expect(url == plain)
        #expect(embedded == RTSPCredentials(username: "admin", password: "pw"))
    }

    /// SecuritySpy URL Generator output: the `auth=` key leaves the saved URL and becomes a `.urlKey` login.
    @Test func sanitizeTakesTheSecuritySpyKeyOut() throws {
        let pasted = "rtsp://localhost:8000/stream?cameraNum=0&width=1920&fps=15&vcodec=h264&acodec=none&auth=API_Abc123xyz"
        let (url, embedded) = try RTSPURL.sanitize(pasted)
        #expect(url == "rtsp://localhost:8000/stream?cameraNum=0&width=1920&fps=15&vcodec=h264&acodec=none")
        #expect(embedded == RTSPCredentials(username: "", password: "API_Abc123xyz", kind: .urlKey))
        #expect(!url.contains("API_"))

        // key first / only parameter / upper case; user:pass@ wins over the key
        #expect(try RTSPURL.sanitize("rtsp://h:8000/++stream?AUTH=k1&cameraNum=2").url == "rtsp://h:8000/++stream?cameraNum=2")
        #expect(try RTSPURL.sanitize("rtsp://h:8000/stream?auth=k1") == ("rtsp://h:8000/stream", RTSPCredentials(username: "", password: "k1", kind: .urlKey)))
        #expect(try RTSPURL.sanitize("rtsp://u:p@h/s?auth=k1").embedded == RTSPCredentials(username: "u", password: "p"))
        #expect(try RTSPURL.sanitize("rtsp://u:p@h/s?auth=k1").url == "rtsp://h/s")
        // empty key: stripped, no login
        #expect(try RTSPURL.sanitize("rtsp://h/s?a=1&auth=") == ("rtsp://h/s?a=1", nil))
    }

    @Test func keyGoesBackOnlyAtConnectTime() {
        let key = RTSPCredentials(username: "", password: "API_k&y=1", kind: .urlKey)
        let url = "rtsp://127.0.0.1:8000/stream?cameraNum=0&vcodec=h264"
        #expect(RTSPURL.withCredentials(url, key) == url + "&auth=API_k%26y%3D1")
        #expect(RTSPURL.withCredentials("rtsp://h/s", key) == "rtsp://h/s?auth=API_k%26y%3D1")
        #expect(RTSPURL.withCredentials("rtsp://h/s?", key) == "rtsp://h/s?auth=API_k%26y%3D1")
        // the full URL's own query parses back to the same key
        let back = URLComponents(string: RTSPURL.withCredentials(url, key))?.queryItems?.first { $0.name == "auth" }?.value
        #expect(back == "API_k&y=1")
        // logs: never the key
        #expect(RTSPURL.redacted(url, key) == url + "&auth=***")
        #expect(RTSPURL.redacted(url, key) == RTSPURL.redacted(RTSPURL.withCredentials(url, key)))
        #expect(!String(describing: key).contains("API_"))
        #expect(!String(reflecting: key).contains("API_"))
        #expect(!"\(Mirror(reflecting: key).children.map { "\($0.value)" })".contains("API_"))
        #expect(LogRedaction.redactCredentials(in: "Opening 'rtsp://h/s?a=1&auth=API_x9' for reading") == "Opening 'rtsp://h/s?a=1&auth=***' for reading")
        #expect(LogRedaction.redactCredentials(in: "rtsp://h/s?Auth=API_x9&b=2") == "rtsp://h/s?Auth=***&b=2")
    }

    @Test func sanitizeRejectsBadInput() {
        #expect(throws: RTSPURLError.empty) { try RTSPURL.sanitize(" ") }
        #expect(throws: RTSPURLError.notRTSP) { try RTSPURL.sanitize("http://cam/") }
        #expect(throws: RTSPURLError.missingHost) { try RTSPURL.sanitize("rtsp:///path") }
    }

    /// The app's own check: SecuritySpy re-streams only, the secret is the `auth=` key, a `user:pass@` is dropped.
    @Test func securitySpyOnly() throws {
        #expect(throws: RTSPURLError.notSecuritySpy) { try RTSPURL.sanitizeSecuritySpy(plain) }
        #expect(throws: RTSPURLError.notRTSP) { try RTSPURL.sanitizeSecuritySpy("http://h:8000/stream?cameraNum=0") }
        let (url, key) = try RTSPURL.sanitizeSecuritySpy(" rtsp://u:p@h:8000/stream?cameraNum=1&auth=API_k1 ")
        #expect(url == "rtsp://h:8000/stream?cameraNum=1")
        #expect(key == RTSPCredentials(username: "", password: "API_k1", kind: .urlKey))
        #expect(try RTSPURL.sanitizeSecuritySpy("rtsp://u:p@h:8000/stream?cameraNum=1").key == nil)
        #expect(try RTSPURL.sanitizeSecuritySpy(RTSPURL.defaultMain) == (RTSPURL.defaultMain, nil))
    }

    /// SecuritySpy's URL Generator gives `auth=<API key>` or `auth=<resource token>` (a token scoped to the one
    /// stream URL, what the owner uses since 2026-11-30): both are accepted, saved and redacted the same way.
    @Test(arguments: [
        ("API key", "rtsp://localhost:8000/stream?cameraNum=0&vcodec=h264&acodec=none&auth=API_Abc123xyz", "API_Abc123xyz"),
        ("resource token", "rtsp://localhost:8000/stream?cameraNum=0&vcodec=h264&acodec=none&auth=rt-9F2kQ7xLm_3bVz8WcN0pYh", "rt-9F2kQ7xLm_3bVz8WcN0pYh"),
    ])
    func apiKeyAndResourceTokenAreTreatedAlike(_ kind: String, _ pasted: String, _ secret: String) throws {
        let clean = "rtsp://localhost:8000/stream?cameraNum=0&vcodec=h264&acodec=none"
        let shown = clean + "&auth=***"
        let (url, key) = try RTSPURL.sanitizeSecuritySpy(pasted)
        #expect(url == clean, "\(kind)")
        #expect(key == RTSPCredentials(username: "", password: secret, kind: .urlKey), "\(kind)")

        // logs, About, error text: never the secret
        #expect(RTSPURL.redacted(pasted) == shown)
        #expect(RTSPURL.redacted(url, key) == shown)
        #expect(LogRedaction.redactCredentials(in: "[rtsp @ 0x1] Opening '\(pasted)' for reading") == "[rtsp @ 0x1] Opening '\(shown)' for reading")
        let k = try #require(key)
        for text in [String(describing: k), String(reflecting: k), "\(Mirror(reflecting: k).children.map { "\($0.value)" })"] {
            #expect(!text.contains(secret), "\(kind): \(text)")
        }
        var s = AppSettings()
        s.rtsp.url = pasted
        s = s.sanitized()
        #expect(!String(describing: s).contains(secret) && !String(reflecting: s).contains(secret))
        #expect(CameraPage(s).mainURL == shown)   // Settings → Camera shows it hidden

        // settings.json: the whole URL, back to the same key
        let json = String(decoding: try SettingsStore.encode(s), as: UTF8.self)
        #expect(json.contains(pasted.replacingOccurrences(of: "/", with: "\\/")))
        let back = try SettingsStore.decode(Data(json.utf8))
        #expect(back.rtsp.url == clean && back.rtsp.key == key)
        #expect(RTSPURL.withCredentials(back.rtsp.url, back.rtsp.key) == pasted)   // what FFmpeg gets
    }

    @Test func localNetworkHosts() {
        #expect(RTSPURL.isLocalNetworkHost("192.168.31.65"))
        #expect(RTSPURL.isLocalNetworkHost("10.1.2.3"))
        #expect(RTSPURL.isLocalNetworkHost("172.20.0.1"))
        #expect(RTSPURL.isLocalNetworkHost("cam.local"))
        #expect(!RTSPURL.isLocalNetworkHost("127.0.0.1"))
        #expect(!RTSPURL.isLocalNetworkHost("172.32.0.1"))
        #expect(!RTSPURL.isLocalNetworkHost("8.8.8.8"))
    }

    @Test func backoffSchedule() {
        #expect((1...7).map(Backoff.delay(forAttempt:)) == [1, 2, 5, 10, 30, 30, 30])
    }
}

@Suite("Annex-B → AVCC")
struct AnnexBTests {
    // H.264: AUD, SPS, PPS, IDR slice, with 4- and 3-byte start codes and a trailing zero.
    static let h264AU: [UInt8] = [0, 0, 0, 1, 0x09, 0xF0,
                                  0, 0, 0, 1, 0x67, 0x42, 0x00, 0x1F,
                                  0, 0, 1, 0x68, 0xCE, 0x38, 0x80,
                                  0, 0, 1, 0x65, 0x88, 0x84, 0x00, 0x21, 0x00]

    @Test func splitsNALUnits() {
        let units = AnnexB.nalUnits(in: Self.h264AU)
        #expect(units.map { Self.h264AU[$0].first! } == [0x09, 0x67, 0x68, 0x65])
        #expect(Array(Self.h264AU[units[3]]) == [0x65, 0x88, 0x84, 0x00, 0x21]) // trailing zero dropped
    }

    @Test func convertsH264KeyframeAndCollectsParameterSets() {
        var ps = ParameterSets(codec: .h264)
        let au = AccessUnitConverter.convert(annexB: Self.h264AU, codec: .h264, parameterSets: &ps)
        #expect(au.isKeyframe)
        #expect(au.parameterSetsChanged)
        #expect(au.avcc == [0, 0, 0, 5, 0x65, 0x88, 0x84, 0x00, 0x21])
        #expect(ps.isComplete)
        #expect(ps.ordered == [[0x67, 0x42, 0x00, 0x1F], [0x68, 0xCE, 0x38, 0x80]])

        // Same parameter sets again → not "changed"
        let again = AccessUnitConverter.convert(annexB: Self.h264AU, codec: .h264, parameterSets: &ps)
        #expect(!again.parameterSetsChanged)

        // Non-IDR slice
        let p = AccessUnitConverter.convert(annexB: [0, 0, 1, 0x41, 0x9A, 0x01], codec: .h264, parameterSets: &ps)
        #expect(!p.isKeyframe && p.avcc == [0, 0, 0, 3, 0x41, 0x9A, 0x01])
    }

    @Test func hevcNeedsVPSAndDetectsIRAP() {
        var ps = ParameterSets(codec: .hevc)
        // VPS(32)=0x40 0x01, SPS(33)=0x42 0x01, PPS(34)=0x44 0x01, IDR_W_RADL(19)=0x26 0x01, AUD(35)=0x46 0x01
        let au: [UInt8] = [0, 0, 0, 1, 0x46, 0x01, 0x50,
                           0, 0, 0, 1, 0x40, 0x01, 0x0C,
                           0, 0, 0, 1, 0x42, 0x01, 0x01,
                           0, 0, 0, 1, 0x44, 0x01, 0xC1,
                           0, 0, 0, 1, 0x26, 0x01, 0xAF, 0x09]
        let out = AccessUnitConverter.convert(annexB: au, codec: .hevc, parameterSets: &ps)
        #expect(out.isKeyframe)
        #expect(ps.isComplete && ps.ordered.count == 3)
        #expect(out.avcc == [0, 0, 0, 4, 0x26, 0x01, 0xAF, 0x09])

        var partial = ParameterSets(codec: .hevc)
        _ = AccessUnitConverter.convert(annexB: [0, 0, 1, 0x42, 0x01, 0x01, 0, 0, 1, 0x44, 0x01, 0xC1], codec: .hevc, parameterSets: &partial)
        #expect(!partial.isComplete) // no VPS yet
    }
}

@Suite("Settings")
struct SettingsTests {
    @Test func defaults() {
        let s = AppSettings()
        #expect(s.rtsp.url == "rtsp://localhost:8000/stream?cameraNum=0&vcodec=h264&acodec=none")
        #expect(s.rtsp.key == nil && !s.rtsp.legacyRememberLogin)
    }

    /// The SecuritySpy URL is saved whole, `auth=` included (2026-11-30); a `user:pass@` part never is.
    @Test func roundTripsTheTokenButNoLogin() throws {
        var s = AppSettings()
        s.rtsp.url = "rtsp://admin:hunter2@192.168.31.65:8000/stream?cameraNum=2&auth=API_SeCrEt"
        let data = try SettingsStore.encode(s)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("hunter2") && !text.contains("admin") && !text.contains("rememberLogin"))
        #expect(text.contains(#""url" : "rtsp:\/\/192.168.31.65:8000\/stream?cameraNum=2&auth=API_SeCrEt""#))
        let back = try SettingsStore.decode(data)
        #expect(back.rtsp.url == "rtsp://192.168.31.65:8000/stream?cameraNum=2")
        #expect(back.rtsp.key == RTSPCredentials(username: "", password: "API_SeCrEt", kind: .urlKey))
        #expect(try SettingsStore.decode(SettingsStore.encode(back)) == back)
    }

    @Test func missingAndUnknownKeysUseDefaults() throws {
        let json = #"{"schemaVersion":1,"source":"webcam","rtsp":{"transport":"udp","useSubStreamForDetection":false},"futureThing":42,"webcam":{"powerLineFrequency":"bogus"}}"#
        let s = try SettingsStore.decode(Data(json.utf8))
        #expect(s.rtsp == AppSettings.RTSPSettings())
        #expect(!String(decoding: try SettingsStore.encode(s), as: UTF8.self).contains("useSubStreamForDetection"))
    }

    @Test func storeSavesAtomicallyAndLoads() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SettingsStore(fileURL: dir.appending(path: "settings.json"))
        #expect(store.load() == AppSettings()) // missing file → defaults
        var s = AppSettings()
        s.rtsp.key = RTSPCredentials(username: "", password: "tok", kind: .urlKey)
        try store.save(s)
        #expect(store.load() == s)
    }

    @Test func detectionSettingsDefaultClampAndTolerateOldFiles() throws {
        #expect(AppSettings().detection.fps == 5)
        #expect(!AppSettings().detection.showDebugOverlay)
        // a Phase 1 file (no "detection" key) loads with the defaults
        let old = try SettingsStore.decode(Data(#"{"schemaVersion":1,"source":"rtsp"}"#.utf8))
        #expect(old.detection == AppSettings.DetectionSettings())
        var s = AppSettings()
        s.detection.fps = 99
        s.detection.showDebugOverlay = true
        let back = try SettingsStore.decode(SettingsStore.encode(s))
        #expect(back.detection.fps == 15)
        #expect(back.detection.showDebugOverlay)
        let partial = try SettingsStore.decode(Data(#"{"detection":{"fps":"fast"}}"#.utf8))
        #expect(partial.detection.fps == 5)
    }
}

/// The preview and the boxes pause while the main window isn't on screen (simplification Batch 4).
@MainActor @Suite("Preview visibility")
struct PreviewVisibilityTests {
    @Test func aWindowNotOnScreenReportsHiddenAndWatchingStops() {
        let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 120, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        let visibility = WindowVisibility()
        var seen: [Bool] = []
        visibility.watch(w) { seen.append($0) }
        #expect(seen == [false] && !visibility.isVisible)   // never ordered front = closed
        visibility.watch(nil) { _ in Issue.record("no window: no callback") }
        #expect(seen == [false])
    }
}
