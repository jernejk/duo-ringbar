import AppKit
import MacReactions
import RingBarCore
import SpriteKit

enum Ease {
    static func linear(_ t: Double) -> Double { t }
    static func into(_ t: Double) -> Double { Easing.easeInCubic(t) }
    static func out(_ t: Double) -> Double { Easing.easeOutCubic(t) }
    static func inOut(_ t: Double) -> Double { Easing.easeInOutCubic(t) }
    static func spring(_ t: Double) -> Double { Easing.springOvershoot(t) }
}

func mix(_ a: CGFloat, _ b: CGFloat, _ t: Double) -> CGFloat { a + (b - a) * CGFloat(t) }

/// One play on one display: a clock, a list of movements, and the props every scene uses.
///
/// The stage keeps its movements, so a movement must not keep the stage: take `size`, `world` and the rest out of it first.
///
/// SpriteKit's own actions don't run here. The overlay keeps its scenes paused and moves them from one clock, so that all
/// displays stay in step; every movement is therefore a function of time. It also means any frame can be drawn on its own.
@MainActor
final class Stage {
    let event: CelebrationEvent
    let caption: CelebrationCaption
    let look: LabLook
    let size: CGSize
    let random: RandomSource
    /// Reduce Motion: a still card instead of a scene.
    let still: Bool
    /// The intensity setting, 0.25…2: how much confetti.
    let amount: Double
    /// Scales a scene laid out for a 1440 × 900 screen to this one.
    let u: CGFloat
    /// Just below the menu bar icon.
    let anchor: CGPoint
    /// Everything that shakes. Captions sit on `front` and stay readable.
    let world = SKNode(), front = SKNode()
    private(set) lazy var confetti = Confetti(self)

    private struct Step {
        let start: TimeInterval, length: TimeInterval
        let ease: (Double) -> Double
        let apply: (Double) -> Void
        var done = false
    }

    private let root: SKNode
    private var steps: [Step] = []
    private var loops: [(_ delta: TimeInterval, _ time: TimeInterval) -> Void] = []
    private var time: TimeInterval = 0
    private var length: TimeInterval = 1
    private var leaving: TimeInterval?

    init(_ event: CelebrationEvent, caption: CelebrationCaption, in root: SKNode, size: CGSize, anchor: CGPoint, context: ReactionContext) {
        self.event = event
        self.caption = caption
        self.root = root
        self.size = size
        self.anchor = anchor
        look = LabLook(event.provider)
        random = context.random
        still = context.reduceMotion
        amount = context.intensity
        u = min(max(min(size.width / 1_440, size.height / 900), 0.6), 1.7)
        front.zPosition = 100
        root.addChild(world)
        root.addChild(front)
    }

    // MARK: The clock

    /// Runs `apply` from 0 to 1 (eased) between `start` and `start + length`. Without a length it runs once, with 1.
    func at(_ start: TimeInterval, for length: TimeInterval = 0, _ ease: @escaping (Double) -> Double = Ease.linear, _ apply: @escaping (Double) -> Void) {
        steps.append(Step(start: start, length: length, ease: ease, apply: apply))
    }

    func always(_ apply: @escaping (_ delta: TimeInterval, _ time: TimeInterval) -> Void) { loops.append(apply) }

    /// Ends the scene, fading what is left.
    func end(at end: TimeInterval, fade: TimeInterval = 0.45) {
        length = end
        at(end - fade, for: fade, Ease.into) { [root] in root.alpha = 1 - $0 }
    }

    func advance(by delta: TimeInterval, to elapsed: TimeInterval) {
        time = elapsed
        for i in steps.indices where !steps[i].done && elapsed >= steps[i].start {
            let step = steps[i]
            let t = step.length <= 0 ? 1 : min(1, (elapsed - step.start) / step.length)
            step.apply(t >= 1 ? 1 : step.ease(t))
            if t >= 1 { steps[i].done = true }
        }
        for loop in loops { loop(delta, elapsed) }
        confetti.advance(by: delta, to: elapsed)
        if let leaving { root.alpha = min(root.alpha, CGFloat(max(0, 1 - (elapsed - leaving) / 0.3))) }
    }

