import AppKit
import RingBarCore
import RingBarUI

let outDir = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "screenshots", isDirectory: true)
let fm = FileManager.default
let colors = ["#D97757", "#10A37F", "#8957E5", "#4285F4"].map { RGBA(hex: $0)! }
let elapsedBySegment = [0.50, 0.35, 0.65, 0.80]
let settings = PaceSettings()

enum PaceCase: String, CaseIterable {
    case under, on, over, farOver = "far-over"

    var ratio: Double {
        switch self {
        case .under: 0.6
        case .on: 0.97
        case .over: 1.2
        case .farOver: 1.6
        }
    }
}

@MainActor
func segment(_ i: Int, _ pace: PaceCase, style: SegmentStyle = .known) -> SegmentModel {
    let e = elapsedBySegment[i]
    let used = min(e * pace.ratio, 1)
    let ratio = Pace.ratio(used: used, elapsed: e, grace: settings.graceFraction)
    return SegmentModel(color: colors[i], remaining: 1 - used,
                        shadePosition: Pace.shadePosition(ratio: ratio, settings: settings),
                        shadeOpacity: Pace.shadeOpacity(used: used, elapsed: e, settings: settings), style: style)
}

@MainActor
func model(_ rings: [[SegmentModel]], _ appearance: Appearance, monochrome: Bool = false,
           anchor: FillAnchor = .outer) -> RingRenderModel {
    RingRenderModel(rings: rings, appearance: appearance, monochrome: monochrome,
                    icon: IconSettings(gapDegrees: 60, fillAnchor: anchor))
}

@MainActor
func barColor(_ appearance: Appearance) -> NSColor {
    appearance == .dark ? NSColor(srgbRed: 0.137, green: 0.137, blue: 0.149, alpha: 1)
                        : NSColor(srgbRed: 0.929, green: 0.929, blue: 0.929, alpha: 1)
}

@MainActor
func labelColor(_ appearance: Appearance) -> NSColor { appearance == .dark ? .white : .black }

@MainActor
func canvas(width: CGFloat, height: CGFloat, scale: CGFloat, _ draw: (NSRect) -> Void) -> CGImage? {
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
    draw(NSRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage
}

@MainActor
func drawIcon(_ m: RingRenderModel, at origin: NSPoint, pointScale: CGFloat, renderScale: CGFloat) {
    guard let cg = RingRenderer.render(m, scale: renderScale) else { return }
    let size = NSSize(width: m.pointSize.width * pointScale, height: m.pointSize.height * pointScale)
    let rect = NSRect(origin: origin, size: size)
    if m.monochrome {
        let tinted = NSImage(size: size, flipped: false) { r in
            NSGraphicsContext.current?.cgContext.clip(to: r, mask: cg)
            labelColor(m.appearance).setFill()
            r.fill()
            return true
        }
        tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    } else {
        NSImage(cgImage: cg, size: size).draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                                              respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.none.rawValue)])
    }
}

@MainActor
func menuBarStrip(_ m: RingRenderModel, scale: CGFloat) -> CGImage? {
    let pad: CGFloat = 8
    let w = m.pointSize.width + pad * 2, h: CGFloat = 24
    return canvas(width: w, height: h, scale: scale) { r in
        barColor(m.appearance).setFill()
        r.fill()
        drawIcon(m, at: NSPoint(x: pad, y: (h - m.pointSize.height) / 2), pointScale: 1, renderScale: scale)
    }
}

@MainActor
func label(_ text: String, at p: NSPoint, size: CGFloat = 11, color: NSColor, weight: NSFont.Weight = .regular) {
    NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
        .draw(at: p)
}

@MainActor
func write(_ image: CGImage?, _ relative: String) throws {
    guard let image else { throw CocoaError(.fileWriteUnknown) }
    let url = outDir.appendingPathComponent(relative)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try RingRenderer.writePNG(image, to: url)
    written += 1
}

var written = 0

