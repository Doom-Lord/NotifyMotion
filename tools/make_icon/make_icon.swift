// SPDX-License-Identifier: GPL-3.0-or-later
// Draws the NotifyMotion app icon (own work, CC0 like the sounds) and writes the macOS
// AppIcon.appiconset. Deterministic: pure Core Graphics, no fonts or images.
//   swift tools/make_icon/make_icon.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.appiconset")

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

/// Everything is drawn on a 1024 grid (macOS template: 824-pt squircle, 100-pt margin) and scaled.
func draw(_ ctx: CGContext, size: CGFloat) {
    ctx.scaleBy(x: size / 1024, y: size / 1024)
    // y up in CG; flip so the numbers below read top-down
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)

    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    // soft drop shadow under the tile
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: color(0, 0, 0, 0.35))
    ctx.addPath(squircle)
    ctx.setFillColor(color(16, 32, 56))
    ctx.fillPath()
    ctx.restoreGState()

    // background: night-blue to teal
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(18, 38, 74), color(18, 104, 120)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])

    // the "zone": a ground polygon in translucent orange
    let zone = CGMutablePath()
    zone.move(to: CGPoint(x: 250, y: 800)); zone.addLine(to: CGPoint(x: 350, y: 650))
    zone.addLine(to: CGPoint(x: 680, y: 650)); zone.addLine(to: CGPoint(x: 780, y: 800)); zone.closeSubpath()
    ctx.addPath(zone)
    ctx.setFillColor(color(255, 149, 0, 0.28))
    ctx.fillPath()
    ctx.addPath(zone)
    ctx.setStrokeColor(color(255, 170, 60))
    ctx.setLineWidth(12)
    ctx.setLineJoin(.round)
    ctx.strokePath()

    // viewfinder corners
    ctx.setStrokeColor(color(255, 255, 255, 0.9))
    ctx.setLineWidth(26)
    ctx.setLineCap(.round)
    let f = CGRect(x: 195, y: 195, width: 634, height: 660), l: CGFloat = 100
    for (p, dx, dy) in [(CGPoint(x: f.minX, y: f.minY), 1.0, 1.0), (CGPoint(x: f.maxX, y: f.minY), -1.0, 1.0),
                        (CGPoint(x: f.minX, y: f.maxY), 1.0, -1.0), (CGPoint(x: f.maxX, y: f.maxY), -1.0, -1.0)] {
        ctx.move(to: CGPoint(x: p.x, y: p.y + dy * l)); ctx.addLine(to: p); ctx.addLine(to: CGPoint(x: p.x + dx * l, y: p.y))
    }
    ctx.strokePath()

    // the person: head + body, white
    ctx.setFillColor(color(255, 255, 255))
    ctx.fillEllipse(in: CGRect(x: 400, y: 300, width: 116, height: 116))
    let body = CGMutablePath()
    body.addRoundedRect(in: CGRect(x: 368, y: 430, width: 180, height: 262), cornerWidth: 80, cornerHeight: 80)
    ctx.addPath(body)
    ctx.fillPath()
    // feet point inside the zone (the trigger rule)
    ctx.setFillColor(color(52, 199, 89))
    ctx.fillEllipse(in: CGRect(x: 434, y: 700, width: 48, height: 48))

    // sound waves, top right
    ctx.setStrokeColor(color(255, 200, 70))
    ctx.setLineWidth(24)
    for (i, r) in [80.0, 140.0, 200.0].enumerated() {
        ctx.setAlpha(1 - CGFloat(i) * 0.22)
        ctx.addArc(center: CGPoint(x: 590, y: 420), radius: r, startAngle: -.pi / 4.2, endAngle: .pi / 4.2, clockwise: false)
        ctx.strokePath()
    }
    ctx.setAlpha(1)
    ctx.restoreGState()
}

func png(size: Int) -> Data {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    draw(ctx, size: CGFloat(size))
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return data as Data
}

try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var images: [[String: String]] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = pt * scale
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try png(size: px).write(to: out.appending(path: name))
        images.append(["idiom": "mac", "size": "\(pt)x\(pt)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: out.appending(path: "Contents.json"))
print("wrote \(images.count) icons to \(out.path)")
