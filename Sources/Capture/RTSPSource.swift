// SPDX-License-Identifier: GPL-3.0-or-later
import CoreMedia
import FFmpeg
import Foundation
import Network
import Synchronization

/// A SecuritySpy re-stream over RTSP: FFmpeg demuxes (TCP only), VideoToolbox decodes.
/// Runs on its own thread, publishes every frame to the `FrameHub` it was created with and reports
/// `SourceState` through `onState` on that thread; reconnects with back-off (PRD §2.1).
final class RTSPSource: @unchecked Sendable {
    struct Options: Sendable {
        /// URL **without** credentials (as stored in settings).
        var url: String
        var credentials: RTSPCredentials?
        /// false = one attempt only (used by the detect-stream probe).
        var reconnect = true
        var openTimeout: Double = 5
        /// Max silence while streaming before we call the stream dead.
        var readTimeout: Double = 5
        /// "main" / "detect" / "probe", for logs.
        var role = "main"
    }

    let hub: FrameHub
    let options: Options
    /// For logs and the status bar. Never contains credentials.
    var displayName: String { RTSPURL.host(of: options.url) ?? "SecuritySpy" }

    private let interrupt: InterruptContext
    private let startedOnce = Atomic<Bool>(false)

    init(options: Options, hub: FrameHub) {
        self.options = options
        self.hub = hub
        self.interrupt = InterruptContext()
        FFmpegSetup.configure()
    }