for count in 1...4 {
    for pace in PaceCase.allCases {
        for appearance in Appearance.allCases {
            let m = model([(0..<count).map { segment($0, pace) }], appearance)
            for scale in [1, 2, 3] as [CGFloat] {
                try write(menuBarStrip(m, scale: scale), "icons/\(count)seg/\(pace.rawValue)-\(appearance.rawValue)-\(Int(scale))x.png")
            }
            try write(menuBarStrip(m, scale: 8), "icons/\(count)seg/\(pace.rawValue)-\(appearance.rawValue)-8x.png")
        }
    }
}

let fills = [0.0, 0.01, 0.5, 0.99, 1.0]
for appearance in Appearance.allCases {
    let cell: CGFloat = 18 * 5, gutter: CGFloat = 70
    let image = canvas(width: gutter + cell * CGFloat(fills.count), height: 30 + cell * 4, scale: 2) { r in
        barColor(appearance).setFill()
        r.fill()
        for (c, f) in fills.enumerated() {
            label("\(Int(f * 100))% left", at: NSPoint(x: gutter + CGFloat(c) * cell + 20, y: 8), color: labelColor(appearance))
        }
        for count in 1...4 {
            let y = 30 + CGFloat(count - 1) * cell
            label("\(count) seg", at: NSPoint(x: 12, y: y + cell / 2 - 8), color: labelColor(appearance))
            for (c, f) in fills.enumerated() {
                let segs = (0..<count).map { SegmentModel(color: colors[$0], remaining: f, shadePosition: 0, style: .known) }
                drawIcon(model([segs], appearance), at: NSPoint(x: gutter + CGFloat(c) * cell + 4, y: y + 4),
                         pointScale: 4.5, renderScale: 9)
            }
        }
    }
    try write(image, "extras/fill-levels-\(appearance.rawValue).png")

    let mixed = model([[segment(0, .under), segment(1, .over, style: .stale),
                        SegmentModel(color: colors[2], remaining: nil, shadePosition: 0, style: .unknown),
                        segment(3, .farOver)]], appearance)
    try write(menuBarStrip(mixed, scale: 2), "extras/mixed-states-\(appearance.rawValue)-2x.png")
    try write(menuBarStrip(mixed, scale: 8), "extras/mixed-states-\(appearance.rawValue)-8x.png")

    for pace in PaceCase.allCases {
        let mono = model([[segment(0, pace), segment(1, pace)]], appearance, monochrome: true)
        try write(menuBarStrip(mono, scale: 8), "extras/monochrome-\(pace.rawValue)-\(appearance.rawValue)-8x.png")
    }

    let anchorImage = canvas(width: 70 + 4 * 90, height: 30 + 2 * 90, scale: 2) { r in
        barColor(appearance).setFill()
        r.fill()
        for (row, anchor) in [FillAnchor.outer, .clockwise].enumerated() {
            label(anchor.rawValue, at: NSPoint(x: 10, y: 30 + CGFloat(row) * 90 + 37), color: labelColor(appearance))
            for count in 1...4 {
                if row == 0 { label("\(count) seg", at: NSPoint(x: 70 + CGFloat(count - 1) * 90 + 28, y: 8), color: labelColor(appearance)) }
                let segs = (0..<count).map { SegmentModel(color: colors[$0], remaining: 0.4, shadePosition: 0, style: .known) }
                drawIcon(model([segs], appearance, anchor: anchor), at: NSPoint(x: 70 + CGFloat(count - 1) * 90 + 4, y: 30 + CGFloat(row) * 90 + 4),
                         pointScale: 4.5, renderScale: 9)
            }
        }
    }
    try write(anchorImage, "extras/anchors-\(appearance.rawValue).png")

    let two = model([[segment(0, .under), segment(1, .over)],
                     [segment(2, .on), SegmentModel(color: colors[3], remaining: nil, shadePosition: 0, style: .unknown),
                      SegmentModel(color: RGBA(hex: "#B4B4B8")!, remaining: nil, shadePosition: 0, style: .unknown)]], appearance)
    try write(menuBarStrip(two, scale: 2), "extras/two-rings-\(appearance.rawValue)-2x.png")
    try write(menuBarStrip(two, scale: 8), "extras/two-rings-\(appearance.rawValue)-8x.png")

    let context = canvas(width: 360, height: 24, scale: 2) { r in
        barColor(appearance).setFill()
        r.fill()
        let font = NSFont.menuBarFont(ofSize: 13)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: labelColor(appearance)]
        NSAttributedString(string: "Mon 2 Nov  08:12", attributes: attrs).draw(at: NSPoint(x: 240, y: 3.5))
        NSAttributedString(string: "Finder   File   Edit   View", attributes: attrs).draw(at: NSPoint(x: 10, y: 3.5))
        drawIcon(model([[segment(0, .under), segment(1, .over)]], appearance), at: NSPoint(x: 206, y: 3), pointScale: 1, renderScale: 2)
    }
    try write(context, "extras/menubar-context-\(appearance.rawValue).png")
}

