import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

// 600x400 logical points rendered at 1x (600x400) for crisp Finder DMG background
let w = 600
let h = 400
let cs = CGColorSpaceCreateDeviceRGB()
let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// Sleek dark indigo-slate gradient background
let bgColors = [
    CGColor(red: 0.08, green: 0.10, blue: 0.20, alpha: 1.0),
    CGColor(red: 0.12, green: 0.14, blue: 0.28, alpha: 1.0),
    CGColor(red: 0.07, green: 0.17, blue: 0.25, alpha: 1.0)
] as CFArray
if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 0.5, 1.0]) {
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(h)), end: CGPoint(x: CGFloat(w), y: 0), options: [])
}

// Subtle glow behind center arrow
let glowColors = [
    CGColor(red: 0.10, green: 0.78, blue: 0.52, alpha: 0.16),
    CGColor(red: 0.10, green: 0.78, blue: 0.52, alpha: 0.0)
] as CFArray
if let rad = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0, 1]) {
    ctx.drawRadialGradient(rad, startCenter: CGPoint(x: 300, y: 205), startRadius: 0,
                           endCenter: CGPoint(x: 300, y: 205), endRadius: 170, options: [])
}

func drawCenteredText(_ text: String, size: CGFloat, bold: Bool, color: CGColor, y: CGFloat) {
    let fontName = (bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString
    let attrs: [CFString: Any] = [
        kCTFontAttributeName: CTFontCreateWithName(fontName, size, nil),
        kCTForegroundColorAttributeName: color
    ]
    let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!)
    let bounds = CTLineGetBoundsWithOptions(line, [])
    ctx.textPosition = CGPoint(x: (CGFloat(w) - bounds.width) / 2.0, y: y)
    CTLineDraw(line, ctx)
}

// Top title
drawCenteredText("Novela QC  v1.2.1", size: 22, bold: true, color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.96), y: 342)
drawCenteredText("Arraste o aplicativo para a pasta Aplicativos", size: 13, bold: false, color: CGColor(red: 0.78, green: 0.84, blue: 0.92, alpha: 0.88), y: 318)

// Subtle drop-target rings for left (App at x=165, y=205) and right (Applications at x=435, y=205)
for cx in [165.0, 435.0] {
    let r = CGRect(x: cx - 64, y: 205 - 64, width: 128, height: 128)
    let p = CGPath(roundedRect: r, cornerWidth: 26, cornerHeight: 26, transform: nil)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.05))
    ctx.addPath(p)
    ctx.fillPath()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
    ctx.setLineWidth(1.5)
    ctx.addPath(p)
    ctx.strokePath()
}

// Sleek emerald arrow in the center pointing right (x: 258 -> 342, y: 205)
ctx.setStrokeColor(CGColor(red: 0.14, green: 0.85, blue: 0.58, alpha: 0.95))
ctx.setLineWidth(5.5)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.beginPath()
ctx.move(to: CGPoint(x: 256, y: 205))
ctx.addLine(to: CGPoint(x: 340, y: 205))
ctx.move(to: CGPoint(x: 322, y: 222))
ctx.addLine(to: CGPoint(x: 342, y: 205))
ctx.addLine(to: CGPoint(x: 322, y: 188))
ctx.strokePath()

// Bottom credit
drawCenteredText("Marcos Mondoni  •  Universal (Apple Silicon & Intel)", size: 10.5, bold: false, color: CGColor(red: 0.65, green: 0.72, blue: 0.82, alpha: 0.75), y: 24)

let outURL = URL(fileURLWithPath: CommandLine.arguments[1])
if let img = ctx.makeImage(),
   let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil) {
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}
print("Saved DMG background to \(outURL.path)")
