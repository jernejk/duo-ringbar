import AppKit
import RingBarCore
import SpriteKit

/// Over pace: it rains across the whole screen, on every lab in its own way. Far over pace is the same weather as a storm.
extension Scenes {
    static func weather(_ s: Stage) {
        switch s.event.provider {
        case .claude: umbrella(s)
        case .codex: tokenRain(s)
        case .copilot: squares(s)
        case .antigravity: upsideDown(s)
        case .grok: blackHole(s)
        default: shower(s)
        }
        s.end(at: length(s))
    }

    private static func length(_ s: Stage) -> TimeInterval { s.event.far ? 6 : 5 }
    /// When the rain stops, so the last drops are down before the scene fades.
    private static func dry(_ s: Stage) -> TimeInterval { length(s) - 0.9 }

    // MARK: The labs

    /// Claude's critter has an umbrella. In a storm it doesn't have it for long.
    private static func umbrella(_ s: Stage) {
        let u = s.u, far = s.event.far, card = forecast(s, at: CGPoint(x: s.size.width / 2, y: s.size.height * 0.37))
        let feet = CGPoint(x: card.position.x - 40 * u, y: card.position.y + card.size.height / 2 - 3 * u)
        clouds(s)
        let critter = Actor(.critter, height: 240 * u, at: feet)
        critter.node.zPosition = 101
        critter.node.alpha = 0
        s.front.addChild(critter.node)
        s.at(0.15) { _ in critter.node.alpha = 1 }
        hop(s, critter, from: CGPoint(x: feet.x - 420 * u, y: feet.y - 330 * u), to: feet, height: 420 * u, at: 0.25, for: 0.55, landing: 8)

        let dot = critter.scale, grip = CGPoint(x: feet.x + 12 * dot, y: feet.y + 15 * dot), lean = 0.26
        let shelter = SKSpriteNode(texture: Art.pixels("umbrella", Critter.umbrella) { Critter.drawUmbrella(in: $0) },
                                   size: CGSize(width: Critter.umbrella.width * dot, height: Critter.umbrella.height * dot))
        shelter.anchorPoint = CGPoint(x: 0.5, y: Critter.umbrellaGrip / Critter.umbrella.height)
        shelter.position = grip
        shelter.zPosition = 102
        shelter.alpha = 0
        s.front.addChild(shelter)
        s.at(0.85, for: 0.32, Ease.spring) { t in
            shelter.alpha = min(1, CGFloat(t) * 3)
            shelter.xScale = mix(0.12, 1, t)
            shelter.yScale = mix(0.7, 1, t)
        }
        let gust = 2.7, length = length(s)
        s.always { _, time in
            guard !far || time < gust else { return }
            let nervous = far ? min(1, max(0, (time - 1.4) / 1.2)) : 0
            shelter.zRotation = lean + CGFloat(0.03 * sin(time * 3) + 0.09 * nervous * sin(time * 17))
        }
        if far {
            // The gust turns it inside out and takes it along. What is left is a wet critter.
            s.at(gust, for: 0.16) { t in
                shelter.yScale = mix(1, -0.55, t)
                shelter.zRotation = lean - 0.5 * CGFloat(t)
            }
            s.at(gust + 0.16, for: 1.3, Ease.into) { t in
                shelter.position = CGPoint(x: grip.x + 980 * u * CGFloat(t), y: grip.y + 260 * u * CGFloat(t) + 70 * u * CGFloat(sin(t * 7)))
                shelter.zRotation = lean - 0.5 - 7 * CGFloat(t)
            }
            s.at(gust + 0.1) { _ in critter.frame = 9 }
            s.always { _, time in
                guard time > gust + 0.4 else { return }
                critter.node.position.x = feet.x + 2.5 * u * CGFloat(sin(time * 40))
            }
        } else {
            s.at(length - 1.1) { _ in critter.frame = 7 }
        }
        let reach = Critter.umbrella.width * dot / 2, middle = grip.x - 4.5 * dot, top = grip.y + 15 * dot, head = feet.y + 13 * dot
        pour(s, wind: { time in far ? (time < gust - 0.3 ? 0.12 : 0.34) : 0.04 }) { x, time in
            if time > 1, !far || time < gust {
                let off = abs(x - middle) / reach
                if off < 1 { return top - 6 * dot * off * off }
            }
            return abs(x - feet.x) < 9.5 * dot && time > 0.9 ? head - (far && time > gust ? 5 * dot : 0) : nil
        }
    }

