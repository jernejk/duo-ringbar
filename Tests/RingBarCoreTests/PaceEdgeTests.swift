import CoreGraphics
import Foundation
import Testing
@testable import RingBarCore

/// Pace and shading at the edges: overage, zero use, zero grace, custom thresholds, the end of a window.
struct PaceEdgeTests {
    let observed = T.date(2026, 11, 4, 12)

    func evaluate(_ used: Double, _ elapsed: Double, _ settings: PaceSettings = PaceSettings()) -> PaceResult {
        let snap = T.snapshot(used: used, elapsed: elapsed, at: observed)
        return Pace.evaluate(used: used, window: snap.window!, observedAt: observed, settings: settings)
    }

    @Test func overageBeyondTheAllowanceIsUsedUpWithAnEmptyRing() throws {
        let r = evaluate(1.2, 0.6)
        #expect(r.status == .farOver && r.projection == .usedUp)
        #expect(r.shadePosition == 1 && r.shadeOpacity == 1)
        let state = StateBuilder.build(T.sub(), snapshot: T.snapshot(used: 1.2, elapsed: 0.6, at: observed),
                                       config: T.config([T.sub()]), now: observed)
        #expect(state.remaining == 0 && state.used == 1.2)
        let segment = SegmentModel(state: state)
        #expect(segment.remaining == 0 && segment.shade == SegmentModel.shadeSteps && segment.opacity == SegmentModel.opacitySteps)
        let row = RowPresenter.present(state, now: observed, formatter: DisplayFormatter(timeZone: T.brisbane))
        #expect(row.trailing == "120% used" && row.remaining == 0)
        #expect(row.lines[1].text == "Far over (+60 pts ahead)" && row.lines[1].tone == .critical)
        #expect(row.lines[2].text == "Used up as of the reading" && row.lines[2].tone == .critical)
    }

    @Test func zeroUsageHasNoShadeOrProjectionAndBecomesRoomToBurnPastTheGrace() {
        for elapsed in [0.0, 0.01, 0.5, 0.99] {
            let r = evaluate(0, elapsed)
            #expect(r.shadeOpacity == 0 && r.shadePosition == 0 && r.projection == .none)
            // At the exact reset, zero usage matches the pace line.
            let expected: PaceStatus = elapsed == 0 ? .onPace : (elapsed < 0.1 ? .under : .burn)
            #expect(r.status == expected, "elapsed \(elapsed)")
        }
    }

    @Test func zeroGraceShadesAnyRealLeadAtFullOpacity() {
        let s = PaceSettings(graceFraction: 0)
        let r = evaluate(0.51, 0.50, s)
        #expect(r.status == .over && r.shadeOpacity == 1 && r.shadePosition > 0 && r.shadePosition < 0.2)
        #expect(evaluate(0.50, 0.50, s).shadeOpacity == 0)
        if case .runsOut = r.projection {} else { Issue.record("an over-pace reading with no grace still projects") }
    }

    @Test func onPaceFromEqualToYellowAtIsValid() throws {
        let home = try TempHome()
        var config = T.config([T.sub()])
        config.pace = PaceSettings(onPaceFrom: 1.0, yellowAt: 1.0)
        #expect(ConfigValidator.validate(config, home: home.url).filter(\.isError).isEmpty)
        #expect(evaluate(0.49, 0.50, config.pace).status == .under)
        #expect(evaluate(0.51, 0.50, config.pace).status == .onPace)
        #expect(evaluate(0.60, 0.50, config.pace).status == .over)
    }

    @Test func customThresholdsKeepTheShadeContinuousAndMonotonic() {
        let s = PaceSettings(yellowAt: 1.1, orangeAt: 1.5, redAt: 2.0)
        #expect(Pace.shadePosition(ratio: 1.1, settings: s) == 0)
        #expect(abs(Pace.shadePosition(ratio: 1.5, settings: s) - 0.5) < 1e-12)
        #expect(Pace.shadePosition(ratio: 2.0, settings: s) == 1)
        var previous = -1.0
        for i in 0...400 {
            let p = Pace.shadePosition(ratio: 0.9 + Double(i) / 250, settings: s)
            #expect(p >= previous && (0...1).contains(p))
            previous = p
        }
    }

    @Test func theTintNeverFadesAsUsageRisesWithinOneReading() {
        for elapsed in [0.05, 0.25, 0.5, 0.75, 0.95] {
            var previous = -1.0
            for i in 0...200 {
                let used = elapsed + Double(i) / 400
                let r = evaluate(used, elapsed)
                let palette = Palette.forAppearance(.dark, monochrome: false)
                let alpha = Shade.color(position: r.shadePosition, opacity: r.shadeOpacity, palette: palette).a
                #expect(alpha >= previous - 1e-12, "elapsed \(elapsed) used \(used)")
                previous = alpha
            }
        }
    }