    var isOver: Bool { time >= length || leaving.map { time - $0 >= 0.3 } ?? false }

    /// Lets go of every movement and the nodes it holds. A scene must not outlive its play.
    func close() {
        steps = []
        loops = []
    }

    /// Stops early.
    func leave() { if time < length - 0.4 { leaving = time } }

    // MARK: Props

    func shade(at point: CGPoint, _ width: CGFloat, _ height: CGFloat, _ strength: Double = 0.5) {
        let node = Art.shade(CGSize(width: width, height: height), strength)
        node.position = point
        node.alpha = 0
        world.addChild(node)
        at(0, for: 0.35, Ease.out) { node.alpha = CGFloat($0) }
    }

    /// The lab, what happened, and what it means, on a card that reads on any wallpaper.
    @discardableResult
    func card(at point: CGPoint, from start: TimeInterval, _ words: CelebrationCaption? = nil) -> SKSpriteNode {
        let words = words ?? caption, u = u
        let title = Art.font(28 * u, .bold), detail = Art.font(16.5 * u, .medium)
        let a = Art.measure(words.title, title), b = Art.measure(words.detail, detail)
        let icon = 52 * u, pad = 18 * u, gap = 15 * u
        let box = CGSize(width: pad + icon + gap + max(a.width, b.width) + pad * 1.5, height: 88 * u)
        let look = look, mark = look.marks.first
        let node = Art.sprite("card \(event.provider) \(words.title)|\(words.detail)", box) { context, box in
            let shape = CGPath(roundedRect: CGRect(origin: .zero, size: box).insetBy(dx: 1, dy: 1), cornerWidth: 26 * u, cornerHeight: 26 * u, transform: nil)
            context.addPath(shape)
            context.setFillColor(RGBA(0.075, 0.075, 0.095, 0.95).cgColor)
            context.fillPath()
            context.addPath(shape)
            context.setStrokeColor(RGBA(1, 1, 1, 0.16).cgColor)
            context.setLineWidth(1.2)
            context.strokePath()
            let disc = CGRect(x: pad, y: (box.height - icon) / 2, width: icon, height: icon)
            context.setFillColor(look.tint.cgColor)
            context.fillEllipse(in: disc)
            if let mark { Art.fill(mark, in: disc.insetBy(dx: icon * 0.21, dy: icon * 0.21), look.tint.isPale ? RGBA(0.07, 0.07, 0.09) : RGBA(1, 1, 1), context) }
            let x = pad + icon + gap, middle = box.height / 2
            Art.draw(words.title, title, RGBA(1, 1, 1), at: CGPoint(x: x, y: middle - 3 * u), in: context)
            Art.draw(words.detail, detail, RGBA(1, 1, 1, 0.72), at: CGPoint(x: x, y: middle - 4 * u - b.height), in: context)
        }
        node.position = point
        node.alpha = 0
        front.addChild(node)
        at(start, for: 0.42, Ease.spring) { t in
            node.alpha = min(1, CGFloat(t) * 1.6)
            node.setScale(mix(0.72, 1, t))
        }
        return node
    }

    func shake(at start: TimeInterval, _ strength: CGFloat) {
        let world = world, reach = strength * u
        at(start, for: 0.5) { t in
            let fade = CGFloat((1 - t) * (1 - t)) * reach
            world.position = CGPoint(x: fade * CGFloat(sin(t * 38)), y: fade * CGFloat(cos(t * 31)))
        }
    }

    /// One soft blink of light, never a strobe.
    func flash(at start: TimeInterval, _ strength: CGFloat = 0.2) {
        let light = SKSpriteNode(color: .white, size: size)
        light.position = CGPoint(x: size.width / 2, y: size.height / 2)
        light.alpha = 0
        light.zPosition = 90
        world.addChild(light)
        at(start, for: 0.4, Ease.out) { light.alpha = strength * CGFloat(1 - $0) }
    }

