import AppKit
import RingBarCore

/// The top of the menu: which limits it shows, and one sentence on how they are going.
/// The profile switch is drawn here rather than with a control, so a click changes the rows without closing the menu and
/// the same code renders the README pictures.
@MainActor
public final class GlanceHeaderView: NSView, MenuPlated {
    public struct Content: Equatable {
        public var profile: ScopeFilter
        public var summary: PaceSummary

        public init(profile: ScopeFilter, summary: PaceSummary) {
            self.profile = profile
            self.summary = summary
        }
    }

    public var content: Content {
        didSet {
            guard content != oldValue else { return }
            frame.size.height = Self.height(for: content)
            setAccessibilityLabel(content.summary.title + ". " + content.summary.detail)
            needsDisplay = true
        }
    }
    public var plate: MenuPlate? { didSet { if plate != oldValue { needsDisplay = true } } }
    public var onSelect: ((ScopeFilter) -> Void)?
    private var hovered: Int? {
        didSet { if hovered != oldValue { needsDisplay = true } }
    }

    static let inset: CGFloat = 14
    static let barHeight: CGFloat = 26
    static let choices = ScopeFilter.allCases
    static let titleFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
    static let detailFont = NSFont.systemFont(ofSize: 11)
    // Eight fixed labels. Hovering changes only the segment background.
    private static let labels = choices.map { choice in
        [false, true].map { selected in
            let text = NSAttributedString(string: choice == .starred ? "★ Starred" : choice.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: selected ? .semibold : .medium),
                .foregroundColor: selected ? NSColor.labelColor : SubscriptionRowView.quietText,
            ])
            return (text, text.size())
        }
    }

    public init(content: Content) {
        self.content = content
        super.init(frame: NSRect(x: 0, y: 0, width: SubscriptionRowView.width, height: Self.height(for: content)))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(content.summary.title + ". " + content.summary.detail)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not supported") }

    public override var isFlipped: Bool { true }

    static func detail(_ content: Content) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: content.summary.detail, attributes: [
            .font: detailFont, .foregroundColor: SubscriptionRowView.quietText, .paragraphStyle: paragraph,
        ])
    }

    static var textWidth: CGFloat { SubscriptionRowView.width - 2 * inset }

    public static func height(for content: Content) -> CGFloat {
        let text = detail(content).boundingRect(with: NSSize(width: textWidth, height: 500),
                                                options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        return 6 + barHeight + 9 + 18 + 1 + ceil(text) + 7
    }

    private var bar: NSRect { NSRect(x: Self.inset, y: 6, width: bounds.width - 2 * Self.inset, height: Self.barHeight) }

    private func segment(_ index: Int) -> NSRect {
        let width = (bar.width - 4) / CGFloat(Self.choices.count)
        return NSRect(x: bar.minX + 2 + width * CGFloat(index), y: bar.minY + 2, width: width, height: bar.height - 4)
    }

    private func index(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        return Self.choices.indices.first { segment($0).contains(point) }
    }

    public override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }
    public override func mouseMoved(with event: NSEvent) { hovered = index(at: event) }
    public override func mouseExited(with event: NSEvent) { hovered = nil }
    public override func mouseUp(with event: NSEvent) {
        guard let index = index(at: event) else { return }
        choose(index)
    }

    private func choose(_ index: Int) {
        let next = Self.choices[index]
        guard next != content.profile else { return }
        onSelect?(next)
    }

    public override func draw(_ dirtyRect: NSRect) {
        plate?.draw(in: self)
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: bar, xRadius: 7, yRadius: 7).fill()
        for (i, choice) in Self.choices.enumerated() {
            let box = segment(i), selected = choice == content.profile
            if selected || hovered == i {
                NSColor.labelColor.withAlphaComponent(selected ? 0.16 : 0.06).setFill()
                NSBezierPath(roundedRect: box, xRadius: 5.5, yRadius: 5.5).fill()
            }
            let (label, size) = Self.labels[i][selected ? 1 : 0]
            label.draw(at: NSPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2))
        }
        var y = bar.maxY + 9
        NSAttributedString(string: content.summary.title, attributes: [
            .font: Self.titleFont,
            .foregroundColor: content.summary.alarming ? SubscriptionRowView.overText : NSColor.labelColor,
        ]).draw(at: NSPoint(x: Self.inset, y: y))
        y += 19
        Self.detail(content).draw(with: NSRect(x: Self.inset, y: y, width: Self.textWidth, height: bounds.height - y),
                                  options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    // MARK: Accessibility

    /// Each profile is a radio button VoiceOver can press.
    final class Choice: NSAccessibilityElement {
        weak var owner: GlanceHeaderView?
        var index = 0
        override func accessibilityPerformPress() -> Bool {
            let owner = owner, index = index
            MainActor.assumeIsolated { owner?.choose(index) }
            return true
        }
    }

    public override func accessibilityChildren() -> [Any]? {
        Self.choices.enumerated().map { i, choice in
            let element = Choice()
            element.owner = self
            element.index = i
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(.radioButton)
            element.setAccessibilityLabel(choice.title)
            element.setAccessibilityValue(choice == content.profile ? 1 : 0)
            element.setAccessibilityFrameInParentSpace(segment(i))
            return element
        }
    }
}
