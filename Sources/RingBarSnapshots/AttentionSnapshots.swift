import AppKit
import SwiftUI
import RingBarCore
import RingBarUI
import RingBarDashboard

private let swatches = [("Graphite", "#1C1C1E"), ("Porcelain", "#F2F2F7"), ("Slate", "#6C83A4"), ("Mist", "#C8D2E0"), ("Midnight", "#2E3B52")]
private func background(_ hex: String) -> NSColor {
    let c = RGBA(hex: hex)!
    return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
}

@MainActor
func renderAttentionSnapshots() async throws {
    let fixture = FixtureHistory()
    let config = FixtureHistory.config
    let states = fixture.states
    let ring = config.rings[0]
    let chosen = Attention.iconSelection(for: ring, states: states, config: config, now: fixture.end)
    let formatter = DisplayFormatter(timeZone: TimeZone(identifier: "Australia/Brisbane")!)
    let glance = Attention.menuOrder(states).map { state in
        RowPresenter.glance(state, config: config, now: fixture.end, formatter: formatter, inIcon: chosen.contains { $0.id == state.id })
    }
    let detailed = Attention.menuOrder(states).map { state in
        RowPresenter.present(state, now: fixture.end, formatter: formatter, inIcon: chosen.contains { $0.id == state.id })
    }
    let followed = QuotaInsight.expand(states, config: config, now: fixture.end).filter { config.follows($0) }
    let header = GlanceHeaderView.Content(profile: .starred, summary: PaceSummary(followed.map(PaceOutlook.init)))
    let labels = ["Calm", "Over", "Far over", "Used up", "Burn", "3% left", "Stale", "Unknown", "JK’s four"]
    func renderModel(_ column: Int, _ a: Appearance) -> RingRenderModel {
        if column == 8 { return RingRenderModel(states: [chosen], appearance: a, monochrome: false, icon: config.icon) }
        let segments = Array(states.prefix(4)).enumerated().map { i, s in
            let target = i == 2
            let left = target ? [0.55, 0.4, 0.22, 0, 0.76, 0.03, 0.55, 0.0][column] : [0.74, 0.42, 0.55, 0.65][i]
            return SegmentModel(color: s.color, remaining: target && column == 7 ? nil : left,
                                shadePosition: target ? [0, 0.35, 1, 1, 0, 0, 0, 0][column] : 0,
                                style: target && column == 6 ? .stale : .known,
                                burnPosition: target && column == 4 ? 1 : nil, burnOpacity: 1)
        }
        return model([segments], a)
    }

    let ink = NSColor(white: 0.12, alpha: 1), secondary = NSColor(white: 0.33, alpha: 1)
    try write(canvas(width: 1180, height: 1205, scale: 1) { bounds in
        NSColor.white.setFill()
        bounds.fill()
        label("Menu bar icon", at: .init(x: 20, y: 13), size: 23, color: ink, weight: .semibold)
        label("Band = what’s left, hairline = used  ·  inner red wedge: over pace  ·  inner lime wedge: room to burn  ·  each pair at 18 pt and 4×", at: .init(x: 20, y: 45), size: 13, color: secondary)
        for (ai, a) in [Appearance.dark, .light].enumerated() {
            let top = CGFloat(86 + ai * 459)
            label(a.rawValue.capitalized + " palette", at: .init(x: 18, y: top), size: 14, color: ink, weight: .semibold)
            for (i, heading) in labels.enumerated() {
                label(heading, at: .init(x: CGFloat(125 + i * 116), y: top + 1), size: 13, color: ink, weight: .medium)
            }
            for (j, swatch) in swatches.enumerated() {
                let y = top + CGFloat(25 + 82 * j)
                background(swatch.1).setFill()
                NSRect(x: 12, y: y, width: 1156, height: 81).fill()
                let fg: NSColor = [1,3].contains(j) ? .black : .white
                label(swatch.0, at: .init(x: 22,y: y + 25), size: 14,color: fg,weight: .semibold)
                label(swatch.1, at: .init(x: 22,y: y + 44), size: 11,color: fg)
                for i in labels.indices {
                    let x = CGFloat(120 + i * 116)
                    let m = renderModel(i, a)
                    drawIcon(m, at: .init(x: x, y: y + 31), pointScale: 1, renderScale: 1)
                    drawIcon(m, at: .init(x: x + 22, y: y + 4), pointScale: 4, renderScale: 4)
                }
            }
        }
        // Monochrome (template) icons: shape alone carries the state, a solid wedge over and an outlined one burn.
        let top = CGFloat(86 + 2 * 459)
        label("Template", at: .init(x: 18, y: top), size: 14, color: ink, weight: .semibold)
        for (i, heading) in labels.enumerated() {
            label(heading, at: .init(x: CGFloat(125 + i * 116), y: top + 1), size: 13, color: ink, weight: .medium)
        }
        for (j, a) in [Appearance.dark, .light].enumerated() {
            let swatch = swatches[j == 0 ? 0 : 1]
            let y = top + CGFloat(25 + 82 * j)
            background(swatch.1).setFill()
            NSRect(x: 12, y: y, width: 1156, height: 81).fill()
            let fg: NSColor = j == 1 ? .black : .white
            label(swatch.0, at: .init(x: 22, y: y + 25), size: 14, color: fg, weight: .semibold)
            label(swatch.1, at: .init(x: 22, y: y + 44), size: 11, color: fg)
            for i in labels.indices {
                let x = CGFloat(120 + i * 116)
                var m = renderModel(i, a)
                m.monochrome = true
                drawIcon(m, at: .init(x: x, y: y + 31), pointScale: 1, renderScale: 1)
                drawIcon(m, at: .init(x: x + 22, y: y + 4), pointScale: 4, renderScale: 4)
            }
        }
    }, "icon-sheet.png")

    try write(canvas(width: 470, height: 120, scale: 2) { _ in
        for (i, swatch) in swatches.enumerated() {
            let y = CGFloat(i * 24)
            let a: Appearance = [1,3].contains(i) ? .light : .dark
            let fg = labelColor(a)
            background(swatch.1).setFill()
            NSRect(x: 0,y: y,width: 470,height: 24).fill()
            label("Finder", at: .init(x: 12,y: y + 4),size: 13,color: fg,weight: .semibold)
            label("File    Edit    View", at: .init(x: 67,y: y + 4),size: 13,color: fg)
            drawIcon(renderModel(8,a), at: .init(x: 295,y: y + 3),pointScale: 1,renderScale: 2)
            label("Tue 24 Nov   00:00", at: .init(x: 332,y: y + 4),size: 13,color: fg)
        }
    }, "menu-bar.png")

    for a in Appearance.allCases {
        let demo = DashboardModel(history: fixture, states: states, config: config, now: fixture.end, scope: .starred, price: FixtureHistory.price)
        demo.news = fixture.posts
        demo.signal = fixture.signal
        demo.labUpdates = fixture.updates
        await demo.load()
        for page in DashboardPage.allCases {
            demo.page = page
            try renderPage(demo, appearance: a, name: page.rawValue)
        }
        demo.page = .burn
        demo.selected = "copilot"
        try renderPage(demo, appearance: a, name: "Detail")
        try write(MenuPanelRenderer.render(sections: [.init(title: "Personal", rows: glance)], header: header, appearance: a),
                  "dropdown-\(a.rawValue).png")
        try write(MenuPanelRenderer.render(sections: [.init(title: "Personal", rows: detailed)], header: header, appearance: a),
                  "dropdown-detail-\(a.rawValue).png")
        for scope in [ScopeFilter.personal, .unified] {
            let data = DashboardModel(history: fixture, states: states, config: config, now: fixture.end, scope: scope, price: FixtureHistory.price)
            await data.load()
            data.page = .history
            let view = DashboardView(model: data, expanded: true).frame(width: 1070)
                .environment(\.timeZone, TimeZone(identifier: "Australia/Brisbane")!)
                .environment(\.locale, Locale(identifier: "en_AU"))
                .environment(\.colorScheme, a == .dark ? .dark : .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            try write(renderer.cgImage, "dashboard-\(scope.rawValue)-\(a.rawValue).png")
        }
    }
}

@MainActor func renderPage(_ data: DashboardModel, appearance: Appearance, name: String) throws {
    let width = ProcessInfo.processInfo.environment["RINGBAR_SNAPSHOT_WIDTH"].flatMap(Double.init) ?? 1160
    let view = DashboardView(model: data, expanded: true).frame(width: max(940, min(1800, width)))
        .environment(\.colorScheme, appearance == .dark ? .dark : .light)
    // AppKit-backed pickers and text fields need a real hosting view. ImageRenderer substitutes warning tiles.
    _ = NSApplication.shared
    let host = NSHostingView(rootView: view)
    host.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
    let size = host.fittingSize
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width)), pixelsHigh: Int(ceil(size.height)),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw CocoaError(.fileWriteUnknown) }
    host.cacheDisplay(in: host.bounds, to: rep)
    try write(rep.cgImage, "\(name)-\(appearance.rawValue).png")
    window.contentView = nil
}
