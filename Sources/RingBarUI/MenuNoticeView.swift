import AppKit
import RingBarCore

/// A wrapped, non-interactive line of text as wide as the subscription rows, so a long config error
/// doesn't stretch the whole menu.
@MainActor
public final class MenuNoticeView: NSView, MenuPlated {
    static let insets = NSEdgeInsets(top: 3, left: 14, bottom: 3, right: 14)
    static let font = NSFont.menuFont(ofSize: 12)

    public let text: String
    public let tone: RowPresentation.Tone
    public var plate: MenuPlate? { didSet { if plate != oldValue { needsDisplay = true } } }

    public init(text: String, tone: RowPresentation.Tone) {
        self.text = text
        self.tone = tone
        super.init(frame: NSRect(x: 0, y: 0, width: SubscriptionRowView.width, height: Self.height(for: text)))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public override var isFlipped: Bool { true }

    static var textWidth: CGFloat { SubscriptionRowView.width - insets.left - insets.right }

    static func attributes(_ tone: RowPresentation.Tone) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let color: NSColor = switch tone {
        case .secondary: SubscriptionRowView.quietText
        case .warning: .systemOrange
        case .critical: .systemRed
        case .opportunity: .systemGreen
        }
        return [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
    }

    public static func height(for text: String) -> CGFloat {
        let rect = NSAttributedString(string: text, attributes: attributes(.secondary))
            .boundingRect(with: NSSize(width: textWidth, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(rect.height) + insets.top + insets.bottom
    }

    public override func draw(_ dirtyRect: NSRect) {
        plate?.draw(in: self)
        NSAttributedString(string: text, attributes: Self.attributes(tone))
            .draw(with: NSRect(x: Self.insets.left, y: Self.insets.top, width: Self.textWidth,
                               height: bounds.height - Self.insets.top - Self.insets.bottom),
                  options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}
