// SPDX-License-Identifier: GPL-3.0-or-later
#if DEBUG
import Foundation

/// Debug builds only, with NOTIFYMOTION_DEBUG_HANGS=1: pings the main thread every 50 ms from a background thread and logs when
/// it answers late (> 100 ms), plus a per-minute worst case. Used to check the UI stays smooth
/// (e.g. with 100 snapshots in the library) without Instruments.
final class HangMonitor: @unchecked Sendable {
    static let shared = HangMonitor()
    private let queue = DispatchQueue(label: "nm.hangmonitor", qos: .utility)
    private var started = false
    private var worstMS = 0.0
    private var stalls = 0
    private var windowStart = Date()

    func start() {
        queue.async { [self] in
            guard !started else { return }
            started = true
            tick()
        }
    }

    private func tick() {
        let sent = DispatchTime.now()
        DispatchQueue.main.async { [self] in
            let ms = Double(DispatchTime.now().uptimeNanoseconds - sent.uptimeNanoseconds) / 1e6
            queue.async { [self] in record(ms) }
        }
        queue.asyncAfter(deadline: .now() + .milliseconds(50)) { [self] in tick() }
    }

    private func record(_ ms: Double) {
        worstMS = max(worstMS, ms)
        if ms > 100 {
            stalls += 1
            Log.app.notice("main thread stalled \(Int(ms), privacy: .public) ms")
        }
        if Date().timeIntervalSince(windowStart) >= 60 {
            Log.app.notice("main thread last 60 s: worst \(Int(self.worstMS), privacy: .public) ms, \(self.stalls, privacy: .public) stalls > 100 ms")
            worstMS = 0
            stalls = 0
            windowStart = Date()
        }
    }
}
#endif
