// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import CoreVideo
import Foundation

/// Layer 6: re-check a person about to fire on a crop of the full-resolution frame.
enum SecondLook {
    struct Verdict: Sendable, Equatable {
        var trackID = 0
        var passed: Bool
        var personScore: Float
        var birdScore: Float
    }

    /// Box (normalised) + `padding` on every side, at least `minPixels` square where the frame allows,
    /// in frame pixels, inside the frame.
    static func cropRect(for rect: CGRect, frameWidth: Int, frameHeight: Int, padding: Double, minPixels: Int) -> CGRect {
        let fw = Double(frameWidth), fh = Double(frameHeight)
        var w = Double(rect.width) * fw * (1 + 2 * padding)
        var h = Double(rect.height) * fh * (1 + 2 * padding)
        w = min(max(w, Double(minPixels)), fw)
        h = min(max(h, Double(minPixels)), fh)
        let cx = Double(rect.midX) * fw, cy = Double(rect.midY) * fh
        let x = min(max(cx - w / 2, 0), fw - w)
        let y = min(max(cy - h / 2, 0), fh - h)
        return CGRect(x: x, y: y, width: w, height: h).integral.intersection(CGRect(x: 0, y: 0, width: fw, height: fh))
    }

    /// Pass = the best person overlapping the target scores ≥ `minScore` and beats the best overlapping bird.
    static func verdict(_ detections: [Detection], target: CGRect, minScore: Float, matchIoU: Double = 0.3) -> Verdict {
        var person: Float = 0, bird: Float = 0
        for d in detections where Geometry.iou(d.rect, target) >= matchIoU {
            if d.isPerson { person = max(person, d.score) }
            if d.isBird { bird = max(bird, d.score) }
        }
        return Verdict(passed: person >= minScore && person > bird, personScore: person, birdScore: bird)
    }
}

/// Region-of-interest crop: the model looks only at the area around the enabled zones, so small,
/// far people get more model pixels (ARCHITECTURE.md).
enum RegionOfInterest {
    /// Extra room above the zones (fraction of the frame height): zones are drawn on the ground,
    /// so a person standing at the far edge of a zone reaches above it.
    static let headroom = 0.35

    /// Normalised region around the zones (+ margin, + headroom), nil without zones.
    static func rect(zones: [Zone], margin: Double) -> CGRect? {
        let boxes = zones.filter { $0.enabled && $0.isValid }.map { Geometry.boundingRect($0.points) }
        guard var r = boxes.first else { return nil }
        for b in boxes.dropFirst() { r = r.union(b) }
        let mx = r.width * margin, my = r.height * margin
        r = CGRect(x: r.minX - mx, y: r.minY - my - headroom, width: r.width + 2 * mx, height: r.height + 2 * my + headroom)
        return r.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// Crop in frame pixels, grown to at least `minPixels` per side (smaller adds no detail) and kept
    /// inside the frame. Nil when it would cover (nearly) the whole frame anyway.
    static func cropPixels(_ roi: CGRect, frameWidth: Int, frameHeight: Int, minPixels: Int) -> CGRect? {
        let fw = Double(frameWidth), fh = Double(frameHeight)
        var w = max(Double(roi.width) * fw, min(Double(minPixels), fw))
        var h = max(Double(roi.height) * fh, min(Double(minPixels), fh))
        w = min(w, fw); h = min(h, fh)
        if w >= 0.9 * fw, h >= 0.9 * fh { return nil }
        let cx = Double(roi.midX) * fw, cy = Double(roi.midY) * fh
        let x = min(max(cx - w / 2, 0), fw - w)
        let y = min(max(cy - h / 2, 0), fh - h)
        return CGRect(x: x, y: y, width: w, height: h).integral.intersection(CGRect(x: 0, y: 0, width: fw, height: fh))
    }
}

/// Night / IR detection: Hikvision IR pictures are grayscale, so their chroma sits at neutral.
/// `rms` = root-mean-square distance of Cb/Cr from neutral (0–128 scale); colour daylight
/// pictures of the owner's scene measure 3.9–6.5, the dawn low-light colour sample 3.1, IR ≈ 0–1.
enum ChromaMeter {
    /// Samples a grid (~2,000 points) of the chroma. NV12 (420v/420f) or BGRA. Nil for other formats.
    static func rms(_ pb: CVPixelBuffer) -> Double? {
        let format = CVPixelBufferGetPixelFormatType(pb)
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return nil }
            return rmsCbCr(base.assumingMemoryBound(to: UInt8.self), width: CVPixelBufferGetWidthOfPlane(pb, 1),
                           height: CVPixelBufferGetHeightOfPlane(pb, 1), rowBytes: CVPixelBufferGetBytesPerRowOfPlane(pb, 1))
        case kCVPixelFormatType_32BGRA:
            guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
            return rmsBGRA(base.assumingMemoryBound(to: UInt8.self), width: CVPixelBufferGetWidth(pb),
                           height: CVPixelBufferGetHeight(pb), rowBytes: CVPixelBufferGetBytesPerRow(pb))
        default:
            return nil
        }
    }

    /// Interleaved CbCr plane (NV12 plane 1). The top 10 % is skipped (camera clock overlay).
    static func rmsCbCr(_ p: UnsafePointer<UInt8>, width: Int, height: Int, rowBytes: Int) -> Double {
        let step = max(1, Int((Double(width * height) / 2000).squareRoot()))
        var sum = 0.0, n = 0.0
        var y = height / 10
        while y < height {
            var x = 0
            let row = p + y * rowBytes
            while x < width {
                let cb = Double(row[2 * x]) - 128, cr = Double(row[2 * x + 1]) - 128
                sum += cb * cb + cr * cr
                n += 1
                x += step
            }
            y += step
        }
        return n > 0 ? (sum / n).squareRoot() : 0
    }

    static func rmsBGRA(_ p: UnsafePointer<UInt8>, width: Int, height: Int, rowBytes: Int) -> Double {
        let step = max(1, Int((Double(width * height) / 2000).squareRoot()))
        var sum = 0.0, n = 0.0
        var y = height / 10
        while y < height {
            var x = 0
            let row = p + y * rowBytes
            while x < width {
                let b = Double(row[4 * x]), g = Double(row[4 * x + 1]), r = Double(row[4 * x + 2])
                let cb = -0.1687 * r - 0.3313 * g + 0.5 * b, cr = 0.5 * r - 0.4187 * g - 0.0813 * b
                sum += cb * cb + cr * cr
                n += 1
                x += step
            }
            y += step
        }
        return n > 0 ? (sum / n).squareRoot() : 0
    }
}

/// Day/night decision with hysteresis so it doesn't flap at dusk: the first measurement decides
/// at once; after that the picture must stay on the other side of the band for `hold`.
struct NightDetector: Sendable, Equatable {
    var enterBelow = 1.5
    var exitAbove = 2.5
    var hold: Duration = .seconds(10)
    private(set) var isNight = false
    private(set) var lastRMS: Double?
    private var started = false
    private var crossingSince: ContinuousClock.Instant?

    init() {}

    @discardableResult
    mutating func update(rms: Double, at now: ContinuousClock.Instant) -> Bool {
        lastRMS = rms
        guard started else {
            started = true
            isNight = rms < (enterBelow + exitAbove) / 2
            return isNight
        }
        let crossing = isNight ? rms > exitAbove : rms < enterBelow
        if crossing {
            let since = crossingSince ?? now
            crossingSince = since
            if now - since >= hold {
                isNight.toggle()
                crossingSince = nil
            }
        } else {
            crossingSince = nil
        }
        return isNight
    }
}
