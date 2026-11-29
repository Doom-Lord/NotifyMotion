// SPDX-License-Identifier: GPL-3.0-or-later
import Accelerate
import CoreGraphics
import CoreVideo
import Foundation

/// Letterbox maths, identical to YOLOv9's `letterbox()` (and the Python reference in
/// tools/convert_model/reference.py): scale = min(S/w, S/h); resized = round(w·s), round(h·s);
/// pad = round((S − resized)/2 − 0.1); pad colour 114. Python rounds half to even, so do we.
struct LetterboxGeometry: Equatable, Sendable {
    static let padValue: UInt8 = 114

    /// Model input side (square), e.g. 640.
    let inputSize: Int
    /// Full frame size in pixels.
    let frameWidth: Int
    let frameHeight: Int
    /// Region of the frame that was letterboxed (pixels). The whole frame unless a crop was asked for.
    let crop: CGRect
    let scale: Double
    let resizedWidth: Int
    let resizedHeight: Int
    let padLeft: Int
    let padTop: Int

    init(frameWidth: Int, frameHeight: Int, inputSize: Int, crop: CGRect? = nil) {
        self.inputSize = inputSize
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        let region = (crop ?? CGRect(x: 0, y: 0, width: frameWidth, height: frameHeight)).integral
            .intersection(CGRect(x: 0, y: 0, width: frameWidth, height: frameHeight))
        self.crop = region
        let w = Double(max(region.width, 1)), h = Double(max(region.height, 1))
        let s = Double(inputSize)
        scale = min(s / w, s / h)
        resizedWidth = min(inputSize, max(1, Int((w * scale).rounded(.toNearestOrEven))))
        resizedHeight = min(inputSize, max(1, Int((h * scale).rounded(.toNearestOrEven))))
        padLeft = Int((Double(inputSize - resizedWidth) / 2 - 0.1).rounded(.toNearestOrEven))
        padTop = Int((Double(inputSize - resizedHeight) / 2 - 0.1).rounded(.toNearestOrEven))
    }

    /// Box in model-input pixels (x1, y1, x2, y2) → frame pixels, clipped to the crop region.
    func framePixels(x1: Float, y1: Float, x2: Float, y2: Float) -> CGRect {
        let s = Float(scale), pl = Float(padLeft), pt = Float(padTop)
        let cw = Float(crop.width), ch = Float(crop.height)
        let fx1 = min(max((x1 - pl) / s, 0), cw)
        let fy1 = min(max((y1 - pt) / s, 0), ch)
        let fx2 = min(max((x2 - pl) / s, 0), cw)
        let fy2 = min(max((y2 - pt) / s, 0), ch)
        return CGRect(x: Double(fx1) + crop.minX, y: Double(fy1) + crop.minY,
                      width: Double(fx2 - fx1), height: Double(fy2 - fy1))
    }

    /// Box in model-input pixels → normalised frame coordinates (0–1, top-left origin).
    func normalized(x1: Float, y1: Float, x2: Float, y2: Float) -> CGRect {
        let r = framePixels(x1: x1, y1: y1, x2: x2, y2: y2)
        let fw = Double(frameWidth), fh = Double(frameHeight)
        return CGRect(x: r.minX / fw, y: r.minY / fh, width: r.width / fw, height: r.height / fh)
    }
}

enum LetterboxError: Error, LocalizedError {
    case unsupportedPixelFormat(OSType)
    case poolFailed(CVReturn)
    case vImage(String, vImage_Error)

    var errorDescription: String? {
        switch self {
        case .unsupportedPixelFormat(let f): "Unsupported pixel format \(FourCC(f))"
        case .poolFailed(let r): "Pixel buffer pool failed (\(r))"
        case .vImage(let op, let e): "\(op) failed (vImage \(e))"
        }
    }
}

/// Turns camera frames into the model's square BGRA input with vImage, reusing every buffer.
/// NV12 (`420v`/`420f`) path: crop → scale the Y and CbCr planes → convert YCbCr→BGRA straight
/// into the letterboxed region (so the colour conversion only touches ≤ 640×640 pixels).
/// BGRA path (tests, still images): crop → scale into the region.
///
/// Not thread-safe: owned by one actor (`ModelRunner`).
final class Letterboxer {
    let inputSize: Int
    private let pool: CVPixelBufferPool
    private var yScratch = ScratchBuffer()
    private var cbcrScratch = ScratchBuffer()
    private var bgraScratch = ScratchBuffer()
    private var tempScratch = ScratchBuffer()
    private var conversions: [ConversionKey: vImage_YpCbCrToARGB] = [:]

