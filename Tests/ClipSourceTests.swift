// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import AVFoundation
import CoreVideo
import Foundation
import Synchronization
import Testing
@testable import NotifyMotion

@Suite("ClipSource (Debug: dropped clip)")
struct ClipSourceTests {
    /// A 1 s, 10 fps, 320×180 H.264 clip in a temp folder.
    static func makeClip(frames: Int = 10, fps: Int32 = 10) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("test.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            #expect(adaptor.append(makePixelBuffer(width: 320, height: 180), withPresentationTime: CMTime(value: Int64(i), timescale: fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }

    @Test func playsInRealTimeAsNV12ThenLoopsAfterAGap() async throws {
        let url = try await Self.makeClip()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let hub = FrameHub(name: "clip")
        let times = Mutex<[ContinuousClock.Instant]>([])
        let formats = Mutex<Set<OSType>>([])
        hub.observe { f in
            times.withLock { $0.append(f.receivedAt) }
            formats.withLock { _ = $0.insert(CVPixelBufferGetPixelFormatType(f.pixelBuffer)) }
        }
        let states = Mutex<[SourceState]>([])
        let clip = ClipSource(url: url, hub: hub)
        #expect(clip.displayName == "test")
        clip.start { s in states.withLock { $0.append(s) } }
        // one pass ≈ 0.9 s, then a 2 s gap, then the second pass
        try await Task.sleep(for: .milliseconds(3600))
        clip.stop()
        try await Task.sleep(for: .milliseconds(200))

        let t = times.withLock { $0 }
        #expect(states.withLock { $0 } == [.connecting, .live])
        #expect(formats.withLock { $0 } == [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        #expect(t.count > 10 && t.count <= 20)   // first pass + part of the second
        let firstPass = (t[9] - t[0]).seconds
        #expect(firstPass > 0.8 && firstPass < 1.2)   // paced at 10 fps, not as fast as possible
        let gap = (t[10] - t[9]).seconds
        #expect(gap >= 2.0)   // the line tracker (1.5 s) forgets the clip's end before it restarts

        let after = times.withLock { $0.count }
        try await Task.sleep(for: .milliseconds(300))
        #expect(times.withLock { $0.count } == after)   // stopped: no more frames
    }

    @Test func notAVideoGoesToReconnectingWithAReason() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("bad.mov")
        try Data("not a movie".utf8).write(to: url)
        let states = Mutex<[SourceState]>([])
        let clip = ClipSource(url: url, hub: FrameHub(name: "bad"))
        clip.start { s in states.withLock { $0.append(s) } }
        for _ in 0..<50 where states.withLock({ $0.count }) < 2 { try await Task.sleep(for: .milliseconds(20)) }
        clip.stop()
        let s = states.withLock { $0 }
        #expect(s.first == .connecting)
        guard s.count == 2, case .reconnecting(_, _, let reason) = s[1] else {
            Issue.record("expected connecting → reconnecting, got \(s)"); return
        }
        #expect(reason.hasPrefix("can't play the clip"))
    }
}
#endif
