import Foundation
import AVFoundation
import CoreImage
import CoreGraphics
import CoreText
import Vision
import ImageIO
import UniformTypeIdentifiers
import Accelerate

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

func normalizeText(_ s: String) -> String {
    return s.lowercased().filter { $0.isLetter || $0.isNumber }
}

func isMediaPendingBoilerplate(_ line: String) -> Bool {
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
    // Check Cyrillic / CJK / Hangul characters (only appear on Premiere Media Pending screen)
    for scalar in line.unicodeScalars {
        let v = scalar.value
        if (v >= 0x0400 && v <= 0x04FF) || // Cyrillic
           (v >= 0x3040 && v <= 0x30FF) || // Japanese
           (v >= 0x4E00 && v <= 0x9FFF) || // CJK
           (v >= 0xAC00 && v <= 0xD7AF) {  // Hangul
            return true
        }
    }
    return false
}

struct FrameStats {
    let index: Int
    let pts: Double
    let meanY: Double
    let y02: Double
    let y50: Double
    let y95: Double
    let y98: Double
    let darkRatio: Double
    let yellowGreenRatio: Double
    let redOfflineRatio: Double
    let meanSat: Double
    let meanChroma: Double
    let diffPrev: Double
}

struct ShotInfo {
    let id: Int
    let startFrame: Int
    let endFrame: Int
    let startPts: Double
    let endPts: Double
    let midPts: Double
    let meanY: Double
    let y02: Double
    let contrast: Double
    let meanSat: Double
    let meanChroma: Double
    let isBlack: Bool
    let isMediaPending: Bool
}

struct AudioWindow {
    let start: Double
    let end: Double
    let rmsDb: Double
    let voiceDb: Double
    let peakDb: Double
}

struct SubtitleEntry {
    let start: Double
    let end: Double
    let text: String
    let minConfidence: Float
}

// MARK: - Simple Biquad Bandpass for Voice (300Hz - 3000Hz)

class Biquad {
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

// MARK: - Audio Analysis

func analyzeAudio(asset: AVAsset) throws -> (sampleRate: Double, channels: Int, windows: [AudioWindow]) {
    let audioTracks = asset.tracks(withMediaType: .audio)
    guard let track = audioTracks.first else {
        return (0, 0, [])
    }

    let reader = try AVAssetReader(asset: asset)
    let targetSR: Double = 16000.0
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

    let windowSize = Int(targetSR * 0.1) // 100ms
    var windows: [AudioWindow] = []
    var sumSq: Double = 0
    var sumVoiceSq: Double = 0
    var maxAbs: Double = 0
    var count = 0
    var windowIdx = 0

    while let sampleBuffer = output.copyNextSampleBuffer() {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
        var length = 0
        var dataPtr: UnsafeMutablePointer<Int8>?
        CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &dataPtr)
        guard let ptr = dataPtr else { continue }
        let floatCount = length / MemoryLayout<Float>.size
        let floats = ptr.withMemoryRebound(to: Float.self, capacity: floatCount) { $0 }

        for i in 0..<floatCount {
            let s = Double(floats[i])
            let a = abs(s)
            if a > maxAbs { maxAbs = a }
            sumSq += s * s
            let v = lp.process(hp.process(s))
            sumVoiceSq += v * v
            count += 1
            if count >= windowSize {
                let rms = sqrt(sumSq / Double(count))
                let vrms = sqrt(sumVoiceSq / Double(count))
                let rmsDb = rms > 1e-9 ? 20.0 * log10(rms) : -120.0
                let voiceDb = vrms > 1e-9 ? 20.0 * log10(vrms) : -120.0
                let peakDb = maxAbs > 1e-9 ? 20.0 * log10(maxAbs) : -120.0
                let start = Double(windowIdx) * 0.1
                windows.append(AudioWindow(start: start, end: start + 0.1, rmsDb: rmsDb, voiceDb: voiceDb, peakDb: peakDb))
                sumSq = 0
                sumVoiceSq = 0
                maxAbs = 0
                count = 0
                windowIdx += 1
            }
        }
    }

