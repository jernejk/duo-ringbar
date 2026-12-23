import CoreGraphics
import RingBarCore
import SpriteKit

/// Claude's critter and its big red button. They are all squares, so they are drawn here instead of cut from a picture:
/// crisp at any size, and every pose lines up with the next one. All measures are in dots of the pixel art.
@MainActor
enum Critter {
    enum Arm { case side, low, up, reach, press }
    enum Eyes { case open, right, happy, shut, wink }

    struct Pose {
        var legs: CGFloat = 3
        var body = CGSize(width: 17, height: 9)
        var left = Arm.side, right = Arm.side
        var eyes = Eyes.open
        var asleep = false
    }

    static let cell = CGSize(width: 39, height: 26)
    static let columns = 4

    /// The frames of `Sheet.critter`: idle, crouch, jump, cheer, arm over the button, pressing it, asleep, winking, holding an
    /// umbrella, soaked.
    static let poses = [
        Pose(),
        Pose(legs: 1, body: CGSize(width: 19, height: 7), left: .low, right: .low),
        Pose(legs: 2, left: .up, right: .up),
        Pose(left: .up, right: .up, eyes: .happy),
        Pose(right: .reach, eyes: .right),
        Pose(right: .press, eyes: .right),
        Pose(legs: 1, body: CGSize(width: 19, height: 8), left: .low, right: .low, eyes: .shut, asleep: true),
        Pose(right: .up, eyes: .wink),
        Pose(right: .up),
        Pose(legs: 1, body: CGSize(width: 19, height: 7), left: .low, right: .low, eyes: .shut),
    ]

    private static let ink = RGBA(0.055, 0.05, 0.07)

    /// Draws one pose with its feet on the bottom edge.
    static func draw(_ pose: Pose, in context: CGContext) {
        let skin = pose.asleep ? RGBA(0.70, 0.37, 0.26) : RGBA(0.90, 0.47, 0.32)
        let light = pose.asleep ? RGBA(0.76, 0.43, 0.31) : RGBA(0.97, 0.61, 0.45), dark = pose.asleep ? RGBA(0.58, 0.29, 0.20) : RGBA(0.74, 0.35, 0.23)
        let body = CGRect(x: (cell.width - pose.body.width) / 2, y: 1 + pose.legs, width: pose.body.width, height: pose.body.height)
        let step = (body.width - 2) / 3
        let legs = (0..<4).map { CGRect(x: body.minX + (CGFloat($0) * step).rounded(), y: 1, width: 2, height: pose.legs + 1) }
        let arms = parts(pose.right, body) + parts(pose.left, body).map { CGRect(x: cell.width - $0.maxX, y: $0.minY, width: $0.width, height: $0.height) }
        outlined(legs + arms + [body], skin, in: context)
        // A little light from above.
        fill([CGRect(x: body.minX, y: body.maxY - 1, width: body.width, height: 1)], light, in: context)
        fill([CGRect(x: body.minX, y: body.minY, width: body.width, height: 1)], dark, in: context)

        let left = body.minX + (body.width - 9) / 2, y = body.minY + (body.height / 2).rounded(.down) - 1
        func open(_ x: CGFloat) -> [CGRect] { [CGRect(x: x, y: y, width: 2, height: 3)] }
        func shut(_ x: CGFloat) -> [CGRect] { [CGRect(x: x - 1, y: y, width: 4, height: 1)] }
        func happy(_ x: CGFloat) -> [CGRect] {
            [CGRect(x: x - 1, y: y, width: 1, height: 1), CGRect(x: x, y: y + 1, width: 2, height: 1), CGRect(x: x + 2, y: y, width: 1, height: 1)]
        }
        let eyes = switch pose.eyes {
        case .open: open(left) + open(left + 7)
        case .right: open(left + 1) + open(left + 8)
        case .happy: happy(left) + happy(left + 7)
        case .shut: shut(left) + shut(left + 7)
        case .wink: open(left) + shut(left + 7)
        }
        fill(eyes, ink, in: context)
    }

