import AppKit
import RingBarCore
import RingBarDashboard
import RingBarUI

// Renders every PNG in screenshots/ from the real renderer, row views and state code. Nothing is read from disk.

// `--astra` and `--opus` render the attention set (UI v1 and UI v2 share the code; v2 is what's checked in now).
// `--compare` composes screenshots/compare/ from screenshots/astra/ and screenshots/opus/.
// `--live <config.json> <out-dir>` draws the icon, dropdown and dashboard from real data (see LiveSnapshots.swift); the
// folder is required, because the pictures hold real usage numbers and belong outside the repository.
// `--celebrations <folder> [kind | provider | kind-provider | still | at:<seconds> …]` draws contact sheets of the
// celebration scenes, or single moments of them. `--celebrations screenshots poster` draws the README's picture.
// `--film tour <file.mp4> <sound>` draws the README's film (see Film/), `--pages screenshots/insights` its dashboard pictures.
let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "--celebrations" {
    guard arguments.count > 1 else {
        print("usage: RingBarSnapshots --celebrations <folder> [poster | kind | provider | kind-provider | still | at:<seconds> …]")
        exit(2)
    }
    _ = NSApplication.shared
    let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
    if arguments.contains("poster") { try renderCelebrationPoster(to: folder.appendingPathComponent("celebrations.png")) } else {
        try renderCelebrationSheets(only: Set(arguments.dropFirst(2)), to: folder)
    }
    exit(0)
}
let named = ["--astra": "screenshots/astra", "--opus": "screenshots/opus", "--compare": "screenshots/compare"]
if arguments.first == "--film" {
    try await makeFilm(Array(arguments.dropFirst()))
    exit(0)
}
if arguments.first == "--pages", arguments.count >= 2 {
    try await Capture.gallery(to: URL(fileURLWithPath: arguments[1], isDirectory: true), only: Set(arguments.dropFirst(2)))
    exit(0)
}

