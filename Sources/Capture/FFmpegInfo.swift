// SPDX-License-Identifier: GPL-3.0-or-later
import FFmpeg
import Foundation
import os

/// Version and licence of the statically linked FFmpeg (shown in About and logged at launch).
enum FFmpegInfo {
    static var version: String { String(cString: av_version_info()) }
    static var license: String { String(cString: avformat_license()) }

    static func describe() -> String {
        "FFmpeg \(version) avformat=\(versionString(avformat_version())) avcodec=\(versionString(avcodec_version())) avutil=\(versionString(avutil_version())) license=\(license)"
    }

    private static func versionString(_ v: UInt32) -> String {
        "\(v >> 16).\((v >> 8) & 0xFF).\(v & 0xFF)"
    }
}

/// One-time FFmpeg setup: networking + routing FFmpeg's own log lines into os.Logger with
/// credentials redacted (FFmpeg may print the URL it was given, which contains user:pass@).
enum FFmpegSetup {
    private static let once: Void = {
        avformat_network_init()
        av_log_set_level(AV_LOG_WARNING)
        av_log_set_callback(ffmpegLogCallback)
    }()

    static func configure() { _ = once }
}

private let ffmpegLogger = Logger(subsystem: Log.subsystem, category: "ffmpeg")

private func ffmpegLogCallback(_ avcl: UnsafeMutableRawPointer?, _ level: Int32, _ format: UnsafePointer<CChar>?, _ args: CVaListPointer?) {
    guard let format, let args, level <= av_log_get_level() else { return }
    var buffer = [CChar](repeating: 0, count: 1024)
    _ = vsnprintf(&buffer, buffer.count, format, args)
    let raw = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    let line = LogRedaction.redactCredentials(in: raw.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !line.isEmpty else { return }
    if level <= AV_LOG_ERROR {
        ffmpegLogger.error("\(line, privacy: .public)")
    } else {
        ffmpegLogger.notice("\(line, privacy: .public)")
    }
}

/// FFmpeg error codes are C macros; Swift needs them spelled out.
enum AVErr {
    static func tag(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> Int32 {
        -Int32(bitPattern: UInt32(a) | UInt32(b) << 8 | UInt32(c) << 16 | UInt32(d) << 24)
    }
    static let eof = tag(0x45, 0x4F, 0x46, 0x20)             // 'E','O','F',' '
    static let exit = tag(0x45, 0x58, 0x49, 0x54)            // 'E','X','I','T'
    static let invalidData = tag(0x49, 0x4E, 0x44, 0x41)     // 'I','N','D','A'
    static let httpUnauthorized = tag(0xF8, 0x34, 0x30, 0x31) // 0xF8,'4','0','1'
    static let httpForbidden = tag(0xF8, 0x34, 0x30, 0x33)    // 0xF8,'4','0','3'
    static let httpNotFound = tag(0xF8, 0x34, 0x30, 0x34)     // 0xF8,'4','0','4'
    static func posix(_ e: Int32) -> Int32 { -e }

    static func describe(_ code: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 256)
        av_strerror(code, &buf, buf.count)
        return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static let noPTS = Int64.min // AV_NOPTS_VALUE
}
