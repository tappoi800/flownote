// CI: measures a screen recording of a note → the home screen (`-FlowNoteFadeRecord`), or with
// `open` of the home screen → a note (`-FlowNoteFadeOpenRecord`).
//
//   swift fade_video.swift <video.mov> <fade-record.json> <out.json> [open]
//
// Opening: the note is the last frame. Going back from it, the bars get further from the note's
// frame by frame through the fade; the frame where that stops (the home screen, still) is where
// the fade starts. Each frame is fitted the same way (how much of the note screen shows).
//
// Every frame of the video is read. The fade is found from the end (the home screen): it starts
// after the last frame whose bars are still the note's (`firstChange`: what changed in that
// frame; `changed` in each row: what changed from the frame before). From there, each frame
// is fitted as the note screen (that frame) over the home screen (the last frame) at one
// opacity: `bars` over the tab strip and the tool bar, `pages` over the rest where the two
// differ. If anything moved (even 1 px), the fit leaves pixels far off: `barsOff` counts the
// pixels of the bars more than 40 levels off, `barsWorst` the worst.
import AVFoundation
import Foundation

struct Frame { let t: Double; let w: Int; let h: Int; let y: [UInt8] }

let args = CommandLine.arguments
guard args.count >= 4 else { print("usage: fade_video.swift video info out [open]"); exit(2) }
let opening = args.count > 4 && args[4] == "open"
let asset = AVURLAsset(url: URL(fileURLWithPath: args[1]))
let info = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[2])))) as? [String: Any] ?? [:]
guard let track = asset.tracks(withMediaType: .video).first, let reader = try? AVAssetReader(asset: asset) else {
    print("no video"); exit(1)
}
let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
reader.add(output)
reader.startReading()

