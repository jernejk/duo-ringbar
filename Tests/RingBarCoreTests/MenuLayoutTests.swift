import AppKit
import Testing
@testable import RingBarCore
@testable import RingBarUI

@MainActor
struct MenuLayoutTests {
    @Test func refreshReplacesTextAndHeightTogether() {
        var p = RowPresenterTests().row(used: 0.70, elapsed: 0.5)
        let row = SubscriptionRowView(presentation: p)
        let initial = row.frame.height
        p.lines.append(.init(text: "Reset expires in 2h\nTwo resets left", tone: .critical, isDeadline: true))
        row.presentation = p
        #expect(row.frame.height > initial)
        #expect(row.frame.height == SubscriptionRowView.height(for: p))
        #expect(row.accessibilityLabel() == p.accessibilityLabel)
        p.lines = [.init(text: "Under pace", tone: .secondary, trailing: "1h 30m", mark: .calm)]
        p.remaining = nil
        row.presentation = p
        #expect(row.frame.height < initial)
        #expect(row.frame.height == SubscriptionRowView(presentation: p).frame.height)
        #expect(row.accessibilityLabel()?.contains("1h 30m") == true)
    }

    @Test func measuredLinesReserveTheDrawnCountdownAndDeadlineInsets() throws {
        var p = RowPresenterTests().row(used: 0.1, elapsed: 0.5)
        p.lines = [.init(text: String(repeating: "Long label ", count: 8), tone: .opportunity, trailing: "5d 14h", mark: .burn),
                   .init(text: "Expiry\n1 reset available", tone: .critical, isDeadline: true)]
        let layout = SubscriptionRowView.measure(p)
        let countdown = try #require(layout.lines.first?.time)
        #expect(countdown.string == "5d 14h")
        #expect(layout.lines[0].width == SubscriptionRowView.textWidth - ceil(countdown.size().width) - 10)
        #expect(layout.lines[1].width == SubscriptionRowView.textWidth - 34)
        #expect(layout.lines[1].time == nil)
        #expect(layout.lines[0].height > 14)
    }

    @Test func cachedRowTracksAppearanceAndReadingChanges() throws {
        let over = RowPresenterTests().row(used: 0.7, elapsed: 0.5)
        let burn = RowPresenterTests().row(used: 0.1, elapsed: 0.8)
        let row = SubscriptionRowView(presentation: over)
        let light = try pixels(row, .aqua)
        let dark = try pixels(row, .darkAqua)
        #expect(light != dark)
        #expect(dark == (try pixels(SubscriptionRowView(presentation: over), .darkAqua)))
        #expect(light == (try pixels(row, .aqua)))
        row.presentation = burn
        #expect(try pixels(row, .darkAqua) == pixels(SubscriptionRowView(presentation: burn), .darkAqua))
    }

    private func pixels(_ row: SubscriptionRowView, _ name: NSAppearance.Name) throws -> Data {
        let appearance = try #require(NSAppearance(named: name))
        row.appearance = appearance
        let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(row.bounds.width),
            pixelsHigh: Int(row.bounds.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: image))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let cg = context.cgContext
        cg.translateBy(x: 0, y: row.bounds.height)
        cg.scaleBy(x: 1, y: -1)
        cg.clear(row.bounds)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        appearance.performAsCurrentDrawingAppearance { row.draw(row.bounds) }
        let bytes = try #require(image.cgImage?.dataProvider?.data)
        return bytes as Data
    }
}
