// Turns a generated sprite sheet on a flat key colour into a transparent one that RingBar can animate.
//
//   swift scripts/cut-sprites.swift <sheet.png> <out.png> <magenta|green> <columns>x<rows> <left,top,width,height> [dx,dx,…]
//
// The rectangle is the part of every cell to keep, in pixels from the cell's top left. The optional numbers move
// single frames sideways, so that a character stays in place when its drawing sits elsewhere in the cell.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 5 else { print("usage: cut-sprites.swift <sheet> <out> <magenta|green> <columns>x<rows> <l,t,w,h> [dx,…]"); exit(2) }
let grid = arguments[3].split(separator: "x").compactMap { Int($0) }
let keep = arguments[4].split(separator: ",").compactMap { Int($0) }
let shifts = arguments.count > 5 ? arguments[5].split(separator: ",").compactMap { Int($0) } : []
let magenta = arguments[2] == "magenta"
guard grid.count == 2, keep.count == 4,
      let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arguments[0]) as CFURL, nil),
      let sheet = CGImageSourceCreateImageAtIndex(source, 0, nil) else { print("cannot read the sheet"); exit(1) }

let space = CGColorSpace(name: CGColorSpace.sRGB)!, info = CGImageAlphaInfo.premultipliedLast.rawValue
let w = sheet.width, h = sheet.height
var pixels = [UInt8](repeating: 0, count: w * h * 4)
CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: info)!
    .draw(sheet, in: CGRect(x: 0, y: 0, width: w, height: h))

struct Colour { var r = 0.0, g = 0.0, b = 0.0, a = 0.0 }

/// How much of a pixel is the key, 0…1, and what is left without it.
func unkey(_ i: Int) -> Colour {
    let r = Double(pixels[i]), g = Double(pixels[i + 1]), b = Double(pixels[i + 2])
    let key = magenta ? (min(r, b) - g) / 255 : (g - max(r, b)) / 255
    if key < 0.15 { return Colour(r: r, g: g, b: b, a: 1) }
    let a = key > 0.8 ? 0 : 1 - key
    guard a > 0.05 else { return Colour() }
    func clear(_ value: Double, _ k: Double) -> Double { min(255, max(0, (value - (1 - a) * k) / a)) }
    return magenta ? Colour(r: clear(r, 255), g: clear(g, 0), b: clear(b, 255), a: a)
                   : Colour(r: clear(r, 0), g: clear(g, 255), b: clear(b, 0), a: a)
}

let cellW = w / grid[0], cellH = h / grid[1], outW = keep[2] * grid[0], outH = keep[3] * grid[1]
var cut = [Colour](repeating: Colour(), count: outW * outH)
for frame in 0..<(grid[0] * grid[1]) {
    let column = frame % grid[0], row = frame / grid[0], shift = shifts.indices.contains(frame) ? shifts[frame] : 0
    for y in 0..<keep[3] {
        for x in 0..<keep[2] {
            let sx = keep[0] + x - shift, sy = keep[1] + y
            guard sx >= 0, sx < cellW, sy >= 0, sy < cellH else { continue }
            cut[(row * keep[3] + y) * outW + column * keep[2] + x] = unkey(((row * cellH + sy) * w + column * cellW + sx) * 4)
        }
    }
}

// The generator leaves faint noise in flat areas. A small palette removes it and shrinks the file about five times.
var palette = [Colour]()
let solid = cut.filter { $0.a == 1 }
for i in 0..<56 { palette.append(solid[solid.count * i / 56]) }
func nearest(_ c: Colour) -> Int {
    var best = 0, distance = Double.infinity
    for (i, p) in palette.enumerated() {
        let d = (p.r - c.r) * (p.r - c.r) + (p.g - c.g) * (p.g - c.g) + (p.b - c.b) * (p.b - c.b)
        if d < distance { distance = d; best = i }
    }
    return best
}
let sample = stride(from: 0, to: solid.count, by: max(1, solid.count / 24_000)).map { solid[$0] }
for _ in 0..<14 {
    var sums = [Colour](repeating: Colour(), count: palette.count)
    for c in sample { let i = nearest(c); sums[i].r += c.r; sums[i].g += c.g; sums[i].b += c.b; sums[i].a += 1 }
    for i in palette.indices {
        // An empty entry restarts at the colour the palette serves worst.
        if sums[i].a == 0 {
            if let far = sample.max(by: { a, b in
                func gap(_ c: Colour) -> Double { let p = palette[nearest(c)]; return abs(p.r - c.r) + abs(p.g - c.g) + abs(p.b - c.b) }
                return gap(a) < gap(b)
            }) { palette[i] = far }
        } else { palette[i] = Colour(r: sums[i].r / sums[i].a, g: sums[i].g / sums[i].a, b: sums[i].b / sums[i].a, a: 1) }
    }
}

var out = [UInt8](repeating: 0, count: outW * outH * 4)
for (i, c) in cut.enumerated() where c.a > 0 {
    let p = palette[nearest(c)]
    out[i * 4] = UInt8((p.r * c.a).rounded()); out[i * 4 + 1] = UInt8((p.g * c.a).rounded())
    out[i * 4 + 2] = UInt8((p.b * c.a).rounded()); out[i * 4 + 3] = UInt8((c.a * 255).rounded())
}
let result = CGContext(data: &out, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: outW * 4, space: space, bitmapInfo: info)!.makeImage()!
let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: arguments[1]) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, result, nil)
guard CGImageDestinationFinalize(destination) else { print("cannot write \(arguments[1])"); exit(1) }
print("\(arguments[1]): \(outW)×\(outH), cells \(keep[2])×\(keep[3])")
