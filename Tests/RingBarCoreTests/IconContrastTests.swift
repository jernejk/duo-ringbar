import Foundation
import CoreGraphics
import Testing
@testable import RingBarCore

/// The five bars the icon must read on (PLAN §6.1), with the appearance macOS gives each.
let iconBackgrounds: [(hex: String, appearance: Appearance)] = [
    ("#1C1C1E", .dark), ("#F2F2F7", .light), ("#6C83A4", .dark), ("#C8D2E0", .light), ("#2E3B52", .dark),
]
let iconBrands = ["#D97757", "#10A37F", "#8957E5", "#B4B4B8", "#4285F4"]

/// One ring drawn at 8× over an opaque bar, read back as sRGB pixels.
struct RenderedRing {
    static let scale = 8
    static let size = 18 * scale
    let pixels: [UInt8]

    init(_ segments: [SegmentModel], background: RGBA?, appearance: Appearance, monochrome: Bool = false,
         anchor: FillAnchor = .clockwise) throws {
        let model = RingRenderModel(rings: [segments], appearance: appearance, monochrome: monochrome,
                                    icon: IconSettings(fillAnchor: anchor))
        let n = Self.size
        let ctx = try #require(CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        if let background {
            ctx.setFillColor(background.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
        }
        ctx.scaleBy(x: CGFloat(Self.scale), y: CGFloat(Self.scale))
        RingRenderer.draw(model, in: ctx)
        // The bytes belong to the context, which could otherwise be gone before they are copied.
        pixels = try withExtendedLifetime(ctx) {
            Array(UnsafeBufferPointer(start: try #require(ctx.data).assumingMemoryBound(to: UInt8.self), count: n * n * 4))
        }
    }

    /// The pixel at a polar position in points: angle in degrees (0 = right, 90 = up), radius from the centre.
    func at(_ degrees: Double, _ radius: Double) -> RGBA {
        let c = Double(Self.size) / 2, s = Double(Self.scale)
        let x = Int((c + radius * s * cos(degrees * .pi / 180)).rounded(.down))
        let y = Int((c - radius * s * sin(degrees * .pi / 180)).rounded(.down))
        let i = (y * Self.size + x) * 4
        let a = Double(pixels[i + 3]) / 255
        func channel(_ v: UInt8) -> Double { a > 0 ? min(Double(v) / 255 / a, 1) : 0 }
        return RGBA(channel(pixels[i]), channel(pixels[i + 1]), channel(pixels[i + 2]), a)
    }
}

struct OKLCHTests {
    @Test func roundTripsEverySRGBCorner() {
        let samples = iconBrands.map { RGBA(hex: $0)! } + [RGBA(1, 0, 0), RGBA(0, 1, 0), RGBA(0, 0, 1), RGBA(1, 1, 0),
                                                         RGBA(0, 1, 1), RGBA(1, 0, 1), RGBA(0.2, 0.4, 0.6), RGBA(0.98, 0.02, 0.5)]
        for c in samples {
            let back = RGBA(oklch: c.oklch)
            #expect(abs(back.r - c.r) < 1e-6 && abs(back.g - c.g) < 1e-6 && abs(back.b - c.b) < 1e-6, "\(c)")
        }
    }

    @Test func matchesPublishedReferenceValues() {
        // Ottosson's reference: sRGB red is L 0.6280, C 0.2577, h 29.23°; white is L 1, C 0.
        let red = RGBA(1, 0, 0).oklch
        #expect(abs(red.l - 0.6280) < 5e-4 && abs(red.c - 0.2577) < 5e-4 && abs(red.h - 29.23) < 0.05)
        let white = RGBA(1, 1, 1).oklch
        #expect(abs(white.l - 1) < 1e-4 && white.c < 1e-4)
    }

    @Test func gamutMappingKeepsHueAndLightness() {
        let wanted = OKLCH(l: 0.75, c: 0.4, h: 260)
        let mapped = RGBA.gamutMapped(wanted).oklch
        #expect(abs(mapped.l - 0.75) < 1e-3 && OKLCH.hueDistance(mapped.h, 260) < 0.5 && mapped.c < 0.4)
        #expect(RGBA.inGamut(OKLCH(l: mapped.l, c: mapped.c - 1e-4, h: mapped.h)))
    }

    /// Sharma, Wu and Dalal (2005), table 1: pairs 1, 7, 17 and 25.
    @Test func deltaE2000MatchesSharmaTestData() {
        let pairs: [((Double, Double, Double), (Double, Double, Double), Double)] = [
            ((50, 2.6772, -79.7751), (50, 0, -82.7485), 2.0425),
            ((50, 0, 0), (50, -1, 2), 2.3669),
            ((50, 2.5, 0), (73, 25, -18), 27.1492),
            ((60.2574, -34.0099, 36.2677), (60.4626, -34.1751, 39.4387), 1.2644),
        ]
        for (x, y, expected) in pairs {
            #expect(abs(RGBA.deltaE2000(lab: x, y) - expected) < 1e-4)
            #expect(abs(RGBA.deltaE2000(lab: y, x) - expected) < 1e-4)
        }
    }
}

struct BrandInkTests {
    @Test(arguments: Appearance.allCases)
    func keepsHueAndChromaAndMovesLightnessIntoTheBand(appearance: Appearance) throws {
        let band = appearance == .dark ? BrandInk.darkBand : BrandInk.lightBand
        for hex in ["#D97757", "#10A37F", "#8957E5", "#4285F4"] {
            let brand = try #require(RGBA(hex: hex)).oklch
            let ink = try #require(RGBA(hex: hex)).allowanceColor(appearance).oklch
            #expect(OKLCH.hueDistance(ink.h, brand.h) < 1, "\(hex) \(appearance)")
            let inBand = ink.l >= band.lowerBound - 1e-3 && ink.l <= band.upperBound + 1e-3
            #expect(inBand, "\(hex) \(appearance)")
            // Chroma only drops where sRGB can't hold it at the new lightness.
            #expect(ink.c >= brand.c * 0.78, "\(hex) \(appearance)")
        }
    }

    @Test func greyBrandGoesNearWhiteOnDarkAndGraphiteOnLight() throws {
        let grok = try #require(RGBA(hex: "#B4B4B8"))
        #expect(grok.allowanceColor(.dark).oklch.l > 0.9)
        #expect(grok.allowanceColor(.light).oklch.l < 0.45)
    }

    @Test func brandsStayRecognisable() throws {
        // Claude stays terracotta (not peach or brown), Codex green, Copilot violet, Antigravity blue.
        let expected: [(String, ClosedRange<Double>)] = [("#D97757", 30...50), ("#10A37F", 155...180),
                                                         ("#8957E5", 285...305), ("#4285F4", 250...270)]
        for (hex, hues) in expected {
            for appearance in Appearance.allCases {
                let ink = try #require(RGBA(hex: hex)).allowanceColor(appearance)
                #expect(hues.contains(ink.oklch.h) && ink.oklch.c > 0.1, "\(hex) \(appearance)")
                #expect(RGBA.deltaE2000(ink, try #require(RGBA(hex: hex))) < 18, "\(hex) \(appearance) drifted from the brand")
            }
        }
    }
}

struct IconContrastTests {
    @Test(arguments: Appearance.allCases)
    func indicatorsAreFarFromEveryBrandAndEachOther(appearance: Appearance) throws {
        let over = IndicatorInk.over(appearance), burn = IndicatorInk.burn(appearance)
        for hex in iconBrands {
            let ink = try #require(RGBA(hex: hex)).allowanceColor(appearance)
            #expect(RGBA.deltaE2000(over, ink) >= 20, "over vs \(hex) \(appearance)")
            #expect(RGBA.deltaE2000(burn, ink) >= 20, "burn vs \(hex) \(appearance)")
        }
        #expect(RGBA.deltaE2000(over, burn) >= 40)
        // The over family is red only: no amber or orange to confuse with Claude.
        let h = over.oklch.h
        #expect(h < 25 || h > 350)
    }

    /// The band against the bar, the track and its keyline, read from rendered pixels on all five bars.
    @Test(arguments: iconBackgrounds.map(\.hex))
    func renderedFillReadsAgainstTheBarAndTheTrack(hex: String) throws {
        let background = try #require(RGBA(hex: hex))
        let appearance = try #require(iconBackgrounds.first { $0.hex == hex }).appearance
        for brand in iconBrands {
            let segment = SegmentModel(color: try #require(RGBA(hex: brand)), remaining: 0.5, shadePosition: 0, style: .known)
            let ring = try RenderedRing([segment], background: background, appearance: appearance)
            // Clockwise from 240°: the left half is band, the right half is the used hairline.
            let fill = ring.at(180, RingGeometry.strokeRadius), track = ring.at(0, RingGeometry.strokeRadius)
            let bar = ring.at(135, 8.95)
            let keyline = ring.at(180, RingGeometry.outerRadius + RingGeometry.keylineWidth / 2)
            #expect(RGBA.deltaE2000(fill, bar) >= 13, "\(hex) · \(brand) fill vs bar")
            #expect(RGBA.deltaE2000(fill, track) >= 13, "\(hex) · \(brand) fill vs track")
            // Where hue alone is weak (blue and violet on JK's slate), the keyline outlines the band.
            #expect(RGBA.contrast(fill, keyline) >= 3, "\(hex) · \(brand) fill vs keyline")
            if hex != "#6C83A4" {
                #expect(RGBA.contrast(fill, bar) >= 2.4, "\(hex) · \(brand) fill vs bar")
            }
        }
    }

    @Test func usedAndLeftDifferInShapeNotOnlyColour() throws {
        // Walk outward through the band and through the track and count covered pixels: the band is several times
        // thicker, so used vs left reads in a template image too.
        let segment = SegmentModel(color: RGBA(hex: "#10A37F")!, remaining: 0.5, shadePosition: 0, style: .known)
        let ring = try RenderedRing([segment], background: nil, appearance: .dark, monochrome: true)
        func thickness(_ degrees: Double) -> Int {
            stride(from: 4.0, through: 9.0, by: 1.0 / 16).filter { ring.at(degrees, $0).a > 0.2 }.count
        }
        #expect(thickness(180) >= 3 * thickness(0))
        #expect(thickness(0) > 0)
    }

    @Test(arguments: Appearance.allCases)
    func wedgeSitsInsideTheBandWithAClearGap(appearance: Appearance) throws {
        #expect((0.7...1.0).contains(RingGeometry.wedgeGap))
        let over = SegmentModel(color: RGBA(hex: "#8957E5")!, remaining: 0.3, shadePosition: 1, style: .known)
        let ring = try RenderedRing([over, over, over, over], background: nil, appearance: appearance)
        let mid = RingGeometry(gapDegrees: 60).segment(1, of: 4)
        let bisector = (mid.start + mid.end) / 2
        #expect(ring.at(bisector, (RingGeometry.wedgeRadius + RingGeometry.wedgeInnerRadius) / 2).a > 0.95)
        // Between the wedge and the band's keyline: nothing drawn.
        #expect(ring.at(bisector, RingGeometry.wedgeRadius + 0.3).a == 0)
        // And at each divider, the neighbouring wedges stay apart.
        let divider = RingGeometry(gapDegrees: 60).dividers(count: 4)[0]
        #expect(ring.at(divider, RingGeometry.wedgeRadius - 0.2).a == 0)
        #expect(ring.at(divider, RingGeometry.wedgeInnerRadius + 0.3).a == 0)
    }

    @Test(arguments: Appearance.allCases)
    func everyOverFarOverAndBurnStatusDrawsAVisibleWedge(appearance: Appearance) throws {
        let cases: [SegmentModel] = [
            SegmentModel(color: RGBA(hex: "#10A37F")!, remaining: 0.5, shadePosition: 0.0001, shadeOpacity: 0.0001, style: .known),
            SegmentModel(color: RGBA(hex: "#10A37F")!, remaining: 0.2, shadePosition: 1, style: .known),
            SegmentModel(color: RGBA(hex: "#10A37F")!, remaining: 0, shadePosition: 1, style: .known),
            SegmentModel(color: RGBA(hex: "#10A37F")!, remaining: 0.7, shadePosition: 0, style: .known,
                         burnPosition: 0, burnOpacity: 0.0001),
        ]
        for (i, segment) in cases.enumerated() {
            let ring = try RenderedRing([segment], background: nil, appearance: appearance)
            #expect(ring.at(90, 3).a >= 0.6, "case \(i) \(appearance)")
        }
        let calm = SegmentModel(color: RGBA(hex: "#10A37F")!, remaining: 0.5, shadePosition: 0, style: .known)
        #expect(try RenderedRing([calm], background: nil, appearance: appearance).at(90, 3).a == 0)
    }

    @Test func overRampsFromVisibleToSolid() {
        var previous = 0.0
        for i in 1...50 {
            let a = Shade.indicator(burn: false, position: Double(i) / 50, opacity: 1, appearance: .dark).a
            #expect(a >= previous - 1e-12 && a >= IndicatorInk.minimumOverAlpha)
            previous = a
        }
        #expect(previous == 1)
        let weakest = Shade.indicator(burn: true, position: 0, opacity: 0.01, appearance: .light).a
        let strongest = Shade.indicator(burn: true, position: 1, opacity: 1, appearance: .light).a
        #expect(weakest >= IndicatorInk.minimumBurnAlpha && strongest > weakest && strongest < 1)
    }

    @Test func monochromeOverIsSolidAndBurnIsOutlined() throws {
        let over = SegmentModel(color: RGBA(1, 1, 1), remaining: 0.5, shadePosition: 0.2, style: .known)
        let burn = SegmentModel(color: RGBA(1, 1, 1), remaining: 0.5, shadePosition: 0, style: .known,
                                burnPosition: 0.5, burnOpacity: 1)
        let middle = (RingGeometry.wedgeRadius + RingGeometry.monochromeWedgeInnerRadius) / 2
        let solid = try RenderedRing([over], background: nil, appearance: .light, monochrome: true)
        #expect(solid.at(90, middle).a > 0.85)
        let outlined = try RenderedRing([burn], background: nil, appearance: .light, monochrome: true)
        #expect(outlined.at(90, middle).a < 0.05)
        #expect(outlined.at(90, RingGeometry.wedgeRadius - 0.3).a > 0.8)
    }

    @Test(arguments: [false, true])
    func weakestIndicatorsAndRemainderHaveDistinctPixelsAt18Points(monochrome: Bool) throws {
        func pixels(left: Double, over: Double = 0, burn: Double? = nil) throws -> Data {
            let segment = SegmentModel(color: RGBA(0.3, 0.6, 0.9), remaining: left, shadePosition: over,
                                       shadeOpacity: 0.0001, style: .known, burnPosition: burn, burnOpacity: 0.0001)
            let empty = SegmentModel(color: RGBA(0.5, 0.5, 0.5), remaining: 0, shadePosition: 0, style: .known)
            let model = RingRenderModel(rings: [[empty, segment, empty, empty]], appearance: .dark,
                                        monochrome: monochrome, icon: IconSettings())
            let image = try #require(RingRenderer.render(model, scale: 1))
            return try #require(image.dataProvider?.data) as Data
        }
        let calm = try pixels(left: 0)
        let over = try pixels(left: 0, over: 0.0001)
        let burn = try pixels(left: 0, burn: 0)
        let remainder = try pixels(left: 0.0001)
        // Require a visible alpha change even in template mode, with no reliance on hue.
        func peakAlphaDifference(_ a: Data, _ b: Data) -> Int {
            stride(from: 3, to: a.count, by: 4).map { abs(Int(a[$0]) - Int(b[$0])) }.max() ?? 0
        }
        for pair in [(calm, over), (calm, burn), (calm, remainder)] {
            #expect(peakAlphaDifference(pair.0, pair.1) >= 70)
        }
        // Over vs burn: hue in colour; solid vs outlined in a template, which needs Retina pixels to show the hollow.
        func retina(over: Double = 0, burn: Double? = nil) throws -> Data {
            let segment = SegmentModel(color: RGBA(0.3, 0.6, 0.9), remaining: 0, shadePosition: over, shadeOpacity: 0.0001,
                                       style: .known, burnPosition: burn, burnOpacity: 0.0001)
            let model = RingRenderModel(rings: [[segment, segment, segment, segment]], appearance: .dark,
                                        monochrome: monochrome, icon: IconSettings())
            return try #require(RingRenderer.render(model, scale: monochrome ? 2 : 1)?.dataProvider?.data) as Data
        }
        let a = try retina(over: 0.0001), b = try retina(burn: 0)
        #expect((zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0) >= 70)
    }

    @Test func substepRemainderAndAttentionSurviveQuantization() {
        func segment(_ left: Double, over: Double = 0, burn: Double? = nil) -> SegmentModel {
            SegmentModel(color: RGBA(1, 1, 1), remaining: left, shadePosition: over, shadeOpacity: 0.0001,
                         style: .known, burnPosition: burn, burnOpacity: 0.0001)
        }
        #expect(segment(0.0001).remaining == 0 && segment(0.0001).hasRemainder)
        #expect(segment(0) != segment(0.0001))
        #expect(segment(0.5, over: 0.0001).shade > 0)
        #expect(segment(0.5, burn: 0).burnLevel > 0)
    }

    @Test func tinyRemainderLeavesAnEndMarkOnEveryBar() throws {
        for (hex, appearance) in iconBackgrounds {
            let background = try #require(RGBA(hex: hex))
            let tiny = SegmentModel(color: RGBA(hex: "#8957E5")!, remaining: 0.004, shadePosition: 0, style: .known)
            let none = SegmentModel(color: RGBA(hex: "#8957E5")!, remaining: 0, shadePosition: 0, style: .known)
            let a = try RenderedRing([tiny], background: background, appearance: appearance)
            let b = try RenderedRing([none], background: background, appearance: appearance)
            // Just inside the start of the sweep (240°), at the band's outer part, clear of the track hairline.
            let mark = a.at(239, RingGeometry.strokeRadius + 1.1), bare = b.at(239, RingGeometry.strokeRadius + 1.1)
            #expect(RGBA.deltaE2000(mark, bare) >= 15, "\(hex)")
        }
    }
}
