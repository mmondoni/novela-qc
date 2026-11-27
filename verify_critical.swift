import Foundation
import AVFoundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

func saveJPEG(_ image: CGImage, to url: URL) {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
    CGImageDestinationFinalize(dest)
}

let checks: [(ep: String, times: [Double], label: String)] = [
    ("EP30", [161.30, 161.50, 161.80, 162.10], "EP30_MP"),
    ("EP51", [112.50, 112.60, 112.63, 112.70], "EP51_OFFLINE"),
    ("EP34", [97.45, 97.55, 97.65, 97.80], "EP34_BLACK"),
    ("EP56", [18.70, 18.77, 18.80, 18.87], "EP56_CUT"),
]

let thumbW = 200, thumbH = 356, pad = 6, labelH = 22
let cols = 4, rows = checks.count
let sheetW = cols * (thumbW + pad) + pad
let sheetH = rows * (thumbH + labelH + pad) + pad
let ctx = CGContext(data: nil, width: sheetW, height: sheetH, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))

for (r, item) in checks.enumerated() {
    let url = URL(fileURLWithPath: "/Users/marcosmondoni/Movies/ESPOSA/V2/V2/\(item.ep).mp4")
    let asset = AVURLAsset(url: url)
    let gen = AVAssetImageGenerator(asset: asset)
    gen.appliesPreferredTrackTransform = true
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    gen.maximumSize = CGSize(width: 400, height: 712)

    for (c, t) in item.times.enumerated() {
        let x = pad + c * (thumbW + pad)
        let yTop = sheetH - pad - r * (thumbH + labelH + pad)
        let imgY = yTop - thumbH
        if let cg = try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) {
            ctx.draw(cg, in: CGRect(x: x, y: imgY, width: thumbW, height: thumbH))
        }
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.85))
        ctx.fill(CGRect(x: x, y: imgY - labelH, width: thumbW, height: labelH))
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: CTFontCreateWithName("Menlo-Bold" as CFString, 11, nil),
            kCTForegroundColorAttributeName: CGColor(red: 1, green: 0.95, blue: 0.3, alpha: 1)
        ]
        let str = String(format: "%@ %.2fs", item.label, t)
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, str as CFString, attrs as CFDictionary)!)
        ctx.textPosition = CGPoint(x: x + 4, y: imgY - labelH + 6)
        CTLineDraw(line, ctx)
    }
}

if let img = ctx.makeImage() {
    saveJPEG(img, to: URL(fileURLWithPath: "/Users/marcosmondoni/.gemini/antigravity/scratch/novela-qc/out/verify_critical.jpg"))
}
print("Saved verify_critical.jpg")
