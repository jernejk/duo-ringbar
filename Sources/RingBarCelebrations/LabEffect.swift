import AppKit
import MacReactions
import RingBarCore
import SpriteKit

/// A celebration that fits the lab and what happened, as an effect for MacReactions' screen overlay.
@MainActor
public final class LabEffect: ReactionEffect {
    public static let reaction = Reaction(id: CelebrationSettings.lab)
    /// Longer than any scene: each one says itself when it is over.
    public static let defaultDuration: TimeInterval = 8

    /// What to play. MacReactions makes effects without arguments, one per display, as soon as `play` is called, so the
    /// moment travels here.
    public struct Play {
        public var event: CelebrationEvent
        public var caption: CelebrationCaption
        /// The menu bar icon's middle, measured from the right edge of its screen. Every display has its own menu bar.
        public var fromRight: CGFloat
        /// The height of the menu bar.
        public var fromTop: CGFloat

        public init(event: CelebrationEvent, caption: CelebrationCaption, fromRight: CGFloat = 260, fromTop: CGFloat = 32) {
            self.event = event
            self.caption = caption
            self.fromRight = fromRight
            self.fromTop = fromTop
        }
    }

    public static var next: Play?

    private var stage: Stage?
    private var context: ReactionContext?

    public init() {}

    public static func register() { ReactionRegistry.shared.register(LabEffect.self, for: reaction) }

    /// Call when a play has ended on every display: drops its pictures.
    public static func clear() {
        next = nil
        Art.forget()
    }

    public func begin(in container: SKNode, size: CGSize, context: ReactionContext) {
        self.context = context
        guard let play = Self.next else { return }
        let stage = Stage(play.event, caption: play.caption, in: container, size: size,
                          anchor: CGPoint(x: size.width - play.fromRight, y: size.height - play.fromTop), context: context)
        Scenes.build(on: stage)
        self.stage = stage
    }

    public func update(deltaTime: TimeInterval, elapsed: TimeInterval) {
        guard let stage else { context?.finish(); return }
        stage.advance(by: deltaTime, to: elapsed)
        guard stage.isOver else { return }
        stage.close()
        self.stage = nil
        context?.finish()
    }

    public func windDown() { stage?.leave() }
}