// Luminance of every pixel (0–255).
var frames: [Frame] = []
while let sample = output.copyNextSampleBuffer() {
    guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
    let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
    let row = CVPixelBufferGetBytesPerRow(buffer)
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    var y = [UInt8](repeating: 0, count: w * h)
    for j in 0..<h {
        let p = base + j * row
        for i in 0..<w {
            let b = Int(p[4 * i]), g = Int(p[4 * i + 1]), r = Int(p[4 * i + 2])
            y[j * w + i] = UInt8((299 * r + 587 * g + 114 * b) / 1000)
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
    // Only the frames around the fade are kept (the screen still before is one frame).
    if let last = frames.last, last.y == y { continue }
    frames.append(Frame(t: t, w: w, h: h, y: y))
}
guard frames.count > 3 else { print("too few frames: \(frames.count)"); exit(1) }
let w = frames[0].w, h = frames[0].h

// Points → video pixels.
let screen = info["screen"] as? [Double] ?? [Double(w) / 2, Double(h) / 2]
let k = Double(w) / screen[0]
func rect(_ key: String) -> (Int, Int, Int, Int)? {
    guard let r = info[key] as? [Double], r.count == 4 else { return nil }
    let x0 = max(Int((r[0] * k).rounded()), 0), y0 = max(Int((r[1] * k).rounded()), 0)
    let x1 = min(Int(((r[0] + r[2]) * k).rounded()), w), y1 = min(Int(((r[1] + r[3]) * k).rounded()), h)
    return (x0, y0, x1, y1)
}
var bars = Set<Int>()
for key in ["tabStrip", "toolBar"] {
    guard let (x0, y0, x1, y1) = rect(key) else { continue }
    for j in y0..<y1 { for i in x0..<x1 { bars.insert(j * w + i) } }
}
let barsBottom = ["tabStrip", "toolBar"].compactMap { rect($0)?.3 }.max() ?? 0

// Pixels changed from one frame to the next, and where (points).
func differs(_ a: [UInt8], _ b: [UInt8]) -> (count: Int, box: [Int]) {
    var n = 0, x0 = w, y0 = h, x1 = 0, y1 = 0
    for idx in 0..<(w * h) where abs(Int(a[idx]) - Int(b[idx])) > 24 {
        n += 1
        let i = idx % w, j = idx / w
        x0 = min(x0, i); y0 = min(y0, j); x1 = max(x1, i); y1 = max(y1, j)
    }
    return (n, n == 0 ? [] : [x0, y0, x1 + 1, y1 + 1].map { Int((Double($0) / k).rounded()) })
}
// The fade, found from the end (the home screen): how far each frame's bars are from it. The
// last frame still as far as the note before it is where the fade starts (`start`).
let barList = Array(bars).sorted()
func far(_ f: [UInt8], from g: [UInt8]) -> Double {
    var sum = 0.0
    for idx in stride(from: 0, to: barList.count, by: 7) { sum += abs(Double(f[barList[idx]]) - Double(g[barList[idx]])) }
    return sum / Double(max(barList.count / 7, 1))
}
var start = 0
var home = frames[frames.count - 1].y
if opening {
    let last = frames[frames.count - 1].y
    let toNote = frames.map { far($0.y, from: last) }
    var noteFrom = frames.count - 1
    while noteFrom > 0, toNote[noteFrom - 1] < 2 { noteFrom -= 1 }
    start = noteFrom - 1
    while start > 0, toNote[start - 1] > toNote[start] + 0.5 { start -= 1 }
    guard toNote[start] > 10 else { print("no fade found"); exit(1) }
    home = frames[start].y
}
let distances = frames.map { far($0.y, from: home) }
if !opening {
    var homeFrom = frames.count - 1
    while homeFrom > 0, distances[homeFrom - 1] < 2 { homeFrom -= 1 }
    let before = distances[max(homeFrom - 60, 0)..<homeFrom]
    guard let steady = before.max(), steady > 10 else { print("no fade found"); exit(1) }
    start = homeFrom - 1
    while start > 0, distances[start] < steady - 2 { start -= 1 }
}
let first = differs(frames[max(start - 1, 0)].y, frames[start].y)
let note = opening ? frames[frames.count - 1].y : frames[start].y

// The pixels where the note screen and the home screen differ enough to read an opacity.
let barPixels = bars.filter { abs(Int(note[$0]) - Int(home[$0])) > 30 }
var pagePixels: [Int] = []
for idx in stride(from: barsBottom * w, to: w * h, by: 3) where abs(Int(note[idx]) - Int(home[idx])) > 30 { pagePixels.append(idx) }

func opacity(_ f: [UInt8], _ pixels: [Int]) -> Double? {
    var num = 0.0, den = 0.0
    for idx in pixels {
        let d = Double(note[idx]) - Double(home[idx])
        num += (Double(f[idx]) - Double(home[idx])) * d
        den += d * d
    }
    return den > 0 ? num / den : nil
}

var rows: [[String: Any]] = []
let t0 = frames[start].t
for n in max(start - 3, 1)..<frames.count {
    let f = frames[n]
    let changed = differs(frames[n - 1].y, f.y)
    let a = opacity(f.y, Array(barPixels)) ?? -1
    var off = 0, worst = 0.0
    for idx in bars {
        let e = abs(Double(f.y[idx]) - (a * Double(note[idx]) + (1 - a) * Double(home[idx])))
        if e > 40 { off += 1 }
        worst = max(worst, e)
    }
    rows.append(["ms": ((f.t - t0) * 1000).rounded(), "bars": (a * 1000).rounded() / 1000,
                 "pages": ((opacity(f.y, pagePixels) ?? -1) * 1000).rounded() / 1000,
                 "barsOff": off, "barsWorst": worst.rounded(), "changed": changed.count, "changedBox": changed.box])
    if (f.t - t0) > 0.6 { break }
}
// The frames at the fade's own times (FADE_FRAMES: a folder), for putting two videos side by side.
if let folder = ProcessInfo.processInfo.environment["FADE_FRAMES"] {
    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    for ms in [0, 17, 33, 50, 67, 100, 133, 167, 200, 233, 267, 300, 333, 500] {
        // The frame on the screen then: the last one not after it.
        var n = start
        while n + 1 < frames.count, (frames[n + 1].t - t0) * 1000 <= Double(ms) + 4 { n += 1 }
        var data = Data("P5\n\(w) \(h)\n255\n".utf8)
        data.append(contentsOf: frames[n].y)
        try? data.write(to: URL(fileURLWithPath: String(format: "%@/%03d.pgm", folder, ms)))
    }
}
let result: [String: Any] = ["video": [w, h], "frames": frames.count, "firstChange": ["pixels": first.count, "box": first.box] as [String: Any],
                             "barPixels": barPixels.count, "pagePixels": pagePixels.count, "rows": rows]
let data = try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted])
try! data.write(to: URL(fileURLWithPath: args[3]))
print(String(data: data, encoding: .utf8)!)
