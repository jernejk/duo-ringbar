import Foundation

public struct ArcSpan: Sendable, Equatable {
    public var start: Double
    public var end: Double

    public var length: Double { start - end }
}

public struct RingGeometry: Sendable, Equatable {
    public static let canvas = 18.0
    public static let outerRadius = 8.0
    public static let ringWidth = 3.2
    public static let strokeRadius = outerRadius - ringWidth / 2
    /// The pace wedge is an annular sector inside the band: from `wedgeInnerRadius` to `wedgeRadius`, which leaves a
    /// clear `wedgeGap` before the band's inner edge, and `wedgeSideGap` of constant width at each divider.
    public static let wedgeRadius = 3.9
    public static let wedgeInnerRadius = 2.0
    /// Template images have no hue, so their wedges run deeper to leave room for burn's outline.
    public static let monochromeWedgeInnerRadius = 1.2
    public static let outlineWidth = 0.55
    public static let wedgeSideGap = 0.9
    public static var wedgeGap: Double { outerRadius - ringWidth - wedgeRadius }
    /// The used part is a hairline; what's left is the full band.
    public static let trackWidth = 0.85
    /// A thin keyline each side of the band, so a fill reads on mid-tone bars.
    public static let keylineWidth = 0.35
    /// The shortest arc a positive remainder draws, so 0.4 % left still shows as an end mark.
    public static let remainderMark = 1.0
    public static let ringSpacing = 3.0
    public static let dividerWidth = 1.0

    public var gapDegrees: Double

    public init(gapDegrees: Double = 60) { self.gapDegrees = gapDegrees }

    public var startAngle: Double { 270 - gapDegrees / 2 }
    public var sweep: Double { 360 - gapDegrees }

    public func span(count: Int) -> Double { sweep / Double(max(count, 1)) }

    public func segment(_ index: Int, of count: Int) -> ArcSpan {
        let s = span(count: count)
        return ArcSpan(start: startAngle - Double(index) * s, end: startAngle - Double(index + 1) * s)
    }

    public func dividers(count: Int) -> [Double] {
        guard count > 1 else { return [] }
        return (1..<count).map { startAngle - Double($0) * span(count: count) }
    }

    public func fill(_ index: Int, of count: Int, remaining: Double, anchor: FillAnchor) -> [ArcSpan] {
        let seg = segment(index, of: count)
        return fill(in: seg, remaining: remaining, anchor: anchor)
    }

    func fill(in seg: ArcSpan, remaining: Double, anchor: FillAnchor) -> [ArcSpan] {
        let length = seg.length * min(max(remaining, 0), 1)
        guard length > 0 else { return [] }
        switch anchor {
        case .clockwise:
            return [ArcSpan(start: seg.start, end: seg.start - length)]
        case .outer:
            if seg.end < 90 && 90 < seg.start {
                return [ArcSpan(start: seg.start, end: seg.start - length / 2),
                        ArcSpan(start: seg.end + length / 2, end: seg.end)]
            }
            if sin(seg.start * .pi / 180) > sin(seg.end * .pi / 180) {
                return [ArcSpan(start: seg.end + length, end: seg.end)]
            }
            return [ArcSpan(start: seg.start, end: seg.start - length)]
        }
    }

    /// The wedge's outline for one segment: outer and inner arcs, each trimmed so the gap to its neighbours has
    /// constant width `wedgeSideGap` (not a constant angle, which would close up at the centre).
    public func wedge(in seg: ArcSpan, innerRadius: Double = wedgeInnerRadius) -> (outer: ArcSpan, inner: ArcSpan)? {
        let half = Self.wedgeSideGap / 2
        let outerTrim = asin(half / Self.wedgeRadius) * 180 / .pi
        let innerTrim = asin(min(half / innerRadius, 1)) * 180 / .pi
        let outer = ArcSpan(start: seg.start - outerTrim, end: seg.end + outerTrim)
        let inner = ArcSpan(start: seg.start - innerTrim, end: seg.end + innerTrim)
        guard outer.length > 4 else { return nil }
        // When the inner arc would vanish, the wedge closes to a point on the bisector.
        if inner.length <= 0 { let mid = (seg.start + seg.end) / 2; return (outer, ArcSpan(start: mid, end: mid)) }
        return (outer, inner)
    }

    public static func width(rings: Int) -> Double {
        Double(max(rings, 1)) * canvas + Double(max(rings - 1, 0)) * ringSpacing
    }
}