    /// A ring that runs outwards from an impact.
    func wave(at start: TimeInterval, _ point: CGPoint, to reach: CGFloat, _ colour: RGBA) {
        let node = SKShapeNode(circleOfRadius: 100)
        node.position = point
        node.fillColor = .clear
        node.strokeColor = colour.ns
        node.lineWidth = 9
        node.alpha = 0
        node.zPosition = 4
        world.addChild(node)
        at(start, for: 0.55, Ease.out) { t in
            node.setScale(max(0.05, reach / 100 * CGFloat(t)))
            node.alpha = CGFloat(1 - t) * 0.8
        }
    }

    /// Marks that circle something, passing behind it and in front of it.
    func orbit(_ point: CGPoint, _ reach: CGSize, count: Int, from start: TimeInterval, to end: TimeInterval) {
        guard !look.marks.isEmpty else { return }
        let u = u
        for i in 0..<count {
            let coin = Art.coin(look.marks[i % look.marks.count], 46 * u, look, light: i % 2 == 1)
            coin.alpha = 0
            world.addChild(coin)
            let turn = Double(i) / Double(count) * 2 * .pi
            always { _, time in
                guard time >= start, time <= end + 0.4 else { coin.alpha = 0; return }
                let angle = turn - (time - start) * 1.9, near = -sin(angle)
                let open = Ease.out(min(1, (time - start) / 0.5))
                coin.position = CGPoint(x: point.x + reach.width * CGFloat(cos(angle) * open), y: point.y + reach.height * CGFloat(sin(angle) * open))
                coin.zPosition = near > 0 ? 6 : -2
                coin.setScale(CGFloat(0.82 + 0.26 * near))
                coin.alpha = CGFloat(min(1, (time - start) / 0.25) * max(0, min(1, (end + 0.4 - time) / 0.4)))
            }
        }
    }
}

/// RingBar's own shape: what's left of an allowance as an arc that starts at the top.
@MainActor
final class Ring {
    let node = SKNode()
    let radius: CGFloat
    private let arc = SKShapeNode()
    private let label: Bool
    private var count: SKSpriteNode?
    private let scale: CGFloat

    /// The share left, 0…1.
    var level: Double = 0 {
        didSet { draw() }
    }

    init(radius: CGFloat, width: CGFloat, _ colour: RGBA, count label: Bool = false) {
        self.radius = radius
        self.label = label
        scale = radius / 120
        let track = SKShapeNode(circleOfRadius: radius)
        track.fillColor = RGBA(0.05, 0.05, 0.07, 0.72).ns
        track.strokeColor = RGBA(1, 1, 1, 0.2).ns
        track.lineWidth = width
        node.addChild(track)
        arc.strokeColor = colour.ns
        arc.fillColor = .clear
        arc.lineWidth = width
        arc.lineCap = .round
        arc.zPosition = 1
        node.addChild(arc)
        draw()
    }

    var colour: RGBA = RGBA(1, 1, 1) {
        didSet { arc.strokeColor = colour.ns }
    }

    private func draw() {
        let path = CGMutablePath()
        if level > 0.002 {
            path.addArc(center: .zero, radius: radius, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi * CGFloat(min(level, 0.9999)), clockwise: true)
        }
        arc.path = path
        guard label else { return }
        count?.removeFromParent()
        let text = Art.text("\(Int((level * 100).rounded()))%", Art.font(33 * scale, .bold), RGBA(1, 1, 1))
        text.position = CGPoint(x: 0, y: -52 * scale)
        text.zPosition = 2
        node.addChild(text)
        count = text
    }
}

/// A character from a sheet, standing on `feet`.
@MainActor
final class Actor {
    let node: SKSpriteNode
    let sheet: Sheet
    let scale: CGFloat

    init(_ sheet: Sheet, height: CGFloat, at feet: CGPoint) {
        self.sheet = sheet
        scale = height / sheet.cell.height
        node = SKSpriteNode(texture: sheet.frames.first, size: CGSize(width: sheet.cell.width * scale, height: height))
        node.anchorPoint = CGPoint(x: 0.5, y: sheet.ground)
        node.position = feet
        node.zPosition = 2
    }

    var frame = 0 {
        didSet { if frame != oldValue, sheet.frames.indices.contains(frame) { node.texture = sheet.frames[frame] } }
    }
}

