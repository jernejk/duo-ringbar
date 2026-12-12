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
    public var hasRemainder: Bool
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
        hasRemainder = (remaining ?? 0) > 0
        self.remaining = Int((min(max(remaining ?? 0, 0), 1) * Double(Self.remainingSteps)).rounded())
        let opacity = Int((min(max(shadeOpacity, 0), 1) * Double(Self.opacitySteps)).rounded())
        let visible = self.style != .unknown && shadeOpacity > 0 && shadePosition > 0
        self.shade = visible ? max(1, Int((min(max(shadePosition, 0), 1) * Double(Self.shadeSteps)).rounded())) : 0
        self.opacity = self.shade > 0 ? opacity : 0
        let burnAlpha = Int((min(max(burnOpacity, 0), 1) * Double(Self.opacitySteps)).rounded())
        if let burnPosition, self.style != .unknown, burnOpacity > 0 {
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
        // Used up is the strongest warning whether or not the source knows when it resets.
        let usedUp = state.freshness != .unknown && (state.used ?? 0) >= 1 && !state.isUnlimited
        self.init(color: state.color, remaining: state.freshness == .unknown ? nil : state.remaining,
                  shadePosition: usedUp ? 1 : state.pace?.shadePosition ?? 0,
                  shadeOpacity: usedUp ? 1 : state.pace?.shadeOpacity ?? 0, style: style,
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
    public var style: RingStyle

    public var accessibility: AccessibilityStyle

    public init(rings: [[SegmentModel]], appearance: Appearance, monochrome: Bool, icon: IconSettings,
                accessibility: AccessibilityStyle = .standard) {
        self.rings = icon.style == .individual ? rings.flatMap { $0.map { [$0] } } : rings
        style = icon.style
        self.appearance = appearance
        self.monochrome = monochrome
        gapDegrees = Int(icon.gapDegrees.rounded())
        fillAnchor = icon.fillAnchor
        self.accessibility = accessibility
    }

    public init(states: [[SubscriptionState]], appearance: Appearance, monochrome: Bool, icon: IconSettings,
                accessibility: AccessibilityStyle = .standard) {
        self.init(rings: states.map { $0.map(SegmentModel.init(state:)) }, appearance: appearance,
                  monochrome: monochrome, icon: icon, accessibility: accessibility)
    }

    /// Only animate a genuine change to the same fresh bands. Style and account changes
    /// switch immediately, so a different subscription never inherits another's reading.
    public func sweep(from previous: RingRenderModel, steps: Int = 16) -> [RingRenderModel] {
        guard (2...60).contains(steps), style == previous.style, fillAnchor == previous.fillAnchor,
              gapDegrees == previous.gapDegrees, monochrome == previous.monochrome,
              appearance == previous.appearance, rings.map(\.count) == previous.rings.map(\.count) else { return [] }
        var changed: [(Int, Int, Int)] = []
        for r in rings.indices {
            for i in rings[r].indices {
                let a = previous.rings[r][i], b = rings[r][i]
                guard a.style == b.style, a.color == b.color else { return [] }
                let delta = b.remaining - a.remaining
                if abs(delta) >= 6, a.style == .known { changed.append((r,i,delta)) }
            }
        }
        guard !changed.isEmpty else { return [] }
        return (1...steps).map { step in
            let t = Double(step) / Double(steps)
            let eased = 1 - (1-t) * (1-t) * (1-t)
            var frame = self
            for (r,i,delta) in changed {
                let first = previous.rings[r][i].remaining
                let value = first + Int((Double(delta) * eased).rounded())
                frame.rings[r][i].remaining = value
                frame.rings[r][i].hasRemainder = value > 0 || rings[r][i].hasRemainder
            }
            return frame
        }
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
        let palette = Palette.forAppearance(model.appearance, monochrome: model.monochrome,
                                            increaseContrast: model.accessibility.increaseContrast)
        for (r, ring) in model.rings.enumerated() {
            let x = Double(r) * (RingGeometry.canvas + RingGeometry.ringSpacing)
            let center = CGPoint(x: x + RingGeometry.canvas / 2, y: RingGeometry.canvas / 2)
            if model.style == .nested && ring.count > 1 {
                nested(ring, center: center, palette: palette, model: model, in: ctx)
            } else {
                drawRing(ring, center: center, geometry: geometry, palette: palette, model: model, in: ctx)
            }
        }
    }

    /// Each band gets a complete sweep. At 18 pt the center and gaps are reserved before sizing the strokes.
    static func nested(_ ring: [SegmentModel], center: CGPoint, palette: Palette, model: RingRenderModel, in ctx: CGContext) {
        let pitch = 7.8 / Double(ring.count)
        let width = pitch - 0.6
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        for (i, seg) in ring.enumerated() {
            let radius = 8.45 - pitch * (Double(i) + 0.5)
            let start = Double.pi / 2 - 0.22
            let sweep = 2 * Double.pi - 0.44
            func arc(_ share: Double, _ color: RGBA, _ line: Double) {
                ctx.beginPath()
                ctx.addArc(center: center, radius: radius, startAngle: start, endAngle: start - sweep * share, clockwise: true)
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(line)
                ctx.strokePath()
            }
            if seg.style == .unknown {
                ctx.setLineDash(phase: 0, lengths: [0.6, 1.5])
                arc(1, palette.unknown, 0.75)
                ctx.setLineDash(phase: 0, lengths: [])
                continue
            }
            let base = model.monochrome ? RGBA(0,0,0) : seg.color.rgba.allowanceColor(model.appearance)
            arc(1, base.withAlpha(model.accessibility.increaseContrast ? 0.52 : 0.3), width * 0.72)
            if seg.hasRemainder {
                arc(max(seg.remainingFraction, 0.012), base.withAlpha(seg.style == .stale ? 0.5 : base.a), width)
            }
            if seg.shade > 0 || seg.burnLevel > 0 {
                arc(0.014, Shade.indicator(burn: seg.burnLevel > 0, position: 1, opacity: 1,
                                           appearance: model.appearance, monochrome: model.monochrome), width)
            }
        }
    }

    /// One ring, back to front: the pace wedge inside, then per segment a hairline track for the used part and, for
    /// what's left, a keyline and the band in the brand's ink. Hue never has to carry used versus left on its own.
    static func drawRing(_ ring: [SegmentModel], center: CGPoint, geometry: RingGeometry, palette: Palette,
                         model: RingRenderModel, in ctx: CGContext) {
        let count = ring.count
        ctx.saveGState()
        ctx.setLineCap(.butt)
        for (i, seg) in ring.enumerated() {
            let whole = geometry.segment(i, of: count)
            var span = whole
            // Reserve the divider first so it cannot erase a neighbouring remainder.
            let inset = RingGeometry.dividerWidth / (2 * RingGeometry.strokeRadius) * 180 / .pi
            if i > 0 { span.start -= inset }
            if i < count - 1 { span.end += inset }
            if seg.style == .unknown {
                ctx.setLineDash(phase: 0, lengths: [1.4, 1.1])
                stroke(span, center: center, color: palette.unknown, width: 1.7, in: ctx)
                ctx.setLineDash(phase: 0, lengths: [])
                continue
            }
            if seg.shade > 0 || seg.burnLevel > 0 {
                drawWedge(seg, in: whole, center: center, geometry: geometry, model: model, in: ctx)
            }
            if !model.monochrome {
                // A soft halo under the hairline keeps it from merging into mid-tone bars.
                stroke(span, center: center, color: palette.keyline.withAlpha(palette.keyline.a * 0.5),
                       width: RingGeometry.trackWidth + 0.7, in: ctx)
            }
            stroke(span, center: center, color: palette.track, width: RingGeometry.trackWidth, in: ctx)
            guard seg.hasRemainder else { continue }
            let base = model.monochrome ? RGBA(0, 0, 0) : seg.color.rgba.allowanceColor(model.appearance)
            // Keep the configured colour's own alpha (#RRGGBBAA), dimmed further when the reading is stale.
            let fill = base.withAlpha(base.a * (seg.style == .stale ? staleFillAlpha : 1))
            let arcs = geometry.fill(in: span, remaining: max(seg.remainingFraction, 0.0001), anchor: model.fillAnchor)
            let mark = RingGeometry.remainderMark / RingGeometry.strokeRadius * 180 / .pi
            for var arc in arcs {
                // One narrow radial end mark, even when the fraction rounds to zero.
                if arc.length < mark {
                    if arc.start == span.start { arc.end = arc.start - mark } else { arc.start = arc.end + mark }
                }
                if !model.monochrome {
                    // The keyline: the band's arc widened each side and, along the arc, at its free end.
                    var key = arc
                    let pad = RingGeometry.keylineWidth / RingGeometry.strokeRadius * 180 / .pi
                    if key.start < span.start - 1e-9 { key.start += pad }
                    if key.end > span.end + 1e-9 { key.end -= pad }
                    stroke(key, center: center, color: palette.keyline.withAlpha(palette.keyline.a * seg.color.rgba.a),
                           width: RingGeometry.ringWidth + 2 * RingGeometry.keylineWidth, in: ctx)
                }
                stroke(arc, center: center, color: fill, width: RingGeometry.ringWidth, in: ctx)
            }
        }
        ctx.restoreGState()
    }

    /// Diagonal strokes inside the pace wedge, so over-pace is not carried by hue alone.
    static func drawPaceHatch(center: CGPoint, path: CGPath, shade: RGBA, position: Double, in ctx: CGContext) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let lines = 2 + Int((min(max(position, 0), 1) * 6).rounded())
        let ink = RGBA(shade.r, shade.g, shade.b, min(1, max(shade.a, 0.35) + 0.4))
        // Strong wedges need cutouts: another stroke of the same opaque colour disappears.
        if shade.a >= 0.5 { ctx.setBlendMode(.clear) }
        ctx.setStrokeColor(ink.cgColor)
        ctx.setLineWidth(0.7)
        let reach = RingGeometry.wedgeRadius
        ctx.beginPath()
        for i in 0..<lines {
            let t = (Double(i) + 0.5) / Double(lines)
            let y = center.y - reach + 2 * reach * t
            ctx.move(to: CGPoint(x: center.x - reach, y: y + reach * 0.6))
            ctx.addLine(to: CGPoint(x: center.x + reach, y: y - reach * 0.6))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// The pace wedge: an annular sector inside the segment. Over pace is a red that firms up to solid at far over;
    /// room to burn is lime. In monochrome, over is a solid wedge and burn an outlined one, so shape alone tells them
    /// apart.
    static func drawWedge(_ seg: SegmentModel, in whole: ArcSpan, center: CGPoint, geometry: RingGeometry,
                          model: RingRenderModel, in ctx: CGContext) {
        let innerRadius = model.monochrome ? RingGeometry.monochromeWedgeInnerRadius : RingGeometry.wedgeInnerRadius
        guard let (outer, inner) = geometry.wedge(in: whole, innerRadius: innerRadius) else { return }
        let burn = seg.burnLevel > 0
        var ink = Shade.indicator(burn: burn, position: burn ? seg.burnPosition ?? 0 : seg.shadePosition,
                                  opacity: burn ? seg.burnFade : seg.shadeOpacity,
                                  appearance: model.appearance, monochrome: model.monochrome,
                                  increaseContrast: model.accessibility.increaseContrast)
        if seg.style == .stale { ink.a *= staleShadeFactor }
        let path = CGMutablePath()
        path.addArc(center: center, radius: RingGeometry.wedgeRadius, startAngle: radians(outer.start),
                    endAngle: radians(outer.end), clockwise: true)
        path.addArc(center: center, radius: innerRadius, startAngle: radians(inner.end),
                    endAngle: radians(inner.start), clockwise: false)
        path.closeSubpath()
        ctx.saveGState()
        if burn && model.monochrome {
            // Outline only: clip to the wedge and stroke its edge at twice the width, so the line stays inside.
            ctx.addPath(path)
            ctx.clip()
            ctx.addPath(path)
            ctx.setStrokeColor(ink.withAlpha(max(ink.a, 0.9 * (seg.style == .stale ? staleShadeFactor : 1))).cgColor)
            ctx.setLineWidth(2 * RingGeometry.outlineWidth)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        } else {
            ctx.addPath(path)
            ctx.setFillColor(ink.cgColor)
            ctx.fillPath()
            if !burn && model.accessibility.differentiateWithoutColor {
                drawPaceHatch(center: center, path: path, shade: ink, position: seg.shadePosition, in: ctx)
            }
        }
        ctx.restoreGState()
    }

    static func stroke(_ arc: ArcSpan, center: CGPoint, color: RGBA, width: CGFloat, in ctx: CGContext) {
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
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
