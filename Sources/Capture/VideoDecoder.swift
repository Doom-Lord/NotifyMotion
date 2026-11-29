// SPDX-License-Identifier: GPL-3.0-or-later
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

enum DecoderError: Error, LocalizedError, Equatable {
    case formatDescription(OSStatus)
    case session(OSStatus)
    case sampleBuffer(OSStatus)
    case decode(OSStatus)

    var errorDescription: String? {
        switch self {
        case .formatDescription(let s): "Invalid SPS/PPS (\(s))"
        case .session(let s): "Could not create the video decoder (\(s))"
        case .sampleBuffer(let s): "Could not wrap the frame (\(s))"
        case .decode(let s): "Decode failed (\(s))"
        }
    }

    /// The session is unusable (e.g. after sleep or a GPU reset) and must be rebuilt.
    var needsNewSession: Bool {
        if case .decode(let s) = self { return s == kVTInvalidSessionErr || s == kVTVideoDecoderMalfunctionErr }
        return false
    }
}

/// Hardware H.264/H.265 decoding with VideoToolbox. Not thread-safe: use from one thread.
/// Output frames are NV12 (`420v`), IOSurface-backed, Metal-compatible.
final class VideoDecoder {
    let codec: VideoCodec
    private(set) var formatDescription: CMVideoFormatDescription?
    private var session: VTDecompressionSession?

    init(codec: VideoCodec) {
        self.codec = codec
    }

    deinit { invalidate() }

    var dimensions: CMVideoDimensions? {
        formatDescription.map(CMVideoFormatDescriptionGetDimensions)
    }

    var isConfigured: Bool { session != nil }

    /// (Re)builds the format description from the current parameter sets. Keeps the session if
    /// it can accept the new description, otherwise creates a new one.
    func configure(_ parameterSets: ParameterSets) throws(DecoderError) {
        let description = try Self.makeFormatDescription(parameterSets)
        if let session, VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: description) {
            formatDescription = description
            return
        }
        invalidate()
        formatDescription = description
        try makeSession()
    }

    func resetSession() throws(DecoderError) {
        guard formatDescription != nil else { return }
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        try makeSession()
    }

    func invalidate() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
    }

    /// Decodes one access unit (AVCC). `onFrame` is called synchronously for each output image.
    func decode(avcc: [UInt8], pts: CMTime, onFrame: @escaping (CVPixelBuffer, CMTime) -> Void) throws(DecoderError) {
        guard let session, let formatDescription, !avcc.isEmpty else { return }
        let sample = try Self.makeSampleBuffer(avcc, pts: pts, format: formatDescription)
        // flags [] = synchronous: the handler runs on this thread before DecodeFrame returns,
        // so these captures are never touched concurrently.
        nonisolated(unsafe) var decodeError: OSStatus = noErr
        nonisolated(unsafe) let onFrame = onFrame
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, outPTS, _ in
            guard status == noErr, let image else {
                decodeError = status
                return
            }
            onFrame(image, outPTS)
        }
        if status != noErr { throw .decode(status) }
        if decodeError != noErr { throw .decode(decodeError) }
    }

    // MARK: - Helpers

    private func makeSession() throws(DecoderError) {
        guard let formatDescription else { return }
        let decoderSpec: [CFString: Any] = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true]
        let imageAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var newSession: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: decoderSpec as CFDictionary,
            imageBufferAttributes: imageAttributes as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &newSession
        )
        guard status == noErr, let newSession else { throw .session(status) }
        VTSessionSetProperty(newSession, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = newSession
    }

    static func makeFormatDescription(_ parameterSets: ParameterSets) throws(DecoderError) -> CMVideoFormatDescription {
        let sets = parameterSets.ordered
        guard parameterSets.isComplete else { throw .formatDescription(kCMFormatDescriptionError_InvalidParameter) }
        // Contiguous copies so the pointers stay valid for the call.
        let buffers = sets.map { set -> UnsafeMutableBufferPointer<UInt8> in
            let b = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: set.count)
            _ = b.initialize(from: set)
            return b
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers = buffers.map { UnsafePointer($0.baseAddress!) }
        let sizes = sets.map(\.count)
        var description: CMFormatDescription?
        let status: OSStatus = pointers.withUnsafeBufferPointer { p in
            sizes.withUnsafeBufferPointer { s in
                switch parameterSets.codec {
                case .h264:
                    CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                        parameterSetPointers: p.baseAddress!, parameterSetSizes: s.baseAddress!,
                        nalUnitHeaderLength: 4, formatDescriptionOut: &description)
                case .hevc:
                    CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault, parameterSetCount: sets.count,
                        parameterSetPointers: p.baseAddress!, parameterSetSizes: s.baseAddress!,
                        nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &description)
                }
            }
        }
        guard status == noErr, let description else { throw .formatDescription(status) }
        return description
    }

    private static func makeSampleBuffer(_ avcc: [UInt8], pts: CMTime, format: CMVideoFormatDescription) throws(DecoderError) -> CMSampleBuffer {
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: avcc.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == kCMBlockBufferNoErr, let block else { throw .sampleBuffer(status) }
        status = avcc.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard status == kCMBlockBufferNoErr else { throw .sampleBuffer(status) }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var size = avcc.count
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw .sampleBuffer(status) }
        return sample
    }
}
