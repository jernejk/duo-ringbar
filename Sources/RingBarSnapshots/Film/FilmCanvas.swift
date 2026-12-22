import AppKit
import CoreText
import RingBarCore

// MARK: - Time

/// Where `t` is within a stretch that starts at `from`: 0 before it, 1 after it.
func part(_ t: Double, _ from: Double, _ length: Double) -> Double { length <= 0 ? (t < from ? 0 : 1) : min(1, max(0, (t - from) / length)) }
/// Slow, fast, slow.
func eased(_ x: Double) -> Double { x * x * x * (x * (x * 6 - 15) + 10) }
/// Fast, then settles.
func settled(_ x: Double) -> Double { 1 - pow(1 - x, 4) }
/// Up at `from`, down at `to`.
func shown(_ t: Double, _ from: Double, _ to: Double, fade: Double = 0.35) -> Double { eased(part(t, from, fade)) * (1 - eased(part(t, to - fade, fade))) }
func mix(_ a: Double, _ b: Double, _ x: Double) -> Double { a + (b - a) * x }
func mix(_ a: CGRect, _ b: CGRect, _ x: Double) -> CGRect {
    // Widths change by a constant factor per second, which reads as an even zoom.
    guard a.width > 0, b.width > 0, abs(a.width - b.width) > 0.01 else {
        return CGRect(x: mix(a.minX, b.minX, x), y: mix(a.minY, b.minY, x), width: mix(a.width, b.width, x), height: mix(a.height, b.height, x))
    }
    let width = a.width * pow(b.width / a.width, x), share = (width - a.width) / (b.width - a.width)
    return CGRect(x: mix(a.minX, b.minX, share), y: mix(a.minY, b.minY, share), width: width, height: mix(a.height, b.height, share))
}

// MARK: - Pictures

/// A picture with smaller copies of itself, so that it stays clean when the camera is far away.
final class Sheet: @unchecked Sendable {
    let size: CGSize
    let levels: [CGImage]
    private let density: CGFloat

    init(_ image: CGImage, scale: CGFloat) {
        size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        density = scale
        var made: [CGImage] = [], current = Sheet.flat(image, width: image.width, height: image.height)
        while let picture = current {
            made.append(picture)
            guard picture.width > 600, made.count < 4 else { break }
            current = Sheet.flat(picture, width: picture.width / 2, height: picture.height / 2)
        }
        levels = made
    }

    convenience init?(contentsOf url: URL, scale: CGFloat) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        self.init(image, scale: scale)
    }

    private static func flat(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: Canvas.space, bitmapInfo: Canvas.format)
        c?.interpolationQuality = .high
        c?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return c?.makeImage()
    }

    /// The smallest copy that still has a pixel for every pixel on screen.
    func level(for pixelsPerPoint: CGFloat) -> CGImage {
        var best = 0
        for (i, image) in levels.enumerated() where CGFloat(image.width) / size.width >= pixelsPerPoint * 0.98 { best = i }
        return levels[best]
    }

    func colour(at p: CGPoint) -> CGColor {
        let image = levels[0], x = Int(p.x * density), y = Int(p.y * density)
        guard let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let c = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: Canvas.space, bitmapInfo: Canvas.format) else { return CGColor(gray: 0, alpha: 1) }
        c.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        defer { withExtendedLifetime(c) {} }
        let b = c.data!.assumingMemoryBound(to: UInt8.self)
        return RGBA(Double(b[2]) / 255, Double(b[1]) / 255, Double(b[0]) / 255).cgColor
    }
}

// MARK: - Letters

/// Text as outlines: it can move by a fraction of a pixel without shimmering.
final class Lettering: @unchecked Sendable {
    struct Line { let path: CGPath; let width: CGFloat }
    static let shared = Lettering()
    private var lines: [String: Line] = [:]
    private let lock = NSLock()

    func line(_ text: String, size: CGFloat, weight: NSFont.Weight, tracking: CGFloat, mono: Bool) -> Line {
        let key = "\(size)|\(weight.rawValue)|\(tracking)|\(mono)|\(text)"
        lock.lock()
        defer { lock.unlock() }
        if let known = lines[key] { return known }
        let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .kern: tracking * size]))
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let n = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: n), at = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: n), &at)
            let face = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            for i in 0..<n {
                var move = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: at[i].x, ty: 0)
                if let glyph = CTFontCreatePathForGlyph(face, glyphs[i], &move) { path.addPath(glyph) }
            }
        }
        let made = Line(path: path.copy() ?? path, width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - tracking * size)
        lines[key] = made
        return made
    }
}

// MARK: - The canvas

/// 1920 × 1080 with the origin at the top left, whatever the size of the finished film.
struct Canvas {
    static let size = CGSize(width: 1_920, height: 1_080)
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static let format = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    enum Side { case left, centre, right }

    let c: CGContext

    static let white = RGBA(1, 1, 1), ink = RGBA(0.93, 0.94, 0.98), soft = RGBA(0.66, 0.69, 0.78), faint = RGBA(0.42, 0.45, 0.55)

