import Foundation
import CoreGraphics
import ImageIO

let args = CommandLine.arguments
guard args.count >= 2 else { exit(1) }
let path = args[1]
guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
      let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    print("load failed")
    exit(1)
}
let w = img.width
let h = img.height
print("size \(w)x\(h)")
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
guard let raw = ctx.data else { exit(1) }
let ptr = raw.assumingMemoryBound(to: UInt8.self)

func px(_ x: Int, _ y: Int) -> (Int, Int, Int) {
    let yy = h - 1 - y
    let i = (yy * w + x) * 4
    if x < 0 || y < 0 || x >= w || y >= h { return (0, 0, 0) }
    return (Int(ptr[i]), Int(ptr[i + 1]), Int(ptr[i + 2]))
}

func hex(_ c: (Int, Int, Int)) -> String {
    String(format: "#%02X%02X%02X", c.0, c.1, c.2)
}

func luminance(_ c: (Int, Int, Int)) -> Double {
    0.2126 * Double(c.0) + 0.7152 * Double(c.1) + 0.0722 * Double(c.2)
}

if args.count >= 3 {
    let mode = args[2]
    if mode == "at" && args.count >= 5 {
        let x = Int(args[3])!
        let y = Int(args[4])!
        print(hex(px(x, y)))
    } else if mode == "white" && args.count >= 7 {
        let x0 = Int(args[3])!
        let y0 = Int(args[4])!
        let x1 = Int(args[5])!
        let y1 = Int(args[6])!
        let th = args.count >= 8 ? Int(args[7])! : 244
        var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1, count = 0
        for y in y0..<min(y1, h) {
            for x in x0..<min(x1, w) {
                let c = px(x, y)
                if min(c.0, c.1, c.2) >= th {
                    count += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        print("white count=\(count) box=(\(minX),\(minY))-(\(maxX),\(maxY)) w=\(maxX - minX + 1) h=\(maxY - minY + 1)")
    } else if mode == "rowrange" && args.count >= 6 {
        let y = Int(args[3])!
        let x0 = Int(args[4])!
        let x1 = Int(args[5])!
        var last = ""
        for x in x0..<min(x1, w) {
            let c = hex(px(x, y))
            if c != last {
                print("x=\(x) \(c)")
                last = c
            }
        }
    } else if mode == "colrange" && args.count >= 6 {
        let x = Int(args[3])!
        let y0 = Int(args[4])!
        let y1 = Int(args[5])!
        var last = ""
        for y in y0..<min(y1, h) {
            let c = hex(px(x, y))
            if c != last {
                print("y=\(y) \(c)")
                last = c
            }
        }
    } else if mode == "row" && args.count >= 4 {
        let y = Int(args[3])!
        var last = ""
        for x in 0..<w {
            let c = hex(px(x, y))
            if c != last {
                print("x=\(x) \(c)")
                last = c
            }
        }
    } else if mode == "col" && args.count >= 4 {
        let x = Int(args[3])!
        var last = ""
        for y in 0..<h {
            let c = hex(px(x, y))
            if c != last {
                print("y=\(y) \(c)")
                last = c
            }
        }
    } else if mode == "band" && args.count >= 5 {
        let y = Int(args[3])!
        let tol = Int(args[4])!
        let base = px(0, y)
        var runs: [String] = []
        var inRun = false
        var start = 0
        for x in 0..<w {
            let c = px(x, y)
            let diff = abs(c.0 - base.0) + abs(c.1 - base.1) + abs(c.2 - base.2)
            let dark = luminance(c) < luminance(base) - 12
            let hit = diff > tol || dark
            if hit && !inRun {
                inRun = true
                start = x
            } else if !hit && inRun {
                inRun = false
                runs.append("\(start)-\(x - 1)")
            }
        }
        if inRun { runs.append("\(start)-\(w - 1)") }
        print("base \(hex(base)) runs \(runs.joined(separator: ","))")
    } else if mode == "darkrows" && args.count >= 4 {
        let y0 = Int(args[3])!
        let y1 = args.count >= 5 ? Int(args[4])! : h
        var out: [String] = []
        for y in y0..<min(y1, h) {
            var count = 0
            for x in 0..<w where luminance(px(x, y)) < 120 {
                count += 1
            }
            if count > 0 { out.append("y=\(y) dark=\(count)") }
        }
        print(out.joined(separator: "\n"))
    } else if mode == "darkcols" && args.count >= 4 {
        let y0 = Int(args[3])!
        let y1 = args.count >= 5 ? Int(args[4])! : h
        var out: [String] = []
        for x in 0..<w {
            var count = 0
            for y in y0..<min(y1, h) where luminance(px(x, y)) < 120 {
                count += 1
            }
            if count > 0 { out.append("x=\(x) dark=\(count)") }
        }
        print(out.joined(separator: "\n"))
    }
}
