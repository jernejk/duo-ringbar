import AppKit
import RingBarCore

/// The window on the right in which the app is shown, and the words next to it.
struct Stage {
    static let box = CGRect(x: 650, y: 84, width: 1_186, height: 912), radius: CGFloat = 26
    static let page = RGBA(0.071, 0.078, 0.114)

    /// Part of the shown picture, in its own points, with the window's shape.
    static func view(_ x: CGFloat, _ y: CGFloat, width: CGFloat) -> CGRect { CGRect(x: x, y: y, width: width, height: width * box.height / box.width) }
    static func view(centre: CGPoint, width: CGFloat) -> CGRect { view(centre.x - width / 2, centre.y - width * box.height / box.width / 2, width: width) }
}

/// Where the camera looks. Each move starts at `t` and takes `over` seconds; moves don't overlap.
struct Camera {
    var keys: [(t: Double, view: CGRect, over: Double)]

    func at(_ t: Double) -> CGRect {
        var view = keys[0].view
        for key in keys.dropFirst() { view = mix(view, key.view, eased(part(t, key.t, key.over))) }
        return view
    }

    /// Where a point of the picture is on the canvas.
    func place(_ p: CGPoint, _ t: Double) -> CGPoint {
        let view = at(t), k = Stage.box.width / view.width
        return CGPoint(x: Stage.box.minX + (p.x - view.minX) * k, y: Stage.box.minY + (p.y - view.minY) * k)
    }
}

/// Everything that a film draws once and then moves around.
final class Props: @unchecked Sendable {
    let backdrop: CGImage, shadow: CGImage
    static let margin: CGFloat = 90

