// Extract frames from a screen recording as PNG files (macOS, AVFoundation only).
//
//   swift scripts/ci/extract_frames.swift <video.mov> <output-dir> [frames-per-second] [x,y,w,h]
//
// With a crop rectangle (device pixels), frames are kept at full resolution and cropped;
// without one they are scaled down to 1032x1376.
//
// Used by CI to look at the in-between frames of a pinch / zoom bounce, which XCUITest
// screenshots cannot capture (they wait until animations have finished).

import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    print("usage: extract_frames.swift <video> <output-dir> [fps]")
    exit(2)
}
let video = URL(fileURLWithPath: arguments[1])
let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
let fps = arguments.count > 3 ? Double(arguments[3]) ?? 15 : 15
let crop: CGRect? = arguments.count > 4 ? {
    let v = arguments[4].split(separator: ",").compactMap { Double($0) }
    return v.count == 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : nil
}() : nil
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

let asset = AVURLAsset(url: video)
let duration = CMTimeGetSeconds(asset.duration)
let generator = AVAssetImageGenerator(asset: asset)
generator.appliesPreferredTrackTransform = true
generator.requestedTimeToleranceBefore = .zero
generator.requestedTimeToleranceAfter = .zero
if crop == nil {
    generator.maximumSize = CGSize(width: 1032, height: 1376)
}

var index = 0
var time = 0.0
while time < duration {
    let at = CMTime(seconds: time, preferredTimescale: 600)
    if let full = try? generator.copyCGImage(at: at, actualTime: nil),
       let image = crop.map({ full.cropping(to: $0) }) ?? full {
        let url = output.appendingPathComponent(String(format: "frame-%04d.png", index))
        if let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
        }
    }
    index += 1
    time += 1 / fps
}
print("extracted \(index) frames from \(String(format: "%.1f", duration)) s of video")
