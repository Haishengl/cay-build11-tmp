import CoreGraphics
import Foundation
import ImageIO

let args = CommandLine.arguments
guard args.count >= 4 else {
    print("usage: cay_sbs <dst> <a> <b> [scale]")
    exit(1)
}
let dst = args[1]
let aPath = args[2]
let bPath = args[3]
let scale = args.count >= 5 ? Double(args[4])! : 1.0

func load(_ path: String) -> CGImage? {
    guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(s, 0, nil)
}

guard let a = load(aPath), let b = load(bPath) else {
    print("load failed")
    exit(1)
}

let gap = 12
let width = Int(Double(a.width + b.width) * scale) + gap
let height = Int(Double(max(a.height, b.height)) * scale)
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    exit(1)
}
ctx.interpolationQuality = .high
ctx.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.12, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
ctx.draw(a, in: CGRect(x: 0, y: 0, width: Int(Double(a.width) * scale), height: Int(Double(a.height) * scale)))
ctx.draw(b, in: CGRect(x: Int(Double(a.width) * scale) + gap, y: 0, width: Int(Double(b.width) * scale), height: Int(Double(b.height) * scale)))
guard let out = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dst) as CFURL, "public.png" as CFString, 1, nil) else {
    exit(1)
}
CGImageDestinationAddImage(dest, out, nil)
CGImageDestinationFinalize(dest)
print("saved \(dst) \(width)x\(height)")