    /// A right arm. The left one is its mirror image.
    private static func parts(_ arm: Arm, _ body: CGRect) -> [CGRect] {
        func part(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: body.maxX + x, y: body.minY + y, width: width, height: height)
        }
        return switch arm {
        case .side: [part(0, 2, 3, 4)]
        case .low: [part(0, 0, 3, 3)]
        case .up: [part(0, 5, 2, 3), part(1, 7, 3, 3), part(2, 9, 3, 4)]
        case .reach: [part(0, 5, 2, 3), part(1, 7, 3, 3), part(3, 10, 6, 3)]
        case .press: [part(0, 5, 4, 3), part(3, 6, 6, 3)]
        }
    }

    /// The button, 14 dots wide, standing on the same ground. Its middle is `buttonOffset` dots right of the critter's.
    static let button = CGSize(width: 14, height: 14)
    static let buttonOffset: CGFloat = 16

    static func drawButton(pressed: Bool, in context: CGContext) {
        let stand = CGRect(x: 2, y: 1, width: 10, height: 6), band = CGRect(x: 1, y: 7, width: 12, height: 2)
        let dome = pressed ? [CGRect(x: 3, y: 9, width: 8, height: 1)] : [CGRect(x: 3, y: 9, width: 8, height: 2), CGRect(x: 4, y: 11, width: 6, height: 1)]
        outlined(dome, RGBA(0.90, 0.10, 0.12), in: context)
        if !pressed { fill([CGRect(x: 5, y: 10, width: 2, height: 1), CGRect(x: 5, y: 11, width: 1, height: 1)], RGBA(1, 0.66, 0.62), in: context) }
        outlined([stand], RGBA(0.36, 0.36, 0.40), in: context)
        fill([CGRect(x: 10, y: 1, width: 2, height: 6)], RGBA(0.26, 0.26, 0.30), in: context)
        outlined([band], RGBA(1, 0.80, 0.12), in: context)
        fill((0..<3).flatMap { [CGRect(x: 2 + CGFloat($0) * 4, y: 7, width: 2, height: 1), CGRect(x: 3 + CGFloat($0) * 4, y: 8, width: 2, height: 1)] }, ink, in: context)
    }

    /// Open, seen from the side, with its handle at the bottom.
    static let umbrella = CGSize(width: 35, height: 24)
    /// How high the hand holds it.
    static let umbrellaGrip: CGFloat = 4

    static func drawUmbrella(in context: CGContext) {
        let middle = umbrella.width / 2
        outlined([CGRect(x: 17, y: 2, width: 1, height: 14), CGRect(x: 18, y: 1, width: 3, height: 1), CGRect(x: 20, y: 2, width: 1, height: 1)], RGBA(0.80, 0.76, 0.70), in: context)
        // The rows of the dome from its rim up, and a scalloped rim below them.
        let rows = [33, 33, 31, 29, 25, 19, 11].enumerated().map { CGRect(x: middle - CGFloat($1) / 2, y: 14 + CGFloat($0), width: CGFloat($1), height: 1) }
        let rim = (0..<3).map { CGRect(x: 1 + CGFloat($0) * 12, y: 13, width: 9, height: 1) }
        outlined(rows + rim + [CGRect(x: 17, y: 21, width: 1, height: 1)], RGBA(0.94, 0.93, 0.89), in: context)
        // Panels in Claude's colour that narrow towards the top.
        fill(rows.enumerated().flatMap { i, row in
            [CGRect(x: row.minX, y: row.minY, width: (row.width * 0.27).rounded(), height: 1), CGRect(x: row.maxX - (row.width * 0.27).rounded(), y: row.minY, width: (row.width * 0.27).rounded(), height: 1),
             CGRect(x: middle - (row.width * 0.13).rounded() - 0.5, y: row.minY, width: (row.width * 0.13).rounded() * 2 + 1, height: 1)]
        }, RGBA(0.85, 0.40, 0.26), in: context)
        fill([CGRect(x: 1, y: 13, width: 9, height: 1), CGRect(x: 13, y: 13, width: 9, height: 1), CGRect(x: 25, y: 13, width: 9, height: 1)], RGBA(0.70, 0.31, 0.20), in: context)
    }

    /// Blocks that touch become one shape with one outline, its corners cut.
    private static func outlined(_ blocks: [CGRect], _ colour: RGBA, in context: CGContext) {
        fill(blocks.flatMap { [$0.insetBy(dx: -1, dy: 0), $0.insetBy(dx: 0, dy: -1)] }, ink, in: context)
        fill(blocks, colour, in: context)
    }

    private static func fill(_ blocks: [CGRect], _ colour: RGBA, in context: CGContext) {
        context.setFillColor(colour.cgColor)
        context.fill(blocks)
    }
}
