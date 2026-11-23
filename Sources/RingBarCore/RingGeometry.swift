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
    public static let wedgeRadius = 4.5
    public static let trackWidth = 0.85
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

    public static func width(rings: Int) -> Double {
        Double(max(rings, 1)) * canvas + Double(max(rings - 1, 0)) * ringSpacing
    }
}