    if count > 0 {
        let rms = sqrt(sumSq / Double(count))
        let vrms = sqrt(sumVoiceSq / Double(count))
        let rmsDb = rms > 1e-9 ? 20.0 * log10(rms) : -120.0
        let voiceDb = vrms > 1e-9 ? 20.0 * log10(vrms) : -120.0
        let peakDb = maxAbs > 1e-9 ? 20.0 * log10(maxAbs) : -120.0
        let start = Double(windowIdx) * 0.1
        windows.append(AudioWindow(start: start, end: start + Double(count)/targetSR, rmsDb: rmsDb, voiceDb: voiceDb, peakDb: peakDb))
    }

    let desc = track.formatDescriptions.first
    var origSR: Double = 48000
    var origCh: Int = 2
    if let d = desc {
        let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(d as! CMAudioFormatDescription)
        if let p = asbd?.pointee {
            origSR = p.mSampleRate
            origCh = Int(p.mChannelsPerFrame)
        }
    }
    return (origSR, origCh, windows)
}

// MARK: - Single-pass Video Analysis + Sequential Subtitle OCR

func analyzeVideoAndOCR(asset: AVAsset, ocrIntervalSec: Double = 0.65) throws -> (width: Int, height: Int, fps: Double, duration: Double, frames: [FrameStats], subs: [SubtitleEntry]) {
    guard let track = asset.tracks(withMediaType: .video).first else {
        throw NSError(domain: "QC", code: 1, userInfo: [NSLocalizedDescriptionKey: "No video track"])
    }
    let natSize = track.naturalSize.applying(track.preferredTransform)
    let origW = Int(abs(natSize.width).rounded())
    let origH = Int(abs(natSize.height).rounded())
    let fps = Double(track.nominalFrameRate)
    let duration = CMTimeGetSeconds(asset.duration)

    // Pass 1: ultra-fast 180x320 every-frame stats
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

    while let sampleBuffer = output.copyNextSampleBuffer() {
        let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { continue }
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
        var sumChroma: Double = 0
        var darkCount = 0
        var ygCount = 0
        var redCount = 0
        var diffSum: Int = 0
        let hasPrev = (prevLuma.count == totalPixels)

        var pIdx = 0
        for y in 0..<h {
            let row = bytes.advanced(by: y * bpr)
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

                // Premiere Media Pending yellow-green gradient pixel check
                if g >= r - 18 && g > b + 35 && r > b + 20 && g > 75 {
                    ygCount += 1
                }
                // Media Offline red pixel check
                if r > 110 && r > (g * 17) / 10 && r > (b * 17) / 10 {
                    redCount += 1
                }

                let mx = max(r, max(g, b))
                let mn = min(r, min(g, b))
                let chroma = mx - mn
                sumChroma += Double(chroma)
                if mx > 0 {
                    sumSat += Double(chroma) / Double(mx)
                }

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
            y50: percentile(0.50),
            y95: percentile(0.95),
            y98: percentile(0.98),
            darkRatio: Double(darkCount) / Double(totalPixels),
            yellowGreenRatio: Double(ygCount) / Double(totalPixels),
            redOfflineRatio: Double(redCount) / Double(totalPixels),
            meanSat: sumSat / Double(totalPixels),
            meanChroma: sumChroma / Double(totalPixels),
            diffPrev: hasPrev ? Double(diffSum) / Double(totalPixels) : 0.0
        ))

        prevLuma = currLuma
        frameIdx += 1
    }

    // Pass 2: Sequential decode at 540x960 for fast subtitle OCR (no random seeks!)
    let ocrScale = 540.0 / Double(max(1, min(origW, origH)))
    let ocrW = max(16, (Int((Double(origW) * ocrScale).rounded()) / 2) * 2)
    let ocrH = max(16, (Int((Double(origH) * ocrScale).rounded()) / 2) * 2)

    let ocrReader = try AVAssetReader(asset: asset)
    let ocrSettings: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: ocrW,
        kCVPixelBufferHeightKey as String: ocrH
    ]
    let ocrOutput = AVAssetReaderTrackOutput(track: track, outputSettings: ocrSettings)
    ocrOutput.alwaysCopiesSampleData = false
    ocrReader.add(ocrOutput)
    ocrReader.startReading()

    let ciCtx = CIContext(options: [.useSoftwareRenderer: false])
    var rawSamples: [(Double, String, Float)] = []
    var nextOcrPts: Double = 0.0

    while let sampleBuffer = ocrOutput.copyNextSampleBuffer() {
        let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        if pts < nextOcrPts { continue }
        nextOcrPts = pts + ocrIntervalSec

        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { continue }
        let ciImg = CIImage(cvPixelBuffer: pb)
        let ext = ciImg.extent
        // Bottom-middle subtitle band (y from 10% to 48% from bottom in CIImage coordinates)
        let cropRect = CGRect(x: ext.minX, y: ext.minY + ext.height * 0.12, width: ext.width, height: ext.height * 0.36)
        if let cgCropped = ciCtx.createCGImage(ciImg, from: cropRect) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["pt-BR", "pt-PT"]
            request.usesLanguageCorrection = false
            let handler = VNImageRequestHandler(cgImage: cgCropped, options: [:])
            try? handler.perform([request])
            if let results = request.results, !results.isEmpty {
                let sorted = results.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
                var lines: [String] = []
                var minConf: Float = 1.0
                for obs in sorted {
                    if let cand = obs.topCandidates(1).first {
                        let s = cand.string.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !s.isEmpty && cand.confidence >= 0.38 && !isMediaPendingBoilerplate(s) {
                            lines.append(s)
                            if cand.confidence < minConf { minConf = cand.confidence }
                        }
                    }
                }
                let combined = lines.joined(separator: " / ")
                if !combined.isEmpty {
                    rawSamples.append((pts, combined, minConf))
                }
            }
        }
    }

    var merged: [SubtitleEntry] = []
    for (ts, txt, conf) in rawSamples {
        if let last = merged.last,
           (ts - last.end) <= ocrIntervalSec * 1.6,
           normalizeText(last.text) == normalizeText(txt) {
            let bestText = txt.count >= last.text.count ? txt : last.text
            merged[merged.count - 1] = SubtitleEntry(
                start: last.start,
                end: ts + ocrIntervalSec,
                text: bestText,
                minConfidence: min(last.minConfidence, conf)
            )
        } else {
            merged.append(SubtitleEntry(start: ts, end: ts + ocrIntervalSec, text: txt, minConfidence: conf))
        }
    }

    return (origW, origH, fps, duration, stats, merged)
}

