import Foundation
import AVFoundation
import CoreImage
import CoreGraphics
import CoreText
import Vision
import ImageIO
import UniformTypeIdentifiers

// MARK: - Data Models

struct TimeIntervalIssue: Codable, Identifiable {
    let id = UUID()
    let kind: String
    let start: String
    let end: String
    let seconds: Double
    let detail: String
    enum CodingKeys: String, CodingKey { case kind, start, end, seconds, detail }
}

struct FlashIssue: Codable, Identifiable {
    let id = UUID()
    let tc: String
    let frame: Int
    let reason: String
    enum CodingKeys: String, CodingKey { case tc, frame, reason }
}

struct ColorIssue: Codable, Identifiable {
    let id = UUID()
    let shot: Int
    let start: String
    let end: String
    let y02: Double
    let contrast: Double
    let sat: Double
    enum CodingKeys: String, CodingKey { case shot, start, end, y02, contrast, sat }
}

struct SubtitleTypoIssue: Codable, Identifiable {
    let id = UUID()
    let tc: String
    let text: String
    let note: String
    enum CodingKeys: String, CodingKey { case tc, text, note }
}

struct RawSubtitle: Codable {
    let start: String
    let end: String
    let text: String
}

struct EpisodeQCResult: Codable, Identifiable {
    let id = UUID()
    let fileName: String
    let filePath: String
    let width: Int
    let height: Int
    let fps: Double
    let duration: Double
    let totalFrames: Int
    let elapsed: Double

    let mediaPending: [TimeIntervalIssue]
    let blackFrames: [TimeIntervalIssue]
    let flashFrames: [FlashIssue]
    let silences: [TimeIntervalIssue]
    let colorSuspects: [ColorIssue]
    let missingDialogue: [TimeIntervalIssue]
    let subtitleTypos: [SubtitleTypoIssue]
    let rawSubtitles: [RawSubtitle]

    let aiAudioIssues: [AIAudioIssue]
    let aiSubtitleIssues: [AISubtitleIssue]
    let aiNote: String?

    let suspectsImagePath: String?
    let shotsColorImagePath: String?
    let audioPath: String?

    var hasCritical: Bool {
        !mediaPending.isEmpty || !blackFrames.isEmpty || !flashFrames.isEmpty ||
        aiAudioIssues.contains(where: { $0.severity.uppercased().contains("CRÍTICO") || $0.severity.uppercased().contains("CRITICO") })
    }
    var hasAttention: Bool {
        !silences.isEmpty || !colorSuspects.isEmpty || !missingDialogue.isEmpty ||
        aiAudioIssues.contains(where: { !$0.severity.uppercased().contains("CRÍTICO") && !$0.severity.uppercased().contains("CRITICO") })
    }
    var hasSubTypos: Bool {
        !subtitleTypos.isEmpty || !aiSubtitleIssues.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case fileName, filePath, width, height, fps, duration, totalFrames, elapsed
        case mediaPending, blackFrames, flashFrames, silences, colorSuspects, missingDialogue, subtitleTypos, rawSubtitles
        case aiAudioIssues, aiSubtitleIssues, aiNote
        case suspectsImagePath, shotsColorImagePath, audioPath
    }
}

struct QCOptions {
    var exportAudio: Bool = true
    var exportContactSheets: Bool = true
    var directorName: String = "Fábio"
    var geminiApiKey: String = ""
    var geminiModel: String = "gemini-flash-latest"
    var scriptByEpisode: [Int: String] = [:]
}

// MARK: - Helpers

func formatTC(_ seconds: Double, fps: Double) -> String {
    guard seconds.isFinite && seconds >= 0 else { return "00:00:00" }
    let totalFrames = Int((seconds * fps).rounded())
    let fpsInt = max(1, Int(fps.rounded()))
    let ff = totalFrames % fpsInt
    let totalSec = totalFrames / fpsInt
    let ss = totalSec % 60
    let mm = totalSec / 60
    return String(format: "%02d:%02d:%02d", mm, ss, ff)
}

func saveJPEG(_ image: CGImage, to url: URL, quality: CGFloat = 0.78) -> Bool {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        return false
    }
    let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
    CGImageDestinationAddImage(dest, image, opts as CFDictionary)
    return CGImageDestinationFinalize(dest)
}

private func normalizeText(_ s: String) -> String {
    return s.lowercased().filter { $0.isLetter || $0.isNumber }
}

