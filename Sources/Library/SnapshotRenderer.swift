// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

/// Turns a main-stream frame into the two snapshot JPEGs (PRD §6): the full frame with the zone (or
/// the line and its direction arrow) and the person box drawn on it, and a clean crop of the person. No EXIF/GPS metadata is written.
/// Runs on whatever thread calls it (the library saves on a background task).
enum SnapshotRenderer {
    static let jpegQuality = 0.8
    /// Crop = box + this much on every side, at least `cropMinPixels` square.
    static let cropPadding = 0.25
    static let cropMinPixels = 96
    static let boxColor = (r: 0.20, g: 0.90, b: 0.35)

    struct Output {
        var annotated: Data
        var crop: Data
        var width: Int
        var height: Int
    }

    enum RenderError: Error, LocalizedError {
        case convert, draw, encode
        var errorDescription: String? {
            switch self {
            case .convert: "the video frame could not be converted"
            case .draw: "the snapshot could not be drawn"
            case .encode: "the JPEG could not be written"
            }
        }
    }

    static func render(_ frame: Frame, box: CGRect, zonePoints: [CGPoint], line: CrossingLine? = nil, color: ZoneColor,
                       label: String) throws -> Output {
        guard let image = cgImage(from: frame.pixelBuffer) else { throw RenderError.convert }
        return try render(image, box: box, zonePoints: zonePoints, line: line, color: color, label: label)
    }

    static func render(_ image: CGImage, box: CGRect, zonePoints: [CGPoint], line: CrossingLine? = nil, color: ZoneColor,
                       label: String) throws -> Output {
        guard let annotated = annotate(image, box: box, zonePoints: zonePoints, line: line, color: color, label: label) else { throw RenderError.draw }
        let rect = cropRect(box: box, width: image.width, height: image.height)
        guard let cropped = image.cropping(to: rect) else { throw RenderError.draw }
        guard let a = jpeg(annotated), let c = jpeg(cropped) else { throw RenderError.encode }
        return Output(annotated: a, crop: c, width: image.width, height: image.height)
    }

    /// NV12 (or BGRA) → CGImage via VideoToolbox (handles the YCbCr matrix and range).
    static func cgImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        var image: CGImage?
        let status = VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &image)
        return status == noErr ? image : nil
    }

    /// Crop rectangle in image pixels (CGImage coordinates: top-left origin).
    static func cropRect(box: CGRect, width: Int, height: Int) -> CGRect {
        SecondLook.cropRect(for: box, frameWidth: width, frameHeight: height, padding: cropPadding, minPixels: cropMinPixels)
    }

    static func annotate(_ image: CGImage, box: CGRect, zonePoints: [CGPoint], line: CrossingLine? = nil, color: ZoneColor,
                         label: String) -> CGImage? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        let fw = CGFloat(w), fh = CGFloat(h)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: fw, height: fh))
        // normalised top-left → CG bottom-left
        func p(_ n: CGPoint) -> CGPoint { CGPoint(x: n.x * fw, y: (1 - n.y) * fh) }
        let unit = max(fh / 1080, 0.35)

        let zc = color.rgb
        if zonePoints.count >= 3 {
            ctx.beginPath()
            ctx.move(to: p(zonePoints[0]))
            for q in zonePoints.dropFirst() { ctx.addLine(to: p(q)) }
            ctx.closePath()
            ctx.setFillColor(red: zc.r, green: zc.g, blue: zc.b, alpha: 0.18)
            ctx.setStrokeColor(red: zc.r, green: zc.g, blue: zc.b, alpha: 0.9)
            ctx.setLineWidth(max(3 * unit, 2))
            ctx.drawPath(using: .fillStroke)
        }
        if let line {
            // marks are computed y-down in pixels, then flipped like every other point
            let a = CGPoint(x: line.start.x * fw, y: line.start.y * fh), b = CGPoint(x: line.end.x * fw, y: line.end.y * fh)
            func flip(_ q: CGPoint) -> CGPoint { CGPoint(x: q.x, y: fh - q.y) }
            ctx.setStrokeColor(red: zc.r, green: zc.g, blue: zc.b, alpha: 0.95)
            ctx.setLineWidth(max(4 * unit, 2))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokeLineSegments(between: [flip(a), flip(b)])
            let marks = LineMarks(a, b, direction: line.direction, length: 60 * unit)
            for arrow in marks.arrows {
                let (h1, h2) = LineMarks.headStrokes(tail: arrow.tail, head: arrow.head, size: 16 * unit)
                ctx.strokeLineSegments(between: [flip(arrow.tail), flip(arrow.head), flip(h1), flip(arrow.head), flip(h2), flip(arrow.head)])
            }
        }

        let b = CGRect(x: box.minX * fw, y: (1 - box.maxY) * fh, width: box.width * fw, height: box.height * fh)
        let bc = boxColor
        ctx.setStrokeColor(red: bc.r, green: bc.g, blue: bc.b, alpha: 1)
        ctx.setLineWidth(max(4 * unit, 2))
        ctx.stroke(b)

        // label above the box (inside the frame)
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 28 * unit, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, 28 * unit, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: attrs))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let tw = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let pad = 8 * unit
        let lh = ascent + descent + 2 * pad
        var lx = min(max(b.minX - 2 * unit, 0), max(fw - tw - 2 * pad, 0))
        var ly = b.maxY + 2 * unit
        if ly + lh > fh { ly = max(b.maxY - lh, 0) } // no room above: inside the box's top
        lx = lx.rounded(); ly = ly.rounded()
        ctx.setFillColor(red: bc.r, green: bc.g, blue: bc.b, alpha: 1)
        ctx.fill(CGRect(x: lx, y: ly, width: tw + 2 * pad, height: lh))
        ctx.textPosition = CGPoint(x: lx + pad, y: ly + pad + descent)
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }

    static func jpeg(_ image: CGImage, quality: Double = jpegQuality) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// Downscaled image for the grid (ImageIO decodes JPEGs at reduced size, so this is cheap).
    static func thumbnail(of url: URL, maxPixels: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// "person 87% · Courtyard · 14:03:22"
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    static func label(score: Double, zoneName: String, date: Date) -> String {
        "person \(Int((score * 100).rounded()))% · \(zoneName) · \(timeFormatter.string(from: date))"
    }
}
