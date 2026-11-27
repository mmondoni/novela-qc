import Foundation
import AVFoundation
import CoreImage
import Vision

func formatTC(_ seconds: Double, fps: Double) -> String {
    guard seconds.isFinite && seconds >= 0 else { return "00:00" }
    let totalSec = Int(seconds.rounded(.down))
    return String(format: "%02d:%02d", totalSec / 60, totalSec % 60)
}

func normalize(_ s: String) -> String {
    return s.lowercased().filter { $0.isLetter || $0.isNumber }
}

let args = CommandLine.arguments
guard args.count >= 3 else { exit(1) }

let inURL = URL(fileURLWithPath: args[1])
let outURL = URL(fileURLWithPath: args[2])
let asset = AVURLAsset(url: inURL)
guard let track = asset.tracks(withMediaType: .video).first else { exit(1) }

let natSize = track.naturalSize.applying(track.preferredTransform)
let origW = Int(abs(natSize.width).rounded())
let origH = Int(abs(natSize.height).rounded())
let fps = track.nominalFrameRate > 0 ? Double(track.nominalFrameRate) : 29.97

let scale = 540.0 / Double(max(1, min(origW, origH)))
let ocrW = max(16, (Int((Double(origW) * scale).rounded()) / 2) * 2)
let ocrH = max(16, (Int((Double(origH) * scale).rounded()) / 2) * 2)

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
let interval = 0.6
var nextPts = 0.0
var merged: [(start: Double, end: Double, text: String)] = []

while let sb = output.copyNextSampleBuffer() {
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
            let lines = sorted.compactMap { obs -> String? in
                guard let c = obs.topCandidates(1).first, c.confidence >= 0.38 else { return nil }
                let s = c.string.trimmingCharacters(in: .whitespacesAndNewlines)
                return s.isEmpty ? nil : s
            }
            let combined = lines.joined(separator: " / ")
            if !combined.isEmpty {
                if let last = merged.last, (pts - last.end) <= interval * 1.6, normalize(last.text) == normalize(combined) {
                    let best = combined.count >= last.text.count ? combined : last.text
                    merged[merged.count - 1] = (last.start, pts + interval, best)
                } else {
                    merged.append((pts, pts + interval, combined))
                }
            }
        }
    }
}

let outText = merged.map { "[\(formatTC($0.start, fps: fps))-\(formatTC($0.end, fps: fps))] \($0.text)" }.joined(separator: "\n")
try outText.write(to: outURL, atomically: true, encoding: .utf8)
print("SUBS \(inURL.lastPathComponent): \(merged.count)")
