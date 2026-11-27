import Foundation
import AppKit
import CoreGraphics
import CoreText

let args = CommandLine.arguments
guard args.count >= 3 else { exit(1) }
let txtPath = args[1]
let pdfPath = args[2]

let content = (try? String(contentsOfFile: txtPath, encoding: .utf8)) ?? ""
let lines = content.components(separatedBy: "\n")

let pageW: CGFloat = 595.2
let pageH: CGFloat = 841.8
let margin: CGFloat = 42.0
let contentW = pageW - margin * 2
var mediaBox = CGRect(x: 0, y: 0, width: pageW, height: pageH)
guard let ctx = CGContext(URL(fileURLWithPath: pdfPath) as CFURL, mediaBox: &mediaBox, nil) else { exit(1) }

var currentY: CGFloat = pageH - margin
var pageNum = 0

func drawText(_ text: String, font: NSFont, color: NSColor, x: CGFloat, y: CGFloat, maxWidth: CGFloat) -> CGFloat {
    let para = NSMutableParagraphStyle()
    para.lineBreakMode = .byWordWrapping
    para.lineSpacing = 2.0
    let attr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para])
    let fs = CTFramesetterCreateWithAttributedString(attr)
    let fit = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRangeMake(0, attr.length), nil, CGSize(width: maxWidth, height: 10000), nil)
    let h = ceil(fit.height)
    let rect = CGRect(x: x, y: y - h, width: maxWidth, height: h)
    let frame = CTFramesetterCreateFrame(fs, CFRangeMake(0, attr.length), CGPath(rect: rect, transform: nil), nil)
    CTFrameDraw(frame, ctx)
    return h
}

func beginPage() {
    if pageNum > 0 { ctx.endPDFPage() }
    pageNum += 1
    ctx.beginPDFPage(nil)
    currentY = pageH - margin
    _ = drawText("Esposa da Sorte — QC Completo V2 (EP11–EP60)   |   Página \(pageNum)", font: NSFont.systemFont(ofSize: 8.5), color: .gray, x: margin, y: 20, maxWidth: contentW)
}

func ensureSpace(_ h: CGFloat) {
    if currentY - h < margin + 16 { beginPage() }
}

beginPage()

let df = DateFormatter()
df.dateFormat = "dd/MM/yyyy HH:mm"

_ = drawText("Relatório Completo de QC — Esposa da Sorte (V2)", font: NSFont.boldSystemFont(ofSize: 17), color: NSColor(calibratedRed: 0.1, green: 0.12, blue: 0.2, alpha: 1), x: margin, y: currentY, maxWidth: contentW)
currentY -= 24
_ = drawText("Gerado em \(df.string(from: Date()))  •  50 episódios (EP11_1 a EP60_1)  •  Vídeo + Áudio + Legenda × Roteiro", font: NSFont.systemFont(ofSize: 9.5), color: .darkGray, x: margin, y: currentY, maxWidth: contentW)
currentY -= 22

for rawLine in lines.dropFirst() {
    let line = rawLine.trimmingCharacters(in: .whitespaces)
    if line.isEmpty {
        currentY -= 4
        continue
    }
    if line.hasPrefix("===") && line.hasSuffix("===") {
        let title = line.replacingOccurrences(of: "===", with: "").trimmingCharacters(in: .whitespaces)
        let accent: NSColor = title.contains("CRÍTICOS") ? .systemRed : (title.contains("ATENÇÃO") ? .systemOrange : (title.contains("LEGENDAS") ? .systemBlue : .systemGreen))
        ensureSpace(32)
        currentY -= 6
        ctx.setFillColor(accent.withAlphaComponent(0.12).cgColor)
        ctx.fill(CGRect(x: margin, y: currentY - 21, width: contentW, height: 21))
        ctx.setFillColor(accent.cgColor)
        ctx.fill(CGRect(x: margin, y: currentY - 21, width: 4, height: 21))
        _ = drawText(title, font: NSFont.boldSystemFont(ofSize: 11.5), color: accent, x: margin + 10, y: currentY - 4, maxWidth: contentW - 14)
        currentY -= 26
    } else if line.hasPrefix("EP") && line.hasSuffix(":") {
        ensureSpace(22)
        currentY -= 3
        let h = drawText(line, font: NSFont.boldSystemFont(ofSize: 10), color: .black, x: margin, y: currentY, maxWidth: contentW)
        currentY -= (h + 2)
    } else if line.hasPrefix("- ") {
        let isCrit = line.contains("Voz do Fábio") || line.contains("sentido oposto")
        let font = isCrit ? NSFont.boldSystemFont(ofSize: 9.2) : NSFont.systemFont(ofSize: 9.2)
        let col: NSColor = line.contains("Voz do Fábio") ? .systemRed : .black
        ensureSpace(24)
        let h = drawText("• " + String(line.dropFirst(2)), font: font, color: col, x: margin + 10, y: currentY, maxWidth: contentW - 10)
        currentY -= (h + 2.5)
    } else {
        ensureSpace(22)
        let h = drawText(line, font: NSFont.systemFont(ofSize: 9.2), color: .black, x: margin, y: currentY, maxWidth: contentW)
        currentY -= (h + 2.5)
    }
}

ctx.endPDFPage()
ctx.closePDF()
print("PDF saved to \(pdfPath)")
