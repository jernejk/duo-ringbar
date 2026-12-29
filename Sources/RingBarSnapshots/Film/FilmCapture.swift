import AppKit
import SwiftUI
import RingBarCore
import RingBarDashboard
import RingBarUI

/// Real views drawn large enough for close-ups.
@MainActor
enum Capture {
    static let scale: CGFloat = 4

    static func page(_ model: DashboardModel, width: CGFloat = 1_160, appearance: Appearance = .dark) throws -> Sheet {
        try view(DashboardView(model: model, expanded: true).frame(width: width), appearance: appearance)
    }

    static func view(_ content: some View, appearance: Appearance = .dark) throws -> Sheet {
        let dressed = content
            .environment(\.timeZone, TimeZone(identifier: "Australia/Brisbane")!)
            .environment(\.locale, Locale(identifier: "en_AU"))
            .environment(\.colorScheme, appearance == .dark ? .dark : .light)
        // This draws the letters again at any size, but puts a yellow tile where AppKit draws a menu or a link.
        let renderer = ImageRenderer(content: dressed)
        renderer.scale = scale
        guard let sharp = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
        let holes = tiles(in: sharp)
        guard !holes.isEmpty else { return Sheet(sharp, scale: scale) }
        // Those parts come from the view as a window draws it.
        let live = try hosted(dressed, appearance: appearance)
        guard abs(live.width - sharp.width) <= 4, abs(live.height - sharp.height) <= 4,
              let c = CGContext(data: nil, width: sharp.width, height: sharp.height, bitsPerComponent: 8, bytesPerRow: 0, space: Canvas.space, bitmapInfo: Canvas.format) else {
            print("the two pictures differ: \(live.width)×\(live.height) and \(sharp.width)×\(sharp.height)")
            return Sheet(live, scale: scale)
        }
        let full = CGRect(x: 0, y: 0, width: sharp.width, height: sharp.height)
        c.draw(sharp, in: full)
        for hole in holes {
            c.saveGState()
            c.clip(to: CGRect(x: hole.minX, y: full.height - hole.maxY, width: hole.width, height: hole.height))
            c.draw(live, in: CGRect(x: 0, y: full.height - CGFloat(live.height), width: CGFloat(live.width), height: CGFloat(live.height)))
            c.restoreGState()
        }
        guard let whole = c.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return Sheet(whole, scale: scale)
    }

    /// The README's pictures of the dashboard, at one and a half times the size: `Overview-light.png` and so on.
    /// `only` names the pages to draw; without any, all of them.
    static func gallery(to folder: URL, only: Set<String> = []) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fixture = FixtureHistory()
        var config = FixtureHistory.config
        config.icon.style = .nested
        let model = DashboardModel(history: fixture, states: fixture.states, config: config, now: fixture.end, scope: .starred, price: FixtureHistory.price)
        model.news = fixture.posts
        model.signal = fixture.signal
        model.labUpdates = fixture.updates
        model.opensAtLogin = true
        await model.load()
        func save(_ name: String, _ appearance: Appearance) throws {
            let large = try page(model, appearance: appearance).levels[0], width = large.width * 3 / 8, height = large.height * 3 / 8
            guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: Canvas.space, bitmapInfo: Canvas.format) else { throw CocoaError(.fileWriteUnknown) }
            c.interpolationQuality = .high
            c.draw(large, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let image = c.makeImage() else { throw CocoaError(.fileWriteUnknown) }
            let file = "\(name)-\(appearance == .dark ? "dark" : "light").png"
            try RingRenderer.writePNG(image, to: folder.appendingPathComponent(file))
            print("\(file): \(width)×\(height)")
        }
        let shown: [(DashboardPage, Appearance)] = [(.overview, .light), (.overview, .dark), (.limits, .light), (.burn, .dark), (.pace, .dark),
                                                    (.tokens, .light), (.cost, .light), (.history, .light), (.resets, .dark), (.settings, .dark)]
        for (page, appearance) in shown where only.isEmpty || only.contains(page.rawValue) {
            model.page = page
            try save(page.rawValue, appearance)
        }
        guard only.isEmpty || only.contains("Detail") else { return }
        model.page = .burn
        model.selected = "copilot"
        try save("Detail", .light)
    }

    static func hosted(_ content: some View, appearance: Appearance) throws -> CGImage {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: content)
        host.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        defer { window.contentView = nil }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * scale)), pixelsHigh: Int(ceil(size.height * scale)),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw CocoaError(.fileWriteUnknown) }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let image = rep.cgImage else { throw CocoaError(.fileWriteUnknown) }
        return image
    }

    /// The yellow tiles with their red signs, as boxes in pixels from the top left.
    private static func tiles(in image: CGImage) -> [CGRect] {
        let w = image.width, h = image.height, cell = 8
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: Canvas.space, bitmapInfo: Canvas.format) else { return [] }
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        defer { withExtendedLifetime(c) {} }
        let p = c.data!.assumingMemoryBound(to: UInt8.self), columns = w / cell, rows = h / cell
        var flagged = [Bool](repeating: false, count: columns * rows)
        for y in 0..<rows {
            for x in 0..<columns {
                let i = ((y * cell + cell / 2) * w + x * cell + cell / 2) * 4
                let b = Int(p[i]), g = Int(p[i + 1]), r = Int(p[i + 2])
                flagged[y * columns + x] = r > 240 && (200...220).contains(g) && b < 30
            }
        }
        var found: [CGRect] = []
        for start in flagged.indices where flagged[start] {
            var stack = [start], box = CGRect.null
            flagged[start] = false
            while let i = stack.popLast() {
                let x = i % columns, y = i / columns
                box = box.union(CGRect(x: x * cell, y: y * cell, width: cell, height: cell))
                // Look a little further than the next cell, past the red sign's edge.
                for dy in -2...2 { for dx in -2...2 {
                    let nx = x + dx, ny = y + dy
                    if nx >= 0, ny >= 0, nx < columns, ny < rows, flagged[ny * columns + nx] { flagged[ny * columns + nx] = false; stack.append(ny * columns + nx) }
                } }
            }
            if box.width >= 24, box.height >= 24 { found.append(box.insetBy(dx: -10, dy: -10)) }
        }
        return found
    }
}
