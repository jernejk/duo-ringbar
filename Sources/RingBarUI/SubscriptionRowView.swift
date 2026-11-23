import AppKit
import RingBarCore

@MainActor
public final class SubscriptionRowView: NSView {
    public static let width: CGFloat = 320
    static let inset: CGFloat = 14
    static let textX: CGFloat = 30
    static let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let trailingFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    static let lineFont = NSFont.systemFont(ofSize: 11)
    static let barHeight: CGFloat = 6
    static let lineSpacing: CGFloat = 2

    public var presentation: RowPresentation {
        didSet {
            guard presentation != oldValue else { return }
            frame.size.height = Self.height(for: presentation)
            setAccessibilityLabel(presentation.accessibilityLabel)
            needsDisplay = true
        }
    }

    public init(presentation: RowPresentation) {
        self.presentation = presentation
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.height(for: presentation)))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(presentation.accessibilityLabel)
        setAccessibilityHelp("The bar is allowance left. The tick marks where an on-pace week would be.")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public override var isFlipped: Bool { true }

    static var textWidth: CGFloat { width - textX - inset }

    static func attributes(_ tone: RowPresentation.Tone) -> [NSAttributedString.Key: Any] {
        let color: NSColor = switch tone {
        case .secondary: .secondaryLabelColor
        case .warning: .systemOrange
        case .critical: .systemRed
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        return [.font: lineFont, .foregroundColor: color, .paragraphStyle: paragraph]
    }

    static func lineHeight(_ line: RowPresentation.Line) -> CGFloat {
        let rect = NSAttributedString(string: line.text, attributes: attributes(line.tone))
            .boundingRect(with: NSSize(width: textWidth, height: 1_000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(rect.height)
    }

    public static func height(for p: RowPresentation) -> CGFloat {
        let barBlock: CGFloat = p.remaining == nil ? 4 : barHeight + 8
        return 8 + 17 + barBlock + p.lines.reduce(0) { $0 + lineHeight($1) + lineSpacing } + 6
    }

    public override func draw(_ dirtyRect: NSRect) {
        let p = presentation
        let x = Self.textX
        var y: CGFloat = 8

        NSColor(srgbRed: p.color.r, green: p.color.g, blue: p.color.b, alpha: p.remaining == nil ? 0.45 : 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: Self.inset, y: y + 4.5, width: 9, height: 9)).fill()

        let trailing = NSAttributedString(string: p.trailing, attributes: [
            .font: Self.trailingFont,
            .foregroundColor: p.remaining == nil ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ])
        let trailingWidth = ceil(trailing.size().width)
        trailing.draw(at: NSPoint(x: bounds.width - Self.inset - trailingWidth, y: y))
        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: p.title, attributes: [
            .font: Self.titleFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: titleParagraph,
        ]).draw(in: NSRect(x: x, y: y, width: bounds.width - x - Self.inset - trailingWidth - 8, height: 17))
        y += 17

        if let remaining = p.remaining {
            y += 4
            drawBar(remaining: remaining, in: NSRect(x: x, y: y, width: Self.textWidth, height: Self.barHeight))
            y += Self.barHeight + 4
        } else {
            y += 4
        }

        for line in p.lines {
            let h = Self.lineHeight(line)
            NSAttributedString(string: line.text, attributes: Self.attributes(line.tone))
                .draw(with: NSRect(x: x, y: y, width: Self.textWidth, height: h), options: [.usesLineFragmentOrigin, .usesFontLeading])
            y += h + Self.lineSpacing
        }
    }

    func drawBar(remaining: Double, in rect: NSRect) {
        let p = presentation
        let track = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let differentiate = NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
        (contrast ? NSColor.secondaryLabelColor.withAlphaComponent(0.45) : NSColor.quaternaryLabelColor).setFill()
        track.fill()
        if p.shadePosition > 0 && p.shadeOpacity > 0 {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let shade = Shade.color(position: p.shadePosition, opacity: p.shadeOpacity,
                                    palette: Palette.forAppearance(dark ? .dark : .light, monochrome: false,
                                                                   increaseContrast: contrast))
            NSColor(srgbRed: shade.r, green: shade.g, blue: shade.b, alpha: shade.a).setFill()
            track.fill()
        }
        if remaining > 0 {
            NSGraphicsContext.saveGraphicsState()
            track.addClip()
            NSColor(srgbRed: p.color.r, green: p.color.g, blue: p.color.b, alpha: p.stale ? 0.55 : 1).setFill()
            NSRect(x: rect.minX, y: rect.minY, width: rect.width * remaining, height: rect.height).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        if differentiate && p.shadePosition > 0 && p.shadeOpacity > 0 {
            drawBarHatch(in: rect, alpha: min(1, p.shadeOpacity + 0.35))
        }
        if let tick = p.tick {
            let tx = rect.minX + rect.width * min(max(tick, 0), 1)
            let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            (contrast ? NSColor.labelColor : NSColor.labelColor.withAlphaComponent(0.8)).setFill()
            NSBezierPath(roundedRect: NSRect(x: tx - 1, y: rect.minY - 2, width: contrast ? 2.5 : 2, height: rect.height + 4),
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