// MARK: - Contact Sheet Builder

func buildContactSheet(asset: AVAsset, items: [(time: Double, label: String)], outURL: URL, thumbW: Int = 180, thumbH: Int = 320, cols: Int = 6) {
    guard !items.isEmpty else { return }
    let gen = AVAssetImageGenerator(asset: asset)
    gen.appliesPreferredTrackTransform = true
    gen.requestedTimeToleranceBefore = CMTime(seconds: 0.02, preferredTimescale: 600)
    gen.requestedTimeToleranceAfter = CMTime(seconds: 0.02, preferredTimescale: 600)
    gen.maximumSize = CGSize(width: thumbW * 2, height: thumbH * 2)

    let rows = (items.count + cols - 1) / cols
    let pad = 6
    let labelH = 22
    let cellW = thumbW + pad
    let cellH = thumbH + labelH + pad
    let sheetW = cols * cellW + pad
    let sheetH = rows * cellH + pad

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: sheetW,
        height: sheetH,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return }

    ctx.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))

    for (idx, item) in items.enumerated() {
        let r = idx / cols
        let c = idx % cols
        let x = pad + c * cellW
        let yTop = sheetH - pad - r * cellH
        let imgY = yTop - thumbH

        let cm = CMTime(seconds: max(0, item.time), preferredTimescale: 600)
        if let cg = try? gen.copyCGImage(at: cm, actualTime: nil) {
            ctx.draw(cg, in: CGRect(x: x, y: imgY, width: thumbW, height: thumbH))
        }

        ctx.setFillColor(CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.85))
        ctx.fill(CGRect(x: x, y: imgY - labelH, width: thumbW, height: labelH))

        let attrs: [CFString: Any] = [
            kCTFontAttributeName: CTFontCreateWithName("Menlo-Bold" as CFString, 11, nil),
            kCTForegroundColorAttributeName: CGColor(red: 1, green: 0.95, blue: 0.3, alpha: 1)
        ]
        let attrStr = CFAttributedStringCreate(nil, item.label as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        ctx.textPosition = CGPoint(x: x + 4, y: imgY - labelH + 6)
        CTLineDraw(line, ctx)
    }

    if let sheetImg = ctx.makeImage() {
        _ = saveJPEG(sheetImg, to: outURL, quality: 0.78)
    }
}

