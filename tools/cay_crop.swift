import CoreGraphics
import Foundation
import ImageIO

let args = CommandLine.arguments
guard args.count >= 7 else {
    print("usage: cay_crop <src> <dst> <x> <y> <w> <h> [scale]")
    exit(1)
}
let src = args[1]
let dst = args[2]
let x = Int(args[3])!
let y = Int(args[4])!
let w = Int(args[5])!
let h = Int(args[6])!
let scale = args.count >= 8 ? Double(args[7])! : 1.0
guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: src) as CFURL, nil),
      let img = CGImageSourceCreateImageAtIndex(s, 0, nil),
      let cropped = img.cropping(to: CGRect(x: x, y: y, width: w, height: h)) else {
    print("crop failed")
    exit(1)
}
let outW = Int(Double(w) * scale)
let outH = Int(Double(h) * scale)
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    exit(1)
}
ctx.interpolationQuality = .high
ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))
guard let out = ctx.makeImage() else { exit(1) }
guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dst) as CFURL, "public.png" as CFString, 1, nil) else {
    exit(1)
}
CGImageDestinationAddImage(dest, out, nil)
CGImageDestinationFinalize(dest)
print("saved \(dst) \(outW)x\(outH)")
