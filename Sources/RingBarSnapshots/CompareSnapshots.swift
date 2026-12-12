import AppKit
import RingBarCore

/// Side-by-side sheets for review: UI v1 (Astra) on the left, UI v2 (Opus) on the right, at the same scale.
@MainActor
func renderComparisons(astra: URL, opus: URL) throws {
    func load(_ dir: URL, _ name: String) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(dir.appendingPathComponent(name) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CocoaError(.fileReadNoSuchFile) }
        return image
    }
    for (name, out, pixelScale) in [("menu-bar.png", "compare-menu-bar.png", 2.0), ("dropdown-dark.png", "compare-dropdown-dark.png", 2.0),
                                    ("dashboard-personal-dark.png", "compare-dashboard-dark.png", 2.0)] {
        try write(pair(try load(astra, name), try load(opus, name), pixelScale: pixelScale), out)
    }
    try write(iconZoom(), "compare-icon-zoom.png")
}

/// Two images at the same scale with a label above each.
@MainActor
func pair(_ left: CGImage, _ right: CGImage, pixelScale: CGFloat) -> CGImage? {
    let l = NSSize(width: CGFloat(left.width) / pixelScale, height: CGFloat(left.height) / pixelScale)
    let r = NSSize(width: CGFloat(right.width) / pixelScale, height: CGFloat(right.height) / pixelScale)
    let pad: CGFloat = 24, head: CGFloat = 34
    let width = pad * 3 + l.width + r.width, height = head + pad + max(l.height, r.height)
    return canvas(width: width, height: height, scale: pixelScale) { bounds in
        NSColor(white: 0.5, alpha: 1).setFill()
        bounds.fill()
        comparisonLabel("UI v1 · Astra 6.2", at: NSPoint(x: pad, y: 10))
        comparisonLabel("UI v2 · Opus 5.5", at: NSPoint(x: pad * 2 + l.width, y: 10))
        NSImage(cgImage: left, size: l).draw(in: NSRect(origin: NSPoint(x: pad, y: head), size: l))
        NSImage(cgImage: right, size: r).draw(in: NSRect(origin: NSPoint(x: pad * 2 + l.width, y: head), size: r))
    }
}

@MainActor
func comparisonLabel(_ text: String, at point: NSPoint) {
    label(text, at: point, size: 13, color: .white, weight: .semibold)
}

/// JK's five-subscription icon on the five test bars, cropped from each pass's `menu-bar.png` (rendered at 2×) and
/// enlarged 4× with no smoothing, so each square is one Retina pixel: 8× the point size. Actual size sits alongside.
@MainActor
func iconZoom() throws -> CGImage? {
    func crop(_ dir: String, row: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: dir + "/menu-bar.png") as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let cropped = image.cropping(to: CGRect(x: 295 * 2 - 6, y: (row * 24 + 3) * 2 - 6, width: 48, height: 48))
        else { throw CocoaError(.fileReadNoSuchFile) }
        return cropped
    }
    let names = ["Graphite #1C1C1E · dark", "Porcelain #F2F2F7 · light", "Slate #6C83A4 · dark (JK’s bar)",
                 "Mist #C8D2E0 · light", "Midnight #2E3B52 · dark"]
    let cell: CGFloat = 48 * 4, left: CGFloat = 210, head: CGFloat = 44, gap: CGFloat = 30
    let width = left + 2 * (cell + 60 + gap), height = head + CGFloat(names.count) * (cell + 8)
    let rows = try (0..<names.count).map { (try crop("screenshots/astra", row: $0), try crop("screenshots/opus", row: $0)) }
    return canvas(width: width, height: height, scale: 1) { bounds in
        NSColor(white: 0.5, alpha: 1).setFill()
        bounds.fill()
        comparisonLabel("UI v1 · Astra 6.2", at: NSPoint(x: left, y: 14))
        comparisonLabel("UI v2 · Opus 5.5", at: NSPoint(x: left + cell + 60 + gap, y: 14))
        for (i, (v1, v2)) in rows.enumerated() {
            let y = head + CGFloat(i) * (cell + 8)
            label(names[i], at: NSPoint(x: 14, y: y + cell / 2 - 8), size: 12, color: .white, weight: .medium)
            for (k, image) in [v1, v2].enumerated() {
                let x = left + CGFloat(k) * (cell + 60 + gap)
                NSGraphicsContext.current?.imageInterpolation = .none
                NSImage(cgImage: image, size: NSSize(width: 48, height: 48))
                    .draw(in: NSRect(x: x, y: y, width: cell, height: cell), from: .zero, operation: .copy, fraction: 1,
                          respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.none.rawValue)])
                NSImage(cgImage: image, size: NSSize(width: 24, height: 24))
                    .draw(in: NSRect(x: x + cell + 12, y: y + cell / 2 - 12, width: 24, height: 24), from: .zero,
                          operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
    }
}
