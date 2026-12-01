// SPDX-License-Identifier: GPL-3.0-or-later
import os

/// Central loggers. Subsystem = bundle id; one category per module.
/// Never interpolate credentials. Use `privacy: .public` only for non-sensitive values.
enum Log {
    static let subsystem = "com.doomlord.NotifyMotion"

    static let app = Logger(subsystem: subsystem, category: "app")
    static let capture = Logger(subsystem: subsystem, category: "capture")
    static let detect = Logger(subsystem: subsystem, category: "detect")
    static let zone = Logger(subsystem: subsystem, category: "zone")
    static let audio = Logger(subsystem: subsystem, category: "audio")
    static let library = Logger(subsystem: subsystem, category: "library")
}

extension Duration {
    /// The duration in seconds, for timings and log lines (Capture, Detection, App and tools/replay use it).
    var seconds: Double {
        let c = components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}
