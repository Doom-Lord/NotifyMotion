// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import NotifyMotion

private let testKey = RTSPCredentials(username: "", password: "TESTKEY123", kind: .urlKey)

@Suite struct SecuritySpyTriggerURLTests {
    @Test func buildsTriggerURLFromTheStreamURL() {
        let url = SecuritySpyTrigger.url(streamURL: "rtsp://localhost:8000/stream?cameraNum=3&vcodec=h264&acodec=none", key: testKey)
        #expect(url?.absoluteString == "http://localhost:8000/++triggermd?cameraNum=3&auth=TESTKEY123")
    }

    @Test func defaultPortWhenTheStreamURLHasNone() {
        let url = SecuritySpyTrigger.url(streamURL: "rtsp://192.168.1.5/stream?cameraNum=0", key: testKey)
        #expect(url?.absoluteString == "http://192.168.1.5:8000/++triggermd?cameraNum=0&auth=TESTKEY123")
    }

    @Test func encodesTheKey() {
        let key = RTSPCredentials(username: "", password: "a+b/c=d&e", kind: .urlKey)
        let url = SecuritySpyTrigger.url(streamURL: "rtsp://localhost:8000/stream?cameraNum=0", key: key)
        #expect(url?.absoluteString == "http://localhost:8000/++triggermd?cameraNum=0&auth=a%2Bb/c%3Dd%26e")
        let auth = URLComponents(url: url!, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems?
            .first { $0.name == "auth" }?.value?.removingPercentEncoding
        #expect(auth == "a+b/c=d&e")
    }

    @Test func nilWithoutKeyOrCamera() {
        #expect(SecuritySpyTrigger.url(streamURL: RTSPURL.defaultMain, key: nil) == nil)
        #expect(SecuritySpyTrigger.url(streamURL: RTSPURL.defaultMain,
                                       key: RTSPCredentials(username: "", password: "", kind: .urlKey)) == nil)
        #expect(SecuritySpyTrigger.url(streamURL: RTSPURL.defaultMain,
                                       key: RTSPCredentials(username: "u", password: "p", kind: .login)) == nil)
        #expect(SecuritySpyTrigger.url(streamURL: "rtsp://localhost:8000/stream", key: testKey) == nil)
    }
}

@Suite struct SecuritySpyTriggerSettingsTests {
    @Test func offByDefaultAndForOldFiles() throws {
        #expect(SoundSettings().triggerSecuritySpy == false)
        let old = try JSONDecoder().decode(SoundSettings.self, from: Data(#"{"armed":true}"#.utf8))
        #expect(old.triggerSecuritySpy == false && old.armed)
    }

    @Test func roundTripsThroughSettingsJSON() throws {
        var s = AppSettings()
        s.sound.triggerSecuritySpy = true
        let back = try SettingsStore.decode(SettingsStore.encode(s))
        #expect(back.sound.triggerSecuritySpy)
        #expect(AlarmPage(back).triggerSecuritySpy)
    }
}

/// A fake SecuritySpy web server: answers every request with `status`, records the URLs it got.
private final class FakeSecuritySpy: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var requests: [URL] = []
    private static let lock = NSLock()

    static func reset(status: Int) { lock.withLock { self.status = status; requests = [] } }
    static var seen: [URL] { lock.withLock { requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let code = Self.lock.withLock {
            if let url = request.url { Self.requests.append(url) }
            return Self.status
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1",
                                       headerFields: code == 303 ? ["Location": "/login"] : [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(code == 200 ? "The control message was received OK".utf8 : "".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeSecuritySpy.self]
        return URLSession(configuration: config)
    }
}

@Suite(.serialized) struct SecuritySpyTriggerSendTests {
    let url = SecuritySpyTrigger.url(streamURL: "rtsp://localhost:8000/stream?cameraNum=0", key: testKey)!

    @Test func okSendsOneRequest() async {
        FakeSecuritySpy.reset(status: 200)
        let outcome = await SecuritySpyTrigger(session: FakeSecuritySpy.session()).send(url, label: "Gate")
        #expect(outcome == .ok)
        #expect(FakeSecuritySpy.seen == [url])
    }

    @Test func unauthorizedIsReported() async {
        FakeSecuritySpy.reset(status: 401)
        let outcome = await SecuritySpyTrigger(session: FakeSecuritySpy.session()).send(url, label: "Gate")
        #expect(outcome == .unauthorized)
        #expect(FakeSecuritySpy.seen.count == 1)
    }

    @Test func otherStatusIsAFailure() async {
        FakeSecuritySpy.reset(status: 500)
        let outcome = await SecuritySpyTrigger(session: FakeSecuritySpy.session()).send(url, label: "Gate")
        #expect(outcome == .http(500))
    }

    @Test func outcomeLabelsNeverHoldTheKey() {
        for o in [SecuritySpyTrigger.Outcome.ok, .unauthorized, .http(500), .failed("timed out")] {
            #expect(!o.label.contains("TESTKEY123"))
        }
    }
}