    init() {
        backdrop = Props.wall()
        let size = CGSize(width: Stage.box.width + 2 * Props.margin, height: Stage.box.height + 2 * Props.margin), scale: CGFloat = 0.5
        let c = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: Canvas.space, bitmapInfo: Canvas.format)!
        c.scaleBy(x: scale, y: scale)
        c.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: CGColor(gray: 0, alpha: 0.75))
        c.setFillColor(CGColor(gray: 0, alpha: 1))
        c.addPath(Canvas.rounded(CGRect(x: Props.margin, y: Props.margin, width: Stage.box.width, height: Stage.box.height), Stage.radius))
        c.fillPath()
        shadow = c.makeImage()!
    }

    /// A dark wall with two soft lights. A little noise keeps the encoder from drawing steps into it.
    private static func wall() -> CGImage {
        let w = 2_560, h = 1_440
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: Canvas.space, bitmapInfo: Canvas.format)!
        let base = CGGradient(colorsSpace: Canvas.space, colors: [RGBA(0.043, 0.047, 0.078).cgColor, RGBA(0.078, 0.082, 0.137).cgColor] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(base, start: CGPoint(x: 0, y: h), end: CGPoint(x: w, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        for (x, y, r, colour) in [(0.06, 0.12, 0.62, RGBA(0.36, 0.28, 0.75, 0.30)), (0.92, 0.95, 0.66, RGBA(0.10, 0.45, 0.62, 0.22))] {
            let light = CGGradient(colorsSpace: Canvas.space, colors: [colour.cgColor, colour.withAlpha(0).cgColor] as CFArray, locations: [0, 1])!
            let p = CGPoint(x: Double(w) * x, y: Double(h) * y)
            c.drawRadialGradient(light, startCenter: p, startRadius: 0, endCenter: p, endRadius: Double(w) * r, options: [])
        }
        let bytes = c.data!.assumingMemoryBound(to: UInt8.self)
        var seed: UInt32 = 2_463_534_242
        for i in 0..<(w * h) {
            seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
            let grain = Int(seed % 5) - 2
            for k in 0..<3 { bytes[i * 4 + k] = UInt8(min(255, max(0, Int(bytes[i * 4 + k]) + grain))) }
        }
        return c.makeImage()!
    }
}

extension Canvas {
    func wall(_ props: Props) { image(props.backdrop, in: CGRect(origin: .zero, size: Canvas.size), quality: .low) }

    /// The app's window. It rises a little as it comes in and stays under the next one for a moment.
    func stage(_ props: Props, _ t: Double, from: Double, to: Double, view: CGRect, fill: RGBA = Stage.page, world: (Canvas) -> Void) {
        guard t > from - 0.02, t < to + 0.3 else { return }
        let x = settled(part(t, from, 0.75)), alpha = eased(part(t, from, 0.3)) * (1 - eased(part(t, to, 0.3)))
        guard alpha > 0.002 else { return }
        let box = Stage.box, zoom = 0.955 + 0.045 * x
        c.saveGState()
        c.translateBy(x: box.midX, y: box.midY + 64 * (1 - x))
        c.scaleBy(x: zoom, y: zoom)
        c.translateBy(x: -box.midX, y: -box.midY)
        with(alpha: alpha) { image(props.shadow, in: box.insetBy(dx: -Props.margin, dy: -Props.margin), quality: .low) }
        layer(alpha: alpha, in: box) {
            c.saveGState()
            c.addPath(Canvas.rounded(box, Stage.radius))
            c.clip()
            self.box(box, fill)
            let k = box.width / view.width
            c.translateBy(x: box.minX, y: box.minY)
            c.scaleBy(x: k, y: k)
            c.translateBy(x: -view.minX, y: -view.minY)
            world(self)
            c.restoreGState()
            outline(box.insetBy(dx: 0.75, dy: 0.75), RGBA(1, 1, 1, 0.14), radius: Stage.radius, width: 1.5)
        }
        c.restoreGState()
    }

    /// Dims everything in view but one part of it.
    func spotlight(_ part: CGRect, in view: CGRect, radius: CGFloat = 10, _ x: Double) {
        guard x > 0.002 else { return }
        c.saveGState()
        c.addRect(view.insetBy(dx: -20, dy: -20))
        c.addPath(Canvas.rounded(part, radius))
        c.setFillColor(RGBA(0.03, 0.035, 0.06, 0.62 * x).cgColor)
        c.fillPath(using: .evenOdd)
        c.restoreGState()
    }

    /// The words on the left: a headline of short lines and a sentence below it.
    func words(_ t: Double, from: Double, to: Double, _ lines: [String], _ note: [String] = [], accent: RGBA = Canvas.ink, middle: CGFloat = 500) {
        guard t >= from, t <= to else { return }
        let size: CGFloat = 92, step: CGFloat = 100, small: CGFloat = 36, gap: CGFloat = 50
        let height = CGFloat(lines.count) * step + (note.isEmpty ? 0 : 34 + CGFloat(note.count) * gap)
        var y = middle - height / 2 + size * 0.8
        let gone = eased(part(t, to - 0.28, 0.28))
        for (i, line) in lines.enumerated() {
            let x = part(t, from + 0.08 * Double(i), 0.6)
            with(alpha: eased(min(1, x * 1.7)) * (1 - gone)) { _ = text(line, 92, y + 46 * (1 - settled(x)) - 18 * gone, size: size, weight: .bold, accent, tracking: -0.022) }
            y += step
        }
        y += 4
        for (i, line) in note.enumerated() {
            let x = part(t, from + 0.45 + 0.07 * Double(i), 0.6)
            with(alpha: eased(min(1, x * 1.5)) * (1 - gone)) { _ = text(line, 96, y + 26 * (1 - settled(x)) - 12 * gone, size: small, weight: .regular, Canvas.soft) }
            y += gap
        }
    }

    /// RingBar's ring at any size.
    func ring(_ model: RingRenderModel, centre: CGPoint, size: CGFloat) {
        c.saveGState()
        c.translateBy(x: centre.x - size / 2, y: centre.y + size / 2)
        c.scaleBy(x: size / RingGeometry.canvas, y: -size / RingGeometry.canvas)
        RingRenderer.draw(model, in: c)
        c.restoreGState()
    }

    /// One key of a keyboard, pressed by `press`.
    func key(_ label: String, centre: CGPoint, size: CGFloat, press: Double = 0, _ accent: RGBA = RGBA(0.62, 0.60, 1)) {
        let r = CGRect(x: centre.x - size / 2, y: centre.y - size / 2 + 6 * press, width: size, height: size)
        box(CGRect(x: r.minX, y: r.minY + 9 - 6 * press, width: size, height: size), RGBA(0.02, 0.02, 0.04), radius: size * 0.22)
        box(r, RGBA.lerp(RGBA(0.17, 0.18, 0.26), accent, press * 0.75), radius: size * 0.22)
        outline(r.insetBy(dx: 1, dy: 1), RGBA(1, 1, 1, 0.16 + 0.3 * press), radius: size * 0.22, width: 2)
        text(label, r.midX, r.midY + size * 0.155, size: size * 0.44, weight: .semibold, RGBA(1, 1, 1, 0.92), side: .centre)
    }
}