let cell: CGFloat = 170, left: CGFloat = 90, top: CGFloat = 60
let sheet = canvas(width: left + cell * 4, height: top + (cell + 20) * 8 + 20, scale: 1) { r in
    NSColor(white: 0.55, alpha: 1).setFill()
    r.fill()
    label("RingBar icon contact sheet — 1–4 segments × pace state × appearance (8× enlarged, plus 1×/2×/3× actual size)",
          at: NSPoint(x: 16, y: 16), size: 14, color: .black, weight: .semibold)
    for (c, pace) in PaceCase.allCases.enumerated() {
        label(pace.rawValue, at: NSPoint(x: left + CGFloat(c) * cell + 60, y: top - 22), size: 13, color: .black, weight: .medium)
    }
    var row = 0
    for appearance in Appearance.allCases {
        for count in 1...4 {
            let y = top + CGFloat(row) * (cell + 20)
            label("\(count) seg\n\(appearance.rawValue)", at: NSPoint(x: 14, y: y + 60), size: 12, color: .black)
            for (c, pace) in PaceCase.allCases.enumerated() {
                let x = left + CGFloat(c) * cell
                let m = model([(0..<count).map { segment($0, pace) }], appearance)
                barColor(appearance).setFill()
                NSRect(x: x, y: y, width: cell - 10, height: cell + 10).fill()
                drawIcon(m, at: NSPoint(x: x + 4, y: y + 4), pointScale: 8, renderScale: 8)
                for (k, s) in ([1, 2, 3] as [CGFloat]).enumerated() {
                    drawIcon(m, at: NSPoint(x: x + 8 + CGFloat(k) * 50, y: y + 150), pointScale: 1, renderScale: s)
                }
            }
            row += 1
        }
    }
}
try write(sheet, "contact-sheet.png")

let now = Date(timeIntervalSince1970: 1_793_620_800)
let formatter = DisplayFormatter(timeZone: TimeZone(identifier: "Australia/Brisbane")!)
let demo = RingBarConfig.demo
var sections: [MenuSection] = []
for ring in demo.enabledRings {
    var rows: [RowPresentation] = []
    for sub in ring.orderedSubscriptions {
        let provider = ProviderFactory.make(sub, config: demo, env: RingBarEnvironment(home: fm.temporaryDirectory, clock: { now }))
        let state = StateBuilder.build(sub, snapshot: await provider.fetch(), config: demo, now: now)
        let banked = sub.id == "codex-demo" ? BankedResetPresenter.lines(BankedResetController.Summary(
            mode: .auto, threshold: 0.03, available: 3, soonestExpiry: now.addingTimeInterval(5 * 86_400 + 9 * 3_600),
            lastCheckAt: now.addingTimeInterval(-600), lastAttempt: nil, holdUntil: nil, holdReason: nil, confirming: false,
            lastError: nil),
            formatter: formatter) : []
        rows.append(RowPresenter.present(state, now: now, formatter: formatter, extra: banked))
    }
    sections.append(MenuSection(title: ring.displayLabel, rows: rows))
}
for appearance in Appearance.allCases {
    try write(MenuPanelRenderer.render(sections: sections, appearance: appearance), "dropdown-\(appearance.rawValue).png")
}

print("wrote \(written) PNGs to \(outDir.path)")