/// Confetti, part of it with the lab's marks.
@MainActor
final class Confetti {
    private struct Piece {
        let node: SKSpriteNode
        let logo: Bool
        var position: CGPoint
        var velocity: CGVector
        /// The speed it settles at. Upwards on Antigravity's side of the world.
        let settle: CGFloat
        let sway: CGFloat, rate: Double, phase: Double, turn: Double, flip: Double
        let born: TimeInterval
    }

    /// Pieces circling a point before they are let go.
    private struct Swirl {
        let node: SKSpriteNode
        let logo: Bool
        let reach: CGFloat, turn: Double, size: Double
    }

    private unowned let stage: Stage
    private var pieces: [Piece] = []
    private var time: TimeInterval = 0
    private let layer = SKNode()

    init(_ stage: Stage) {
        self.stage = stage
        layer.zPosition = 5
        stage.world.addChild(layer)
    }

    private func make(logo: Bool, near: Bool) -> SKSpriteNode {
        let random = stage.random, look = stage.look, u = stage.u
        if logo, let mark = random.pick(look.marks) {
            let size = (near ? random.cgFloat(in: 34...50) : random.cgFloat(in: 20...30)) * u
            let node = Art.coin(mark, (size / 4).rounded() * 4, look, light: random.bool(probability: 0.45))
            node.zPosition = near ? 3 : 1
            return node
        }
        let colour = random.pick(look.colours) ?? look.tint
        let shape = random.int(in: 0...3)
        let long = (near ? random.cgFloat(in: 15...26) : random.cgFloat(in: 9...15)) * u
        let box = CGSize(width: long, height: shape == 0 ? long : shape == 3 ? long * 0.28 : long * 0.55)
        // One texture per colour and shape, stretched to size.
        let texture = Art.texture("piece \(shape) \(colour.quantized)", CGSize(width: 24, height: shape == 0 ? 24 : shape == 3 ? 7 : 13)) { context, box in
            context.setFillColor(colour.withAlpha(near ? 1 : 0.86).cgColor)
            let rect = CGRect(origin: .zero, size: box)
            if shape == 0 { context.fillEllipse(in: rect) } else {
                context.addPath(CGPath(roundedRect: rect, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
                context.fillPath()
            }
        }
        let node = SKSpriteNode(texture: texture, size: box)
        node.zPosition = near ? 2 : 0
        return node
    }

    private func add(_ node: SKSpriteNode, logo: Bool, near: Bool, at point: CGPoint, _ velocity: CGVector) {
        let random = stage.random, height = stage.size.height
        let speed = height * (near ? random.cgFloat(in: 0.36...0.54) : random.cgFloat(in: 0.24...0.36))
        node.position = point
        if node.parent == nil { layer.addChild(node) }
        pieces.append(Piece(node: node, logo: logo, position: point, velocity: velocity, settle: stage.look.flow == .rise ? speed * 0.8 : -speed,
                            sway: random.cgFloat(in: 8...26) * stage.u, rate: random.double(in: 1.6...3.4), phase: random.double(in: 0...6.28),
                            turn: random.double(in: 1.5...6) * (random.bool() ? 1 : -1), flip: random.double(in: 0.5...1.3), born: time))
    }

    /// A popper: everything at once from one point, around `angle` (radians, 0 = right, π/2 = up).
    func burst(at start: TimeInterval, from point: CGPoint, count: Int, logos: Double = 0.35, angle: Double = .pi / 2, spread: Double = 2.6,
               speed: ClosedRange<CGFloat> = 500...1_500) {
        guard !stage.still else { return }
        stage.at(start) { [weak self] _ in
            guard let self else { return }
            let random = self.stage.random
            for _ in 0..<Int((Double(count) * self.stage.amount).rounded()) {
                let logo = random.bool(probability: logos), near = random.bool(probability: 0.6)
                let direction = angle + random.double(in: -spread / 2...spread / 2), force = random.cgFloat(in: speed) * self.stage.u
                self.add(self.make(logo: logo, near: near), logo: logo, near: near, at: point,
                         CGVector(dx: force * CGFloat(cos(direction)), dy: force * CGFloat(sin(direction))))
            }
        }
    }

    /// Confetti across the whole width, falling in from the top (or rising from the bottom).
    func rain(_ rate: Double, from start: TimeInterval, to end: TimeInterval, logos: Double = 0.3, above area: ClosedRange<CGFloat>? = nil) {
        guard !stage.still else { return }
        var due = 0.0
        stage.always { [weak self] delta, time in
            guard let self, time >= start, time < end else { return }
            due += delta * rate * self.stage.amount * Double(self.stage.size.width / 1_440)
            let random = self.stage.random, size = self.stage.size, rises = self.stage.look.flow == .rise
            while due >= 1 {
                due -= 1
                let logo = random.bool(probability: logos), near = random.bool()
                let x = random.cgFloat(in: area ?? 0...size.width)
                self.add(self.make(logo: logo, near: near), logo: logo, near: near, at: CGPoint(x: x, y: rises ? -40 : size.height + 40), .zero)
            }
        }
    }

    /// Pieces drawn into a spiral around a point, then thrown out of it.
    func swirl(around point: CGPoint, count: Int, reach: CGFloat, from start: TimeInterval, to end: TimeInterval, release: Bool = true) {
        guard !stage.still else { return }
        let random = stage.random
        var swirl: [Swirl] = []
        for _ in 0..<Int((Double(count) * stage.amount).rounded()) {
            let logo = random.bool(probability: 0.35)
            let node = make(logo: logo, near: random.bool(probability: 0.6))
            node.alpha = 0
            layer.addChild(node)
            swirl.append(Swirl(node: node, logo: logo, reach: reach * random.cgFloat(in: 0.7...1.35), turn: random.double(in: 0...6.28),
                               size: random.double(in: 0.8...1.1)))
        }
        stage.at(start, for: end - start) { t in
            for s in swirl {
                let r = s.reach * CGFloat(1 - t * t * t) + 6, angle = s.turn - t * 3 - t * t * t * 9
                s.node.position = CGPoint(x: point.x + r * CGFloat(cos(angle)), y: point.y + r * CGFloat(sin(angle)) * 0.86)
                s.node.zRotation = CGFloat(-angle)
                s.node.setScale(CGFloat(s.size * (1 - 0.75 * t * t * t)))
                s.node.alpha = CGFloat(min(1, t * 5))
            }
        }
        stage.at(end) { [weak self] _ in
            for s in swirl {
                guard let self, release else { s.node.removeFromParent(); continue }
                let direction = random.double(in: 0...6.28), force = random.cgFloat(in: 500...1_500) * self.stage.u
                self.add(s.node, logo: s.logo, near: true, at: point, CGVector(dx: force * CGFloat(cos(direction)), dy: force * CGFloat(sin(direction))))
            }
        }
    }

    func advance(by delta: TimeInterval, to elapsed: TimeInterval) {
        time = elapsed
        let blend = CGFloat(1 - exp(-1.9 * delta)), height = stage.size.height
        for i in pieces.indices {
            pieces[i].velocity.dy += (pieces[i].settle - pieces[i].velocity.dy) * blend
            pieces[i].velocity.dx -= pieces[i].velocity.dx * blend
            pieces[i].position.x += pieces[i].velocity.dx * CGFloat(delta)
            pieces[i].position.y += pieces[i].velocity.dy * CGFloat(delta)
            let p = pieces[i], age = elapsed - p.born
            p.node.position = CGPoint(x: p.position.x + p.sway * CGFloat(sin(p.rate * age + p.phase) * min(1, age)), y: p.position.y)
            let flip = cos(p.flip * age * 2 * .pi + p.phase)
            if p.logo {
                // A mark turns like a coin but is never mirrored.
                p.node.zRotation = CGFloat(sin(age * p.rate * 0.7 + p.phase) * 0.4)
                p.node.xScale = CGFloat(0.3 + 0.7 * abs(flip))
                p.node.yScale = 1
            } else {
                p.node.zRotation = CGFloat(p.turn * age + p.phase)
                p.node.xScale = CGFloat(flip)
                p.node.yScale = 1
            }
        }
        pieces.removeAll { p in
            guard p.settle < 0 ? p.position.y < -60 : p.position.y > height + 60 else { return false }
            p.node.removeFromParent()
            return true
        }
    }
}
