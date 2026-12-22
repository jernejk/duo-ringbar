import AppKit
import RingBarCore
import SpriteKit

/// What makes a scene belong to one lab: its marks, its colours, and how things fall there.
struct LabLook {
    enum Flow { case fall, rise, swirl }

    let marks: [BrandMark]
    let tint: RGBA
    let colours: [RGBA]
    let flow: Flow

    init(_ provider: ProviderKind) {
        func hex(_ values: String...) -> [RGBA] { values.compactMap { RGBA(hex: $0) } }
        switch provider {
        case .codex:
            marks = [.openai, .codex]
            tint = RGBA(hex: "#10A37F")!
            colours = hex("#10A37F", "#2BD9AE", "#FFFFFF", "#7A9DFF", "#B1A7FF", "#0D0D0D")
            flow = .fall
        case .claude:
            marks = [.claude]
            tint = RGBA(hex: "#D97757")!
            colours = hex("#D97757", "#F0EEE6", "#FFB38A", "#C15F3C", "#EBC8B4", "#8C4A32")
            flow = .fall
        case .copilot:
            marks = [.copilot]
            tint = RGBA(hex: "#8957E5")!
            colours = hex("#8957E5", "#D2A8FF", "#58A6FF", "#3FB950", "#F778BA", "#FFA657")
            flow = .fall
        case .antigravity:
            marks = [.antigravity, .gemini]
            tint = RGBA(hex: "#4285F4")!
            colours = hex("#4285F4", "#EA4335", "#FBBC04", "#34A853", "#FFFFFF")
            flow = .rise
        case .grok:
            marks = [.grok]
            tint = RGBA(hex: "#D8D8DE")!
            colours = hex("#FFFFFF", "#B4B4B8", "#71767B", "#1D9BF0", "#2A2A2E")
            flow = .swirl
        case .muse, .fixture:
            marks = []
            tint = RGBA(hex: "#64748B")!
            colours = hex("#EA4335", "#FBBC04", "#34A853", "#4285F4", "#FFFFFF")
            flow = .fall
        }
    }
}

/// The poses of one character, all the same size and standing on the same ground.
@MainActor
final class Sheet {
    /// A generic cartoon of an engineer at a big red button. Frames: idle, arm up, press, press (glowing), jump, thumbs up.
    static var tibo: Sheet { Art.sheet("tibo") { Sheet("tibo", columns: 3, rows: 2, ground: 8 / 464) } }
    /// Frames: idle, tired, hand rising, face-palm, face-palm tilted left, tilted right, crouch, jump.
    static var copilot: Sheet { Art.sheet("copilot") { Sheet("copilot", columns: 4, rows: 2, ground: 7 / 430) } }
    static var critter: Sheet {
        Art.sheet("critter") {
            Sheet(Critter.poses.enumerated().map { i, pose in Art.pixels("critter \(i)", Critter.cell) { Critter.draw(pose, in: $0) } }, cell: Critter.cell, ground: 0)
        }
    }

    let frames: [SKTexture]
    /// One cell, in pixels of the picture or dots of the drawing.
    let cell: CGSize
    /// How far above the bottom of a cell the feet are, as a share of its height.
    let ground: CGFloat

    private init(_ frames: [SKTexture], cell: CGSize, ground: CGFloat) {
        self.frames = frames
        self.cell = cell
        self.ground = ground
    }

    /// Cuts a picture with equal cells, read left to right and top to bottom.
    private convenience init(_ name: String, columns: Int, rows: Int, ground: CGFloat) {
        guard let image = Art.image(name) else {
            self.init([], cell: CGSize(width: 1, height: 1), ground: ground)
            return
        }
        let texture = SKTexture(cgImage: image)
        texture.filteringMode = .nearest
        let frames = (0..<(columns * rows)).map { i in
            let part = SKTexture(rect: CGRect(x: CGFloat(i % columns) / CGFloat(columns), y: CGFloat(rows - 1 - i / columns) / CGFloat(rows),
                                              width: 1 / CGFloat(columns), height: 1 / CGFloat(rows)), in: texture)
            part.filteringMode = .nearest
            return part
        }
        self.init(frames, cell: CGSize(width: CGFloat(image.width) / CGFloat(columns), height: CGFloat(image.height) / CGFloat(rows)), ground: ground)
    }
}

/// Pictures and drawn textures, made once per show and dropped after it: a menu bar app has no business holding them.
@MainActor
enum Art {
    /// The app carries the bundle in Contents/Resources. A plain build has it next to the binary, and tests next to theirs.
    static let bundle: Bundle? = {
        final class Here {}
        let name = "RingBar_RingBarCelebrations.bundle"
        let places = [Bundle.main.resourceURL, Bundle.main.bundleURL, Bundle(for: Here.self).resourceURL,
                      Bundle(for: Here.self).bundleURL.deletingLastPathComponent()]
        return places.compactMap { $0.flatMap { Bundle(url: $0.appendingPathComponent(name)) } }.first
    }()