private func isMediaPendingBoilerplate(_ line: String) -> Bool {
    let low = line.lowercased()
    let patterns = [
        "media pending", "medios pendientes", "midia pendente", "mídia pendente",
        "supporto in attesa", "ausstehende medien", "tehende medien",
        "média en attente", "media en attente", "ожидание", "оидание",
        "медиаданных", "media offline", "mídia offline", "midia offline",
        "medios sin conexión", "待定媒体", "メディアを処理", "미디어 보류"
    ]
    for p in patterns {
        if low.contains(p) { return true }
    }
    for scalar in line.unicodeScalars {
        let v = scalar.value
        if (v >= 0x0400 && v <= 0x04FF) ||
           (v >= 0x3040 && v <= 0x30FF) ||
           (v >= 0x4E00 && v <= 0x9FFF) ||
           (v >= 0xAC00 && v <= 0xD7AF) {
            return true
        }
    }
    return false
}

// MARK: - Biquad Bandpass (300Hz - 3000Hz)

private final class Biquad {
    var b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
    var z1: Double = 0, z2: Double = 0

    init(highpass freq: Double, sampleRate: Double, q: Double = 0.707) {
        let w0 = 2.0 * Double.pi * freq / sampleRate
        let cosw = cos(w0)
        let alpha = sin(w0) / (2.0 * q)
        let a0 = 1.0 + alpha
        b0 = ((1.0 + cosw) / 2.0) / a0
        b1 = (-(1.0 + cosw)) / a0
        b2 = ((1.0 + cosw) / 2.0) / a0
        a1 = (-2.0 * cosw) / a0
        a2 = (1.0 - alpha) / a0
    }

    init(lowpass freq: Double, sampleRate: Double, q: Double = 0.707) {
        let w0 = 2.0 * Double.pi * freq / sampleRate
        let cosw = cos(w0)
        let alpha = sin(w0) / (2.0 * q)
        let a0 = 1.0 + alpha
        b0 = ((1.0 - cosw) / 2.0) / a0
        b1 = (1.0 - cosw) / a0
        b2 = ((1.0 - cosw) / 2.0) / a0
        a1 = (-2.0 * cosw) / a0
        a2 = (1.0 - alpha) / a0
    }

