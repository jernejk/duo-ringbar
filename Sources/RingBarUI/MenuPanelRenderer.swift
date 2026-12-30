import AppKit
import RingBarCore

public struct MenuSection: Sendable {
    public var title: String
    public var rows: [RowPresentation]

    public init(title: String, rows: [RowPresentation]) {
        self.title = title
        self.rows = rows
    }
}

@MainActor
public enum MenuPanelRenderer {
    /// The menu's own items under the rows, as the app builds them (the banked line only when credits are available).
    public static let footer: [(String, String)] = [
        ("Open Dashboard…", "⌘D"), ("Refresh Now", "⌘R"), ("Settings…", "⌘,"), ("More", "›"), ("Quit RingBar", "⌘Q"),
    ]

    public static func footer(bankedLabel: String) -> [(String, String)] {
        [("Use a Banked \(bankedLabel) Reset…", "")] + footer
    }

    public static func render(sections: [MenuSection], header: GlanceHeaderView.Content? = nil, appearance: Appearance,
                              scale: CGFloat = 2, footer: [(String, String)] = footer) -> CGImage? {
        let nsAppearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)!
        let width = SubscriptionRowView.width + 12
        // Section titles only separate several rings, as in the app.
        let headerHeight: CGFloat = header != nil && sections.count == 1 ? 0 : 24, footerRow: CGFloat = 22, separator: CGFloat = 11
        let headerView = header.map { GlanceHeaderView(content: $0) }
        let rows = sections.map { $0.rows.map(SubscriptionRowView.init(presentation:)) }
        var height: CGFloat = 6 + (headerView?.frame.height ?? 0)
        for group in rows {
            height += headerHeight + group.reduce(0) { $0 + $1.frame.height } + separator
        }
        height += CGFloat(footer.count) * footerRow + separator + 6

        let pw = Int((width * scale).rounded()), ph = Int((height * scale).rounded())
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        rep.size = NSSize(width: width, height: height)
        let cg = ctx.cgContext
        cg.scaleBy(x: scale, y: scale)
        cg.translateBy(x: 0, y: height)
        cg.scaleBy(x: 1, y: -1)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        nsAppearance.performAsCurrentDrawingAppearance {

            let panel = NSBezierPath(roundedRect: NSRect(x: 0.5, y: 0.5, width: width - 1, height: height - 1), xRadius: 10, yRadius: 10)
            (appearance == .dark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.965, alpha: 1)).setFill()
            panel.fill()
            NSColor.separatorColor.setStroke()
            panel.lineWidth = 1
            panel.stroke()

            var y: CGFloat = 6
            @MainActor func draw(_ view: NSView, height h: CGFloat) {
                view.appearance = nsAppearance
                NSGraphicsContext.saveGraphicsState()
                let shift = NSAffineTransform()
                shift.translateX(by: 6, yBy: y)
                shift.concat()
                view.draw(NSRect(x: 0, y: 0, width: SubscriptionRowView.width, height: h))
                NSGraphicsContext.restoreGraphicsState()
                y += h
            }
            var top = headerView.map { [$0] as [any MenuPlated] } ?? []
            if headerHeight > 0 {
                MenuPlate.join(top)
                for view in top { draw(view, height: view.frame.height) }
                top = []
            }
            for (section, group) in zip(sections, rows) {
                if headerHeight > 0 {
                    NSAttributedString(string: section.title, attributes: [
                        .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor,
                    ]).draw(at: NSPoint(x: 20, y: y + 5))
                    y += headerHeight
                }
                let plated = top + group
                MenuPlate.join(plated)
                for view in plated { draw(view, height: view.frame.height) }
                top = []
                drawSeparator(at: y + separator / 2, width: width)
                y += separator
            }
            for (title, key) in footer {
                NSAttributedString(string: title, attributes: [.font: NSFont.menuFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
                    .draw(at: NSPoint(x: 20, y: y + 3))
                let k = NSAttributedString(string: key, attributes: [.font: NSFont.menuFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor])
                k.draw(at: NSPoint(x: width - 20 - k.size().width, y: y + 3))
                y += footerRow
                if title == "More" {
                    drawSeparator(at: y + separator / 2, width: width)
                    y += separator
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    static func drawSeparator(at y: CGFloat, width: CGFloat) {
        NSColor.separatorColor.setFill()
        NSRect(x: 14, y: y, width: width - 28, height: 1).fill()
    }
}
