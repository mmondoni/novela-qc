import Foundation
import AppKit
import CoreGraphics
import CoreText

final class ReportGenerator {

    // MARK: - WhatsApp Plain Text

    static func generateWhatsAppText(results: [EpisodeQCResult], batchName: String) -> String {
        let sorted = results.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        var lines: [String] = []
        lines.append("QC \(batchName) (\(sorted.count) episódios)")
        lines.append("")

        // 1. CRÍTICOS
        let criticals = sorted.filter { $0.hasCritical }
        lines.append("=== CRÍTICOS (CORRIGIR) ===")
        if criticals.isEmpty {
            lines.append("Nenhum erro crítico detectado.")
        } else {
            for ep in criticals {
                let tag = (ep.fileName as NSString).deletingPathExtension
                lines.append("")
                lines.append("\(tag):")
                for mp in ep.mediaPending {
                    lines.append("- \(mp.start) a \(mp.end) - \(mp.detail)")
                }
                for blk in ep.blackFrames {
                    lines.append("- \(blk.start) a \(blk.end) - \(blk.detail)")
                }
                for fl in ep.flashFrames {
                    lines.append("- \(fl.tc) - \(fl.reason) (frame \(fl.frame))")
                }
                for ai in ep.aiAudioIssues where ai.severity.uppercased().contains("CRÍTICO") || ai.severity.uppercased().contains("CRITICO") {
                    lines.append("- \(ai.tc) - \(ai.detail)")
                }
            }
        }

        // 2. ATENÇÃO (Áudio / Silêncio / Cor)
        let attentions = sorted.filter { $0.hasAttention }
        lines.append("")
        lines.append("=== ATENÇÃO (ÁUDIO / SILÊNCIO / COR) ===")
        if attentions.isEmpty {
            lines.append("Nenhum ponto de atenção.")
        } else {
            for ep in attentions {
                let tag = (ep.fileName as NSString).deletingPathExtension
                for s in ep.silences {
                    lines.append("\(tag): \(s.start) a \(s.end) - \(s.detail)")
                }
                for md in ep.missingDialogue {
                    lines.append("\(tag): \(md.start) a \(md.end) - \(md.detail)")
                }
                for ai in ep.aiAudioIssues where !ai.severity.uppercased().contains("CRÍTICO") && !ai.severity.uppercased().contains("CRITICO") {
                    lines.append("\(tag): \(ai.tc) - \(ai.detail)")
                }
                for c in ep.colorSuspects {
                    lines.append("\(tag): \(c.start) a \(c.end) - possível plano sem cor/Log (Shot \(c.shot))")
                }
            }
        }

        // 3. LEGENDAS
        let subEps = sorted.filter { $0.hasSubTypos }
        lines.append("")
        lines.append("=== LEGENDAS (CONFERIR / CORRIGIR) ===")
        if subEps.isEmpty {
            lines.append("Nenhum erro de legenda detectado.")
        } else {
            for ep in subEps {
                let tag = (ep.fileName as NSString).deletingPathExtension
                lines.append("")
                lines.append("\(tag):")
                for aiSub in ep.aiSubtitleIssues {
                    lines.append("- \(aiSub.tc) - \(aiSub.detail)")
                }
                for st in ep.subtitleTypos {
                    lines.append("- \(st.tc) - \"\(st.text)\" (\(st.note))")
                }
            }
        }

        let cleanCount = sorted.filter { !$0.hasCritical }.count
        lines.append("")
        lines.append("Resumo: \(criticals.count) crítico(s) | \(cleanCount)/\(sorted.count) sem erro crítico.")
        return lines.joined(separator: "\n")
    }

    // MARK: - Full PDF Report (CoreGraphics + AppKit NSAttributedString)

    static func generatePDF(results: [EpisodeQCResult], batchName: String, to pdfURL: URL) -> Bool {
        let sorted = results.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }

        let pageW: CGFloat = 595.2 // A4 width in pt
        let pageH: CGFloat = 841.8 // A4 height in pt
        let margin: CGFloat = 42.0
        let contentW = pageW - margin * 2

