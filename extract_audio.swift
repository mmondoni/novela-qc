import Foundation
import AVFoundation

let args = CommandLine.arguments
guard args.count >= 5 else {
    fputs("Usage: extract_audio <in.mp4> <out.m4a> <startSec> <durSec>\n", stderr)
    exit(1)
}
let inURL = URL(fileURLWithPath: args[1])
let outURL = URL(fileURLWithPath: args[2])
let startSec = Double(args[3]) ?? 0
let durSec = Double(args[4]) ?? 40

try? FileManager.default.removeItem(at: outURL)
let asset = AVURLAsset(url: inURL)
let totalDur = CMTimeGetSeconds(asset.duration)
let clampedDur = max(0.1, min(durSec, totalDur - startSec))
guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
    fputs("Failed to create export session\n", stderr)
    exit(1)
}
session.outputURL = outURL
session.outputFileType = .m4a
session.timeRange = CMTimeRange(
    start: CMTime(seconds: startSec, preferredTimescale: 600),
    duration: CMTime(seconds: clampedDur, preferredTimescale: 600)
)
let sem = DispatchSemaphore(value: 0)
session.exportAsynchronously { sem.signal() }
sem.wait()
if session.status == .completed {
    print("Exported \(outURL.path)")
} else {
    fputs("Export failed: \(String(describing: session.error))\n", stderr)
    exit(1)
}
