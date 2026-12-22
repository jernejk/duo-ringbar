import CoreGraphics
import Foundation
import Testing
@testable import RingBarCore

struct GeometryTests {
    let g = RingGeometry(gapDegrees: 60)

    @Test func strokeCentreRadius() {
        #expect(RingGeometry.strokeRadius == 6.4)
        #expect(RingGeometry.ringWidth >= 3 * RingGeometry.trackWidth)
        #expect(RingGeometry.wedgeRadius < RingGeometry.outerRadius - RingGeometry.ringWidth)
    }

    @Test(arguments: 1...4)
    func segmentsTileTheSweep(count: Int) {
        var cursor = g.startAngle
        for i in 0..<count {
            let seg = g.segment(i, of: count)
            #expect(abs(seg.start - cursor) < 1e-9)
            #expect(abs(seg.length - 300 / Double(count)) < 1e-9)
            cursor = seg.end
        }
        #expect(abs(cursor - (g.startAngle - 300)) < 1e-9)
        #expect(g.dividers(count: count).count == count - 1)
    }

    @Test func twoSegmentsAreLeftAndRightHalves() {
        let left = g.segment(0, of: 2), right = g.segment(1, of: 2)
        #expect(left.start == 240 && left.end == 90)
        #expect(right.start == 90 && right.end == -60)
        #expect(g.dividers(count: 2) == [90])
    }

    @Test func outerAnchorDrainsFromTheTop() {
        #expect(g.fill(0, of: 2, remaining: 0.5, anchor: .outer) == [ArcSpan(start: 240, end: 165)])
        #expect(g.fill(1, of: 2, remaining: 0.5, anchor: .outer) == [ArcSpan(start: 15, end: -60)])
        #expect(g.fill(0, of: 1, remaining: 0.5, anchor: .outer) == [ArcSpan(start: 240, end: 165), ArcSpan(start: 15, end: -60)])
        #expect(g.fill(1, of: 3, remaining: 0.4, anchor: .outer) == [ArcSpan(start: 140, end: 120), ArcSpan(start: 60, end: 40)])
        #expect(g.fill(2, of: 4, remaining: 1, anchor: .outer) == [ArcSpan(start: 90, end: 15)])
    }

    @Test func clockwiseAnchor() {
        #expect(g.fill(1, of: 2, remaining: 0.5, anchor: .clockwise) == [ArcSpan(start: 90, end: 15)])
    }

    @Test func emptyAndClampedFills() {
        #expect(g.fill(0, of: 4, remaining: 0, anchor: .outer).isEmpty)
        #expect(g.fill(0, of: 4, remaining: 1.7, anchor: .clockwise) == [g.segment(0, of: 4)])
    }

    @Test func expectedRemainingTickRunsOppositeToElapsed() throws {
        let observed = T.date(2026, 11, 4, 12)
        for elapsed in [0.2, 0.8] {
            let snap = T.snapshot(used: 0.3, elapsed: elapsed, at: observed)
            let state = StateBuilder.build(T.sub(), snapshot: snap, config: T.config([T.sub()]), now: observed)
            let tick = try #require(state.expectedRemaining)
            #expect(abs(tick - (1 - elapsed)) < 1e-9)
        }
    }
}

struct RenderTests {
    func model(_ segments: [SegmentModel], appearance: Appearance = .dark, monochrome: Bool = false) -> RingRenderModel {
        RingRenderModel(rings: [segments], appearance: appearance, monochrome: monochrome, icon: IconSettings())
    }

    @Test(arguments: [1.0, 2.0, 3.0, 8.0])
    func pixelSizes(scale: Double) throws {
        let m = model([SegmentModel(color: RGBA(1, 0, 0), remaining: 0.5, shadePosition: 0.4, style: .known)])
        let image = try #require(RingRenderer.render(m, scale: scale))
        #expect(image.width == Int(18 * scale) && image.height == Int(18 * scale))
    }

    @Test func combinedRingsWidth() {
        let seg = SegmentModel(color: RGBA(1, 0, 0), remaining: 0.5, shadePosition: 0, style: .known)
        let m = RingRenderModel(rings: [[seg], [seg, seg]], appearance: .light, monochrome: false, icon: IconSettings())
        #expect(m.pointSize == CGSize(width: 39, height: 18))
    }

    @Test func quantisationMakesTinyChangesShareAKey() {
        let a = SegmentModel(color: RGBA(1, 0, 0), remaining: 0.5001, shadePosition: 0.3001, style: .known)
        let b = SegmentModel(color: RGBA(1, 0, 0), remaining: 0.5002, shadePosition: 0.3002, style: .known)
        #expect(a == b)
        let c = SegmentModel(color: RGBA(1, 0, 0), remaining: 0.51, shadePosition: 0.3, style: .known)
        #expect(a != c)
    }

    @Test func unknownSegmentsCarryNoFillOrShade() {
        let u = SegmentModel(color: RGBA(1, 0, 0), remaining: nil, shadePosition: 0.9, style: .known)
        #expect(u.style == .unknown && u.shade == 0 && u.remaining == 0)
    }

    @Test func dividerIsCleared() throws {
        let segs = (0..<2).map { _ in SegmentModel(color: RGBA(1, 1, 1), remaining: 1, shadePosition: 1, style: .known) }
        let image = try #require(RingRenderer.render(model(segs), scale: 8))
        let alphaAtTop = try alpha(image, x: 72, y: 72 - 8 * 6.75)
        let alphaBesideDivider = try alpha(image, x: 72 + 8 * 2.5, y: 72 - 8 * 6.5)
        #expect(alphaAtTop < 0.05)
        #expect(alphaBesideDivider > 0.9)
    }

    @Test(arguments: Appearance.allCases, [false, true])
    func hatchStaysVisibleOnTheStrongestWedge(_ appearance: Appearance, monochrome: Bool) throws {
        let segment = SegmentModel(color: RGBA(0.2, 0.6, 0.4), remaining: 0.1,
                                   shadePosition: 1, shadeOpacity: 1, style: .known)
        var m = model([segment], appearance: appearance, monochrome: monochrome)
        func pixels(_ model: RingRenderModel) throws -> Data {
            let image = try #require(RingRenderer.render(model, scale: 3))
            return try #require(image.dataProvider?.data) as Data
        }
        let standard = try pixels(m)
        m.accessibility.increaseContrast = true
        let solid = try pixels(m)
        #expect(standard != solid)
        m.accessibility.differentiateWithoutColor = true
        let hatched = try pixels(m)
        #expect(zip(solid, hatched).contains { before, after in Int(before) - Int(after) > 100 })
    }

    @Test func renderingIsCheap() throws {
        let segs = (0..<4).map { SegmentModel(color: RGBA(0.2, 0.6, 0.4), remaining: Double($0) / 4, shadePosition: 0.7, style: .known) }
        let m = model(segs)
        // The work itself, not the wait for a core while something else is building.
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        for _ in 0..<300 { _ = RingRenderer.render(m, scale: 2) }
        let worked = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
        #expect(worked < 1)
    }

    func alpha(_ image: CGImage, x: Double, y: Double) throws -> Double {
        let ctx = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                         bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        defer { withExtendedLifetime(ctx) {} }
        let data = try #require(ctx.data)
        let row = Int(y.rounded()), col = Int(x.rounded())
        let pixel = data.advanced(by: row * image.width * 4 + col * 4).assumingMemoryBound(to: UInt8.self)
        return Double(pixel[3]) / 255
    }
}