    @Test func aReadingAtTheVeryEndOfTheWindowDoesNotProject() {
        let late = evaluate(0.95, 1.0)
        #expect(late.status == .onPace && late.projection == .none)
        let out = evaluate(1.0, 1.0)
        #expect(out.status == .farOver && out.projection == .usedUp)
    }

    @Test func aStaleReadingIsJudgedAtItsReadingTimeNotNow() {
        let snapshot = T.snapshot(used: 0.40, elapsed: 0.30, at: observed)
        let config = T.config([T.sub()])
        let fresh = StateBuilder.build(T.sub(), snapshot: snapshot, config: config, now: observed)
        let later = StateBuilder.build(T.sub(), snapshot: snapshot, config: config, now: observed.addingTimeInterval(6 * 3_600))
        #expect(later.freshness == .stale)
        #expect(later.pace == fresh.pace && later.pace?.status == .farOver)
        let row = RowPresenter.present(later, now: observed.addingTimeInterval(6 * 3_600), formatter: DisplayFormatter(timeZone: T.brisbane))
        #expect(row.lines[0].text.hasSuffix("of week elapsed at reading"))
        #expect(row.lines[2].text.hasPrefix("Runs out ~") && row.lines[2].text.hasSuffix("before reset (at the reading's rate)"))
    }
}

/// The wedge as drawn: clear when on pace, the palette's shade when over, dimmed when stale, absent when unknown.
struct ShadeRenderTests {
    struct Pixel { var r, g, b, a: Double }

    /// One-segment ring at 8×; (72, 48) is 3 pt above the centre, inside the wedge and away from the ring.
    func wedgePixel(_ segment: SegmentModel, appearance: Appearance = .dark, monochrome: Bool = false) throws -> Pixel {
        let model = RingRenderModel(rings: [[segment]], appearance: appearance, monochrome: monochrome, icon: IconSettings())
        let image = try #require(RingRenderer.render(model, scale: 8))
        let ctx = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                         bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        defer { withExtendedLifetime(ctx) {} }
        let data = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        let p = data.advanced(by: 48 * image.width * 4 + 72 * 4)
        let a = Double(p[3]) / 255
        func channel(_ v: UInt8) -> Double { a > 0 ? min(Double(v) / 255 / a, 1) : 0 }
        return Pixel(r: channel(p[0]), g: channel(p[1]), b: channel(p[2]), a: a)
    }

    func segment(position: Double, opacity: Double = 1, style: SegmentStyle = .known) -> SegmentModel {
        SegmentModel(color: RGBA(hex: "#10A37F")!, remaining: 0.4, shadePosition: position, shadeOpacity: opacity, style: style)
    }

    @Test func onPaceLeavesTheWedgeClear() throws {
        #expect(try wedgePixel(segment(position: 0)).a == 0)
        #expect(try wedgePixel(segment(position: 0.8, opacity: 0)).a == 0)
    }

    @Test func overPaceFillsTheWedgeWithThePaletteShade() throws {
        for appearance in Appearance.allCases {
            let palette = Palette.forAppearance(appearance, monochrome: false)
            let expected = Shade.color(position: 1, palette: palette)
            let pixel = try wedgePixel(segment(position: 1), appearance: appearance)
            #expect(abs(pixel.a - expected.a) < 0.01, "\(appearance)")
            #expect(abs(pixel.r - expected.r) < 0.02 && abs(pixel.g - expected.g) < 0.02 && abs(pixel.b - expected.b) < 0.02)
        }
    }

    @Test func staleShadeIsDimmedAndUnknownHasNone() throws {
        let fresh = try wedgePixel(segment(position: 1))
        let stale = try wedgePixel(segment(position: 1, style: .stale))
        #expect(abs(stale.a - fresh.a * RingRenderer.staleShadeFactor) < 0.01)
        let unknown = SegmentModel(color: RGBA(hex: "#10A37F")!, remaining: nil, shadePosition: 1, style: .known)
        #expect(try wedgePixel(unknown).a == 0)
    }

    @Test func monochromeShadeIsBlackSoTheTemplateTintsIt() throws {
        let pixel = try wedgePixel(segment(position: 1), monochrome: true)
        #expect(pixel.a > 0.8 && pixel.r < 0.01 && pixel.g < 0.01 && pixel.b < 0.01)
    }
}
