// SPDX-License-Identifier: GPL-3.0-or-later
//
// Encodes a synthetic test clip (moving box + frame counter) with VideoToolbox and writes it as an
// Annex-B elementary stream with an access-unit delimiter before every frame and SPS/PPS(/VPS)
// before every keyframe (like Hikvision cameras send them in-band).
//
// usage: swift make_stream.swift <h264|hevc> <width> <height> <fps> <seconds> <out.264|out.265> [photo.jpg]
// With a photo (e.g. Tests/Fixtures/images/people_pigeons.jpg) the clip shows it slowly panning
// instead of the plain background, so the person detector has something to find.
// With a video (.mp4/.m4v/.mov, e.g. a camera recording in samples/) the clip is that video scaled
// to <width>x<height>, looped to fill <seconds>, without the text label.
import AVFoundation
import AppKit
import CoreMedia
import VideoToolbox

let args = CommandLine.arguments
guard args.count == 7 || args.count == 8, let w = Int(args[2]), let h = Int(args[3]), let fps = Int(args[4]), let secs = Int(args[5]) else {
    print("usage: swift make_stream.swift <h264|hevc> <width> <height> <fps> <seconds> <out> [photo.jpg]")
    exit(2)
}
let videoURL: URL? = args.count == 8 && ["mp4", "m4v", "mov"].contains(URL(fileURLWithPath: args[7]).pathExtension.lowercased())
    ? URL(fileURLWithPath: args[7]) : nil
let photo: CGImage? = args.count == 8 && videoURL == nil
    ? NSImage(contentsOfFile: args[7]).flatMap { $0.cgImage(forProposedRect: nil, context: nil, hints: nil) }
    : nil
if args.count == 8, photo == nil, videoURL == nil { fatalError("can't read \(args[7])") }

/// Source video frames (BGRA), looping at the end.
final class VideoFrames {
    let url: URL
    var output: AVAssetReaderTrackOutput?
    var reader: AVAssetReader?
    init(_ url: URL) { self.url = url }
    func next() -> CVPixelBuffer? {
        for _ in 0..<2 {
            if reader == nil {
                let asset = AVURLAsset(url: url)
                guard let track = asset.tracks(withMediaType: .video).first, let r = try? AVAssetReader(asset: asset) else { return nil }
                let o = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
                r.add(o)
                r.startReading()
                reader = r
                output = o
            }
            if let s = output?.copyNextSampleBuffer(), let pb = CMSampleBufferGetImageBuffer(s) { return pb }
            reader = nil // end: loop
        }
        return nil
    }
}
let video = videoURL.map(VideoFrames.init)
var transfer: VTPixelTransferSession?
VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
let hevc = args[1] == "hevc"
let outURL = URL(fileURLWithPath: args[6])
var output = Data()
let aud: [UInt8] = hevc ? [0, 0, 0, 1, 0x46, 0x01, 0x50] : [0, 0, 0, 1, 0x09, 0xF0]

var session: VTCompressionSession?
var status = VTCompressionSessionCreate(
    allocator: nil, width: Int32(w), height: Int32(h),
    codecType: hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
    encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
    outputCallback: nil, refcon: nil, compressionSessionOut: &session)
guard status == noErr, let session else { fatalError("VTCompressionSessionCreate \(status)") }
VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanFalse)
VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: (fps * 2) as CFNumber)
VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: (w * h * 2) as CFNumber)
VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel,
                     value: hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_Main_AutoLevel)

@Sendable func parameterSets(_ fd: CMFormatDescription) -> [[UInt8]] {
    var count = 0
    if hevc { CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fd, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil) }
    else { CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil) }
    return (0..<count).map { i in
        var ptr: UnsafePointer<UInt8>?
        var size = 0
        if hevc { CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fd, parameterSetIndex: i, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) }
        else { CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: i, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) }
        return Array(UnsafeBufferPointer(start: ptr, count: size))
    }
}

func write(_ sample: CMSampleBuffer) {
    let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
    let keyframe = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
    output.append(contentsOf: aud)
    if keyframe, let fd = CMSampleBufferGetFormatDescription(sample) {
        for ps in parameterSets(fd) { output.append(contentsOf: [0, 0, 0, 1] + ps) }
    }
    guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
    var length = 0
    var pointer: UnsafeMutablePointer<CChar>?
    CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer)
    let bytes = UnsafeRawBufferPointer(start: pointer, count: length)
    var i = 0
    while i + 4 <= length {
        let n = Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
        output.append(contentsOf: [0, 0, 0, 1])
        output.append(contentsOf: bytes[(i + 4)..<(i + 4 + n)])
        i += 4 + n
    }
}

let total = fps * secs
for frame in 0..<total {
    var pb: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
    guard let pb else { fatalError("pixel buffer") }
    CVPixelBufferLockBaseAddress(pb, [])
    let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                        bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    let t = Double(frame) / Double(total)
    if let video {
        guard let src = video.next(), VTPixelTransferSessionTransferImage(transfer!, from: src, to: pb) == noErr else { fatalError("video frame") }
    } else if let photo {
        // aspect-fill, 10 % larger than the frame, panning left → right and back over the clip
        let s = max(CGFloat(w) / CGFloat(photo.width), CGFloat(h) / CGFloat(photo.height)) * 1.1
        let pw = CGFloat(photo.width) * s, ph = CGFloat(photo.height) * s
        let pan = (1 - cos(2 * .pi * t)) / 2
        ctx.draw(photo, in: CGRect(x: -(pw - CGFloat(w)) * pan, y: -(ph - CGFloat(h)) / 2, width: pw, height: ph))
    } else {
        ctx.setFillColor(CGColor(red: 0.15, green: 0.2 + 0.3 * t, blue: 0.35, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let box = CGFloat(h) / 4
        ctx.setFillColor(CGColor(red: 1, green: 0.8, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: (CGFloat(w) - box) * CGFloat(t), y: CGFloat(h) / 2 - box / 2, width: box, height: box))
    }
    if video == nil {
    let label = "NotifyMotion test \(w)x\(h) \(hevc ? "H.265" : "H.264") frame \(frame)" as NSString
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    label.draw(at: NSPoint(x: 20, y: 20), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: CGFloat(h) / 18, weight: .bold), .foregroundColor: NSColor.white])
    NSGraphicsContext.current = nil
    }
    CVPixelBufferUnlockBaseAddress(pb, [])

    status = VTCompressionSessionEncodeFrame(session, imageBuffer: pb, presentationTimeStamp: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)),
                                             duration: CMTime(value: 1, timescale: CMTimeScale(fps)), frameProperties: nil, infoFlagsOut: nil) { status, _, sample in
        if status == noErr, let sample { write(sample) }
    }
    guard status == noErr else { fatalError("encode \(status)") }
}
VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
try output.write(to: outURL)
print("wrote \(outURL.path) (\(output.count) bytes, \(total) frames)")
