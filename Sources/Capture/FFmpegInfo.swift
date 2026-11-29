// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import FFmpeg

/// Version and licence of the dynamically linked FFmpeg libraries (shown in About and logged at launch).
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
