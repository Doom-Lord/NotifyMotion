// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation
import Synchronization
import Testing
@testable import NotifyMotion

/// End-to-end RTSP tests against tools/rtsp_test_server/server.py on localhost.
/// Enabled only while that server runs (start it with
/// `python3 tools/rtsp_test_server/server.py --sub work/sub.264 --url-key TESTKEY123`).
/// Uses the server's throwaway TEST credentials, not a camera login.
enum TestRTSPServer {
    static let main = "rtsp://127.0.0.1:8554/Streaming/Channels/101"
    static let credentials = RTSPCredentials(username: "testuser", password: "testpass")

    static var isRunning: Bool { tcpConnect(port: 8554, send: nil) }
    /// Second instance: H.265, parameter sets only in-band (`--port 8564 --control-port 8565 --main work/main.265 --no-sprop`).
    static let hevcMain = "rtsp://127.0.0.1:8564/Streaming/Channels/101"
    static var hevcIsRunning: Bool { tcpConnect(port: 8564, send: nil) }

    @discardableResult
    static func control(_ command: String) -> Bool { tcpConnect(port: 8555, send: command + "\n") }

    static func tcpConnect(port: UInt16, send: String?) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
        if ok, let send { _ = send.withCString { Darwin.send(fd, $0, strlen($0), 0) } }
        return ok
    }
}

/// Collects states from a source's callback.
final class StateLog: Sendable {
    private let states = Mutex<[(ContinuousClock.Instant, SourceState)]>([])
    func append(_ s: SourceState) { states.withLock { $0.append((.now, s)) } }
    var all: [SourceState] { states.withLock { $0.map(\.1) } }
    var last: SourceState? { all.last }