    /// Codex: it rains code, and the terminal has something to say about it.
    private static func tokenRain(_ s: Stage) {
        let u = s.u, far = s.event.far, card = forecast(s, at: CGPoint(x: s.size.width / 2, y: s.size.height * 0.37))
        clouds(s)
        let words = far ? " flood warning" : " slow down?"
        let middle = CGPoint(x: card.position.x, y: card.position.y + 150 * u), box = CGSize(width: 610 * u, height: 124 * u)
        let window = Art.sprite("terminal", box) { context, box in
            let shape = CGPath(roundedRect: CGRect(origin: .zero, size: box).insetBy(dx: 1, dy: 1), cornerWidth: 18 * u, cornerHeight: 18 * u, transform: nil)
            context.addPath(shape)
            context.setFillColor(RGBA(0.04, 0.05, 0.06, 0.96).cgColor)
            context.fillPath()
            context.addPath(shape)
            context.setStrokeColor(RGBA(1, 1, 1, 0.18).cgColor)
            context.strokePath()
            for (i, colour) in [RGBA(1, 0.37, 0.34), RGBA(1, 0.74, 0.18), RGBA(0.16, 0.79, 0.25)].enumerated() {
                context.setFillColor(colour.cgColor)
                context.fillEllipse(in: CGRect(x: 18 * u + CGFloat(i) * 20 * u, y: box.height - 28 * u, width: 12 * u, height: 12 * u))
            }
        }
        window.position = middle
        window.zPosition = 5
        window.alpha = 0
        s.world.addChild(window)
        s.at(0.4, for: 0.42, Ease.spring) { t in
            window.alpha = min(1, CGFloat(t) * 1.6)
            window.setScale(mix(0.72, 1, t))
        }
        type(s, [("codex:", RGBA(hex: "#2BD9AE")!), (words, RGBA(0.94, 0.94, 0.96))], at: CGPoint(x: middle.x, y: middle.y - 12 * u), from: 1.1)
        let random = s.random, signs = Array("01{}<>/=;$_+#*").map(String.init)
        let streams = (0..<10).map { i in (0..<(4 + i % 5)).map { _ in random.pick(signs) ?? "0" } }
        let roof = middle.y + box.height / 2
        pour(s, rate: far ? 0.4 : 0.55, pace: 0.62, make: { near in
            let i = random.int(in: 0...9), size = (near ? 24 : 15) * u, line = size * 1.12, signs = streams[i]
            return Art.sprite("stream \(i) \(near)", CGSize(width: size, height: line * CGFloat(signs.count))) { context, _ in
                let font = Art.font(size, .bold, .monospaced)
                for (row, sign) in signs.enumerated() {
                    // The lowest one leads and shines; the others trail off behind it.
                    let fade = 1 - Double(row) / Double(signs.count), colour = row == 0 ? RGBA(0.86, 1, 0.95) : RGBA(hex: "#2BD9AE")!
                    Art.draw(sign, font, colour.withAlpha(fade * (near ? 1 : 0.6)), at: CGPoint(x: size * 0.2, y: CGFloat(row) * line), in: context)
                }
            }
        }) { x, time in time > 0.7 && abs(x - middle.x) < box.width / 2 ? roof : nil }
    }

