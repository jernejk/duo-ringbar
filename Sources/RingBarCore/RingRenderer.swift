import CoreGraphics
import Foundation
import ImageIO

public enum SegmentStyle: String, Hashable, Sendable {
    case known, stale, unknown
}

public struct SegmentModel: Hashable, Sendable {
    public static let remainingSteps = 200
    public static let shadeSteps = 50
    public static let opacitySteps = 20

    public var color: RGBA8
    public var remaining: Int
    public var shade: Int
    public var opacity: Int
    public var style: SegmentStyle
    /// The burn side ("Room to burn"), quantized like the over side's shade. Both are 0 unless the reading is burn.
    /// `burnLevel` is 1 + steps of position, so a burn at position 0 still differs from no burn.
    public var burnLevel: Int
    public var burnOpacity: Int

    public init(color: RGBA, remaining: Double?, shadePosition: Double, shadeOpacity: Double = 1, style: SegmentStyle,
                burnPosition: Double? = nil, burnOpacity: Double = 0) {
        self.color = color.quantized
        self.style = remaining == nil ? .unknown : style
        self.remaining = Int((min(max(remaining ?? 0, 0), 1) * Double(Self.remainingSteps)).rounded())
        let opacity = Int((min(max(shadeOpacity, 0), 1) * Double(Self.opacitySteps)).rounded())
        let visible = self.style != .unknown && opacity > 0
        self.shade = visible ? Int((min(max(shadePosition, 0), 1) * Double(Self.shadeSteps)).rounded()) : 0
        self.opacity = self.shade > 0 ? opacity : 0
        let burnAlpha = Int((min(max(burnOpacity, 0), 1) * Double(Self.opacitySteps)).rounded())
        if let burnPosition, self.style != .unknown, burnAlpha > 0 {
            burnLevel = 1 + Int((min(max(burnPosition, 0), 1) * Double(Self.shadeSteps)).rounded())
            self.burnOpacity = burnAlpha
        } else {
            burnLevel = 0
            self.burnOpacity = 0
        }
    }

    public init(state: SubscriptionState) {
        let style: SegmentStyle = switch state.freshness {
        case .fresh: .known
        case .stale: .stale
        case .unknown: .unknown
        }
        let burn = state.pace?.status == .burn
        self.init(color: state.color, remaining: state.freshness == .unknown ? nil : state.remaining,
                  shadePosition: state.pace?.shadePosition ?? 0, shadeOpacity: state.pace?.shadeOpacity ?? 0, style: style,
                  burnPosition: burn ? state.pace?.burnPosition : nil, burnOpacity: burn ? state.pace?.burnOpacity ?? 0 : 0)
    }

    var remainingFraction: Double { Double(remaining) / Double(Self.remainingSteps) }
    var shadePosition: Double { Double(shade) / Double(Self.shadeSteps) }
    var shadeOpacity: Double { Double(opacity) / Double(Self.opacitySteps) }
    /// Nil when there is no burn indicator.
    var burnPosition: Double? { burnLevel > 0 ? Double(burnLevel - 1) / Double(Self.shadeSteps) : nil }
    var burnFade: Double { Double(burnOpacity) / Double(Self.opacitySteps) }
}

public struct RingRenderModel: Hashable, Sendable {
    public var rings: [[SegmentModel]]
    public var appearance: Appearance
    public var monochrome: Bool
    public var gapDegrees: Int
    public var fillAnchor: FillAnchor

    public init(rings: [[SegmentModel]], appearance: Appearance, monochrome: Bool, icon: IconSettings) {
        self.rings = rings
        self.appearance = appearance
        self.monochrome = monochrome
        gapDegrees = Int(icon.gapDegrees.rounded())
        fillAnchor = icon.fillAnchor
    }

    public init(states: [[SubscriptionState]], appearance: Appearance, monochrome: Bool, icon: IconSettings) {
        self.init(rings: states.map { $0.map(SegmentModel.init(state:)) }, appearance: appearance,
                  monochrome: monochrome, icon: icon)
    }

    public var pointSize: CGSize {
        CGSize(width: RingGeometry.width(rings: rings.count), height: RingGeometry.canvas)
    }
}

public enum RingRenderer {
    static let staleFillAlpha = 0.55
    static let staleShadeFactor = 0.6

    public static func render(_ model: RingRenderModel, scale: CGFloat) -> CGImage? {
        let size = model.pointSize
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        draw(model, in: ctx)
        return ctx.makeImage()
    }

    public static func draw(_ model: RingRenderModel, in ctx: CGContext) {
        let geometry = RingGeometry(gapDegrees: Double(model.gapDegrees))
        let palette = Palette.forAppearance(model.appearance, monochrome: model.monochrome)
        for (r, ring) in model.rings.enumerated() {
            let x = Double(r) * (RingGeometry.canvas + RingGeometry.ringSpacing)
            let center = CGPoint(x: x + RingGeometry.canvas / 2, y: RingGeometry.canvas / 2)
            drawRing(ring, center: center, geometry: geometry, palette: palette, model: model, in: ctx)
        }
    }

    static func drawRing(_ ring: [SegmentModel], center: CGPoint, geometry: RingGeometry, palette: Palette,
                         model: RingRenderModel, in ctx: CGContext) {
        let count = ring.count
        ctx.saveGState()
        ctx.setLineCap(.butt)
        for (i, seg) in ring.enumerated() {
            let span = geometry.segment(i, of: count)
            if seg.style == .unknown {
                ctx.setLineDash(phase: 0, lengths: [1.4, 1.1])
                stroke(span, center: center, color: palette.unknown, in: ctx)
                ctx.setLineDash(phase: 0, lengths: [])
                continue
            }
            if seg.shade > 0 {
                var shade = Shade.color(position: seg.shadePosition, opacity: seg.shadeOpacity, palette: palette)
                if seg.style == .stale { shade.a *= staleShadeFactor }
                ctx.setFillColor(shade.cgColor)
                ctx.beginPath()
                ctx.move(to: center)
                ctx.addArc(center: center, radius: RingGeometry.wedgeRadius, startAngle: radians(span.start),
                           endAngle: radians(span.end), clockwise: true)
                ctx.closePath()
                ctx.fillPath()
            }
            stroke(span, center: center, color: palette.track, in: ctx)
            let base = model.monochrome ? RGBA(0, 0, 0) : seg.color.rgba
            let fill = base.withAlpha(base.a * (seg.style == .stale ? staleFillAlpha : 1))
            for arc in geometry.fill(i, of: count, remaining: seg.remainingFraction, anchor: model.fillAnchor) {
                stroke(arc, center: center, color: fill, in: ctx)
            }
        }
        ctx.setBlendMode(.clear)
        ctx.setLineWidth(RingGeometry.dividerWidth)
        for angle in geometry.dividers(count: count) {
            let reach = RingGeometry.outerRadius + 0.5
            ctx.beginPath()
            ctx.move(to: center)
            ctx.addLine(to: CGPoint(x: center.x + reach * cos(radians(angle)), y: center.y + reach * sin(radians(angle))))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    static func stroke(_ arc: ArcSpan, center: CGPoint, color: RGBA, in ctx: CGContext) {
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(RingGeometry.ringWidth)
        ctx.beginPath()
        ctx.addArc(center: center, radius: RingGeometry.strokeRadius, startAngle: radians(arc.start),
                   endAngle: radians(arc.end), clockwise: true)
        ctx.strokePath()
    }

    static func radians(_ degrees: Double) -> CGFloat { degrees * .pi / 180 }

    public static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    public static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let data = pngData(image) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url, options: .atomic)
    }
}
