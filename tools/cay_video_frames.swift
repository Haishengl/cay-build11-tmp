import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: cay_video_frames <video> <out.png> [count] [frameWidth]")
    exit(1)
}
let video = args[1]
let out = args[2]
let count = args.count >= 4 ? Int(args[3])! : 8
let frameWidth = args.count >= 5 ? Int(args[4])! : 320
let startFrac = args.count >= 6 ? Double(args[5])! : 0.0
let endFrac = args.count >= 7 ? Double(args[6])! : 1.0

let asset = AVURLAsset(url: URL(fileURLWithPath: video))
let duration = CMTimeGetSeconds(asset.duration)
print("duration \(duration)s")

let gen = AVAssetImageGenerator(asset: asset)
gen.appliesPreferredTrackTransform = true
gen.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
gen.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)

var frames: [CGImage] = []
for i in 0..<count {
    let t = duration * (startFrac + (endFrac - startFrac) * (Double(i) + 0.5) / Double(count))
    let time = CMTime(seconds: t, preferredTimescale: 600)
    guard let img = try? gen.copyCGImage(at: time, actualTime: nil) else { continue }
    frames.append(img)
}
guard !frames.isEmpty else {
    print("no frames")
    exit(1)
}

let fh = Int(Double(frameWidth) / Double(frames[0].width) * Double(frames[0].height))
let cols = min(4, frames.count)
let rows = Int(ceil(Double(frames.count) / Double(cols)))
let gap = 8
let W = cols * frameWidth + (cols + 1) * gap
let H = rows * fh + (rows + 1) * gap
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    exit(1)
}
ctx.interpolationQuality = .high
ctx.setFillColor(CGColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
for (i, f) in frames.enumerated() {
    let c = i % cols
    let r = i / cols
    let x = gap + c * (frameWidth + gap)
    let y = H - gap - fh - r * (fh + gap)
    ctx.draw(f, in: CGRect(x: x, y: y, width: frameWidth, height: fh))
}
guard let o = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil) else {
    exit(1)
}
CGImageDestinationAddImage(dest, o, nil)
CGImageDestinationFinalize(dest)
print("saved \(out) \(W)x\(H) frames=\(frames.count)")