// MARK: - Main

let args = CommandLine.arguments
guard args.count >= 3 else {
    fputs("Usage: qc_video <input.mp4> <output_dir>\n", stderr)
    exit(1)
}

let inputPath = args[1]
let outDir = URL(fileURLWithPath: args[2])
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let asset = AVURLAsset(url: URL(fileURLWithPath: inputPath))

do {
    let t0 = Date()
    let vRes = try analyzeVideoAndOCR(asset: asset, ocrIntervalSec: 0.65)
    let fps = vRes.fps > 0 ? vRes.fps : 29.97
    let frames = vRes.frames
    let subs = vRes.subs
    let aRes = try analyzeAudio(asset: asset)

    // 0. Media Pending / Media Offline intervals (frame-perfect!)
    var mpIntervals: [(startF: Int, endF: Int, startT: Double, endT: Double, kind: String)] = []
    var curMPStart: Int? = nil
    var curMPKind = ""
    for f in frames {
        let isYellowPending = f.yellowGreenRatio > 0.72
        let isRedOffline = f.redOfflineRatio > 0.72
        let kind = isYellowPending ? "MEDIA_PENDING" : (isRedOffline ? "MEDIA_OFFLINE" : "")
        if !kind.isEmpty {
            if curMPStart == nil { curMPStart = f.index; curMPKind = kind }
        } else if let s = curMPStart {
            mpIntervals.append((s, f.index - 1, frames[s].pts, frames[f.index - 1].pts, curMPKind))
            curMPStart = nil
        }
    }
    if let s = curMPStart, let last = frames.last {
        mpIntervals.append((s, last.index, frames[s].pts, last.pts, curMPKind))
    }

    // 1. Black frame intervals
    var blackIntervals: [(startF: Int, endF: Int, startT: Double, endT: Double, minY: Double)] = []
    var curBlackStart: Int? = nil
    var curMinY: Double = 255
    for f in frames {
        let isBlack = (f.y95 < 18.0 && f.meanY < 10.0) || (f.darkRatio > 0.97 && f.meanY < 12.0)
        if isBlack {
            if curBlackStart == nil { curBlackStart = f.index; curMinY = f.meanY }
            else { curMinY = min(curMinY, f.meanY) }
        } else if let s = curBlackStart {
            blackIntervals.append((s, f.index - 1, frames[s].pts, frames[f.index - 1].pts, curMinY))
            curBlackStart = nil
        }
    }
    if let s = curBlackStart, let last = frames.last {
        blackIntervals.append((s, last.index, frames[s].pts, last.pts, curMinY))
    }

    // 2. Scene cuts & Flash frames
    var cuts: [Int] = [0]
    for i in 1..<frames.count {
        let d = frames[i].diffPrev
        var neighbors: [Double] = []
        for j in max(1, i-5)...min(frames.count-1, i+5) where j != i {
            neighbors.append(frames[j].diffPrev)
        }
        neighbors.sort()
        let med = neighbors.isEmpty ? 0.0 : neighbors[neighbors.count / 2]
        if d > 20.0 && d > max(med * 3.2, med + 12.0) {
            cuts.append(i)
        }
    }

    var flashSuspects: [(frame: Int, pts: Double, reason: String)] = []
    for k in 1..<cuts.count {
        let gap = cuts[k] - cuts[k-1]
        if gap <= 4 && gap >= 1 {
            let fIdx = cuts[k-1]
            flashSuspects.append((fIdx, frames[fIdx].pts, "flash_cut_\(gap)f"))
        }
    }
    for i in 1..<(frames.count - 1) {
        let yPrev = frames[i-1].meanY
        let yCurr = frames[i].meanY
        let yNext = frames[i+1].meanY
        let avgNeighbor = (yPrev + yNext) / 2.0
        if abs(yCurr - avgNeighbor) > 18.0 && abs(yPrev - yNext) < 8.0 {
            if !flashSuspects.contains(where: { abs($0.frame - i) <= 2 }) {
                flashSuspects.append((i, frames[i].pts, String(format: "luma_flicker_%.0f", yCurr - avgNeighbor)))
            }
        }
    }

    // 3. Shots & Color / Log analysis (excluding black and Media Pending)
    var shots: [ShotInfo] = []
    for k in 0..<cuts.count {
        let sF = cuts[k]
        let eF = (k + 1 < cuts.count) ? (cuts[k+1] - 1) : (frames.count - 1)
        if eF < sF { continue }
        let slice = frames[sF...eF]
        let n = Double(slice.count)
        let mY = slice.reduce(0.0) { $0 + $1.meanY } / n
        let mY02 = slice.reduce(0.0) { $0 + $1.y02 } / n
        let mY98 = slice.reduce(0.0) { $0 + $1.y98 } / n
        let mSat = slice.reduce(0.0) { $0 + $1.meanSat } / n
        let mChr = slice.reduce(0.0) { $0 + $1.meanChroma } / n
        let mpRatio = slice.reduce(0.0) { $0 + max($1.yellowGreenRatio, $1.redOfflineRatio) } / n
        let isBlk = mY < 10.0
        let isMP = mpRatio > 0.65
        let midF = (sF + eF) / 2
        shots.append(ShotInfo(
            id: shots.count + 1,
            startFrame: sF,
            endFrame: eF,
            startPts: frames[sF].pts,
            endPts: frames[eF].pts,
            midPts: frames[midF].pts,
            meanY: mY,
            y02: mY02,
            contrast: mY98 - mY02,
            meanSat: mSat,
            meanChroma: mChr,
            isBlack: isBlk,
            isMediaPending: isMP
        ))
    }

    let realShots = shots.filter { !$0.isBlack && !$0.isMediaPending && ($0.endFrame - $0.startFrame) >= 5 }
    let sortedContrast = realShots.map { $0.contrast }.sorted()
    let sortedSat = realShots.map { $0.meanSat }.sorted()
    let medContrast = sortedContrast.isEmpty ? 180.0 : sortedContrast[sortedContrast.count / 2]
    let medSat = sortedSat.isEmpty ? 0.25 : sortedSat[sortedSat.count / 2]

    var colorSuspects: [ShotInfo] = []
    for sh in realShots {
        let isFlatLog = (sh.y02 > 28.0 && sh.contrast < 145.0 && sh.meanSat < 0.18)
        let isOutlier = (sh.contrast < medContrast * 0.65 && sh.y02 > 24.0) || (sh.meanSat < medSat * 0.50 && sh.y02 > 24.0)
        if isFlatLog || isOutlier {
            colorSuspects.append(sh)
        }
    }

    // 4. Audio silence (Sem som total) & missing dialogue
    var silenceIntervals: [(start: Double, end: Double, avgDb: Double)] = []
    var curSilStart: Double? = nil
    var silDbSum: Double = 0
    var silCount = 0
    for w in aRes.windows {
        if w.rmsDb < -52.0 {
            if curSilStart == nil { curSilStart = w.start; silDbSum = 0; silCount = 0 }
            silDbSum += w.rmsDb
            silCount += 1
        } else if let s = curSilStart {
            let dur = w.start - s
            if dur >= 0.4 {
                silenceIntervals.append((s, w.start, silDbSum / Double(max(1, silCount))))
            }
            curSilStart = nil
        }
    }
    if let s = curSilStart, let last = aRes.windows.last {
        if (last.end - s) >= 0.4 {
            silenceIntervals.append((s, last.end, silDbSum / Double(max(1, silCount))))
        }
    }

    // Filter out very short trailing silence/startup < 0.5s at t=0
    let significantSilences = silenceIntervals.filter { !($0.start < 0.1 && $0.end < 0.6) }

    // Missing dialogue: subtitle present (>= 0.8s) with very low voice energy
    var missingDialogueSuspects: [(sub: SubtitleEntry, maxVoiceDb: Double, avgVoiceDb: Double, avgRmsDb: Double)] = []
    for sub in subs {
        let subWindows = aRes.windows.filter { $0.end > sub.start && $0.start < sub.end }
        guard !subWindows.isEmpty else { continue }
        let maxVoice = subWindows.map { $0.voiceDb }.max() ?? -120.0
        let avgVoice = subWindows.reduce(0.0) { $0 + $1.voiceDb } / Double(subWindows.count)
        let avgRms = subWindows.reduce(0.0) { $0 + $1.rmsDb } / Double(subWindows.count)
        // Strict threshold for real missing dialogue (voice absent)
        if maxVoice < -40.0 || (avgVoice < -46.0 && (sub.end - sub.start) >= 1.0) {
            missingDialogueSuspects.append((sub, maxVoice, avgVoice, avgRms))
        }
    }

    // Also check if ENTIRE episode has almost no voice or no audio at all
    let maxEpisodeVoiceDb = aRes.windows.map { $0.voiceDb }.max() ?? -120.0
    let maxEpisodeRmsDb = aRes.windows.map { $0.rmsDb }.max() ?? -120.0

    // 5. Build Contact Sheets only if there are suspects (and always shots_color.jpg for visual check)
    let shotItems: [(Double, String)] = shots.filter { !$0.isBlack && ($0.endFrame - $0.startFrame) >= 5 }.prefix(60).map { sh in
        let tag = sh.isMediaPending ? "MP" : String(format: "S%02d", sh.id)
        return (sh.midPts, String(format: "%@ %@ c%.0f s%.2f", tag, formatTC(sh.startPts, fps: fps), sh.contrast, sh.meanSat))
    }
    buildContactSheet(asset: asset, items: shotItems, outURL: outDir.appendingPathComponent("shots_color.jpg"), thumbW: 160, thumbH: 284, cols: 6)

    var suspectItems: [(Double, String)] = []
    for fl in flashSuspects.prefix(8) {
        let fIdx = fl.frame
        for offset in [-1, 0, 1] {
            let idx = min(frames.count - 1, max(0, fIdx + offset))
            suspectItems.append((frames[idx].pts, "\(fl.reason) f\(idx) \(formatTC(frames[idx].pts, fps: fps))"))
        }
    }
    for cs in colorSuspects.prefix(12) {
        suspectItems.append((cs.midPts, String(format: "COR S%02d %@ y02:%.0f", cs.id, formatTC(cs.startPts, fps: fps), cs.y02)))
    }
    if !suspectItems.isEmpty {
        buildContactSheet(asset: asset, items: suspectItems, outURL: outDir.appendingPathComponent("suspects.jpg"), thumbW: 180, thumbH: 320, cols: 6)
    }

    // 5c. Export lightweight audio.m4a for direct audio QC listening
    let audioOutURL = outDir.appendingPathComponent("audio.m4a")
    try? FileManager.default.removeItem(at: audioOutURL)
    if let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) {
        exportSession.outputURL = audioOutURL
        exportSession.outputFileType = .m4a
        let sem = DispatchSemaphore(value: 0)
        exportSession.exportAsynchronously { sem.signal() }
        sem.wait()
    }

    // 6. Save JSON summary for batch aggregation
    let elapsed = Date().timeIntervalSince(t0)
    let epName = URL(fileURLWithPath: inputPath).lastPathComponent
    let jsonObj: [String: Any] = [
        "file": epName,
        "width": vRes.width,
        "height": vRes.height,
        "fps": fps,
        "duration": vRes.duration,
        "frames": frames.count,
        "elapsed": elapsed,
        "maxRmsDb": maxEpisodeRmsDb,
        "maxVoiceDb": maxEpisodeVoiceDb,
        "mediaPending": mpIntervals.map { [
            "kind": $0.kind,
            "start": formatTC($0.startT, fps: fps),
            "end": formatTC($0.endT, fps: fps),
            "frames": $0.endF - $0.startF + 1,
            "seconds": Double($0.endF - $0.startF + 1) / fps
        ] },
        "blackFrames": blackIntervals.map { [
            "start": formatTC($0.startT, fps: fps),
            "end": formatTC($0.endT, fps: fps),
            "frames": $0.endF - $0.startF + 1,
            "seconds": Double($0.endF - $0.startF + 1) / fps
        ] },
        "silences": significantSilences.map { [
            "start": formatTC($0.start, fps: fps),
            "end": formatTC($0.end, fps: fps),
            "seconds": $0.end - $0.start,
            "avgDb": $0.avgDb
        ] },
        "flashFrames": flashSuspects.map { [
            "tc": formatTC($0.pts, fps: fps),
            "frame": $0.frame,
            "reason": $0.reason
        ] },
        "colorSuspects": colorSuspects.map { [
            "shot": $0.id,
            "start": formatTC($0.startPts, fps: fps),
            "end": formatTC($0.endPts, fps: fps),
            "y02": $0.y02,
            "contrast": $0.contrast,
            "sat": $0.meanSat
        ] },
        "missingDialogue": missingDialogueSuspects.map { [
            "start": formatTC($0.sub.start, fps: fps),
            "end": formatTC($0.sub.end, fps: fps),
            "maxVoiceDb": $0.maxVoiceDb,
            "avgRmsDb": $0.avgRmsDb,
            "text": $0.sub.text
        ] },
        "subtitles": subs.map { [
            "start": formatTC($0.start, fps: fps),
            "end": formatTC($0.end, fps: fps),
            "text": $0.text,
            "conf": $0.minConfidence
        ] }
    ]

    let jsonData = try JSONSerialization.data(withJSONObject: jsonObj, options: [.prettyPrinted, .sortedKeys])
    try jsonData.write(to: outDir.appendingPathComponent("report.json"))

    print(String(format: "DONE %@ (%.1fs) | MP:%d BLK:%d SIL:%d FLSH:%d COR:%d NODLG:%d SUBS:%d",
                 epName, elapsed, mpIntervals.count, blackIntervals.count, significantSilences.count,
                 flashSuspects.count, colorSuspects.count, missingDialogueSuspects.count, subs.count))
} catch {
    fputs("ERROR \(inputPath): \(error)\n", stderr)
    exit(1)
}