    init(inputSize: Int) throws {
        self.inputSize = inputSize
        let pixelAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: inputSize,
            kCVPixelBufferHeightKey: inputSize,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        let poolAttrs: [CFString: Any] = [kCVPixelBufferPoolMinimumBufferCountKey: 3]
        var pool: CVPixelBufferPool?
        let r = CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, pixelAttrs as CFDictionary, &pool)
        guard r == kCVReturnSuccess, let pool else { throw LetterboxError.poolFailed(r) }
        self.pool = pool
    }

    /// `crop` is in frame pixels (nil = whole frame). For NV12 it is snapped to even pixels.
    func letterbox(_ source: CVPixelBuffer, crop: CGRect? = nil) throws -> (CVPixelBuffer, LetterboxGeometry) {
        let format = CVPixelBufferGetPixelFormatType(source)
        let isNV12 = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        guard isNV12 || format == kCVPixelFormatType_32BGRA else {
            throw LetterboxError.unsupportedPixelFormat(format)
        }
        let fw = CVPixelBufferGetWidth(source), fh = CVPixelBufferGetHeight(source)
        var region = crop
        if isNV12, let c = crop?.integral { // chroma is 2×2 subsampled: keep the crop on even pixels
            let x = Int(c.minX) & ~1, y = Int(c.minY) & ~1
            region = CGRect(x: x, y: y, width: (Int(c.maxX) - x + 1) & ~1, height: (Int(c.maxY) - y + 1) & ~1)
        }
        let geo = LetterboxGeometry(frameWidth: fw, frameHeight: fh, inputSize: inputSize, crop: region)

        var out: CVPixelBuffer?
        let r = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
        guard r == kCVReturnSuccess, let out else { throw LetterboxError.poolFailed(r) }

        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(out, [])
        defer {
            CVPixelBufferUnlockBaseAddress(out, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        var dst = vImage_Buffer(data: CVPixelBufferGetBaseAddress(out), height: vImagePixelCount(inputSize),
                                width: vImagePixelCount(inputSize), rowBytes: CVPixelBufferGetBytesPerRow(out))
        try fillPadding(&dst, geo)
        var region2 = vImage_Buffer(
            data: dst.data.advanced(by: geo.padTop * dst.rowBytes + geo.padLeft * 4),
            height: vImagePixelCount(geo.resizedHeight), width: vImagePixelCount(geo.resizedWidth), rowBytes: dst.rowBytes)

        if isNV12 {
            try nv12(source, geo: geo, fullRange: format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, into: &region2)
        } else {
            try bgra(source, geo: geo, into: &region2)
        }
        return (out, geo)
    }

    // MARK: - Paths

    private func bgra(_ source: CVPixelBuffer, geo: LetterboxGeometry, into dst: inout vImage_Buffer) throws {
        let rb = CVPixelBufferGetBytesPerRow(source)
        var src = vImage_Buffer(
            data: CVPixelBufferGetBaseAddress(source)!.advanced(by: Int(geo.crop.minY) * rb + Int(geo.crop.minX) * 4),
            height: vImagePixelCount(geo.crop.height), width: vImagePixelCount(geo.crop.width), rowBytes: rb)
        let temp = try tempBuffer(for: &src, &dst, scale: vImageScale_ARGB8888)
        let e = vImageScale_ARGB8888(&src, &dst, temp, vImage_Flags(kvImageNoFlags))
        guard e == kvImageNoError else { throw LetterboxError.vImage("scale BGRA", e) }
    }

    private func nv12(_ source: CVPixelBuffer, geo: LetterboxGeometry, fullRange: Bool, into dst: inout vImage_Buffer) throws {
        let cx = Int(geo.crop.minX), cy = Int(geo.crop.minY)
        let cw = Int(geo.crop.width), ch = Int(geo.crop.height)
        let rw = geo.resizedWidth, rh = geo.resizedHeight
        // 4:2:0 conversion wants even sizes; for an odd resized size convert one extra row/column
        // into a scratch buffer and copy the exact region.
        let ew = (rw + 1) & ~1, eh = (rh + 1) & ~1

        let yRB = CVPixelBufferGetBytesPerRowOfPlane(source, 0)
        var ySrc = vImage_Buffer(
            data: CVPixelBufferGetBaseAddressOfPlane(source, 0)!.advanced(by: cy * yRB + cx),
            height: vImagePixelCount(ch), width: vImagePixelCount(cw), rowBytes: yRB)
        let cRB = CVPixelBufferGetBytesPerRowOfPlane(source, 1)
        var cSrc = vImage_Buffer(
            data: CVPixelBufferGetBaseAddressOfPlane(source, 1)!.advanced(by: (cy / 2) * cRB + (cx / 2) * 2),
            height: vImagePixelCount(ch / 2), width: vImagePixelCount(cw / 2), rowBytes: cRB)

        var yDst = yScratch.buffer(width: ew, height: eh, bytesPerPixel: 1)
        var cDst = cbcrScratch.buffer(width: ew / 2, height: eh / 2, bytesPerPixel: 2)
        // Scale Y into the top-left rw×rh; with odd sizes the spare row/column only feeds pixels we discard.
        var yScaled = vImage_Buffer(data: yDst.data, height: vImagePixelCount(rh), width: vImagePixelCount(rw), rowBytes: yDst.rowBytes)
        let yTemp = try tempBuffer(for: &ySrc, &yScaled, scale: vImageScale_Planar8)
        var e = vImageScale_Planar8(&ySrc, &yScaled, yTemp, vImage_Flags(kvImageNoFlags))
        guard e == kvImageNoError else { throw LetterboxError.vImage("scale Y", e) }
        let cTemp = try tempBuffer(for: &cSrc, &cDst, scale: vImageScale_CbCr8)
        e = vImageScale_CbCr8(&cSrc, &cDst, cTemp, vImage_Flags(kvImageNoFlags))
        guard e == kvImageNoError else { throw LetterboxError.vImage("scale CbCr", e) }

        var info = try conversion(matrix: Self.matrix(of: source), fullRange: fullRange)
        let permute: [UInt8] = [3, 2, 1, 0] // ARGB → BGRA
        if ew == rw && eh == rh {
            e = vImageConvert_420Yp8_CbCr8ToARGB8888(&yDst, &cDst, &dst, &info, permute, 255, vImage_Flags(kvImageNoFlags))
            guard e == kvImageNoError else { throw LetterboxError.vImage("YCbCr→BGRA", e) }
        } else {
            var tmp = bgraScratch.buffer(width: ew, height: eh, bytesPerPixel: 4)
            e = vImageConvert_420Yp8_CbCr8ToARGB8888(&yDst, &cDst, &tmp, &info, permute, 255, vImage_Flags(kvImageNoFlags))
            guard e == kvImageNoError else { throw LetterboxError.vImage("YCbCr→BGRA", e) }
            tmp.width = vImagePixelCount(rw)
            tmp.height = vImagePixelCount(rh)
            e = vImageCopyBuffer(&tmp, &dst, 4, vImage_Flags(kvImageNoFlags))
            guard e == kvImageNoError else { throw LetterboxError.vImage("copy", e) }
        }
    }

    private func fillPadding(_ dst: inout vImage_Buffer, _ geo: LetterboxGeometry) throws {
        let p = LetterboxGeometry.padValue
        let color: [UInt8] = [p, p, p, 255]
        func fill(x: Int, y: Int, w: Int, h: Int) throws {
            guard w > 0, h > 0 else { return }
            var b = vImage_Buffer(data: dst.data.advanced(by: y * dst.rowBytes + x * 4),
                                  height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: dst.rowBytes)
            let e = vImageBufferFill_ARGB8888(&b, color, vImage_Flags(kvImageNoFlags))
            guard e == kvImageNoError else { throw LetterboxError.vImage("fill", e) }
        }
        let s = geo.inputSize
        try fill(x: 0, y: 0, w: s, h: geo.padTop)
        try fill(x: 0, y: geo.padTop + geo.resizedHeight, w: s, h: s - geo.padTop - geo.resizedHeight)
        try fill(x: 0, y: geo.padTop, w: geo.padLeft, h: geo.resizedHeight)
        try fill(x: geo.padLeft + geo.resizedWidth, y: geo.padTop, w: s - geo.padLeft - geo.resizedWidth, h: geo.resizedHeight)
    }

    // MARK: - Helpers

    private typealias ScaleFn = (UnsafePointer<vImage_Buffer>, UnsafePointer<vImage_Buffer>, UnsafeMutableRawPointer?, vImage_Flags) -> vImage_Error

    /// vImage scaling needs a temp buffer; reuse one instead of letting it malloc every call.
    private func tempBuffer(for src: inout vImage_Buffer, _ dst: inout vImage_Buffer, scale: ScaleFn) throws -> UnsafeMutableRawPointer? {
        let size = scale(&src, &dst, nil, vImage_Flags(kvImageGetTempBufferSize))
        guard size >= 0 else { throw LetterboxError.vImage("temp size", size) }
        return tempScratch.raw(byteCount: size)
    }

    private enum Matrix: Hashable { case bt601, bt709 }
    private struct ConversionKey: Hashable { let matrix: Matrix; let fullRange: Bool }

    private static func matrix(of buffer: CVPixelBuffer) -> Matrix {
        guard let value = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) else {
            return CVPixelBufferGetHeight(buffer) < 720 ? .bt601 : .bt709 // untagged: SD → 601, HD → 709
        }
        return CFEqual(value, kCVImageBufferYCbCrMatrix_ITU_R_601_4) ? .bt601 : .bt709
    }

    private func conversion(matrix: Matrix, fullRange: Bool) throws -> vImage_YpCbCrToARGB {
        let key = ConversionKey(matrix: matrix, fullRange: fullRange)
        if let info = conversions[key] { return info }
        var range = fullRange
            ? vImage_YpCbCrPixelRange(Yp_bias: 0, CbCr_bias: 128, YpRangeMax: 255, CbCrRangeMax: 255, YpMax: 255, YpMin: 0, CbCrMax: 255, CbCrMin: 0)
            : vImage_YpCbCrPixelRange(Yp_bias: 16, CbCr_bias: 128, YpRangeMax: 235, CbCrRangeMax: 240, YpMax: 255, YpMin: 0, CbCrMax: 255, CbCrMin: 1)
        var info = vImage_YpCbCrToARGB()
        // Same values as vImage's kvImage_YpCbCrToARGBMatrix_ITU_R_601_4 / _709_2 (those globals
        // aren't concurrency-safe to reference under Swift 6).
        var m = matrix == .bt601
            ? vImage_YpCbCrToARGBMatrix(Yp: 1, Cr_R: 1.402, Cr_G: -0.7141363, Cb_G: -0.3441363, Cb_B: 1.772)
            : vImage_YpCbCrToARGBMatrix(Yp: 1, Cr_R: 1.5748, Cr_G: -0.4681243, Cb_G: -0.1873243, Cb_B: 1.8556)
        let e = vImageConvert_YpCbCrToARGB_GenerateConversion(&m, &range, &info, kvImage420Yp8_CbCr8, kvImageARGB8888, vImage_Flags(kvImageNoFlags))
        guard e == kvImageNoError else { throw LetterboxError.vImage("YCbCr conversion setup", e) }
        conversions[key] = info
        return info
    }
}

/// Grow-only, 64-byte aligned scratch memory.
private struct ScratchBuffer: ~Copyable {
    private var pointer: UnsafeMutableRawPointer?
    private var capacity = 0

    mutating func raw(byteCount: Int) -> UnsafeMutableRawPointer? {
        guard byteCount > 0 else { return nil }
        if byteCount > capacity {
            pointer?.deallocate()
            pointer = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 64)
            capacity = byteCount
        }
        return pointer
    }

    mutating func buffer(width: Int, height: Int, bytesPerPixel: Int) -> vImage_Buffer {
        let rowBytes = (width * bytesPerPixel + 63) & ~63
        return vImage_Buffer(data: raw(byteCount: rowBytes * height), height: vImagePixelCount(height),
                             width: vImagePixelCount(width), rowBytes: rowBytes)
    }

    deinit { pointer?.deallocate() }
}

/// Prints an `OSType` pixel format as its four characters, e.g. `420v`.
struct FourCC: CustomStringConvertible {
    let code: OSType
    init(_ code: OSType) { self.code = code }
    var description: String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        return bytes.allSatisfy { $0 >= 32 && $0 < 127 } ? String(decoding: bytes, as: UTF8.self) : String(code)
    }
}