    func with(alpha: Double = 1, _ body: () -> Void) {
        guard alpha > 0.002 else { return }
        c.saveGState()
        if alpha < 0.998 { c.setAlpha(alpha) }
        body()
        c.restoreGState()
    }

    /// Everything inside fades as one picture.
    func layer(alpha: Double, in box: CGRect, _ body: () -> Void) {
        guard alpha > 0.002 else { return }
        c.saveGState()
        if alpha < 0.998 {
            c.clip(to: box)
            c.setAlpha(alpha)
            c.beginTransparencyLayer(in: box, auxiliaryInfo: nil)
            body()
            c.endTransparencyLayer()
        } else { body() }
        c.restoreGState()
    }

    func box(_ r: CGRect, _ colour: RGBA, radius: CGFloat = 0) {
        guard r.width > 0, r.height > 0 else { return }
        c.setFillColor(colour.cgColor)
        if radius <= 0 { c.fill(r) } else { c.addPath(Canvas.rounded(r, radius)); c.fillPath() }
    }

    func outline(_ r: CGRect, _ colour: RGBA, radius: CGFloat, width: CGFloat) {
        c.setStrokeColor(colour.cgColor)
        c.setLineWidth(width)
        c.addPath(Canvas.rounded(r, radius))
        c.strokePath()
    }

    static func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
        let k = min(radius, r.width / 2, r.height / 2)
        return CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil)
    }

    @discardableResult
    func text(_ s: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat, weight: NSFont.Weight = .regular, _ colour: RGBA = Canvas.ink,
              side: Side = .left, tracking: CGFloat = 0, mono: Bool = false) -> CGFloat {
        let line = Lettering.shared.line(s, size: size, weight: weight, tracking: tracking, mono: mono)
        c.saveGState()
        c.translateBy(x: side == .left ? x : side == .centre ? x - line.width / 2 : x - line.width, y: y)
        c.setFillColor(colour.cgColor)
        c.addPath(line.path)
        c.fillPath()
        c.restoreGState()
        return line.width
    }

    func mark(_ mark: BrandMark, centre: CGPoint, size: CGFloat, _ colour: RGBA) {
        c.saveGState()
        c.translateBy(x: centre.x - size / 2, y: centre.y - size / 2)
        c.setFillColor(colour.cgColor)
        c.addPath(mark.path(size: size))
        c.fillPath(using: .evenOdd)
        c.restoreGState()
    }

    /// Part of a picture, given in the picture's own points, inside a box on the canvas.
    func picture(_ sheet: Sheet, at origin: CGPoint = .zero, scale: CGFloat = 1) {
        c.saveGState()
        c.translateBy(x: origin.x, y: origin.y)
        c.scaleBy(x: scale, y: scale)
        let image = sheet.level(for: abs(c.ctm.a) + abs(c.ctm.b))
        c.interpolationQuality = .medium
        c.translateBy(x: 0, y: sheet.size.height)
        c.scaleBy(x: 1, y: -1)
        c.draw(image, in: CGRect(origin: .zero, size: sheet.size))
        c.restoreGState()
    }

    func image(_ image: CGImage, in r: CGRect, quality: CGInterpolationQuality = .medium) {
        c.saveGState()
        c.interpolationQuality = quality
        c.translateBy(x: r.minX, y: r.maxY)
        c.scaleBy(x: 1, y: -1)
        c.draw(image, in: CGRect(origin: .zero, size: r.size))
        c.restoreGState()
    }

    /// The macOS arrow, its tip at the given point.
    func pointer(at p: CGPoint, size: CGFloat = 1, press: Double = 0) {
        c.saveGState()
        c.translateBy(x: p.x, y: p.y)
        c.scaleBy(x: size * (1 - 0.12 * press), y: size * (1 - 0.12 * press))
        let arrow = CGMutablePath()
        arrow.addLines(between: [(0, 0), (0, 33), (7.6, 26.2), (12.4, 37.4), (18, 35), (13.3, 24), (23.4, 23.4)].map { CGPoint(x: $0.0, y: $0.1) })
        arrow.closeSubpath()
        c.setShadow(offset: CGSize(width: 0, height: -3), blur: 8, color: CGColor(gray: 0, alpha: 0.5))
        c.setLineJoin(.round)
        c.setLineWidth(4)
        c.setStrokeColor(CGColor(gray: 1, alpha: 1))
        c.addPath(arrow)
        c.strokePath()
        c.setShadow(offset: .zero, blur: 0, color: nil)
        c.setFillColor(CGColor(gray: 0.02, alpha: 1))
        c.addPath(arrow)
        c.fillPath()
        c.restoreGState()
    }

    /// A ring that spreads from a click.
    func click(at p: CGPoint, _ x: Double, _ colour: RGBA = Canvas.white) {
        guard x > 0, x < 1 else { return }
        let r = 14 + 46 * settled(x)
        c.setStrokeColor(colour.withAlpha(0.85 * (1 - x)).cgColor)
        c.setLineWidth(5 * (1 - x) + 1)
        c.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
    }
}