    func wait(timeout: Double, until predicate: @escaping (SourceState) -> Bool) async -> Bool {
        let end = ContinuousClock.now + .milliseconds(Int(timeout * 1000))
        while ContinuousClock.now < end {
            if let s = last, predicate(s) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
}

@Suite("RTSP against local test server", .serialized, .enabled(if: TestRTSPServer.isRunning))
struct RTSPIntegrationTests {
    func makeSource(_ url: String = TestRTSPServer.main, credentials: RTSPCredentials? = TestRTSPServer.credentials) -> (RTSPSource, FrameHub, StateLog) {
        let hub = FrameHub(name: "test")
        let source = RTSPSource(options: .init(url: url, credentials: credentials), hub: hub)
        let log = StateLog()
        source.start { log.append($0) }
        return (source, hub, log)
    }

    @Test func goesLiveWithin3SecondsAndDecodes() async throws {
        let start = ContinuousClock.now
        let (source, hub, log) = makeSource()
        defer { source.stop() }
        #expect(await log.wait(timeout: 3) { $0 == .live })
        let elapsed = (ContinuousClock.now - start).seconds
        #expect(elapsed < 3, "live after \(elapsed) s")
        try await Task.sleep(for: .seconds(2))
        let stats = hub.stats()
        #expect(stats.width == 1280 && stats.height == 720)
        #expect(stats.fps > 20 && stats.fps < 30, "fps \(stats.fps)")
        #expect(log.all.first == .connecting)
    }

    @Test(.enabled(if: TestRTSPServer.hevcIsRunning))
    func hevcWithInBandParameterSets() async throws {
        let (source, hub, log) = makeSource(TestRTSPServer.hevcMain)
        defer { source.stop() }
        #expect(await log.wait(timeout: 4) { $0 == .live })
        try await Task.sleep(for: .seconds(1))
        #expect(hub.stats().width == 1280 && hub.stats().fps > 20)
    }

    @Test func wrongPasswordFailsAtOnceWithoutRetrying() async {
        let (source, _, log) = makeSource(credentials: RTSPCredentials(username: "testuser", password: "wrong"))
        defer { source.stop() }
        #expect(await log.wait(timeout: 4) { $0 == .failed(.authenticationFailed) })
        #expect(!log.all.contains { if case .reconnecting = $0 { true } else { false } })
    }

    @Test func missingCredentialsIsAnAuthFailure() async {
        let (source, _, log) = makeSource(credentials: nil)
        defer { source.stop() }
        #expect(await log.wait(timeout: 4) { $0 == .failed(.authenticationFailed) })
    }

    @Test func stalledStreamReconnectsAndRecovers() async {
        let (source, hub, log) = makeSource()
        defer { source.stop() }
        #expect(await log.wait(timeout: 3) { $0 == .live })
        TestRTSPServer.control("stall 7") // like pulling the cable: socket stays open, no data
        #expect(await log.wait(timeout: 8) { if case .reconnecting = $0 { true } else { false } })
        #expect(hub.latest == nil) // hub reset while reconnecting
        #expect(await log.wait(timeout: 15) { $0 == .live })
        #expect(hub.latest != nil)
    }

    @Test func cameraDownBacksOffThenRecovers() async {
        let (source, _, log) = makeSource()
        defer { source.stop() }
        #expect(await log.wait(timeout: 3) { $0 == .live })
        TestRTSPServer.control("down 4")
        #expect(await log.wait(timeout: 12) { $0 == .live && log.all.contains { if case .reconnecting(let a, _, _) = $0 { a >= 2 } else { false } } })
        let attempts = log.all.compactMap { if case .reconnecting(let a, let d, _) = $0 { (a, d) } else { nil } }
        #expect(attempts.first?.0 == 1 && attempts.first?.1 == 1)
        #expect(attempts.dropFirst().first?.1 == 2)
    }

    @Test func stopIsQuickAndSilent() async throws {
        let (source, _, log) = makeSource()
        #expect(await log.wait(timeout: 3) { $0 == .live })
        source.stop()
        let count = log.all.count
        try await Task.sleep(for: .seconds(1))
        #expect(log.all.count == count)
    }

    /// What the app connects to: SecuritySpy's re-stream path with the API key as `auth=` (server started with
    /// `--url-key TESTKEY123`), main and second camera.
    @Test func securitySpyPathWithKey() async throws {
        let key = RTSPCredentials(username: "", password: "TESTKEY123", kind: .urlKey)
        let (source, hub, log) = makeSource("rtsp://127.0.0.1:8554/stream?cameraNum=0&vcodec=h264&acodec=none", credentials: key)
        defer { source.stop() }
        #expect(await log.wait(timeout: 3) { $0 == .live })
        try await Task.sleep(for: .seconds(1))
        #expect(hub.stats().width == 1280)

        let (wrong, _, wrongLog) = makeSource("rtsp://127.0.0.1:8554/stream?cameraNum=0",
                                              credentials: RTSPCredentials(username: "", password: "WRONG", kind: .urlKey))
        defer { wrong.stop() }
        #expect(await wrongLog.wait(timeout: 4) { $0 == .failed(.authenticationFailed) })

        let second = await RTSPSource.probe(url: "rtsp://127.0.0.1:8554/stream?cameraNum=1&width=640", credentials: key)
        if case .success(let r) = second { #expect(r.width == 640 && r.height == 360) }
    }

    @Test func subStreamProbe() async {
        let sub = "rtsp://127.0.0.1:8554/Streaming/Channels/102"
        let result = await RTSPSource.probe(url: sub, credentials: TestRTSPServer.credentials)
        // The server is normally started with --sub (640×360); without it the probe must fail cleanly.
        switch result {
        case .success(let r): #expect(r.width == 640 && r.height == 360)
        case .failure(let f): #expect(f != .authenticationFailed)
        }
        let missing = await RTSPSource.probe(url: "rtsp://127.0.0.1:8554/Streaming/Channels/999",
                                             credentials: TestRTSPServer.credentials, timeout: 3)
        #expect(throws: SourceFailure.self) { try missing.get() }
    }
}
