// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum VideoCodec: String, Sendable, Equatable {
    case h264 = "H.264"
    case hevc = "H.265"

    /// NAL unit type from the first header byte.
    func nalType(_ header: UInt8) -> UInt8 {
        switch self {
        case .h264: header & 0x1F
        case .hevc: (header >> 1) & 0x3F
        }
    }

    func isParameterSet(_ type: UInt8) -> Bool {
        switch self {
        case .h264: type == 7 || type == 8                // SPS, PPS
        case .hevc: type == 32 || type == 33 || type == 34 // VPS, SPS, PPS
        }
    }

    func isAccessUnitDelimiter(_ type: UInt8) -> Bool {
        switch self {
        case .h264: type == 9
        case .hevc: type == 35
        }
    }

    /// IDR (H.264) or IRAP (H.265: BLA/IDR/CRA, types 16–23): decoding can start here.
    func isKeyframe(_ type: UInt8) -> Bool {
        switch self {
        case .h264: type == 5
        case .hevc: (16...23).contains(type)
        }
    }
}

/// H.264/H.265 Annex-B byte-stream helpers. RTSP (FFmpeg's RTP depacketizers) delivers access
/// units with start codes; VideoToolbox wants 4-byte length prefixes plus separate parameter sets.
enum AnnexB {
    static func hasStartCode(_ bytes: [UInt8]) -> Bool {
        bytes.starts(with: [0, 0, 1]) || bytes.starts(with: [0, 0, 0, 1])
    }

    /// Ranges of the NAL units (start codes and trailing zero bytes removed).
    static func nalUnits(in bytes: [UInt8]) -> [Range<Int>] {
        var units: [Range<Int>] = []
        let n = bytes.count
        var i = 0
        var start: Int? = nil
        while i + 2 < n {
            if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                if let s = start { units.append(s..<trimZeros(bytes, s, i)) }
                i += 3
                start = i
            } else {
                i += 1
            }
        }
        if let s = start, s < n { units.append(s..<trimZeros(bytes, s, n)) }
        return units.filter { !$0.isEmpty }
    }

    private static func trimZeros(_ bytes: [UInt8], _ start: Int, _ end: Int) -> Int {
        var e = end
        while e > start, bytes[e - 1] == 0 { e -= 1 }
        return e
    }
}

/// Remembers the current VPS/SPS/PPS so in-band changes (new resolution, camera reboot) can be
/// detected and the decoder rebuilt.
struct ParameterSets: Equatable, Sendable {
    let codec: VideoCodec
    private(set) var vps: [UInt8]?
    private(set) var sps: [UInt8]?
    private(set) var pps: [UInt8]?

    init(codec: VideoCodec) { self.codec = codec }

    /// Returns true if this NAL was a parameter set that differs from the stored one.
    @discardableResult
    mutating func ingest(_ nal: ArraySlice<UInt8>) -> Bool {
        guard let header = nal.first else { return false }
        let value = Array(nal)
        switch (codec, codec.nalType(header)) {
        case (.hevc, 32): defer { vps = value }; return vps != value
        case (.h264, 7), (.hevc, 33): defer { sps = value }; return sps != value
        case (.h264, 8), (.hevc, 34): defer { pps = value }; return pps != value
        default: return false
        }
    }

    var isComplete: Bool {
        switch codec {
        case .h264: sps != nil && pps != nil
        case .hevc: vps != nil && sps != nil && pps != nil
        }
    }

    /// In the order CMVideoFormatDescriptionCreateFrom{H264,HEVC}ParameterSets expects.
    var ordered: [[UInt8]] {
        switch codec {
        case .h264: [sps, pps].compactMap { $0 }
        case .hevc: [vps, sps, pps].compactMap { $0 }
        }
    }
}

/// One access unit converted for VideoToolbox.
struct ConvertedAccessUnit: Equatable {
    /// Length-prefixed (4-byte big-endian) NAL units, without parameter sets or delimiters.
    var avcc: [UInt8]
    var isKeyframe: Bool
    /// The access unit carried parameter sets that differ from the previous ones.
    var parameterSetsChanged: Bool
}

enum AccessUnitConverter {
    /// Splits an Annex-B access unit, updates `parameterSets`, and returns the AVCC payload.
    static func convert(annexB bytes: [UInt8], codec: VideoCodec, parameterSets: inout ParameterSets) -> ConvertedAccessUnit {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + 16)
        var keyframe = false
        var changed = false
        for range in AnnexB.nalUnits(in: bytes) {
            let nal = bytes[range]
            let type = codec.nalType(nal[nal.startIndex])
            if codec.isParameterSet(type) {
                if parameterSets.ingest(nal) { changed = true }
                continue
            }
            if codec.isAccessUnitDelimiter(type) { continue }
            if codec.isKeyframe(type) { keyframe = true }
            let length = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: length) { out.append(contentsOf: $0) }
            out.append(contentsOf: nal)
        }
        return ConvertedAccessUnit(avcc: out, isKeyframe: keyframe, parameterSetsChanged: changed)
    }
}
