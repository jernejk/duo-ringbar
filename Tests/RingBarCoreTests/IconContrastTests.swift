import Foundation
import CoreGraphics
import Testing
@testable import RingBarCore

struct IconContrastTests {
    @Test(arguments: ["#1C1C1E", "#F2F2F7", "#6C83A4", "#C8D2E0", "#2E3B52"])
    func renderedBrandAgainstTrackAndWallpaper(hex: String) throws {
        let background = try #require(RGBA(hex: hex))
        let appearance: Appearance = ["#F2F2F7", "#C8D2E0"].contains(hex) ? .light : .dark
        for brand in ["#D97757", "#10A37F", "#8957E5", "#B4B4B8", "#4285F4"] {
            let segment = SegmentModel(color: try #require(RGBA(hex: brand)), remaining: 0.5, shadePosition: 0, style: .known)
            let model = RingRenderModel(rings: [[segment]], appearance: appearance, monochrome: false,
                                        icon: IconSettings(fillAnchor: .clockwise))
            let ctx = try #require(CGContext(data: nil, width: 36, height: 36, bitsPerComponent: 8, bytesPerRow: 144,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(background.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 36, height: 36))
            ctx.scaleBy(x: 2, y: 2)
            RingRenderer.draw(model, in: ctx)
            let pixels = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
            func luminance(_ x: Int) -> Double {
                let p = pixels.advanced(by: (18 * 36 + x) * 4)
                func linear(_ b: UInt8) -> Double {
                    let v = Double(b) / 255
                    return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * linear(p[0]) + 0.7152 * linear(p[1]) + 0.0722 * linear(p[2])
            }
            let fill = luminance(5)
            for (other, minimum) in [(luminance(0), 2.4), (luminance(30), 1.7)] {
                #expect((max(fill, other) + 0.05) / (min(fill, other) + 0.05) >= minimum, "\(hex) · \(brand)")
            }
        }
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
        for pair in [(calm, over), (calm, burn), (over, burn), (calm, remainder)] {
            #expect(peakAlphaDifference(pair.0, pair.1) >= 70)
        }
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
}
