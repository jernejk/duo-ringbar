import AppKit
import RingBarCore

@MainActor
public final class SubscriptionRowView: NSView {
    public static let width: CGFloat = 354
    static let inset: CGFloat = 14
    static let textX: CGFloat = 30
    static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let trailingFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    static let lineFont = NSFont.systemFont(ofSize: 11)
    static let barHeight: CGFloat = 4
    static let lineSpacing: CGFloat = 1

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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public override var isFlipped: Bool { true }

    static var textWidth: CGFloat { width - textX - inset }

    static func attributes(_ tone: RowPresentation.Tone) -> [NSAttributedString.Key: Any] {
        let color: NSColor = switch tone {
        case .secondary: .secondaryLabelColor
        case .warning: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .systemOrange : NSColor(srgbRed: 0.57, green: 0.25, blue: 0.015, alpha: 1) }
        case .critical: .systemRed
        case .opportunity: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.68, green: 0.89, blue: 0.43, alpha: 1)
            : NSColor(srgbRed: 0.19, green: 0.43, blue: 0.07, alpha: 1) }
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

        NSColor(srgbRed: p.color.r, green: p.color.g, blue: p.color.b, alpha: p.color.a * (p.remaining == nil ? 0.45 : 1)).setFill()
        NSBezierPath(ovalIn: NSRect(x: Self.inset, y: y + 4.5, width: 9, height: 9)).fill()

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
        if !p.inIcon {
            title.append(NSAttributedString(string: "   Menu only", attributes: [
                .font: Self.lineFont, .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        title.draw(in: NSRect(x: x, y: y, width: bounds.width - x - Self.inset - trailingWidth - 8, height: 17))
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
        NSColor.quaternaryLabelColor.setFill()
        track.fill()
        let burn = p.burnOpacity > 0
        if burn || (p.shadePosition > 0 && p.shadeOpacity > 0) {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let shade = Shade.indicator(burn: burn, position: burn ? p.burnPosition : p.shadePosition,
                                        opacity: burn ? p.burnOpacity : p.shadeOpacity, appearance: dark ? .dark : .light)
            let color = NSColor(srgbRed: shade.r, green: shade.g, blue: shade.b, alpha: shade.a)
            color.withAlphaComponent(0.55).setFill()
            track.fill()
            color.setFill()
            let mark = NSBezierPath()
            let sign: CGFloat = burn ? 1 : -1
            mark.move(to: NSPoint(x: Self.inset + 4.5, y: rect.midY + sign * 3))
            mark.line(to: NSPoint(x: Self.inset + 1, y: rect.midY - sign * 2.5))
            mark.line(to: NSPoint(x: Self.inset + 8, y: rect.midY - sign * 2.5))
            mark.close()
            mark.fill()
        }
        if remaining > 0 {
            NSGraphicsContext.saveGraphicsState()
            track.addClip()
            NSColor(srgbRed: p.color.r, green: p.color.g, blue: p.color.b, alpha: p.color.a * (p.stale ? 0.55 : 1)).setFill()
            NSRect(x: rect.minX, y: rect.minY, width: rect.width * remaining, height: rect.height).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        if let tick = p.tick {
            let tx = rect.minX + rect.width * min(max(tick, 0), 1)
            NSColor.labelColor.withAlphaComponent(0.8).setFill()
            NSBezierPath(roundedRect: NSRect(x: tx - 1, y: rect.minY - 2, width: 2, height: rect.height + 4),
                         xRadius: 1, yRadius: 1).fill()
        }
    }
}
