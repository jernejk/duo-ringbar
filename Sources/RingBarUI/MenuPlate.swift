import AppKit

/// RingBar's own part of the menu sits on a plate. The menu is glass: over a dark window a light menu turns mid-grey, and
/// small coloured text on it is hard to read.
public struct MenuPlate: Equatable, Sendable {
    /// Whether the plate begins or ends at this view, so its corners there are round.
    public var top: Bool, bottom: Bool

    static let inset: CGFloat = 5
    static let radius: CGFloat = 10

    /// One plate under views that follow each other without a gap.
    @MainActor
    public static func join(_ views: [any MenuPlated]) {
        for (i, view) in views.enumerated() { view.plate = MenuPlate(top: i == 0, bottom: i == views.count - 1) }
    }

    /// Draws this view's piece. The view must be flipped.
    @MainActor
    func draw(in view: NSView) {
        var box = view.bounds.insetBy(dx: Self.inset, dy: 0)
        // An open end runs past the edge, where the next view carries on.
        if !top { box = NSRect(x: box.minX, y: box.minY - 2 * Self.radius, width: box.width, height: box.height + 2 * Self.radius) }
        if !bottom { box.size.height += 2 * Self.radius }
        NSGraphicsContext.saveGraphicsState()
        view.bounds.clip()
        NSColor.controlBackgroundColor.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.9 : 0.5).setFill()
        NSBezierPath(roundedRect: box, xRadius: Self.radius, yRadius: Self.radius).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

@MainActor
public protocol MenuPlated: NSView {
    var plate: MenuPlate? { get set }
}