func usage(_ problem: String) -> Never {
    print(problem)
    print("usage: RingBarSnapshots [--opus | --compare | <folder> | --live <config.json> <out-dir> | --pages <folder> [page…] | --film … | --astra --overwrite-baseline]")
    exit(2)
}
/// A path with every existing component's symlinks resolved, so checks can't be dodged through a link.
func resolved(_ url: URL) -> URL {
    var existing = url.standardizedFileURL
    var tail: [String] = []
    while !FileManager.default.fileExists(atPath: existing.path) && existing.path != "/" {
        tail.insert(existing.lastPathComponent, at: 0)
        existing.deleteLastPathComponent()
    }
    return tail.reduce(existing.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }
}
// Parsed once; everything below uses these operands.
let overwrite = arguments.contains("--overwrite-baseline")
let operands = arguments.filter { $0 != "--overwrite-baseline" }
let destination = operands.first ?? "--opus"
let live = destination == "--live"
if let flag = operands.first(where: { $0.hasPrefix("-") && named[$0] == nil && $0 != "--live" }) { usage("unknown option \(flag)") }
if let flag = operands.dropFirst().first(where: { $0.hasPrefix("-") }) { usage("unexpected option \(flag)") }
if live && operands.count != 3 { usage("--live needs a config and an output folder outside the repository") }
if !live && operands.count > 1 { usage("unexpected argument \(operands[1])") }
let outDir = URL(fileURLWithPath: live ? operands[2] : (named[destination] ?? destination), isDirectory: true)
let liveConfigPath = live ? operands[1] : nil
let astra = !live && destination != "--compare" && (named[destination] != nil || ["astra", "opus"].contains(outDir.lastPathComponent))
// The checkout this tool was built from: real usage numbers never go inside it, and its screenshots/astra/ (UI v1's
// committed baseline for the comparison sheets) is only replaced on purpose.
let packageRoot = resolved(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent())
let target = resolved(outDir)
let isBaseline = target.path == resolved(packageRoot.appendingPathComponent("screenshots/astra")).path
if isBaseline && !overwrite {
    usage("that would overwrite UI v1's baseline in screenshots/astra/ with the current UI; add --overwrite-baseline to do it")
}
if overwrite && !isBaseline { usage("--overwrite-baseline only applies to screenshots/astra/") }
if live && (target.path == packageRoot.path || target.path.hasPrefix(packageRoot.path + "/")) {
    usage("--live writes real usage numbers; choose an output folder outside \(packageRoot.path)")
}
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
func secondaryColor(_ appearance: Appearance) -> NSColor {
    appearance == .dark ? NSColor(white: 1, alpha: 0.55) : NSColor(white: 0, alpha: 0.5)
}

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
func attributed(_ text: String, size: CGFloat, color: NSColor, weight: NSFont.Weight = .regular) -> NSAttributedString {
    NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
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

if destination == "--compare" {
    try renderComparisons(astra: URL(fileURLWithPath: "screenshots/astra"), opus: URL(fileURLWithPath: "screenshots/opus"))
    print("wrote \(written) PNGs to \(outDir.path)")
    exit(0)
}

if live {
    guard arguments.count > 1 else {
        print("usage: RingBarSnapshots --live <config.json> [out-dir]")
        exit(2)
    }
    try await renderLiveSnapshots(configPath: liveConfigPath!)
    print("wrote \(written) PNGs to \(outDir.path)")
    exit(0)
}

if let mode = ProcessInfo.processInfo.environment["RINGBAR_SNAPSHOT_MOTION"], ["1", "preview"].contains(mode) {
    try await renderMotionFrames(preview: mode == "preview")
    print(mode == "preview" ? "wrote RingBar.gif to \(outDir.path)" : "wrote \(written) motion frames to \(outDir.path)")
    exit(0)
}

if astra {
    try await renderAttentionSnapshots()
    print("wrote \(written) PNGs to \(outDir.path)")
    exit(0)
}

// MARK: - Every icon combination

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

// MARK: - A demo week with real-looking readings (Wed 4 Nov 2026, 22:00 Brisbane)

let brisbane = TimeZone(identifier: "Australia/Brisbane")!
let formatter = DisplayFormatter(timeZone: brisbane)
let week: TimeInterval = 7 * 86_400

func brisbaneDate(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = brisbane
    return calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
}

let now = brisbaneDate(4, 22)
let demoConfig = RingBarConfig.builtInDefault

func sub(_ id: String, _ label: String, _ color: String, _ provider: ProviderKind) -> SubscriptionConfig {
    SubscriptionConfig(id: id, provider: provider, label: label, color: color)
}

func reading(used: Double, window: UsageWindow, ageMinutes: Double, source: String, plan: String? = nil) -> UsageSnapshot {
    UsageSnapshot(usedFraction: used, window: window, source: source, observedAt: now.addingTimeInterval(-ageMinutes * 60),
                  fetchedAt: now, plan: plan)
}

func state(_ s: SubscriptionConfig, _ snapshot: UsageSnapshot?) -> SubscriptionState {
    StateBuilder.build(s, snapshot: snapshot, config: demoConfig, now: now)
}

let claudeSub = sub("claude", "Claude Ultra", "#D97757", .claude)
let codexSub = sub("codex", "Codex · ChatGPT Pro 100", "#10A37F", .codex)
let claude = state(claudeSub, reading(used: 0.41, window: .fixed(end: brisbaneDate(8, 10), length: week), ageMinutes: 3,
                                      source: "usage-guard cache"))
let codex = state(codexSub, reading(used: 0.52, window: .fixed(end: brisbaneDate(9, 1, 31), length: week), ageMinutes: 6,
                                    source: "Codex rollouts", plan: "Pro 100"))
let monthEnd = Date(timeIntervalSince1970: 1_796_083_200)
let copilot = state(sub("copilot", "Copilot Max", "#8957E5", .copilot),
                    reading(used: 0.09, window: UsageWindow.calendarMonthUTC(endingAt: monthEnd)!, ageMinutes: 4,
                            source: "usage-guard cache", plan: "individual_max"))
let antigravity = state(sub("antigravity", "Antigravity", "#4285F4", .antigravity),
                        .unknown(source: "Antigravity CLI", fetchedAt: now, reason: "Antigravity CLI is signed out"))
let grok = state(sub("grok", "Grok", "#B4B4B8", .grok),
                 .unknown(source: "Grok CLI", fetchedAt: now, reason: "Grok CLI is signed out"))

let bankedLines = BankedResetPresenter.lines(BankedResetController.Summary(
    mode: .auto, threshold: 0.03, available: 3, soonestExpiry: brisbaneDate(10, 7), lastCheckAt: now.addingTimeInterval(-600),
    lastAttempt: nil, holdUntil: nil, holdReason: nil, confirming: false, lastError: nil), formatter: formatter, now: now)

func row(_ s: SubscriptionState, extra: [RowPresentation.Line] = []) -> RowPresentation {
    RowPresenter.present(s, now: now, formatter: formatter, extra: extra)
}

let personalModel: (Appearance) -> RingRenderModel = { model([[SegmentModel(state: claude), SegmentModel(state: codex)]], $0) }
let twoRingModel: (Appearance) -> RingRenderModel = {
    model([[SegmentModel(state: claude), SegmentModel(state: codex)],
           [SegmentModel(state: copilot), SegmentModel(state: antigravity), SegmentModel(state: grok)]], $0)
}

// MARK: - A menu bar with the ring among system items

struct MenuBarLayout {
    var ringX: CGFloat
    var width: CGFloat
}

@MainActor
func drawMenuBar(_ m: RingRenderModel, width: CGFloat, highlighted: Bool, clock time: String = "Wed 4 Nov  22:00") -> MenuBarLayout {
    let appearance = m.appearance
    let height: CGFloat = 24
    barColor(appearance).setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    let font = NSFont.menuBarFont(ofSize: 13)
    let text: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: labelColor(appearance)]
    var x: CGFloat = 14
    for (i, title) in ["Finder", "File", "Edit", "View"].enumerated() {
        let string = NSAttributedString(string: title, attributes: i == 0 ? text.merging([.font: NSFont.boldSystemFont(ofSize: 13)]) { $1 } : text)
        string.draw(at: NSPoint(x: x, y: 3.5))
        x += string.size().width + 18
    }

    var right = width - 12
    let clock = NSAttributedString(string: time, attributes: text)
    right -= clock.size().width
    clock.draw(at: NSPoint(x: right, y: 3.5))
    for symbol in ["switch.2", "wifi", "battery.75percent", "magnifyingglass"] {
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [labelColor(appearance)]))) else { continue }
        let size = image.size
        right -= 14 + size.width
        image.draw(in: NSRect(x: right, y: (height - size.height) / 2, width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    right -= 12 + m.pointSize.width
    if highlighted {
        (appearance == .dark ? NSColor(white: 1, alpha: 0.2) : NSColor(white: 0, alpha: 0.1)).setFill()
        NSBezierPath(roundedRect: NSRect(x: right - 5, y: 2, width: m.pointSize.width + 10, height: height - 4),
                     xRadius: 5, yRadius: 5).fill()
    }
    drawIcon(m, at: NSPoint(x: right, y: (height - m.pointSize.height) / 2), pointScale: 1, renderScale: 4)
    return MenuBarLayout(ringX: right, width: width)
}

@MainActor
func wallpaper(_ appearance: Appearance, in rect: NSRect) {
    let colors = appearance == .dark
        ? [NSColor(srgbRed: 0.10, green: 0.13, blue: 0.22, alpha: 1), NSColor(srgbRed: 0.20, green: 0.16, blue: 0.27, alpha: 1)]
        : [NSColor(srgbRed: 0.72, green: 0.80, blue: 0.92, alpha: 1), NSColor(srgbRed: 0.90, green: 0.82, blue: 0.86, alpha: 1)]
    NSGradient(colors: colors)?.draw(in: rect, angle: -60)
}

for appearance in Appearance.allCases {
    let width: CGFloat = 640
    try write(canvas(width: width, height: 24, scale: 2) { _ in
        _ = drawMenuBar(twoRingModel(appearance), width: width, highlighted: false)
    }, "extras/menubar-context-\(appearance.rawValue).png")
}

// MARK: - Hero: the ring in the menu bar with its dropdown open, from the dashboard's sample data

let sample = FixtureHistory(), sampleConfig = FixtureHistory.config
let sampleIcon = Attention.iconSelection(for: sampleConfig.rings[0], states: sample.states, config: sampleConfig, now: sample.end)
let sampleRows = Attention.menuOrder(sample.states).map { state in
    RowPresenter.glance(state, config: sampleConfig, now: sample.end, formatter: formatter, inIcon: sampleIcon.contains { $0.id == state.id })
}
let sampleFollowed = QuotaInsight.expand(sample.states, config: sampleConfig, now: sample.end).filter { sampleConfig.follows($0) }
let sampleHeader = GlanceHeaderView.Content(profile: .starred, summary: PaceSummary(sampleFollowed.map(PaceOutlook.init)))
for appearance in Appearance.allCases {
    let sections = [MenuSection(title: "Personal", rows: sampleRows)]
    guard let panel = MenuPanelRenderer.render(sections: sections, header: sampleHeader, appearance: appearance, scale: 2) else { continue }
    let panelSize = NSSize(width: CGFloat(panel.width) / 2, height: CGFloat(panel.height) / 2)
    let width: CGFloat = 640, top: CGFloat = 24 + 5
    try write(canvas(width: width, height: top + panelSize.height + 28, scale: 2) { r in
        wallpaper(appearance, in: r)
        let ring = RingRenderModel(rings: [sampleIcon.map(SegmentModel.init(state:))], appearance: appearance, monochrome: false, icon: sampleConfig.icon)
        let bar = drawMenuBar(ring, width: width, highlighted: true, clock: "Tue 24 Nov  00:00")
        let x = min(bar.ringX - 6, width - panelSize.width - 10)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 14
        shadow.shadowOffset = NSSize(width: 0, height: -5)
        shadow.shadowColor = NSColor(white: 0, alpha: appearance == .dark ? 0.55 : 0.28)
        shadow.set()
        NSImage(cgImage: panel, size: panelSize).draw(in: NSRect(x: x, y: top, width: panelSize.width, height: panelSize.height),
                                                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }, "hero-\(appearance.rawValue).png")
}

// MARK: - Legend: what each part of the ring means

for appearance in Appearance.allCases {
    let legendClaude = state(claudeSub, reading(used: 0.30, window: .fixed(end: brisbaneDate(8, 10), length: week), ageMinutes: 3,
                                                source: "usage-guard cache"))
    let legendCodex = state(codexSub, reading(used: 0.68, window: .fixed(end: brisbaneDate(9, 1, 31), length: week), ageMinutes: 6,
                                              source: "Codex rollouts"))
    let m = model([[SegmentModel(state: legendClaude), SegmentModel(state: legendCodex)]], appearance)
    let width: CGFloat = 800, height: CGFloat = 320, scale: CGFloat = 14
    let center = NSPoint(x: width / 2, y: height / 2)
    func point(_ degrees: Double, _ radius: Double) -> NSPoint {
        NSPoint(x: center.x + scale * radius * cos(degrees * .pi / 180), y: center.y - scale * radius * sin(degrees * .pi / 180))
    }
    struct Callout {
        var title: String
        var detail: String
        var target: NSPoint
        var anchor: NSPoint
        var leftSide: Bool
    }
    let r = RingGeometry.strokeRadius
    let callouts = [
        Callout(title: "Claude Ultra · left half", detail: "the coloured arc is what's left this week",
                target: point(205, r), anchor: NSPoint(x: 256, y: 214), leftSide: true),
        Callout(title: "Grey track", detail: "what you've used so far",
                target: point(112, r), anchor: NSPoint(x: 256, y: 70), leftSide: true),
        Callout(title: "Codex · ChatGPT Pro 100 · right half", detail: "drains from the top as you use it",
                target: point(-35, r), anchor: NSPoint(x: 544, y: 228), leftSide: false),
        Callout(title: "Inner shade · pace", detail: "yellow → orange → red when over pace",
                target: point(28, 3.0), anchor: NSPoint(x: 544, y: 96), leftSide: false),
    ]
    try write(canvas(width: width, height: height, scale: 2) { rect in
        barColor(appearance).setFill()
        rect.fill()
        drawIcon(m, at: NSPoint(x: center.x - 9 * scale, y: center.y - 9 * scale), pointScale: scale, renderScale: scale * 2)
        for c in callouts {
            let title = attributed(c.title, size: 14, color: labelColor(appearance), weight: .semibold)
            let detail = attributed(c.detail, size: 12, color: secondaryColor(appearance))
            let textWidth = max(title.size().width, detail.size().width)
            let x = c.leftSide ? c.anchor.x - textWidth : c.anchor.x
            title.draw(at: NSPoint(x: c.leftSide ? c.anchor.x - title.size().width : x, y: c.anchor.y - 19))
            detail.draw(at: NSPoint(x: c.leftSide ? c.anchor.x - detail.size().width : x, y: c.anchor.y + 1))
            let start = NSPoint(x: c.anchor.x + (c.leftSide ? 8 : -8), y: c.anchor.y)
            let line = NSBezierPath()
            line.move(to: start)
            line.line(to: c.target)
            line.lineWidth = 1.2
            secondaryColor(appearance).setStroke()
            line.stroke()
            labelColor(appearance).setFill()
            NSBezierPath(ovalIn: NSRect(x: c.target.x - 3, y: c.target.y - 3, width: 6, height: 6)).fill()
        }
    }, "legend-\(appearance.rawValue).png")
}

// MARK: - The right half in each state, left half steady

for appearance in Appearance.allCases {
    let steady = SegmentModel(state: state(claudeSub, reading(used: 0.38, window: .fixed(end: brisbaneDate(8, 10), length: week),
                                                              ageMinutes: 3, source: "usage-guard cache")))
    func codexState(used: Double, ageMinutes: Double = 6) -> SubscriptionState {
        state(codexSub, reading(used: used, window: .fixed(end: now.addingTimeInterval(week / 2), length: week),
                                ageMinutes: ageMinutes, source: "Codex rollouts"))
    }
    let cases: [(String, String, SegmentModel)] = [
        ("Under pace", "30% used, half the week gone", SegmentModel(state: codexState(used: 0.30))),
        ("On pace", "51% used, up to 3 points ahead", SegmentModel(state: codexState(used: 0.51))),
        ("Over pace", "57% used: faint yellow to orange", SegmentModel(state: codexState(used: 0.57))),
        ("Far over", "75% used: red, runs out early", SegmentModel(state: codexState(used: 0.75))),
        ("Stale", "an hour-old reading is dimmed", SegmentModel(state: codexState(used: 0.57, ageMinutes: 60))),
        ("No reading", "grey and dashed, never guessed", SegmentModel(state: state(codexSub, nil))),
    ]
    let cell: CGFloat = 132, scale: CGFloat = 5
    try write(canvas(width: cell * CGFloat(cases.count), height: 152, scale: 2) { rect in
        barColor(appearance).setFill()
        rect.fill()
        for (i, (title, detail, seg)) in cases.enumerated() {
            let x = CGFloat(i) * cell
            drawIcon(model([[steady, seg]], appearance), at: NSPoint(x: x + (cell - 18 * scale) / 2, y: 10),
                     pointScale: scale, renderScale: scale * 2)
            let t = attributed(title, size: 13, color: labelColor(appearance), weight: .semibold)
            t.draw(at: NSPoint(x: x + (cell - t.size().width) / 2, y: 106))
            let d = attributed(detail, size: 10, color: secondaryColor(appearance))
            let wrapped = NSRect(x: x + 8, y: 124, width: cell - 16, height: 28)
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let centered = NSMutableAttributedString(attributedString: d)
            centered.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: centered.length))
            centered.draw(with: wrapped, options: [.usesLineFragmentOrigin])
        }
    }, "pace-states-\(appearance.rawValue).png")
}

// MARK: - Extras: fill levels, mixed states, monochrome, anchors, two rings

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

    try write(menuBarStrip(twoRingModel(appearance), scale: 2), "extras/two-rings-\(appearance.rawValue)-2x.png")
    try write(menuBarStrip(twoRingModel(appearance), scale: 8), "extras/two-rings-\(appearance.rawValue)-8x.png")
}

// MARK: - Contact sheet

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

// MARK: - The full dropdown: both rings, banked-reset status, the menu's own items

let sections = [
    MenuSection(title: "Personal", rows: [row(claude), row(codex, extra: bankedLines)]),
    MenuSection(title: "Extras", rows: [row(copilot), row(antigravity), row(grok)]),
]
for appearance in Appearance.allCases {
    try write(MenuPanelRenderer.render(sections: sections, appearance: appearance,
                                       footer: MenuPanelRenderer.footer(bankedLabel: "Codex · ChatGPT Pro 100")),
              "dropdown-\(appearance.rawValue).png")
}

print("wrote \(written) PNGs to \(outDir.path)")
