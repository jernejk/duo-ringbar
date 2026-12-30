import AppKit
import RingBarCore

@MainActor
public final class SubscriptionRowView: NSView, MenuPlated {
    public static let width: CGFloat = 354
    static let inset: CGFloat = 14
    static let textX: CGFloat = 30
    static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let trailingFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    static let lineFont = NSFont.systemFont(ofSize: 11)
    static let barHeight: CGFloat = 5
    static let lineSpacing: CGFloat = 1
    private static let warningText = dynamic(dark: .systemOrange, light: NSColor(srgbRed: 0.57, green: 0.25, blue: 0.015, alpha: 1))
    private static let wordWrap: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        return style
    }()

    // This view is released when the menu closes. Keep only its current layout.
    private var measured: Layout

    public var presentation: RowPresentation {
        didSet {
            guard presentation != oldValue else { return }
            measured = Self.measure(presentation)
            if frame.height != measured.height { frame.size.height = measured.height }
            setAccessibilityLabel(presentation.accessibilityLabel)
            needsDisplay = true
        }
    }

    public var plate: MenuPlate? { didSet { if plate != oldValue { needsDisplay = true } } }

    /// Called when the row is clicked, after the menu closes.
    public var onOpen: (() -> Void)?
    private var hovering = false {
        didSet { if hovering != oldValue { needsDisplay = true } }
    }

    public init(presentation: RowPresentation) {
        self.presentation = presentation
        measured = Self.measure(presentation)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: measured.height))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(presentation.accessibilityLabel)
        setAccessibilityHelp("The bar is allowance left. The tick marks where the allowance would be at an even pace.")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public override var isFlipped: Bool { true }

    public override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }
    public override func mouseEntered(with event: NSEvent) { hovering = onOpen != nil }
    public override func mouseExited(with event: NSEvent) { hovering = false }
    public override func mouseUp(with event: NSEvent) { open() }
    public override func accessibilityPerformPress() -> Bool { open() }

    @discardableResult private func open() -> Bool {
        guard let onOpen else { return false }
        hovering = false
        enclosingMenuItem?.menu?.cancelTracking()
        onOpen()
        return true
    }

    static var textWidth: CGFloat { width - textX - inset }

    static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
    }

    static func srgb(_ c: RGBA) -> NSColor { NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) }

    /// Status text in the icon's indicator families (crimson over, lime burn), tuned for 11 pt text.
    static let overText = dynamic(dark: srgb(IndicatorInk.overText(.dark)), light: srgb(IndicatorInk.overText(.light)))
    static let burnText = dynamic(dark: srgb(IndicatorInk.burnText(.dark)), light: srgb(IndicatorInk.burnText(.light)))

    /// Small print. A little stronger than the system's secondary label, which fades on the menu's glass.
    static let quietText = dynamic(dark: NSColor(white: 1, alpha: 0.66), light: NSColor(white: 0, alpha: 0.62))

    static func attributes(_ tone: RowPresentation.Tone) -> [NSAttributedString.Key: Any] {
        let color: NSColor = switch tone {
        case .secondary: quietText
        case .warning: warningText
        case .critical: .systemRed
        case .opportunity: burnText
        }
        return [.font: lineFont, .foregroundColor: color, .paragraphStyle: wordWrap]
    }

    enum Signal { case over, burn }

    static func signal(_ p: RowPresentation) -> Signal? {
        if p.burnOpacity > 0 { return .burn }
        if p.shadePosition > 0 && p.shadeOpacity > 0 { return .over }
        return nil
    }

    /// The row's lines as drawn. The first pace line (the status) gets the only colour in the row, an inline ▲ or ▼
    /// in the wedge's colour (medium weight when critical); the projection right after it is quieter, in plain secondary text.
    /// Other warnings (a hold, a source detail) keep their own tone.
    static func styledLines(_ p: RowPresentation) -> [NSAttributedString] {
        let signal = signal(p)
        let statusTones: Set<RowPresentation.Tone> = [.warning, .critical, .opportunity]
        var statusIndex: Int?
        if signal != nil { statusIndex = p.lines.firstIndex { !$0.isDeadline && statusTones.contains($0.tone) } }
        return p.lines.enumerated().map { i, line in
            if let mark = line.mark { return marked(line, mark) }
            if line.isDeadline {
                var attrs = Self.attributes(line.tone)
                attrs[.font] = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
                if line.tone == .critical { attrs[.foregroundColor] = overText }
                let text = NSMutableAttributedString(string: line.text, attributes: attrs)
                let firstBreak = (line.text as NSString).range(of: "\n")
                if firstBreak.location != NSNotFound {
                    let start = NSMaxRange(firstBreak)
                    text.setAttributes(Self.attributes(.secondary), range: NSRange(location: start, length: text.length - start))
                }
                return text
            }
            if let statusIndex, i == statusIndex, let signal {
                let text = NSMutableAttributedString()
                // AppKit resolves the ink at draw time, even if the menu changes appearance while open.
                @MainActor func ink(_ appearance: Appearance) -> NSColor {
                    srgb(Shade.indicator(burn: signal == .burn, position: signal == .burn ? p.burnPosition : p.shadePosition,
                                         opacity: signal == .burn ? p.burnOpacity : p.shadeOpacity, appearance: appearance).withAlpha(1))
                }
                // The glyph at full strength: at 11 pt an alpha ramp would just look washed out.
                text.append(NSAttributedString(string: signal == .burn ? "▼ " : "▲ ", attributes: [
                    .font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: dynamic(dark: ink(.dark), light: ink(.light)),
                    .baselineOffset: 0.5,
                ]))
                var attributes = Self.attributes(line.tone)
                attributes[.foregroundColor] = signal == .burn ? burnText : overText
                attributes[.font] = NSFont.systemFont(ofSize: 11, weight: line.tone == .critical ? .medium : .regular)
                text.append(NSAttributedString(string: line.text, attributes: attributes))
                return text
            }
            if let statusIndex, i == statusIndex + 1, line.tone == p.lines[statusIndex].tone {
                return NSAttributedString(string: line.text, attributes: Self.attributes(.secondary))
            }
            return NSAttributedString(string: line.text, attributes: Self.attributes(line.tone))
        }
    }

    /// A glance line: the glyph carries the verdict's colour, and the words follow only when something needs care.
    static func marked(_ line: RowPresentation.Line, _ mark: RowPresentation.Line.Mark) -> NSAttributedString {
        let ink: NSColor = switch mark {
        case .over: overText
        case .burn: burnText
        case .calm: quietText
        }
        let text = NSMutableAttributedString(string: mark == .over ? "▲ " : mark == .burn ? "▼ " : "✓ ", attributes: [
            .font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: ink, .baselineOffset: 0.5,
        ])
        var attributes = attributes(.secondary)
        attributes[.foregroundColor] = mark == .calm ? quietText : ink
        attributes[.font] = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: line.tone == .critical ? .medium : .regular)
        text.append(NSAttributedString(string: line.text, attributes: attributes))
        return text
    }

    static func countdown(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: quietText,
        ])
    }

    struct MeasuredLine {
        let text: NSAttributedString
        let time: NSAttributedString?
        let timeWidth, width, height: CGFloat
    }

    struct Layout {
        let lines: [MeasuredLine]
        let height: CGFloat
    }

    static func measure(_ p: RowPresentation) -> Layout {
        let lines = zip(p.lines, styledLines(p)).map { item, text in
            let time = item.trailing.map(countdown)
            let timeWidth = ceil(time?.size().width ?? 0)
            let width = textWidth - (item.isDeadline ? 34 : time == nil ? 0 : timeWidth + 10)
            let rect = text.boundingRect(with: NSSize(width: width, height: 1_000),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading])
            return MeasuredLine(text: text, time: time, timeWidth: timeWidth, width: width,
                                height: ceil(rect.height) + (item.isDeadline ? 14 : 0))
        }
        let barBlock: CGFloat = p.remaining == nil ? 4 : barHeight + 9
        let height = 8 + 17 + barBlock + lines.reduce(CGFloat.zero) { $0 + $1.height + lineSpacing } + 7
        return Layout(lines: lines, height: height)
    }

    public static func height(for p: RowPresentation) -> CGFloat { measure(p).height }

    private static let glyphs = Dictionary(uniqueKeysWithValues: BrandMark.allCases.map { mark in
        let path = NSBezierPath(cgPath: mark.path(size: 14))
        path.windingRule = .evenOdd
        return (mark, path)
    })

    var appearanceKind: Appearance {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }

    /// The brand colour as the icon draws it on this appearance's bar.
    func brandInk(_ p: RowPresentation) -> NSColor { Self.srgb(p.color.allowanceColor(appearanceKind)) }

    public override func draw(_ dirtyRect: NSRect) {
        let p = presentation
        let x = Self.textX
        var y: CGFloat = 8
        plate?.draw(in: self)
        if hovering {
            NSColor.labelColor.withAlphaComponent(0.07).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 2), xRadius: 7, yRadius: 7).fill()
        }

        let ink = brandInk(p).withAlphaComponent(p.remaining == nil ? 0.45 : 1)
        let dot = NSRect(x: Self.inset + 0.5, y: y + 4.5, width: 9, height: 9)
        if let mark = p.mark {
            // Fainter when the menu bar icon doesn't draw this subscription.
            ink.withAlphaComponent(p.remaining == nil || !p.inIcon ? 0.5 : 1).setFill()
            NSGraphicsContext.saveGraphicsState()
            let place = NSAffineTransform()
            place.translateX(by: Self.inset - 2, yBy: y + 1.5)
            place.concat()
            Self.glyphs[mark]?.fill()
            NSGraphicsContext.restoreGraphicsState()
        } else if p.inIcon {
            ink.setFill()
            NSBezierPath(ovalIn: dot).fill()
        } else {
            // Hollow: this subscription is in the menu but not on the menu bar icon.
            ink.setStroke()
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.9, dy: 0.9))
            ring.lineWidth = 1.6
            ring.stroke()
        }

        let trailing = NSAttributedString(string: p.trailing, attributes: [
            .font: Self.trailingFont,
            .foregroundColor: p.remaining == nil ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ])
        let trailingWidth = ceil(trailing.size().width)
        trailing.draw(at: NSPoint(x: bounds.width - Self.inset - trailingWidth, y: y))
        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineBreakMode = .byTruncatingTail
        let title = NSMutableAttributedString(string: p.title, attributes: [
            .font: Self.titleFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: titleParagraph,
        ])
        if !p.inIcon && p.mark == nil {
            title.append(NSAttributedString(string: "  Menu only", attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor, .baselineOffset: 0.5,
            ]))
        }
        title.draw(in: NSRect(x: x, y: y, width: bounds.width - x - Self.inset - trailingWidth - 8, height: 17))
        y += 17

        if let remaining = p.remaining {
            y += 4
            drawBar(remaining: remaining, in: NSRect(x: x, y: y, width: Self.textWidth, height: Self.barHeight))
            y += Self.barHeight + 5
        } else {
            y += 4
        }

        for (item, line) in zip(p.lines, measured.lines) {
            let h = line.height
            var box = NSRect(x: x, y: y, width: line.width, height: h)
            line.time?.draw(at: NSPoint(x: bounds.width - Self.inset - line.timeWidth, y: y))
            if item.isDeadline {
                let tint = item.tone == .critical ? Self.overText : NSColor.systemOrange
                box = NSRect(x: x, y: y, width: Self.textWidth, height: h)
                tint.withAlphaComponent(0.12).setFill()
                NSBezierPath(roundedRect: box.insetBy(dx: 0, dy: 2), xRadius: 7, yRadius: 7).fill()
                if let symbol = NSImage(systemSymbolName: "hourglass", accessibilityDescription: nil) {
                    let icon = NSRect(x: x + 7, y: box.midY - 8, width: 15, height: 16)
                    let colored = symbol.withSymbolConfiguration(.init(paletteColors: [tint]))
                    (colored ?? symbol).draw(in: icon)
                }
                box = NSRect(x: x + 27, y: y + 7, width: Self.textWidth - 34, height: h - 14)
            }
            line.text.draw(with: box, options: [.usesLineFragmentOrigin, .usesFontLeading])
            y += h + Self.lineSpacing
        }
    }

    /// A neutral bar: what's left in the brand's ink on a quiet track, and the even-pace tick. The pace signal
    /// lives in the status line and its glyph, not in the bar, so green never reads as "used".
    func drawBar(remaining: Double, in rect: NSRect) {
        let p = presentation
        let track = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let differentiate = NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
        (contrast ? NSColor.secondaryLabelColor.withAlphaComponent(0.45) : NSColor.quaternaryLabelColor).setFill()
        track.fill()
        if remaining > 0 {
            NSGraphicsContext.saveGraphicsState()
            track.addClip()
            brandInk(p).withAlphaComponent(p.stale ? 0.55 : 1).setFill()
            // At least a sliver, like the icon's end mark, so 1 % left still shows.
            NSRect(x: rect.minX, y: rect.minY, width: max(rect.width * remaining, 2), height: rect.height).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        if differentiate && p.shadePosition > 0 && p.shadeOpacity > 0 {
            drawBarHatch(in: rect, alpha: min(1, p.shadeOpacity + 0.35))
        }
        if let tick = p.tick {
            let tx = rect.minX + rect.width * min(max(tick, 0), 1)
            // A notch of the menu's own background first, so the tick stays legible over any brand colour.
            NSColor.windowBackgroundColor.withAlphaComponent(0.9).setFill()
            NSBezierPath(roundedRect: NSRect(x: tx - 2, y: rect.minY - 2.5, width: 4, height: rect.height + 5),
                         xRadius: 1.5, yRadius: 1.5).fill()
            NSColor.labelColor.withAlphaComponent(contrast ? 1 : 0.85).setFill()
            NSBezierPath(roundedRect: NSRect(x: tx - 1, y: rect.minY - 2.5, width: 2, height: rect.height + 5),
                         xRadius: 1, yRadius: 1).fill()
        }
    }

    func drawBarHatch(in rect: NSRect, alpha: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).addClip()
        NSColor.labelColor.withAlphaComponent(alpha).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1
        var x = rect.minX - rect.height
        while x < rect.maxX {
            path.move(to: NSPoint(x: x, y: rect.maxY))
            path.line(to: NSPoint(x: x + rect.height, y: rect.minY))
            x += 4
        }
        path.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
}
