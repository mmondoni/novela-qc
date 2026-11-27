import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

func drawAppIcon(size: Int) -> CGImage? {
    let s = CGFloat(size)
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    // Background rounded squircle (macOS Big Sur+ proportions)
    let pad = s * 0.08
    let rect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let corner = rect.width * 0.225
    let path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()

    // Rich dark indigo-to-slate gradient
    let gradColors = [
        CGColor(red: 0.08, green: 0.11, blue: 0.24, alpha: 1.0),
        CGColor(red: 0.16, green: 0.12, blue: 0.34, alpha: 1.0),
        CGColor(red: 0.06, green: 0.19, blue: 0.30, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: gradColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    }

    // Subtle glowing accent orb
    let glowColors = [
        CGColor(red: 0.18, green: 0.85, blue: 0.62, alpha: 0.28),
        CGColor(red: 0.18, green: 0.85, blue: 0.62, alpha: 0.0)
    ] as CFArray
    if let rad = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0, 1]) {
        ctx.drawRadialGradient(rad, startCenter: CGPoint(x: s * 0.72, y: s * 0.28), startRadius: 0,
                               endCenter: CGPoint(x: s * 0.72, y: s * 0.28), endRadius: s * 0.45, options: [])
    }

    // Vertical 9:16 video frame icon (left-center)
    let frameW = s * 0.36
    let frameH = s * 0.58
    let frameX = s * 0.22
    let frameY = (s - frameH) * 0.5
    let frameRect = CGRect(x: frameX, y: frameY, width: frameW, height: frameH)
    let framePath = CGPath(roundedRect: frameRect, cornerWidth: s * 0.045, cornerHeight: s * 0.045, transform: nil)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.10))
    ctx.addPath(framePath)
    ctx.fillPath()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
    ctx.setLineWidth(s * 0.028)
    ctx.addPath(framePath)
    ctx.strokePath()

    // Film perforations / subtitle bars inside the 9:16 frame
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.75))
    let bar1 = CGRect(x: frameX + frameW * 0.18, y: frameY + frameH * 0.22, width: frameW * 0.64, height: s * 0.028)
    let bar2 = CGRect(x: frameX + frameW * 0.26, y: frameY + frameH * 0.14, width: frameW * 0.48, height: s * 0.024)
    ctx.addPath(CGPath(roundedRect: bar1, cornerWidth: s * 0.012, cornerHeight: s * 0.012, transform: nil))
    ctx.addPath(CGPath(roundedRect: bar2, cornerWidth: s * 0.012, cornerHeight: s * 0.012, transform: nil))
    ctx.fillPath()

    // Play triangle inside top of 9:16 frame
    let triCX = frameX + frameW * 0.52
    let triCY = frameY + frameH * 0.60
    let triR = s * 0.085
    ctx.beginPath()
    ctx.move(to: CGPoint(x: triCX - triR * 0.6, y: triCY + triR * 0.75))
    ctx.addLine(to: CGPoint(x: triCX + triR * 0.85, y: triCY))
    ctx.addLine(to: CGPoint(x: triCX - triR * 0.6, y: triCY - triR * 0.75))
    ctx.closePath()
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
    ctx.fillPath()

    // Emerald QC Checkmark badge (bottom-right)
    let badgeR = s * 0.21
    let badgeCX = s * 0.67
    let badgeCY = s * 0.34
    let badgeRect = CGRect(x: badgeCX - badgeR, y: badgeCY - badgeR, width: badgeR * 2, height: badgeR * 2)
    ctx.setFillColor(CGColor(red: 0.10, green: 0.78, blue: 0.52, alpha: 1.0))
    ctx.fillEllipse(in: badgeRect)
    ctx.setStrokeColor(CGColor(red: 0.08, green: 0.11, blue: 0.24, alpha: 1.0))
    ctx.setLineWidth(s * 0.032)
    ctx.strokeEllipse(in: badgeRect)

    // White checkmark inside badge
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1.0))
    ctx.setLineWidth(s * 0.044)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: badgeCX - badgeR * 0.42, y: badgeCY + badgeR * 0.02))
    ctx.addLine(to: CGPoint(x: badgeCX - badgeR * 0.08, y: badgeCY - badgeR * 0.34))
    ctx.addLine(to: CGPoint(x: badgeCX + badgeR * 0.46, y: badgeCY + badgeR * 0.34))
    ctx.strokePath()

    // Crisp "QC" pill top-right
    let pillRect = CGRect(x: s * 0.56, y: s * 0.67, width: s * 0.24, height: s * 0.12)
    let pillPath = CGPath(roundedRect: pillRect, cornerWidth: s * 0.035, cornerHeight: s * 0.035, transform: nil)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
    ctx.addPath(pillPath)
    ctx.fillPath()

    let attrs: [CFString: Any] = [
        kCTFontAttributeName: CTFontCreateWithName("HelveticaNeue-Bold" as CFString, s * 0.075, nil),
        kCTForegroundColorAttributeName: CGColor(red: 1, green: 1, blue: 1, alpha: 0.95)
    ]
    let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, "QC" as CFString, attrs as CFDictionary)!)
    let bounds = CTLineGetBoundsWithOptions(line, [])
    ctx.textPosition = CGPoint(x: pillRect.midX - bounds.width / 2, y: pillRect.midY - bounds.height * 0.36)
    CTLineDraw(line, ctx)

    ctx.restoreGState()

    // Subtle glass border
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
    ctx.setLineWidth(s * 0.012)
    ctx.addPath(path)
    ctx.strokePath()

    return ctx.makeImage()
}

func pngData(_ img: CGImage) -> Data? {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return data as Data
}

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

// Standard macOS ICNS PNG chunk types
let chunks: [(String, Int)] = [
    ("icp4", 16), ("icp5", 32), ("icp6", 64),
    ("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024),
    ("ic11", 32), ("ic12", 64), ("ic13", 256), ("ic14", 512)
]

var body = Data()
for (fourCC, sz) in chunks {
    guard let img = drawAppIcon(size: sz), let png = pngData(img) else { continue }
    if fourCC == "ic08" {
        try? png.write(to: outDir.appendingPathComponent("logo.png"))
    }
    var lenBE = UInt32(8 + png.count).bigEndian
    body.append(contentsOf: fourCC.utf8)
    withUnsafeBytes(of: &lenBE) { body.append(contentsOf: $0) }
    body.append(png)
}

var icns = Data()
var totalLenBE = UInt32(8 + body.count).bigEndian
icns.append(contentsOf: "icns".utf8)
withUnsafeBytes(of: &totalLenBE) { icns.append(contentsOf: $0) }
icns.append(body)
try icns.write(to: outDir.appendingPathComponent("AppIcon.icns"))
print("Generated AppIcon.icns and logo.png")