    static func image(_ name: String) -> CGImage? {
        guard let url = bundle?.url(forResource: name, withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static var cache: [String: SKTexture] = [:]
    private static var sheets: [String: Sheet] = [:]

    static func sheet(_ name: String, _ make: () -> Sheet) -> Sheet {
        if let known = sheets[name] { return known }
        let sheet = make()
        sheets[name] = sheet
        return sheet
    }

    static func forget() {
        cache = [:]
        sheets = [:]
    }

    /// Drawn textures are three times their size in points, enough for a Retina screen and a little growth.
    static let sharpness: CGFloat = 3

    /// Draws into a context whose origin is the bottom left and whose unit is a point.
    static func texture(_ key: String, _ size: CGSize, draw: (CGContext, CGSize) -> Void) -> SKTexture {
        if let known = cache[key] { return known }
        let width = max(1, Int((size.width * sharpness).rounded(.up))), height = max(1, Int((size.height * sharpness).rounded(.up)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return SKTexture() }
        context.scaleBy(x: sharpness, y: sharpness)
        draw(context, size)
        guard let image = context.makeImage() else { return SKTexture() }
        let texture = SKTexture(cgImage: image)
        texture.filteringMode = .linear
        texture.usesMipmaps = true
        cache[key] = texture
        return texture
    }

    /// Pixel art: drawn one unit per dot, and shown without smoothing.
    static func pixels(_ key: String, _ size: CGSize, draw: (CGContext) -> Void) -> SKTexture {
        if let known = cache[key] { return known }
        let dot: CGFloat = 10
        guard let context = CGContext(data: nil, width: Int(size.width * dot), height: Int(size.height * dot), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return SKTexture() }
        context.setShouldAntialias(false)
        context.scaleBy(x: dot, y: dot)
        draw(context)
        guard let image = context.makeImage() else { return SKTexture() }
        let texture = SKTexture(cgImage: image)
        texture.filteringMode = .nearest
        cache[key] = texture
        return texture
    }

    static func sprite(_ key: String, _ size: CGSize, draw: (CGContext, CGSize) -> Void) -> SKSpriteNode {
        SKSpriteNode(texture: texture("\(key) \(Int(size.width * 4))×\(Int(size.height * 4))", size, draw: draw), size: size)
    }

    static func fill(_ mark: BrandMark, in rect: CGRect, _ colour: RGBA, _ context: CGContext) {
        context.saveGState()
        // Marks are drawn with the origin at the top left.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.addPath(mark.path(size: rect.width))
        context.setFillColor(colour.cgColor)
        context.fillPath(using: .evenOdd)
        context.restoreGState()
    }

    static func glyph(_ mark: BrandMark, _ size: CGFloat, _ colour: RGBA) -> SKSpriteNode {
        sprite("glyph \(mark.rawValue) \(colour.quantized)", CGSize(width: size, height: size)) { context, box in
            fill(mark, in: CGRect(origin: .zero, size: box), colour, context)
        }
    }

    /// A round sticker with the lab's mark.
    static func coin(_ mark: BrandMark?, _ size: CGFloat, _ look: LabLook, light: Bool = false) -> SKSpriteNode {
        let face = light ? RGBA(1, 1, 1) : look.tint, ink = light || look.tint.isPale ? RGBA(0.07, 0.07, 0.09) : RGBA(1, 1, 1)
        return sprite("coin \(mark?.rawValue ?? "none") \(face.quantized)", CGSize(width: size, height: size)) { context, box in
            let disc = CGRect(origin: .zero, size: box).insetBy(dx: box.width * 0.03, dy: box.width * 0.03)
            context.setFillColor(face.cgColor)
            context.fillEllipse(in: disc)
            context.setStrokeColor(RGBA(0, 0, 0, 0.18).cgColor)
            context.setLineWidth(max(0.6, box.width * 0.025))
            context.strokeEllipse(in: disc)
            if let mark { fill(mark, in: disc.insetBy(dx: disc.width * 0.21, dy: disc.width * 0.21), ink, context) }
        }
    }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight, _ design: NSFontDescriptor.SystemDesign = .rounded) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }

    static func measure(_ text: String, _ font: NSFont) -> CGSize {
        let size = NSAttributedString(string: text, attributes: [.font: font]).size()
        return CGSize(width: size.width.rounded(.up) + 2, height: size.height.rounded(.up))
    }

    /// Draws a line of text with its bottom left corner at `point`.
    static func draw(_ text: String, _ font: NSFont, _ colour: RGBA, at point: CGPoint, in context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor(cgColor: colour.cgColor) ?? .white]).draw(at: point)
        NSGraphicsContext.restoreGraphicsState()
    }

    static func text(_ text: String, _ font: NSFont, _ colour: RGBA) -> SKSpriteNode {
        sprite("text \(text) \(font.fontName) \(font.pointSize) \(colour.quantized)", measure(text, font)) { context, _ in
            draw(text, font, colour, at: CGPoint(x: 1, y: 0), in: context)
        }
    }

    /// Soft darkness behind a scene, so it reads on any wallpaper.
    static func shade(_ size: CGSize, _ strength: Double) -> SKSpriteNode {
        let node = SKSpriteNode(texture: texture("shade \(Int(strength * 100))", CGSize(width: 128, height: 128)) { context, box in
            let stops = (0...8).map { CGFloat($0) / 8 }
            let colours = stops.map { RGBA(0.02, 0.02, 0.05, strength * Double((1 - $0) * (1 - $0) * (1 + 2 * $0))).cgColor }
            guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colours as CFArray, locations: stops) else { return }
            let middle = CGPoint(x: box.width / 2, y: box.height / 2)
            context.drawRadialGradient(gradient, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: box.width / 2, options: [])
        }, size: size)
        node.zPosition = -10
        return node
    }
}

extension RGBA {
    /// White marks disappear on these.
    var isPale: Bool { 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.72 }

    var ns: NSColor { NSColor(cgColor: cgColor) ?? .white }
}