    /// GitHub Copilot: a month's worth of squares comes down at once.
    private static func squares(_ s: Stage) {
        let u = s.u, far = s.event.far, card = forecast(s, at: CGPoint(x: s.size.width / 2, y: s.size.height * 0.35))
        clouds(s)
        let feet = CGPoint(x: card.position.x - 215 * u, y: card.position.y + card.size.height / 2 - 4 * u)
        let pilot = Actor(.copilot, height: 270 * u, at: feet)
        pilot.node.zPosition = 6
        pilot.node.alpha = 0
        s.world.addChild(pilot.node)
        s.at(0.2, for: 0.4, Ease.spring) { t in
            pilot.node.setScale(mix(0.5, 1, t))
            pilot.node.alpha = min(1, CGFloat(t) * 1.6)
        }
        for (time, frame) in far ? [(1.5, 1), (2.7, 2), (2.9, 3), (3.6, 4), (4.1, 5), (4.6, 3)] : [(1.9, 1)] { s.at(time) { _ in pilot.frame = frame } }
        if far { s.shake(at: 2.9, 7) }

        // The month from left to right. A tick shows how much of it has gone by.
        let columns = 15, rows = 7, cell = 23 * u, step = 28 * u, left = feet.x + 145 * u, bottom = feet.y + 26 * u
        let board = CGSize(width: step * CGFloat(columns) + 22 * u, height: step * CGFloat(rows) + 22 * u)
        let panel = Art.sprite("squares", board) { context, box in
            context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: box), cornerWidth: 14 * u, cornerHeight: 14 * u, transform: nil))
            context.setFillColor(RGBA(0.05, 0.067, 0.09, 0.95).cgColor)
            context.fillPath()
            context.setFillColor(RGBA(1, 1, 1, 0.08).cgColor)
            for x in 0..<columns { for y in 0..<rows {
                context.addPath(CGPath(roundedRect: CGRect(x: 13.5 * u + CGFloat(x) * step, y: 13.5 * u + CGFloat(y) * step, width: cell, height: cell), cornerWidth: 4 * u, cornerHeight: 4 * u, transform: nil))
            } }
            context.fillPath()
        }
        panel.anchorPoint = .zero
        panel.position = CGPoint(x: left - 11 * u, y: bottom - 11 * u)
        panel.zPosition = 5
        panel.alpha = 0
        s.world.addChild(panel)
        s.at(0.3, for: 0.35, Ease.out) { panel.alpha = CGFloat($0) }
        let greens = ["#0E4429", "#006D32", "#26A641", "#39D353"].compactMap { RGBA(hex: $0) }
        let count = Int((Double(columns * rows) * min(1, s.event.usedBefore)).rounded()), last = dry(s) - 0.7, random = s.random, height = s.size.height
        for i in 0..<count {
            let colour = random.pick(far ? Array(greens.dropFirst()) : greens) ?? greens[2]
            let node = Art.sprite("square \(colour.quantized)", CGSize(width: cell, height: cell)) { context, box in
                context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: box), cornerWidth: 4 * u, cornerHeight: 4 * u, transform: nil))
                context.setFillColor(colour.cgColor)
                context.fillPath()
            }
            let slot = CGPoint(x: left + CGFloat(i / rows) * step + step / 2, y: bottom + CGFloat(i % rows) * step + step / 2)
            node.position = CGPoint(x: slot.x, y: height + 60 * u)
            node.zPosition = 5.5
            s.world.addChild(node)
            s.at(0.6 + (last - 0.6) * Double(i) / Double(max(1, count)), for: 0.55, Ease.into) { node.position.y = mix(height + 60 * u, slot.y, $0) }
        }
        let roof = panel.position.y + board.height, head = feet.y + 235 * u
        pour(s, wind: { _ in far ? 0.16 : 0.03 }) { x, time in
            guard time > 0.6 else { return nil }
            if x > panel.position.x, x < panel.position.x + board.width { return roof }
            return abs(x - feet.x) < 78 * u ? head : nil
        }
    }

    /// Antigravity: the clouds are on the floor and it rains towards the ceiling.
    private static func upsideDown(_ s: Stage) {
        let u = s.u, far = s.event.far, rest = CGPoint(x: s.size.width / 2, y: s.size.height * 0.6), card = forecast(s, at: rest)
        clouds(s, onFloor: true)
        // The rain lifts the card a little, and a storm lifts it a lot.
        let lift = (far ? 120 : 26) * u, length = length(s)
        s.always { _, time in
            let risen = Ease.inOut(min(1, max(0, (time - 1) / (length - 2))))
            card.position.y = rest.y + lift * CGFloat(risen) + 7 * u * CGFloat(sin(time * 2.4))
            if far { card.zRotation = 0.022 * CGFloat(sin(time * 6) * risen) }
        }
        let half = card.size.width / 2, colours = s.look.colours, random = s.random
        pour(s, up: true, make: { near in drop(random.pick(colours) ?? RGBA(1, 1, 1), near: near, random.cgFloat(in: 0.8...1.2) * u) }) { x, time in
            guard time > 0.7 else { return nil }
            // The pace plate hangs below the card and is a little narrower.
            let off = abs(x - rest.x)
            return off < 235 * u ? card.position.y - 122 * u : off < half ? card.position.y - 46 * u : nil
        }
    }

    /// Grok: nothing falls. It all goes round, and in.
    private static func blackHole(_ s: Stage) {
        let u = s.u, far = s.event.far, size = s.size, middle = CGPoint(x: size.width / 2, y: size.height * 0.62), random = s.random
        dim(s)
        forecast(s, at: CGPoint(x: middle.x, y: size.height * 0.28))
        let hole = SKNode(), radius = 104 * u
        hole.position = middle
        hole.zPosition = 3
        s.world.addChild(hole)
        for (reach, alpha) in [(1.5, 0.05), (1.32, 0.09), (1.18, 0.16), (1.07, 0.9)] {
            let glow = SKShapeNode(circleOfRadius: radius * reach)
            glow.fillColor = RGBA(0.9, 0.93, 1, alpha).ns
            glow.strokeColor = .clear
            hole.addChild(glow)
        }
        let dark = SKShapeNode(circleOfRadius: radius)
        dark.fillColor = .black
        dark.strokeColor = .clear
        dark.zPosition = 1
        hole.addChild(dark)
        if let mark = s.look.marks.first {
            let glyph = Art.glyph(mark, 92 * u, RGBA(1, 1, 1))
            glyph.zPosition = 2
            hole.addChild(glyph)
        }
        let feast = 2.8, end = length(s)
        s.at(0, for: 0.5, Ease.spring) { hole.setScale(mix(0.05, 1, $0)) }
        s.always { _, time in
            guard time > 0.5 else { return }
            let grown = far ? 0.3 * Ease.inOut(min(1, max(0, (time - 1) / 3))) : 0
            hole.setScale(CGFloat(1 + grown + 0.012 * sin(time * 9)))
        }
        if far {
            s.shake(at: feast, 12)
            s.wave(at: feast, middle, to: 720 * u, s.look.tint)
        }
        let count = Int((far ? 300 : 150) * s.amount), wide = max(size.width, size.height) * 0.62
        for _ in 0..<count {
            let logo = random.bool(probability: 0.05), near = random.bool(probability: 0.4)
            let node = logo ? Art.coin(s.look.marks.first, 26 * u, s.look) : drop(random.pick([RGBA(1, 1, 1), RGBA(0.78, 0.82, 0.9), RGBA(0.11, 0.61, 0.94)]) ?? RGBA(1, 1, 1), near: near, u * 1.25)
            let life = random.double(in: far ? 0.9...1.7 : 1.6...2.8), phase = random.double(in: 0...1), turn = random.double(in: 0...6.28), start = wide * random.cgFloat(in: 0.6...1.15)
            node.alpha = 0
            node.zPosition = 2
            s.world.addChild(node)
            s.always { _, time in
                let run = (time - 0.25) / life + phase, t = run - run.rounded(.down)
                // Born after the scene began, and not again once it is about to end.
                guard time > 0.25, run >= 1 || phase < 0.35, time - t * life < end - 0.9 else { node.alpha = 0; return }
                let pull = t * t, r = mix(start, radius, pull), angle = turn + 1.1 * t + 3.4 * pull * pull
                node.position = CGPoint(x: middle.x + r * CGFloat(cos(angle)), y: middle.y + r * CGFloat(sin(angle)) * 0.8)
                if !logo { node.zRotation = CGFloat(angle + 0.95 * pull) - .pi / 2 }
                node.setScale(CGFloat(1.15 - 0.7 * pull))
                node.alpha = CGFloat(min(1, t * 6) * min(1, (1 - t) * 12))
            }
        }
    }

    /// A lab without a scene of its own.
    private static func shower(_ s: Stage) {
        forecast(s, at: CGPoint(x: s.size.width / 2, y: s.size.height * 0.45))
        clouds(s)
        pour(s) { _, _ in nil }
    }

    // MARK: The parts

    /// The card, and under it what "over pace" means: the time that has gone by, and how far past it the use has run.
    @discardableResult
    private static func forecast(_ s: Stage, at point: CGPoint) -> SKSpriteNode {
        let u = s.u, card = s.card(at: point, from: 0.35), start = 1.05
        guard let elapsed = s.event.elapsed else { return card }
        let used = min(1, max(0, s.event.usedBefore)), hot = s.event.far ? RGBA(1, 0.27, 0.33) : RGBA(1, 0.62, 0.2)
        let box = CGSize(width: 470 * u, height: 70 * u), bar = CGRect(x: -210 * u, y: 5 * u, width: 420 * u, height: 14 * u)
        let plate = Art.sprite("pace plate", box) { context, box in
            context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: box).insetBy(dx: 1, dy: 1), cornerWidth: 20 * u, cornerHeight: 20 * u, transform: nil))
            context.setFillColor(RGBA(0.075, 0.075, 0.095, 0.95).cgColor)
            context.fillPath()
            context.addPath(CGPath(roundedRect: bar.offsetBy(dx: box.width / 2, dy: box.height / 2), cornerWidth: 7 * u, cornerHeight: 7 * u, transform: nil))
            context.setFillColor(RGBA(1, 1, 1, 0.15).cgColor)
            context.fillPath()
        }
        plate.position = CGPoint(x: 0, y: -card.size.height / 2 - 6 * u - box.height / 2)
        card.addChild(plate)
        func strip(_ colour: RGBA, _ z: CGFloat) -> SKShapeNode {
            let node = SKShapeNode()
            node.fillColor = colour.ns
            node.strokeColor = .clear
            node.zPosition = z
            plate.addChild(node)
            return node
        }
        let over = strip(hot, 1), even = strip(s.look.tint, 2), tick = strip(RGBA(1, 1, 1), 3)
        let line = bar.minX + bar.width * CGFloat(elapsed)
        tick.path = CGPath(roundedRect: CGRect(x: -2 * u, y: bar.minY - 5 * u, width: 4 * u, height: bar.height + 10 * u), cornerWidth: 2 * u, cornerHeight: 2 * u, transform: nil)
        tick.position.x = line
        let font = Art.font(14.5 * u, .semibold)
        let now = Art.text("even pace", font, RGBA(1, 1, 1, 0.75)), share = Art.text("\(Int((used * 100).rounded()))% used", font, hot)
        let end = bar.minX + bar.width * CGFloat(used), y = -18 * u
        now.position = CGPoint(x: max(bar.minX + now.size.width / 2, line - (end - line < 90 * u ? now.size.width / 2 : 0)), y: y)
        share.position = CGPoint(x: min(bar.maxX - share.size.width / 2, max(end, now.position.x + (now.size.width + share.size.width) / 2 + 10 * u)), y: y)
        for label in [now, share] {
            label.zPosition = 3
            plate.addChild(label)
        }
        share.alpha = 0
        s.at(start, for: s.event.far ? 1.3 : 1.7, Ease.inOut) { t in
            let level = used * t
            func pill(_ share: Double) -> CGPath? {
                let width = bar.width * CGFloat(share)
                guard width > 1 else { return nil }
                let r = min(bar.height, width) / 2
                return CGPath(roundedRect: CGRect(x: bar.minX, y: bar.minY, width: width, height: bar.height), cornerWidth: r, cornerHeight: r, transform: nil)
            }
            even.path = pill(min(level, elapsed))
            over.path = level > elapsed ? pill(level) : nil
            share.alpha = level > elapsed ? min(1, CGFloat((level - elapsed) / max(0.01, used - elapsed)) * 1.5) : 0
        }
        return card
    }

    /// Bad weather takes the light away. Larger than the screen, because a storm shakes it.
    private static func dim(_ s: Stage) {
        let node = SKSpriteNode(color: RGBA(0.03, 0.04, 0.09).ns, size: CGSize(width: s.size.width + 80 * s.u, height: s.size.height + 80 * s.u)), depth: CGFloat = s.event.far ? 0.56 : 0.36
        node.position = CGPoint(x: s.size.width / 2, y: s.size.height / 2)
        node.zPosition = -11
        node.alpha = 0
        s.world.addChild(node)
        s.at(0, for: 0.6, Ease.out) { node.alpha = depth * CGFloat($0) }
    }

    /// Clouds along the edge it rains from. The one in the middle says whose they are, and a storm has lightning.
    private static func clouds(_ s: Stage, onFloor: Bool = false) {
        dim(s)
        let u = s.u, far = s.event.far, size = s.size, tint = s.look.tint, side: CGFloat = onFloor ? -1 : 1
        let colour = RGBA.lerp(far ? RGBA(0.27, 0.29, 0.36) : RGBA(0.62, 0.66, 0.74), tint, far ? 0.16 : 0.12)
        let box = CGSize(width: 520 * u, height: 250 * u), edge = onFloor ? 58 * u : size.height - 92 * u
        let gap = (far ? 265 : 400) * u, each = Int((size.width / 2 / gap).rounded(.up))
        for i in -each...each {
            let cloud = Art.sprite("cloud \(colour.quantized) \(onFloor)", box) { context, box in
                context.setShadow(offset: CGSize(width: 0, height: -4 * u), blur: 14 * u, color: RGBA(0, 0, 0, 0.42).cgColor)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                // Puffs of different sizes on a round base, lit from above.
                let shape = CGMutablePath()
                for (x, y, r) in [(0.15, 0.33, 0.10), (0.29, 0.47, 0.14), (0.47, 0.60, 0.17), (0.66, 0.50, 0.145), (0.82, 0.36, 0.11), (0.38, 0.30, 0.12), (0.60, 0.29, 0.12)] {
                    shape.addEllipse(in: CGRect(x: box.width * (x - r), y: box.height * y - box.width * r, width: box.width * r * 2, height: box.width * r * 2))
                }
                context.addPath(shape)
                context.clip()
                let colours = [RGBA.lerp(colour, RGBA(0.05, 0.06, 0.12), 0.34).cgColor, colour.cgColor, RGBA.lerp(colour, RGBA(1, 1, 1), 0.22).cgColor]
                if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colours as CFArray, locations: [0, 0.5, 1]) {
                    context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: box.height * 0.06), end: CGPoint(x: 0, y: box.height * 0.92), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
                context.endTransparencyLayer()
            }
            let main = i == 0, odd = i % 2 != 0, scale: CGFloat = main ? 1 : odd ? 0.8 : 0.92
            let rest = CGPoint(x: size.width / 2 + CGFloat(i) * gap, y: edge + (main ? (onFloor ? 0 : -20) : odd ? 20 : 4) * u * side)
            cloud.setScale(scale)
            cloud.zPosition = main ? 8 : 7 - CGFloat(abs(i)) * 0.1
            s.world.addChild(cloud)
            if main {
                let coin = Art.coin(s.event.provider == .codex ? s.look.marks.last : s.look.marks.first, 92 * u, s.look)
                coin.position = CGPoint(x: 0, y: -6 * u)
                // On Antigravity's floor the cloud stays as it is, but the coin has turned over.
                if onFloor { coin.zRotation = .pi }
                coin.zPosition = 1
                cloud.addChild(coin)
            }
            let from: CGFloat = main ? 0 : (i < 0 ? -1 : 1) * 700 * u, above = main ? 300 * u * side : 0, speed = 1.1 + 0.23 * Double(abs(i) % 3)
            var arrived: CGFloat = 0
            s.at(0.04 * Double(abs(i)), for: 0.75, Ease.out) { arrived = CGFloat($0) }
            s.always { _, time in
                cloud.position = CGPoint(x: rest.x + from * (1 - arrived) + 12 * u * CGFloat(sin(time * speed + Double(i))), y: rest.y + above * (1 - arrived))
            }
        }
        guard far else { return }
        let strike = 1.55, x = size.width / 2 + (onFloor ? 430 : -470) * u, long = size.height * 0.46
        let bolt = Art.sprite("bolt \(tint.quantized)", CGSize(width: 150 * u, height: long)) { context, box in
            context.addLines(between: [(0.62, 1.0), (0.30, 0.54), (0.52, 0.56), (0.24, 0.02), (0.86, 0.66), (0.60, 0.65), (0.88, 1.0)].map { CGPoint(x: box.width * $0.0, y: box.height * $0.1) })
            context.closePath()
            context.setShadow(offset: .zero, blur: 16 * u, color: RGBA.lerp(tint, RGBA(1, 1, 1), 0.35).cgColor)
            context.setFillColor(RGBA(1, 0.98, 0.86).cgColor)
            context.fillPath()
        }
        bolt.anchorPoint = CGPoint(x: 0.7, y: 1)
        bolt.position = CGPoint(x: x, y: edge - 40 * u * side)
        bolt.zPosition = 6
        bolt.alpha = 0
        s.world.addChild(bolt)
        s.at(strike, for: 0.5) { t in
            bolt.yScale = side * CGFloat(min(1, 0.4 + t * 8))
            bolt.alpha = CGFloat(t < 0.35 ? 1 : 1 - (t - 0.35) / 0.65)
        }
        s.flash(at: strike, 0.16)
        s.shake(at: strike + 0.08, 9)
    }

    private static func drop(_ colour: RGBA, near: Bool, _ u: CGFloat) -> SKSpriteNode {
        let texture = Art.texture("drop \(colour.quantized)", CGSize(width: 6, height: 40)) { context, box in
            // Bright at the lower end, gone at the upper one.
            let colours = [colour.cgColor, colour.withAlpha(0.75).cgColor, colour.withAlpha(0).cgColor]
            guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colours as CFArray, locations: [0, 0.35, 1]) else { return }
            context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: box), cornerWidth: 3, cornerHeight: 3, transform: nil))
            context.clip()
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: box.height), options: [])
        }
        let node = SKSpriteNode(texture: texture, size: CGSize(width: (near ? 5 : 3) * u, height: (near ? 52 : 30) * u))
        node.alpha = near ? 0.95 : 0.6
        return node
    }

    private struct Fall {
        let node: SKSpriteNode
        let speed: CGFloat
        let near: Bool, streak: Bool
    }

    private struct Splash {
        let node: SKSpriteNode, at: CGPoint, push: CGVector, born: TimeInterval
    }

    /// Rain across the whole width. `lands` gives the height at which a drop at this x meets something; nil lets it fall on.
    private static func pour(_ s: Stage, rate: Double = 1, pace: CGFloat = 1, up: Bool = false, wind: @escaping (TimeInterval) -> CGFloat = { _ in 0 },
                             make: ((_ near: Bool) -> SKSpriteNode)? = nil, lands: @escaping (_ x: CGFloat, _ time: TimeInterval) -> CGFloat?) {
        let u = s.u, size = s.size, far = s.event.far, random = s.random, look = s.look, world = s.world, stop = dry(s), side: CGFloat = up ? 1 : -1
        // Drops for a screen of this width, however large the drops themselves are on it.
        let flow = (far ? 430.0 : 130) * rate * s.amount * Double(size.width / (1_440 * u))
        let colours = [look.tint.isPale ? look.tint : .lerp(look.tint, RGBA(1, 1, 1), 0.25), RGBA.lerp(look.tint, RGBA(0.62, 0.8, 1), 0.65), RGBA(0.74, 0.86, 1)]
        let begin = up ? 30 * u : size.height - 60 * u, past = up ? size.height + 60 * u : -60 * u
        var falls: [Fall] = [], splashes: [Splash] = [], due = 0.0
        s.always { delta, time in
            if time > 0.55, time < stop {
                due += delta * flow * min(1, (time - 0.55) / 0.8)
                while due >= 1 {
                    due -= 1
                    let near = random.bool(probability: 0.55), coin = random.bool(probability: far ? 0.022 : 0.04) && !look.marks.isEmpty
                    let node = coin ? Art.coin(random.pick(look.marks), 28 * u, look) : make?(near) ?? drop(random.pick(colours) ?? look.tint, near: near, u * random.cgFloat(in: 0.8...1.2))
                    if up, !coin { node.yScale = -1 }
                    // The wind blows some in from beside the screen.
                    node.position = CGPoint(x: random.cgFloat(in: -size.height * abs(wind(time)) - 20...size.width + 20), y: begin)
                    node.zPosition = near ? 4 : 1
                    world.addChild(node)
                    falls.append(Fall(node: node, speed: (near ? random.cgFloat(in: 950...1_300) : random.cgFloat(in: 600...850)) * u * pace * (far ? 1.15 : 1) * (coin ? 0.7 : 1),
                                      near: near, streak: !coin))
                }
            }
            let lean = wind(time)
            falls.removeAll { fall in
                let node = fall.node
                node.position.y += side * fall.speed * CGFloat(delta)
                node.position.x += fall.speed * lean * CGFloat(delta)
                if fall.streak { node.zRotation = lean * -side } else { node.zRotation += CGFloat(delta) * 1.6 }
                // Only the near ones hit things; the others are behind them.
                if fall.near, let floor = lands(node.position.x, time), (node.position.y - floor) * side >= 0, abs(node.position.y - floor) < fall.speed * 0.08 {
                    for push in [-1.0, 1.0] where splashes.count < 160 {
                        let bit = SKSpriteNode(texture: Art.texture("splash", CGSize(width: 8, height: 8)) { context, box in
                            context.setFillColor(RGBA(0.86, 0.93, 1).cgColor)
                            context.fillEllipse(in: CGRect(origin: .zero, size: box))
                        }, size: CGSize(width: 5 * u, height: 5 * u))
                        bit.zPosition = 103
                        world.addChild(bit)
                        splashes.append(Splash(node: bit, at: CGPoint(x: node.position.x, y: floor), push: CGVector(dx: push * Double(random.cgFloat(in: 40...130) * u), dy: Double(random.cgFloat(in: 120...230) * u * -side)), born: time))
                    }
                    node.removeFromParent()
                    return true
                }
                guard (node.position.y - past) * side >= 0 else { return false }
                node.removeFromParent()
                return true
            }
            splashes.removeAll { bit in
                let age = time - bit.born, t = CGFloat(age)
                bit.node.position = CGPoint(x: bit.at.x + bit.push.dx * t, y: bit.at.y + bit.push.dy * t + side * 620 * u * t * t)
                bit.node.alpha = max(0, 1 - t / 0.36)
                guard age > 0.36 else { return false }
                bit.node.removeFromParent()
                return true
            }
        }
    }
}