    @inline(__always)
    func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

private struct FrameStats {
    let index: Int
    let pts: Double
    let meanY: Double
    let y02: Double
    let y95: Double
    let y98: Double
    let darkRatio: Double
    let yellowGreenRatio: Double
    let redOfflineRatio: Double
    let horizSmoothness: Double
    let meanSat: Double
    let diffPrev: Double
}

private struct AudioWindow {
    let start: Double
    let end: Double
    let rmsDb: Double
    let voiceDb: Double
}

private struct SubtitleEntry {
    let start: Double
    let end: Double
    let text: String
    let minConfidence: Float
}

// MARK: - Subtitle Typo Scanner

private func scanSubtitleTypos(_ subs: [SubtitleEntry], fps: Double) -> [SubtitleTypoIssue] {
    let rules: [(pattern: String, note: String, caseInsensitive: Bool)] = [
        (#"\bbem vind[oa]s?\b"#, "falta hífen: bem-vindo(a/s)", true),
        (#"\bpor favor t[aá]\b"#, "falta vírgula: por favor, tá", true),
        (#"\bvoce\b"#, "conferir acento em \"você\"", false),
        (#"\bnao\b"#, "conferir til em \"não\"", false),
        (#"\bta\b"#, "conferir acento em \"tá\"", false),
        (#"\bja\b"#, "conferir acento em \"já\"", false),
        (#"\bso\b"#, "conferir acento em \"só\"", false),
        (#"\bconcerteza\b|\bcomcerteza\b"#, "corrigir para \"com certeza\"", true),
        (#"(?<!\.)\.\.(?!\.)"#, "dois pontos seguidos (..)", false),
        (#",,"#, "vírgula duplicada", false),
        (#"[a-zà-ú]{2}[A-ZÀ-Ú]"#, "maiúscula no meio da palavra", false)
    ]

    var compiled: [(NSRegularExpression, String)] = []
    for r in rules {
        let opts: NSRegularExpression.Options = r.caseInsensitive ? [.caseInsensitive] : []
        if let rx = try? NSRegularExpression(pattern: r.pattern, options: opts) {
            compiled.append((rx, r.note))
        }
    }

    var results: [SubtitleTypoIssue] = []
    var seenKeys = Set<String>()
    for sub in subs {
        let txt = sub.text
        let range = NSRange(txt.startIndex..<txt.endIndex, in: txt)
        for (rx, note) in compiled {
            if rx.firstMatch(in: txt, options: [], range: range) != nil {
                let key = "\(normalizeText(txt))|\(note)"
                if !seenKeys.contains(key) {
                    seenKeys.insert(key)
                    results.append(SubtitleTypoIssue(tc: formatTC(sub.start, fps: fps), text: txt, note: note))
                }
                break
            }
        }
    }
    return results
}

// MARK: - Core QC Engine

final class QCEngine {
    static func analyzeEpisode(url: URL, outputDir: URL, options: QCOptions, cancelController: CancelController? = nil) throws -> EpisodeQCResult {
        if cancelController?.isCancelled == true { throw CancellationError() }
        let t0 = Date()
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let asset = AVURLAsset(url: url)

        guard let vTrack = asset.tracks(withMediaType: .video).first else {
            throw NSError(domain: "NovelaQC", code: 1, userInfo: [NSLocalizedDescriptionKey: "Sem faixa de vídeo em \(url.lastPathComponent)"])
        }

        let natSize = vTrack.naturalSize.applying(vTrack.preferredTransform)
        let origW = Int(abs(natSize.width).rounded())
        let origH = Int(abs(natSize.height).rounded())
        let fps = vTrack.nominalFrameRate > 0 ? Double(vTrack.nominalFrameRate) : 29.97
        let duration = CMTimeGetSeconds(asset.duration)

        // 1. Frame-by-frame video analysis
        let frames = try analyzeVideoFrames(asset: asset, track: vTrack, origW: origW, origH: origH, cancelController: cancelController)
        if cancelController?.isCancelled == true { throw CancellationError() }

        // 2. Sequential OCR for subtitles + Media Pending text confirmation
        let (subs, mpOcrTimes) = try runSequentialOCR(asset: asset, track: vTrack, origW: origW, origH: origH, interval: 0.65, cancelController: cancelController)
        if cancelController?.isCancelled == true { throw CancellationError() }

        // 3. Audio analysis
        let audioWindows = try analyzeAudio(asset: asset, cancelController: cancelController)
        if cancelController?.isCancelled == true { throw CancellationError() }

        // 4. Media Pending / Media Offline detection (pixel + smoothness/OCR to avoid wall false positives)
        var mpIntervals: [TimeIntervalIssue] = []
        var curMPStart: Int? = nil
        var curMPKind = ""
        for f in frames {
            let nearMPOcr = mpOcrTimes.contains(where: { abs($0 - f.pts) <= 1.0 })
            let isYellowPending = (f.yellowGreenRatio > 0.72 && (nearMPOcr || f.horizSmoothness < 4.5))
            let isRedOffline = (f.redOfflineRatio > 0.80 && f.horizSmoothness < 4.0)
            let kind = isYellowPending ? "Media Pending" : (isRedOffline ? "Media Offline" : "")
            if !kind.isEmpty {
                if curMPStart == nil { curMPStart = f.index; curMPKind = kind }
            } else if let s = curMPStart {
                let nF = f.index - s
                if nF >= 2 {
                    mpIntervals.append(TimeIntervalIssue(
                        kind: curMPKind,
                        start: formatTC(frames[s].pts, fps: fps),
                        end: formatTC(frames[f.index - 1].pts, fps: fps),
                        seconds: Double(nF) / fps,
                        detail: "\(curMPKind) no vídeo (\(nF) frames)"
                    ))
                }
                curMPStart = nil
            }
        }
        if let s = curMPStart, let last = frames.last {
            let nF = last.index - s + 1
            if nF >= 2 {
                mpIntervals.append(TimeIntervalIssue(
                    kind: curMPKind,
                    start: formatTC(frames[s].pts, fps: fps),
                    end: formatTC(last.pts, fps: fps),
                    seconds: Double(nF) / fps,
                    detail: "\(curMPKind) no vídeo (\(nF) frames)"
                ))
            }
        }

        // 5. Black frames (strict to avoid dark clothing wipes across camera)
        var blackIntervals: [TimeIntervalIssue] = []
        var curBlkStart: Int? = nil
        for f in frames {
            let isBlack = (f.y95 < 16.0 && f.meanY < 6.0 && f.darkRatio > 0.985)
            if isBlack {
                if curBlkStart == nil { curBlkStart = f.index }
            } else if let s = curBlkStart {
                let nF = f.index - s
                blackIntervals.append(TimeIntervalIssue(
                    kind: "Black",
                    start: formatTC(frames[s].pts, fps: fps),
                    end: formatTC(frames[f.index - 1].pts, fps: fps),
                    seconds: Double(nF) / fps,
                    detail: "Black no export (\(nF) frames)"
                ))
                curBlkStart = nil
            }
        }
        if let s = curBlkStart, let last = frames.last {
            let nF = last.index - s + 1
            blackIntervals.append(TimeIntervalIssue(
                kind: "Black",
                start: formatTC(frames[s].pts, fps: fps),
                end: formatTC(last.pts, fps: fps),
                seconds: Double(nF) / fps,
                detail: "Black no export (\(nF) frames)"
            ))
        }

        // 6. Scene cuts & Flash frames (filtering white flashback fades)
        var cuts: [Int] = [0]
        for i in 1..<frames.count {
            let d = frames[i].diffPrev
            var neighbors: [Double] = []
            for j in max(1, i - 5)...min(frames.count - 1, i + 5) where j != i {
                neighbors.append(frames[j].diffPrev)
            }
            neighbors.sort()
            let med = neighbors.isEmpty ? 0.0 : neighbors[neighbors.count / 2]
            if d > 22.0 && d > max(med * 3.4, med + 13.0) {
                cuts.append(i)
            }
        }

        var flashSuspects: [FlashIssue] = []
        for k in 1..<cuts.count {
            let gap = cuts[k] - cuts[k - 1]
            if gap >= 1 && gap <= 3 {
                let fIdx = cuts[k - 1]
                // Ignore intentional white flashback fades (high luma around cut)
                let lo = max(0, fIdx - 2)
                let hi = min(frames.count - 1, fIdx + gap + 2)
                let maxLocalY = frames[lo...hi].map { $0.meanY }.max() ?? 0
                if maxLocalY > 205.0 { continue }
                flashSuspects.append(FlashIssue(
                    tc: formatTC(frames[fIdx].pts, fps: fps),
                    frame: fIdx,
                    reason: "flash frame (\(gap)f)"
                ))
            }
        }

        // 7. Shots & Color / Log analysis
        struct ShotRec {
            let id: Int, sF: Int, eF: Int
            let startPts: Double, endPts: Double, midPts: Double
            let meanY: Double, y02: Double, contrast: Double, meanSat: Double
            let isBlack: Bool, isMP: Bool
        }
        var shots: [ShotRec] = []
        for k in 0..<cuts.count {
            let sF = cuts[k]
            let eF = (k + 1 < cuts.count) ? (cuts[k + 1] - 1) : (frames.count - 1)
            if eF < sF { continue }
            let slice = frames[sF...eF]
            let n = Double(slice.count)
            let mY = slice.reduce(0.0) { $0 + $1.meanY } / n
            let mY02 = slice.reduce(0.0) { $0 + $1.y02 } / n
            let mY98 = slice.reduce(0.0) { $0 + $1.y98 } / n
            let mSat = slice.reduce(0.0) { $0 + $1.meanSat } / n
            let mpR = slice.reduce(0.0) { $0 + max($1.yellowGreenRatio, $1.redOfflineRatio) } / n
            shots.append(ShotRec(
                id: shots.count + 1, sF: sF, eF: eF,
                startPts: frames[sF].pts, endPts: frames[eF].pts, midPts: frames[(sF + eF) / 2].pts,
                meanY: mY, y02: mY02, contrast: mY98 - mY02, meanSat: mSat,
                isBlack: mY < 8.0, isMP: mpR > 0.68
            ))
        }

        let realShots = shots.filter { !$0.isBlack && !$0.isMP && $0.meanY < 200.0 && ($0.eF - $0.sF) >= 10 }
        let sortedC = realShots.map { $0.contrast }.sorted()
        let sortedS = realShots.map { $0.meanSat }.sorted()
        let medC = sortedC.isEmpty ? 180.0 : sortedC[sortedC.count / 2]
        let medS = sortedS.isEmpty ? 0.30 : sortedS[sortedS.count / 2]

        var colorSuspects: [ColorIssue] = []
        for sh in realShots {
            let isFlatLog = (sh.y02 > 30.0 && sh.contrast < 135.0 && sh.meanSat < 0.16)
            let isStrongOutlier = (sh.contrast < medC * 0.58 && sh.y02 > 28.0 && sh.meanSat < medS * 0.65)
            if isFlatLog || isStrongOutlier {
                colorSuspects.append(ColorIssue(
                    shot: sh.id,
                    start: formatTC(sh.startPts, fps: fps),
                    end: formatTC(sh.endPts, fps: fps),
                    y02: sh.y02, contrast: sh.contrast, sat: sh.meanSat
                ))
            }
        }

        // 8. Silences
        var silences: [TimeIntervalIssue] = []
        var curSilStart: Double? = nil
        var silDbSum: Double = 0
        var silCount = 0
        for w in audioWindows {
            if w.rmsDb < -52.0 {
                if curSilStart == nil { curSilStart = w.start; silDbSum = 0; silCount = 0 }
                silDbSum += w.rmsDb
                silCount += 1
            } else if let s = curSilStart {
                let dur = w.start - s
                let isEndTail = (duration - w.start) < 1.0
                if (!isEndTail && dur >= 0.5 && s > 0.2) || (isEndTail && dur >= 1.0) {
                    let avgDb = silDbSum / Double(max(1, silCount))
                    silences.append(TimeIntervalIssue(
                        kind: isEndTail ? "Silêncio final" : "Sem som",
                        start: formatTC(s, fps: fps),
                        end: formatTC(w.start, fps: fps),
                        seconds: dur,
                        detail: String(format: "%.1fs de silêncio (%.1f dB)", dur, avgDb)
                    ))
                }
                curSilStart = nil
            }
        }
        if let s = curSilStart, let last = audioWindows.last {
            let dur = last.end - s
            if dur >= 1.0 {
                let avgDb = silDbSum / Double(max(1, silCount))
                silences.append(TimeIntervalIssue(
                    kind: "Silêncio final",
                    start: formatTC(s, fps: fps),
                    end: formatTC(last.end, fps: fps),
                    seconds: dur,
                    detail: String(format: "%.1fs de silêncio no final (%.1f dB)", dur, avgDb)
                ))
            }
        }

        // 9. Missing dialogue (strict)
        var missingDialogue: [TimeIntervalIssue] = []
        for sub in subs {
            let dur = sub.end - sub.start
            guard dur >= 1.0 else { continue }
            let wins = audioWindows.filter { $0.end > sub.start && $0.start < sub.end }
            guard !wins.isEmpty else { continue }
            let maxV = wins.map { $0.voiceDb }.max() ?? -120.0
            if maxV < -45.0 {
                missingDialogue.append(TimeIntervalIssue(
                    kind: "Sem diálogo",
                    start: formatTC(sub.start, fps: fps),
                    end: formatTC(sub.end, fps: fps),
                    seconds: dur,
                    detail: "Possível falta de diálogo (voz \(String(format: "%.0f", maxV)) dB): \"\(sub.text)\""
                ))
            }
        }

        // 10. Subtitle typos
        let subtitleTypos = scanSubtitleTypos(subs, fps: fps)

        // 11. Contact Sheets
        var shotsColorPath: String? = nil
        var suspectsPath: String? = nil
        if options.exportContactSheets {
            let shotItems: [(Double, String)] = shots.filter { !$0.isBlack && ($0.eF - $0.sF) >= 5 }.prefix(60).map { sh in
                let tag = sh.isMP ? "MP" : String(format: "S%02d", sh.id)
                return (sh.midPts, String(format: "%@ %@ c%.0f", tag, formatTC(sh.startPts, fps: fps), sh.contrast))
            }
            if !shotItems.isEmpty {
                let outU = outputDir.appendingPathComponent("shots_color.jpg")
                buildContactSheet(asset: asset, items: shotItems, outURL: outU, thumbW: 160, thumbH: 284, cols: 6)
                shotsColorPath = outU.path
            }

            var suspItems: [(Double, String)] = []
            for mp in mpIntervals.prefix(6) {
                if let f = frames.first(where: { formatTC($0.pts, fps: fps) == mp.start }) {
                    suspItems.append((f.pts, "MP \(mp.start)"))
                }
            }
            for fl in flashSuspects.prefix(6) {
                for off in [-1, 0, 1] {
                    let idx = min(frames.count - 1, max(0, fl.frame + off))
                    suspItems.append((frames[idx].pts, "FLSH f\(idx) \(formatTC(frames[idx].pts, fps: fps))"))
                }
            }
            for cs in colorSuspects.prefix(6) {
                if let sh = shots.first(where: { $0.id == cs.shot }) {
                    suspItems.append((sh.midPts, "COR S\(cs.shot) \(cs.start)"))
                }
            }
            if !suspItems.isEmpty {
                let outU = outputDir.appendingPathComponent("suspects.jpg")
                buildContactSheet(asset: asset, items: suspItems, outURL: outU, thumbW: 180, thumbH: 320, cols: 6)
                suspectsPath = outU.path
            }
        }

        // 12. Export audio.m4a (always needed when AI audit is enabled, or when user checks exportAudio)
        var audioOutPath: String? = nil
        let needsAI = !options.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if options.exportAudio || needsAI {
            let audioURL = outputDir.appendingPathComponent("audio.m4a")
            try? FileManager.default.removeItem(at: audioURL)
            if let exp = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) {
                exp.outputURL = audioURL
                exp.outputFileType = .m4a
                let sem = DispatchSemaphore(value: 0)
                exp.exportAsynchronously { sem.signal() }
                sem.wait()
                if exp.status == .completed {
                    audioOutPath = audioURL.path
                }
            }
        }

        // 13. Build raw subtitles + run AI / Script Audit
        let rawSubs: [RawSubtitle] = subs.map {
            let sSec = Int($0.start.rounded(.down))
            let eSec = Int($0.end.rounded(.down))
            return RawSubtitle(
                start: String(format: "%02d:%02d", sSec / 60, sSec % 60),
                end: String(format: "%02d:%02d", eSec / 60, eSec % 60),
                text: $0.text
            )
        }

        var epScript: String? = nil
        if !options.scriptByEpisode.isEmpty {
            if let num = ScriptParser.extractEpisodeNumber(from: url.lastPathComponent), let chunk = options.scriptByEpisode[num] {
                epScript = chunk
            } else if let fallback = options.scriptByEpisode[0] {
                epScript = fallback
            }
        }

        let aiOut = GeminiAIAuditor.auditEpisode(
            epFileName: url.lastPathComponent,
            audioURL: audioOutPath.map { URL(fileURLWithPath: $0) },
            subtitles: rawSubs,
            episodeScript: epScript,
            apiKey: options.geminiApiKey,
            model: options.geminiModel,
            directorName: options.directorName,
            cancelController: cancelController
        )
        if cancelController?.isCancelled == true { throw CancellationError() }

        // If user didn't want to keep audio.m4a on disk, clean it up after AI audit
        if !options.exportAudio, let p = audioOutPath {
            try? FileManager.default.removeItem(atPath: p)
            audioOutPath = nil
        }

        let res = EpisodeQCResult(
            fileName: url.lastPathComponent,
            filePath: url.path,
            width: origW,
            height: origH,
            fps: fps,
            duration: duration,
            totalFrames: frames.count,
            elapsed: Date().timeIntervalSince(t0),
            mediaPending: mpIntervals,
            blackFrames: blackIntervals,
            flashFrames: flashSuspects,
            silences: silences,
            colorSuspects: colorSuspects,
            missingDialogue: missingDialogue,
            subtitleTypos: subtitleTypos,
            rawSubtitles: rawSubs,
            aiAudioIssues: aiOut.audioIssues,
            aiSubtitleIssues: aiOut.subtitleIssues,
            aiNote: aiOut.note,
            suspectsImagePath: suspectsPath,
            shotsColorImagePath: shotsColorPath,
            audioPath: audioOutPath
        )

        if let data = try? JSONEncoder().encode(res) {
            try? data.write(to: outputDir.appendingPathComponent("report.json"))
        }
        return res
    }

    // MARK: - Internal Passes

    private static func analyzeVideoFrames(asset: AVAsset, track: AVAssetTrack, origW: Int, origH: Int, cancelController: CancelController? = nil) throws -> [FrameStats] {
        let scale = 180.0 / Double(max(1, min(origW, origH)))
        let dstW = max(16, (Int((Double(origW) * scale).rounded()) / 2) * 2)
        let dstH = max(16, (Int((Double(origH) * scale).rounded()) / 2) * 2)

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: dstW,
            kCVPixelBufferHeightKey as String: dstH
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.startReading()

        var stats: [FrameStats] = []
        var prevLuma = [UInt8]()
        var frameIdx = 0
        var hist = [Int](repeating: 0, count: 256)

        while let sb = output.copyNextSampleBuffer() {
            if frameIdx % 30 == 0 && cancelController?.isCancelled == true {
                reader.cancelReading()
                throw CancellationError()
            }
            let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }

            let w = CVPixelBufferGetWidth(pb)
            let h = CVPixelBufferGetHeight(pb)
            let bpr = CVPixelBufferGetBytesPerRow(pb)
            guard let base = CVPixelBufferGetBaseAddress(pb) else { continue }
            let bytes = base.assumingMemoryBound(to: UInt8.self)

            let totalPixels = w * h
            var currLuma = [UInt8](repeating: 0, count: totalPixels)
            for k in 0..<256 { hist[k] = 0 }

            var sumY: Double = 0
            var sumSat: Double = 0
            var darkCount = 0
            var ygCount = 0
            var redCount = 0
            var diffSum = 0
            var hDiffSum = 0
            let hasPrev = (prevLuma.count == totalPixels)

            var pIdx = 0
            for y in 0..<h {
                let row = bytes.advanced(by: y * bpr)
                var prevRowLuma = 0
                for x in 0..<w {
                    let off = x * 4
                    let b = Int(row[off])
                    let g = Int(row[off + 1])
                    let r = Int(row[off + 2])

                    let luma = (54 * r + 183 * g + 19 * b) >> 8
                    let lumaU8 = UInt8(min(255, max(0, luma)))
                    currLuma[pIdx] = lumaU8
                    hist[Int(lumaU8)] += 1
                    sumY += Double(luma)
                    if luma < 16 { darkCount += 1 }
                    if x > 0 { hDiffSum += abs(luma - prevRowLuma) }
                    prevRowLuma = luma

                    if g >= r - 18 && g > b + 35 && r > b + 20 && g > 75 { ygCount += 1 }
                    if r > 110 && r > (g * 17) / 10 && r > (b * 17) / 10 { redCount += 1 }

                    let mx = max(r, max(g, b))
                    let mn = min(r, min(g, b))
                    if mx > 0 { sumSat += Double(mx - mn) / Double(mx) }

                    if hasPrev {
                        let d = Int(lumaU8) - Int(prevLuma[pIdx])
                        diffSum += d >= 0 ? d : -d
                    }
                    pIdx += 1
                }
            }

            func percentile(_ p: Double) -> Double {
                let target = Int(Double(totalPixels) * p)
                var acc = 0
                for v in 0..<256 {
                    acc += hist[v]
                    if acc >= target { return Double(v) }
                }
                return 255.0
            }

            stats.append(FrameStats(
                index: frameIdx,
                pts: pts,
                meanY: sumY / Double(totalPixels),
                y02: percentile(0.02),
                y95: percentile(0.95),
                y98: percentile(0.98),
                darkRatio: Double(darkCount) / Double(totalPixels),
                yellowGreenRatio: Double(ygCount) / Double(totalPixels),
                redOfflineRatio: Double(redCount) / Double(totalPixels),
                horizSmoothness: Double(hDiffSum) / Double(max(1, totalPixels)),
                meanSat: sumSat / Double(totalPixels),
                diffPrev: hasPrev ? Double(diffSum) / Double(totalPixels) : 0.0
            ))
            prevLuma = currLuma
            frameIdx += 1
        }
        return stats
    }

    private static func runSequentialOCR(asset: AVAsset, track: AVAssetTrack, origW: Int, origH: Int, interval: Double, cancelController: CancelController? = nil) throws -> ([SubtitleEntry], [Double]) {
        let ocrScale = 540.0 / Double(max(1, min(origW, origH)))
        let ocrW = max(16, (Int((Double(origW) * ocrScale).rounded()) / 2) * 2)
        let ocrH = max(16, (Int((Double(origH) * ocrScale).rounded()) / 2) * 2)

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: ocrW,
            kCVPixelBufferHeightKey as String: ocrH
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.startReading()

        let ciCtx = CIContext(options: [.useSoftwareRenderer: false])
        var rawSamples: [(Double, String, Float)] = []
        var mpTimes: [Double] = []
        var nextPts: Double = 0.0

        while let sb = output.copyNextSampleBuffer() {
            if cancelController?.isCancelled == true {
                reader.cancelReading()
                throw CancellationError()
            }
            let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
            if pts < nextPts { continue }
            nextPts = pts + interval

            guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
            let ciImg = CIImage(cvPixelBuffer: pb)
            let ext = ciImg.extent
            let cropRect = CGRect(x: ext.minX, y: ext.minY + ext.height * 0.12, width: ext.width, height: ext.height * 0.36)
            if let cg = ciCtx.createCGImage(ciImg, from: cropRect) {
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.recognitionLanguages = ["pt-BR", "pt-PT"]
                req.usesLanguageCorrection = false
                let handler = VNImageRequestHandler(cgImage: cg, options: [:])
                try? handler.perform([req])
                if let results = req.results, !results.isEmpty {
                    let sorted = results.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
                    var lines: [String] = []
                    var minConf: Float = 1.0
                    var sawMP = false
                    for obs in sorted {
                        if let cand = obs.topCandidates(1).first {
                            let s = cand.string.trimmingCharacters(in: .whitespacesAndNewlines)
                            if s.isEmpty || cand.confidence < 0.38 { continue }
                            if isMediaPendingBoilerplate(s) {
                                sawMP = true
                            } else {
                                lines.append(s)
                                if cand.confidence < minConf { minConf = cand.confidence }
                            }
                        }
                    }
                    if sawMP { mpTimes.append(pts) }
                    let combined = lines.joined(separator: " / ")
                    if !combined.isEmpty { rawSamples.append((pts, combined, minConf)) }
                }
            }
        }

        var merged: [SubtitleEntry] = []
        for (ts, txt, conf) in rawSamples {
            if let last = merged.last,
               (ts - last.end) <= interval * 1.6,
               normalizeText(last.text) == normalizeText(txt) {
                let best = txt.count >= last.text.count ? txt : last.text
                merged[merged.count - 1] = SubtitleEntry(start: last.start, end: ts + interval, text: best, minConfidence: min(last.minConfidence, conf))
            } else {
                merged.append(SubtitleEntry(start: ts, end: ts + interval, text: txt, minConfidence: conf))
            }
        }
        return (merged, mpTimes)
    }

    private static func analyzeAudio(asset: AVAsset, cancelController: CancelController? = nil) throws -> [AudioWindow] {
        guard let track = asset.tracks(withMediaType: .audio).first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let targetSR = 16000.0
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: targetSR,
            AVNumberOfChannelsKey: 1
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.startReading()

        let hp = Biquad(highpass: 300.0, sampleRate: targetSR)
        let lp = Biquad(lowpass: 3000.0, sampleRate: targetSR)
        let winSize = Int(targetSR * 0.1)
        var windows: [AudioWindow] = []
        var sumSq = 0.0, sumVSq = 0.0
        var count = 0, wIdx = 0

        while let sb = output.copyNextSampleBuffer() {
            if cancelController?.isCancelled == true {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let bb = CMSampleBufferGetDataBuffer(sb) else { continue }
            var length = 0
            var ptr: UnsafeMutablePointer<Int8>?
            CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &ptr)
            guard let p = ptr else { continue }
            let nFloats = length / MemoryLayout<Float>.size
            let floats = p.withMemoryRebound(to: Float.self, capacity: nFloats) { $0 }
            for i in 0..<nFloats {
                let s = Double(floats[i])
                sumSq += s * s
                let v = lp.process(hp.process(s))
                sumVSq += v * v
                count += 1
                if count >= winSize {
                    let rms = sqrt(sumSq / Double(count))
                    let vrms = sqrt(sumVSq / Double(count))
                    let start = Double(wIdx) * 0.1
                    windows.append(AudioWindow(
                        start: start, end: start + 0.1,
                        rmsDb: rms > 1e-9 ? 20.0 * log10(rms) : -120.0,
                        voiceDb: vrms > 1e-9 ? 20.0 * log10(vrms) : -120.0
                    ))
                    sumSq = 0; sumVSq = 0; count = 0; wIdx += 1
                }
            }
        }
        if count > 0 {
            let rms = sqrt(sumSq / Double(count))
            let vrms = sqrt(sumVSq / Double(count))
            let start = Double(wIdx) * 0.1
            windows.append(AudioWindow(
                start: start, end: start + Double(count) / targetSR,
                rmsDb: rms > 1e-9 ? 20.0 * log10(rms) : -120.0,
                voiceDb: vrms > 1e-9 ? 20.0 * log10(vrms) : -120.0
            ))
        }
        return windows
    }

    private static func buildContactSheet(asset: AVAsset, items: [(time: Double, label: String)], outURL: URL, thumbW: Int, thumbH: Int, cols: Int) {
        guard !items.isEmpty else { return }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.02, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.02, preferredTimescale: 600)
        gen.maximumSize = CGSize(width: thumbW * 2, height: thumbH * 2)

        let rows = (items.count + cols - 1) / cols
        let pad = 6, labelH = 22
        let cellW = thumbW + pad, cellH = thumbH + labelH + pad
        let sheetW = cols * cellW + pad, sheetH = rows * cellH + pad

        guard let ctx = CGContext(
            data: nil, width: sheetW, height: sheetH, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }

        ctx.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))

        for (idx, item) in items.enumerated() {
            let r = idx / cols, c = idx % cols
            let x = pad + c * cellW
            let imgY = sheetH - pad - r * cellH - thumbH
            if let cg = try? gen.copyCGImage(at: CMTime(seconds: max(0, item.time), preferredTimescale: 600), actualTime: nil) {
                ctx.draw(cg, in: CGRect(x: x, y: imgY, width: thumbW, height: thumbH))
            }
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.85))
            ctx.fill(CGRect(x: x, y: imgY - labelH, width: thumbW, height: labelH))
            let attrs: [CFString: Any] = [
                kCTFontAttributeName: CTFontCreateWithName("Menlo-Bold" as CFString, 11, nil),
                kCTForegroundColorAttributeName: CGColor(red: 1, green: 0.95, blue: 0.3, alpha: 1)
            ]
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, item.label as CFString, attrs as CFDictionary)!)
            ctx.textPosition = CGPoint(x: x + 4, y: imgY - labelH + 6)
            CTLineDraw(line, ctx)
        }
        if let img = ctx.makeImage() { _ = saveJPEG(img, to: outURL) }
    }
}