    func start(onState: @escaping @Sendable (SourceState) -> Void) {
        guard !startedOnce.exchange(true, ordering: .relaxed) else { return }
        let thread = Thread { [self] in run(onState: onState) }
        thread.name = "NotifyMotion.rtsp.\(options.role)"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Idempotent. After `stop()` no more frames or states are delivered.
    func stop() {
        interrupt.stopped.store(true, ordering: .sequentiallyConsistent)
    }

    /// One flag for both: the connection loop and FFmpeg's interrupt callback.
    private var isStopped: Bool { interrupt.stopped.load(ordering: .sequentiallyConsistent) }

    // MARK: - Connection loop

    private enum SessionEnd {
        case stopped
        case failed(code: Int32, reason: String, wasLive: Bool)
    }

    private func run(onState: @escaping @Sendable (SourceState) -> Void) {
        let emit: (SourceState) -> Void = { [weak self] state in
            guard let self, !self.isStopped else { return }
            onState(state)
        }
        let redactedURL = RTSPURL.redacted(options.url, options.credentials)
        var attempt = 0
        var authFailures = 0
        var everLive = false
        emit(.connecting)
        while !isStopped {
            Log.capture.notice("rtsp[\(self.options.role, privacy: .public)]: connecting to \(redactedURL, privacy: .public) (attempt \(attempt + 1, privacy: .public))")
            let end = session(emit: emit, onLive: { everLive = true })
            guard case let .failed(code, reason, wasLive) = end, !isStopped else { break }
            hub.reset()
            if wasLive {
                attempt = 0
                authFailures = 0
            }
            Log.capture.error("rtsp[\(self.options.role, privacy: .public)]: \(reason, privacy: .public) (code \(code, privacy: .public))")

            if code == AVErr.httpUnauthorized || code == AVErr.httpForbidden {
                authFailures += 1
                // A key that never worked is simply wrong: ask again at once instead of retrying.
                // A session that was working gets 3 tries (PRD §2.1), e.g. while SecuritySpy restarts.
                if !everLive || authFailures >= 3 {
                    emit(.failed(.authenticationFailed))
                    return
                }
            } else if isUnreachable(code), let host = RTSPURL.host(of: options.url),
                      RTSPURL.isLocalNetworkHost(host), LocalNetworkProbe.isDenied(host: host, port: port) {
                Log.capture.error("rtsp: Local Network access denied for \(host, privacy: .public)")
                emit(.failed(.localNetworkDenied(host: host)))
                return
            }
            guard options.reconnect else {
                emit(.failed(.unreachable(reason)))
                return
            }
            attempt += 1
            let delay = Backoff.delay(forAttempt: attempt)
            emit(.reconnecting(attempt: attempt, retryIn: delay, reason: reason))
            sleep(seconds: delay)
        }
        Log.capture.notice("rtsp[\(self.options.role, privacy: .public)]: stopped")
    }

    private var port: UInt16 {
        UInt16(URLComponents(string: options.url)?.port ?? 554)
    }

    private func isUnreachable(_ code: Int32) -> Bool {
        [EHOSTUNREACH, ENETUNREACH, EPERM, EACCES, ENETDOWN].map(AVErr.posix).contains(code)
    }

    private func sleep(seconds: Double) {
        let end = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while !isStopped, ContinuousClock.now < end {
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    /// One connect → stream → error cycle.
    private func session(emit: (SourceState) -> Void, onLive: () -> Void) -> SessionEnd {
        var ctx: UnsafeMutablePointer<AVFormatContext>? = avformat_alloc_context()
        guard ctx != nil else { return .failed(code: AVErr.posix(ENOMEM), reason: "out of memory", wasLive: false) }
        ctx!.pointee.interrupt_callback = AVIOInterruptCB(callback: interruptCallback, opaque: Unmanaged.passUnretained(interrupt).toOpaque())

        var opts: OpaquePointer?
        av_dict_set(&opts, "rtsp_transport", "tcp", 0) // interleaved; UDP needs network.server
        av_dict_set(&opts, "timeout", String(Int(options.readTimeout * 1_000_000)), 0) // socket I/O, µs
        av_dict_set(&opts, "allowed_media_types", "video", 0) // don't even SETUP the audio track
        av_dict_set(&opts, "max_delay", "500000", 0)
        av_dict_set(&opts, "user_agent", "NotifyMotion", 0)

        let fullURL = RTSPURL.withCredentials(options.url, options.credentials)
        interrupt.arm(seconds: options.openTimeout)
        let openStart = ContinuousClock.now
        var ret = avformat_open_input(&ctx, fullURL, nil, &opts)
        av_dict_free(&opts)
        guard ret >= 0, let ctx else {
            if ctx != nil { avformat_close_input(&ctx) }
            return isStopped ? .stopped : .failed(code: ret, reason: describe(ret, opening: true), wasLive: false)
        }
        var ctxVar: UnsafeMutablePointer<AVFormatContext>? = ctx
        defer { avformat_close_input(&ctxVar) }
        let openTime = (ContinuousClock.now - openStart).seconds

        // Pick the first H.264/H.265 video stream; discard everything else.
        var videoIndex: Int32 = -1
        var codec: VideoCodec = .h264
        for i in 0..<Int(ctx.pointee.nb_streams) {
            guard let st = ctx.pointee.streams[i], let par = st.pointee.codecpar else { continue }
            if videoIndex < 0, par.pointee.codec_type == AVMEDIA_TYPE_VIDEO,
               par.pointee.codec_id == AV_CODEC_ID_H264 || par.pointee.codec_id == AV_CODEC_ID_HEVC {
                videoIndex = Int32(i)
                codec = par.pointee.codec_id == AV_CODEC_ID_HEVC ? .hevc : .h264
            } else {
                st.pointee.discard = AVDISCARD_ALL
            }
        }
        guard videoIndex >= 0, let stream = ctx.pointee.streams[Int(videoIndex)] else {
            return .failed(code: AVErr.invalidData, reason: "The stream is not H.264 or H.265", wasLive: false)
        }
        let timeBase = stream.pointee.time_base
        var parameterSets = ParameterSets(codec: codec)
        if let par = stream.pointee.codecpar, let extra = par.pointee.extradata, par.pointee.extradata_size > 0 {
            let bytes = Array(UnsafeBufferPointer(start: extra, count: Int(par.pointee.extradata_size)))
            if AnnexB.hasStartCode(bytes) {
                for r in AnnexB.nalUnits(in: bytes) { parameterSets.ingest(bytes[r]) }
            }
        }
        Log.capture.notice("rtsp[\(self.options.role, privacy: .public)]: opened in \(String(format: "%.2f", openTime), privacy: .public)s, \(codec.rawValue, privacy: .public), SDP parameter sets \(parameterSets.isComplete ? "yes" : "no", privacy: .public)")

        let decoder = VideoDecoder()
        var needKeyframe = true
        var live = false
        var packet = av_packet_alloc()
        defer { av_packet_free(&packet) }
        guard let packet else { return .failed(code: AVErr.posix(ENOMEM), reason: "out of memory", wasLive: false) }

        if parameterSets.isComplete {
            do { try decoder.configure(parameterSets) } catch {
                Log.capture.error("rtsp: SDP parameter sets rejected: \(error.localizedDescription, privacy: .public)")
            }
        }

        // First frame must arrive within open + one GOP; afterwards within readTimeout.
        let firstFrameTimeout = max(options.readTimeout, 10)
        while !isStopped {
            interrupt.arm(seconds: live ? options.readTimeout : firstFrameTimeout)
            ret = av_read_frame(ctx, packet)
            // A fired deadline means the socket went quiet. libavformat may still hand back one
            // last packet flushed from its parser, so don't wait a second timeout for the next one.
            if interrupt.deadlineFired, ret >= 0 {
                av_packet_unref(packet)
                ret = AVErr.exit
            }
            if ret < 0 {
                if isStopped { return .stopped }
                let reason = ret == AVErr.exit
                    ? (live ? "No video for \(Int(options.readTimeout)) s" : "No picture from the camera")
                    : describe(ret, opening: false)
                return .failed(code: ret, reason: reason, wasLive: live)
            }
            defer { av_packet_unref(packet) }
            guard packet.pointee.stream_index == videoIndex, let data = packet.pointee.data, packet.pointee.size > 0 else { continue }

            let bytes = Array(UnsafeBufferPointer(start: data, count: Int(packet.pointee.size)))
            let au = AccessUnitConverter.convert(annexB: bytes, codec: codec, parameterSets: &parameterSets)
            if au.parameterSetsChanged || !decoder.isConfigured, parameterSets.isComplete {
                do {
                    try decoder.configure(parameterSets)
                    if let d = decoder.dimensions {
                        Log.capture.notice("rtsp[\(self.options.role, privacy: .public)]: decoder \(codec.rawValue, privacy: .public) \(d.width, privacy: .public)x\(d.height, privacy: .public)")
                    }
                } catch {
                    Log.capture.error("rtsp: decoder setup failed: \(error.localizedDescription, privacy: .public)")
                    needKeyframe = true
                    continue
                }
            }
            if needKeyframe {
                guard au.isKeyframe, decoder.isConfigured else { continue }
                needKeyframe = false
            }
            let pts = packet.pointee.pts == AVErr.noPTS
                ? CMTime.invalid
                : CMTime(value: packet.pointee.pts * Int64(timeBase.num), timescale: timeBase.den)
            do {
                try decoder.decode(avcc: au.avcc, pts: pts) { [hub] image in
                    hub.publish(Frame(pixelBuffer: image))
                }
                if !live, hub.latest != nil {
                    live = true
                    onLive()
                    Log.capture.notice("rtsp[\(self.options.role, privacy: .public)]: live after \(String(format: "%.2f", (ContinuousClock.now - openStart).seconds), privacy: .public)s")
                    emit(.live)
                }
            } catch {
                Log.capture.error("rtsp: \(error.localizedDescription, privacy: .public)")
                if error.needsNewSession { try? decoder.resetSession() }
                needKeyframe = true
            }
        }
        return .stopped
    }

    private func describe(_ code: Int32, opening: Bool) -> String {
        switch code {
        case AVErr.httpUnauthorized: "SecuritySpy rejected the API key"
        case AVErr.httpForbidden: "SecuritySpy refused access (403)"
        case AVErr.httpNotFound: "SecuritySpy has no such camera (404)"
        case AVErr.exit: opening ? "SecuritySpy did not answer within \(Int(options.openTimeout)) s" : "Timed out"
        case AVErr.posix(ECONNREFUSED): "Connection refused (is SecuritySpy's web server on port \(port)?)"
        case AVErr.posix(EHOSTUNREACH), AVErr.posix(ENETUNREACH): "SecuritySpy unreachable"
        case AVErr.eof: "SecuritySpy closed the stream"
        default: LogRedaction.redactCredentials(in: AVErr.describe(code))
        }
    }

    // MARK: - One-shot probe (detect stream)

    struct ProbeResult: Sendable, Equatable {
        var width: Int
        var height: Int
    }

    /// Tries `url` once; returns its resolution if a frame arrives within `timeout`.
    static func probe(url: String, credentials: RTSPCredentials?, timeout: Double = 5) async -> Result<ProbeResult, SourceFailure> {
        let hub = FrameHub(name: "probe")
        var options = Options(url: url, credentials: credentials)
        options.reconnect = false
        options.openTimeout = timeout
        options.readTimeout = timeout
        options.role = "probe"
        let source = RTSPSource(options: options, hub: hub)
        let once = Atomic<Bool>(false)
        return await withCheckedContinuation { continuation in
            let finish: @Sendable (Result<ProbeResult, SourceFailure>) -> Void = { result in
                guard !once.exchange(true, ordering: .sequentiallyConsistent) else { return }
                source.stop()
                continuation.resume(returning: result)
            }
            source.start { state in
                switch state {
                case .live:
                    let f = hub.latest
                    finish(.success(ProbeResult(width: f?.width ?? 0, height: f?.height ?? 0)))
                case .failed(let failure):
                    finish(.failure(failure))
                default:
                    break
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout + 1) {
                finish(.failure(.unreachable("No answer within \(Int(timeout)) s")))
            }
        }
    }
}

/// Lets FFmpeg's blocking calls give up when we stop or when a deadline passes.
private final class InterruptContext: Sendable {
    let stopped = Atomic<Bool>(false)
    private let deadlineNanos = Atomic<UInt64>(UInt64.max)
    private let fired = Atomic<Bool>(false)

    func arm(seconds: Double) {
        fired.store(false, ordering: .relaxed)
        deadlineNanos.store(DispatchTime.now().uptimeNanoseconds + UInt64(seconds * 1e9), ordering: .relaxed)
    }

    /// The deadline passed since the last `arm` (not just a stop request).
    var deadlineFired: Bool { fired.load(ordering: .relaxed) }

    var shouldInterrupt: Bool {
        if stopped.load(ordering: .relaxed) { return true }
        if DispatchTime.now().uptimeNanoseconds > deadlineNanos.load(ordering: .relaxed) {
            fired.store(true, ordering: .relaxed)
            return true
        }
        return false
    }
}

private func interruptCallback(_ opaque: UnsafeMutableRawPointer?) -> Int32 {
    guard let opaque else { return 0 }
    return Unmanaged<InterruptContext>.fromOpaque(opaque).takeUnretainedValue().shouldInterrupt ? 1 : 0
}

/// Asks Network.framework whether macOS Local Network privacy is what blocks a LAN host.
enum LocalNetworkProbe {
    static func isDenied(host: String, port: UInt16, timeout: Double = 2) -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let result = Atomic<Bool>(false)
        let done = DispatchSemaphore(value: 0)
        connection.stateUpdateHandler = { state in
            switch state {
            case .waiting, .failed:
                if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                    result.store(true, ordering: .relaxed)
                }
                done.signal()
            case .ready:
                done.signal()
            default:
                break
            }
        }
        connection.start(queue: .global(qos: .utility))
        _ = done.wait(timeout: .now() + timeout)
        connection.cancel()
        return result.load(ordering: .relaxed)
    }
}