        var mediaBox = CGRect(x: 0, y: 0, width: pageW, height: pageH)
        guard let ctx = CGContext(pdfURL as CFURL, mediaBox: &mediaBox, nil) else { return false }

        var currentY: CGFloat = pageH - margin
        var pageNum = 0

        func beginPage() {
            if pageNum > 0 { ctx.endPDFPage() }
            pageNum += 1
            ctx.beginPDFPage(nil)
            currentY = pageH - margin

            // Footer
            let footerStr = "Novela QC — \(batchName)   |   Página \(pageNum)"
            drawText(footerStr, font: NSFont.systemFont(ofSize: 8.5), color: NSColor.gray, x: margin, y: 20, maxWidth: contentW, in: ctx)
        }

        func ensureSpace(_ needed: CGFloat) {
            if currentY - needed < margin + 16 {
                beginPage()
            }
        }

        func drawText(_ text: String, font: NSFont, color: NSColor, x: CGFloat, y: CGFloat, maxWidth: CGFloat, in context: CGContext) -> CGFloat {
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byWordWrapping
            para.lineSpacing = 2.0
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: para
            ]
            let attr = NSAttributedString(string: text, attributes: attrs)
            let framesetter = CTFramesetterCreateWithAttributedString(attr)
            let fitSize = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter, CFRangeMake(0, attr.length), nil,
                CGSize(width: maxWidth, height: 10000), nil
            )
            let h = ceil(fitSize.height)
            let rect = CGRect(x: x, y: y - h, width: maxWidth, height: h)
            let path = CGPath(rect: rect, transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, attr.length), path, nil)
            CTFrameDraw(frame, context)
            return h
        }

        func addParagraph(_ text: String, size: CGFloat = 10, bold: Bool = false, color: NSColor = .black, indent: CGFloat = 0, spacingAfter: CGFloat = 5) {
            let font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
            let para = NSMutableParagraphStyle()
            para.lineSpacing = 2.0
            let attr = NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: para])
            let fs = CTFramesetterCreateWithAttributedString(attr)
            let est = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRangeMake(0, attr.length), nil, CGSize(width: contentW - indent, height: 10000), nil)
            ensureSpace(ceil(est.height) + spacingAfter + 4)
            let usedH = drawText(text, font: font, color: color, x: margin + indent, y: currentY, maxWidth: contentW - indent, in: ctx)
            currentY -= (usedH + spacingAfter)
        }

        func addSectionHeader(_ title: String, accent: NSColor) {
            ensureSpace(34)
            currentY -= 8
            ctx.setFillColor(accent.withAlphaComponent(0.12).cgColor)
            ctx.fill(CGRect(x: margin, y: currentY - 22, width: contentW, height: 22))
            ctx.setFillColor(accent.cgColor)
            ctx.fill(CGRect(x: margin, y: currentY - 22, width: 4, height: 22))
            _ = drawText(title, font: NSFont.boldSystemFont(ofSize: 12), color: accent, x: margin + 10, y: currentY - 4, maxWidth: contentW - 14, in: ctx)
            currentY -= 28
        }

        // Start Page 1
        beginPage()

        let df = DateFormatter()
        df.dateFormat = "dd/MM/yyyy HH:mm"

        addParagraph("Relatório Técnico de QC — \(batchName)", size: 18, bold: true, color: NSColor(calibratedRed: 0.1, green: 0.12, blue: 0.2, alpha: 1), spacingAfter: 4)
        addParagraph("Gerado em \(df.string(from: Date()))  •  \(sorted.count) episódios analisados", size: 9.5, color: .darkGray, spacingAfter: 12)

        // Summary boxes
        let critCount = sorted.filter { $0.hasCritical }.count
        let attCount = sorted.filter { $0.hasAttention }.count
        let subCount = sorted.reduce(0) { $0 + $1.subtitleTypos.count + $1.aiSubtitleIssues.count }
        let okCount = sorted.count - critCount

        let cards: [(String, String, NSColor)] = [
            ("CRÍTICOS", "\(critCount)", critCount > 0 ? .systemRed : .systemGreen),
            ("ATENÇÃO", "\(attCount)", attCount > 0 ? .systemOrange : .systemGreen),
            ("LEGENDAS", "\(subCount)", subCount > 0 ? .systemBlue : .systemGreen),
            ("APROVADOS", "\(okCount)/\(sorted.count)", .systemGreen)
        ]
        let cardGap: CGFloat = 10
        let cardW = (contentW - cardGap * 3) / 4
        let cardH: CGFloat = 46
        ensureSpace(cardH + 14)
        for (i, card) in cards.enumerated() {
            let cx = margin + CGFloat(i) * (cardW + cardGap)
            let rect = CGRect(x: cx, y: currentY - cardH, width: cardW, height: cardH)
            ctx.setFillColor(card.2.withAlphaComponent(0.10).cgColor)
            ctx.fill(rect)
            ctx.setStrokeColor(card.2.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(rect)
            _ = drawText(card.0, font: NSFont.boldSystemFont(ofSize: 8), color: .darkGray, x: cx + 8, y: currentY - 7, maxWidth: cardW - 16, in: ctx)
            _ = drawText(card.1, font: NSFont.boldSystemFont(ofSize: 16), color: card.2, x: cx + 8, y: currentY - 21, maxWidth: cardW - 16, in: ctx)
        }
        currentY -= (cardH + 14)

        // 1. Critical Issues
        addSectionHeader("1. Erros Críticos (Vídeo & Áudio)", accent: .systemRed)
        let criticalEps = sorted.filter { $0.hasCritical }
        if criticalEps.isEmpty {
            addParagraph("Nenhum erro crítico encontrado no lote.", color: .darkGray)
        } else {
            for ep in criticalEps {
                addParagraph("\(ep.fileName)  (\(String(format: "%.1fs | %.2f fps", ep.duration, ep.fps)))", size: 10.5, bold: true, color: .black, spacingAfter: 3)
                for mp in ep.mediaPending {
                    addParagraph("• [MEDIA PENDING] \(mp.start) → \(mp.end) — \(mp.detail)", size: 9.5, color: .systemRed, indent: 12, spacingAfter: 2)
                }
                for blk in ep.blackFrames {
                    addParagraph("• [BLACK] \(blk.start) → \(blk.end) — \(blk.detail)", size: 9.5, color: .systemRed, indent: 12, spacingAfter: 2)
                }
                for fl in ep.flashFrames {
                    addParagraph("• [FLASH FRAME] \(fl.tc) (frame \(fl.frame)) — \(fl.reason)", size: 9.5, color: .systemRed, indent: 12, spacingAfter: 2)
                }
                for ai in ep.aiAudioIssues where ai.severity.uppercased().contains("CRÍTICO") || ai.severity.uppercased().contains("CRITICO") {
                    addParagraph("• [ÁUDIO] \(ai.tc) — \(ai.detail)", size: 9.5, color: .systemRed, indent: 12, spacingAfter: 2)
                }
                currentY -= 4
            }
        }

        // 2. Attention Issues
        addSectionHeader("2. Pontos de Atenção (Silêncios / Sem Diálogo / Cor)", accent: .systemOrange)
        let attEps = sorted.filter { $0.hasAttention }
        if attEps.isEmpty {
            addParagraph("Nenhum ponto de atenção detectado.", color: .darkGray)
        } else {
            for ep in attEps {
                let tag = ep.fileName
                for s in ep.silences {
                    addParagraph("• \(tag) [\(s.start) → \(s.end)] \(s.kind): \(s.detail)", size: 9.5, indent: 6, spacingAfter: 2)
                }
                for md in ep.missingDialogue {
                    addParagraph("• \(tag) [\(md.start) → \(md.end)] \(md.detail)", size: 9.5, indent: 6, spacingAfter: 2)
                }
                for ai in ep.aiAudioIssues where !ai.severity.uppercased().contains("CRÍTICO") && !ai.severity.uppercased().contains("CRITICO") {
                    addParagraph("• \(tag) [\(ai.tc)] Áudio: \(ai.detail)", size: 9.5, indent: 6, spacingAfter: 2)
                }
                for c in ep.colorSuspects {
                    addParagraph("• \(tag) [\(c.start) → \(c.end)] Suspeita de cor/Log — Shot \(c.shot) (Y02=\(Int(c.y02)), C=\(Int(c.contrast)))", size: 9.5, indent: 6, spacingAfter: 2)
                }
            }
        }

        // 3. Subtitle Typos & AI Mismatches
        addSectionHeader("3. Revisão de Legendas (Áudio × Roteiro × Ortografia)", accent: .systemBlue)
        let subEps = sorted.filter { $0.hasSubTypos }
        if subEps.isEmpty {
            addParagraph("Nenhum erro de legenda detectado.", color: .darkGray)
        } else {
            for ep in subEps {
                addParagraph(ep.fileName, size: 10, bold: true, color: .black, spacingAfter: 2)
                for aiSub in ep.aiSubtitleIssues {
                    addParagraph("• [\(aiSub.tc)] \(aiSub.detail)", size: 9.2, indent: 10, spacingAfter: 2)
                }
                for st in ep.subtitleTypos {
                    addParagraph("• [\(st.tc)] \"\(st.text)\" — \(st.note)", size: 9.2, indent: 10, spacingAfter: 2)
                }
                currentY -= 3
            }
        }

        // 4. Visual Evidence (embed suspects.jpg for flagged episodes)
        let visualEps = sorted.filter { ($0.hasCritical || !$0.colorSuspects.isEmpty) && $0.suspectsImagePath != nil }
        if !visualEps.isEmpty {
            addSectionHeader("4. Evidências Visuais (Frames Suspeitos)", accent: NSColor(calibratedRed: 0.25, green: 0.25, blue: 0.35, alpha: 1))
            for ep in visualEps {
                guard let path = ep.suspectsImagePath,
                      let nsImg = NSImage(contentsOfFile: path),
                      let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
                let imgW = CGFloat(cgImg.width)
                let imgH = CGFloat(cgImg.height)
                let drawW = contentW
                let drawH = min(320.0, drawW * (imgH / max(1, imgW)))
                let finalW = drawH * (imgW / max(1, imgH))

                ensureSpace(drawH + 26)
                addParagraph("\(ep.fileName) — Frames sinalizados:", size: 9.5, bold: true, spacingAfter: 4)
                ctx.draw(cgImg, in: CGRect(x: margin, y: currentY - drawH, width: min(contentW, finalW), height: drawH))
                currentY -= (drawH + 12)
            }
        }

        // 5. Full Episode Table
        addSectionHeader(visualEps.isEmpty ? "4. Resumo por Episódio" : "5. Resumo por Episódio", accent: .darkGray)
        addParagraph("Legenda: MP = Media Pending/Offline  •  BLK = Black no export  •  FLSH = Frame piscando  •  SIL = Silêncio  •  COR = Suspeita de cor/Log  •  LEG = Erro de legenda", size: 8.2, color: .darkGray, spacingAfter: 6)
        for ep in sorted {
            let status: String
            let col: NSColor
            if ep.hasCritical {
                status = "CRÍTICO"
                col = .systemRed
            } else if ep.hasAttention || ep.hasSubTypos {
                status = "ATENÇÃO"
                col = .systemOrange
            } else {
                status = "OK"
                col = NSColor(calibratedRed: 0.1, green: 0.55, blue: 0.2, alpha: 1)
            }
            let totalLeg = ep.subtitleTypos.count + ep.aiSubtitleIssues.count
            let line = String(format: "%-16@  |  %dx%d  %.2ffps  %5.1fs  |  MP:%d  BLK:%d  FLSH:%d  SIL:%d  COR:%d  LEG:%d  |  %@",
                              ep.fileName as NSString, ep.width, ep.height, ep.fps, ep.duration,
                              ep.mediaPending.count, ep.blackFrames.count, ep.flashFrames.count,
                              ep.silences.count, ep.colorSuspects.count, totalLeg, status as NSString)
            let font = NSFont.monospacedSystemFont(ofSize: 7.5, weight: ep.hasCritical ? .bold : .regular)
            ensureSpace(14)
            let used = drawText(line, font: font, color: col, x: margin, y: currentY, maxWidth: contentW, in: ctx)
            currentY -= (used + 2)
        }

        ctx.endPDFPage()
        ctx.closePDF()
        return FileManager.default.fileExists(atPath: pdfURL.path)
    }
}
