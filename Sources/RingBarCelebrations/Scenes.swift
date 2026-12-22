import AppKit
import RingBarCore
import SpriteKit

/// The scenes. Each one is laid out for a 1440 × 900 screen and scaled by `stage.u`.
@MainActor
enum Scenes {
    static func build(on stage: Stage) {
        guard !stage.still else { return still(stage) }
        switch stage.event.kind {
        case .shortReset: corner(stage)
        case .weeklyReset: refill(stage)
        case .monthlyReset: calendar(stage)
        case .bankedReset: ticket(stage)
        case .surpriseReset:
            switch stage.event.provider {
            case .codex: tibo(stage)
            case .claude: critterPresses(stage)
            default: refill(stage)
            }
        case .out:
            if stage.event.short { return corner(stage) }
            switch stage.event.provider {
            case .copilot: facePalm(stage)
            case .claude: critterSleeps(stage)
            default: powerOff(stage)
            }
        case .overPace: storm(stage)
        }
    }

    /// Reduce Motion: the same words on a card, faded in and out.
    static func still(_ s: Stage) {
        let node = s.card(at: CGPoint(x: s.size.width / 2, y: s.size.height * 0.62), from: 0)
        s.at(0, for: 0.4) { t in
            node.setScale(1)
            node.alpha = CGFloat(t)
        }
        s.end(at: 3.8, fade: 0.6)
    }

    // MARK: On time

    /// A week starts over: RingBar's ring fills up again, then lets go of the confetti.
    static func refill(_ s: Stage) {
        let u = s.u, middle = CGPoint(x: s.size.width / 2, y: s.size.height * 0.57), left = max(0, 1 - s.event.usedBefore)
        s.shade(at: CGPoint(x: middle.x, y: middle.y - 40 * u), 1_150 * u, 860 * u)
        let ring = gauge(s, at: middle, radius: 124 * u, from: 0, filling: 0.45...1.4, start: left), full = 1.42
        s.wave(at: full, middle, to: 560 * u, s.look.tint)
        let card = s.card(at: CGPoint(x: middle.x, y: middle.y - 226 * u), from: 0.55)

        switch s.look.flow {
        case .fall:
            s.confetti.burst(at: full, from: middle, count: 84, spread: 6.28, speed: 450...1_450)
            s.confetti.rain(38, from: full + 0.1, to: 3.5)
        case .rise:
            // Antigravity: down is up. The ring floats, and so does everything else.
            s.at(full, for: 3.4) { ring.node.position.y = middle.y + 26 * u * CGFloat(sin($0 * 2 * .pi)) }
            s.confetti.burst(at: full, from: middle, count: 70, spread: 6.28, speed: 350...1_100)
            s.confetti.rain(52, from: 0.5, to: 3.6)
        case .swirl:
            s.confetti.swirl(around: middle, count: 74, reach: 470 * u, from: 0.2, to: full)
            s.confetti.rain(20, from: full + 0.1, to: 3.3)
        }
        if s.event.provider == .claude { cheer(s, on: CGPoint(x: middle.x + card.size.width / 2 - 8 * u, y: card.position.y + card.size.height / 2 - 2 * u), from: full - 0.4) }
        s.end(at: 5)
    }

    /// RingBar's ring with the lab's mark in it, filling up to 100%. The marks take turns: OpenAI's while it fills, Codex's
    /// once it's full.
    private static func gauge(_ s: Stage, at point: CGPoint, radius: CGFloat, from start: TimeInterval, filling: ClosedRange<TimeInterval>, start left: Double) -> Ring {
        let ring = Ring(radius: radius, width: radius * 0.19, s.look.tint, count: true)
        ring.node.position = point
        ring.node.zPosition = 3
        ring.node.alpha = 0
        ring.level = left
        s.world.addChild(ring.node)
        let marks = s.look.marks.map { mark in
            let node = Art.glyph(mark, radius * 0.71, s.look.tint.isPale ? RGBA(1, 1, 1) : .lerp(s.look.tint, RGBA(1, 1, 1), 0.2))
            node.position = CGPoint(x: 0, y: radius * 0.19)
            node.zPosition = 2
            node.alpha = 0
            ring.node.addChild(node)
            return node
        }
        marks.first?.alpha = 1
        s.at(start, for: 0.45, Ease.spring) { t in
            ring.node.setScale(mix(0.3, 1, t))
            ring.node.alpha = min(1, CGFloat(t) * 1.5)
        }
        s.at(filling.lowerBound, for: filling.upperBound - filling.lowerBound, Ease.inOut) { ring.level = left + (1 - left) * $0 }
        s.at(filling.upperBound, for: 0.45) { ring.node.setScale(1 + 0.13 * CGFloat(sin($0 * .pi) * (1 - $0 * 0.4))) }
        if marks.count > 1 {
            s.at(filling.upperBound, for: 0.3) { t in
                marks[0].alpha = t < 0.5 ? 1 : 0
                marks[1].alpha = t < 0.5 ? 0 : 1
                for mark in marks { mark.xScale = CGFloat(abs(cos(t * .pi))) }
            }
        }
        return ring
    }

    /// The critter hops onto the card and is pleased.
    private static func cheer(_ s: Stage, on spot: CGPoint, from start: TimeInterval) {
        let u = s.u, critter = Actor(.critter, height: 140 * u, at: spot)
        critter.node.zPosition = 101
        critter.node.alpha = 0
        s.front.addChild(critter.node)
        hop(s, critter, from: CGPoint(x: spot.x + 170 * u, y: spot.y - 240 * u), to: spot, height: 330 * u, at: start, for: 0.55)
        s.at(start) { _ in critter.node.alpha = 1 }
        for i in 0..<3 { hop(s, critter, from: spot, to: spot, height: 46 * u, at: start + 0.75 + Double(i) * 0.52, for: 0.36, landing: 3) }
    }

    /// One jump, with a crouch before it and the cheer (or any other frame) after it.
    private static func hop(_ s: Stage, _ actor: Actor, from: CGPoint, to: CGPoint, height: CGFloat, at start: TimeInterval, for length: TimeInterval,
                            crouch: Int = 1, air: Int = 2, landing: Int = 0) {
        s.at(max(0, start - 0.1)) { _ in actor.frame = crouch }
        s.at(start, for: length) { t in
            actor.frame = t >= 1 ? landing : air
            actor.node.position = CGPoint(x: mix(from.x, to.x, t), y: mix(from.y, to.y, t) + height * CGFloat(4 * t * (1 - t)))
        }
    }

    /// Five hours are back (or gone): a small word under the menu bar, nothing more.
    static func corner(_ s: Stage) {
        let u = min(s.u, 1.25), out = s.event.kind == .out, size = s.size
        let title = Art.font(16 * u, .bold), detail = Art.font(13 * u, .medium)
        let a = Art.measure(s.caption.title, title), b = Art.measure(s.caption.detail, detail)
        let box = CGSize(width: 66 * u + max(a.width, b.width) + 20 * u, height: 54 * u), caption = s.caption
        let pill = Art.sprite("corner \(caption.title)|\(caption.detail)", box) { context, box in
            let shape = CGPath(roundedRect: CGRect(origin: .zero, size: box).insetBy(dx: 1, dy: 1), cornerWidth: 26 * u, cornerHeight: 26 * u, transform: nil)
            context.addPath(shape)
            context.setFillColor(RGBA(0.075, 0.075, 0.095, 0.95).cgColor)
            context.fillPath()
            context.addPath(shape)
            context.setStrokeColor(RGBA(1, 1, 1, 0.16).cgColor)
            context.strokePath()
            Art.draw(caption.title, title, RGBA(1, 1, 1), at: CGPoint(x: 64 * u, y: box.height / 2 - 1 * u), in: context)
            Art.draw(caption.detail, detail, RGBA(1, 1, 1, 0.72), at: CGPoint(x: 64 * u, y: box.height / 2 - 2 * u - b.height), in: context)
        }
        let x = min(max(s.anchor.x, box.width / 2 + 16), s.size.width - box.width / 2 - 16)
        let rest = CGPoint(x: x, y: s.anchor.y - box.height / 2 - 12 * u)
        let ring = Ring(radius: 17 * u, width: 5 * u, s.look.tint)
        ring.node.position = CGPoint(x: -box.width / 2 + 34 * u, y: 0)
        ring.node.zPosition = 1
        ring.level = out ? 0.12 : max(0, 1 - s.event.usedBefore)
        if let mark = s.look.marks.first {
            let glyph = Art.glyph(mark, 17 * u, RGBA(1, 1, 1))
            glyph.zPosition = 2
            ring.node.addChild(glyph)
            if out { s.at(1.1, for: 0.3) { glyph.alpha = 1 - 0.65 * CGFloat($0) } }
        }
        pill.addChild(ring.node)
        pill.position = CGPoint(x: x, y: s.size.height + box.height)
        s.front.addChild(pill)
        s.at(0, for: 0.45, Ease.spring) { pill.position.y = mix(size.height + box.height, rest.y, $0) }
        if out {
            s.at(0.5, for: 0.6, Ease.into) { ring.level = 0.12 * (1 - $0) }
        } else {
            let left = ring.level
            s.at(0.4, for: 0.6, Ease.inOut) { ring.level = left + (1 - left) * $0 }
            s.at(1.0, for: 0.35) { ring.node.setScale(1 + 0.3 * CGFloat(sin($0 * .pi))) }
            s.confetti.burst(at: 1.0, from: CGPoint(x: rest.x + ring.node.position.x, y: rest.y), count: 20, logos: 0.45, angle: -.pi / 2, spread: 3.4, speed: 160...520)
        }
        s.at(2.9, for: 0.35, Ease.into) { pill.position.y = mix(rest.y, size.height + box.height, $0) }
        s.end(at: 3.4, fade: 0.3)
    }

    /// A month starts over: the last day's page falls off the calendar.
    static func calendar(_ s: Stage) {
        let u = s.u, size = s.size, middle = CGPoint(x: size.width / 2, y: size.height * 0.58)
        // The day before, not the hour before: Copilot's month starts at midnight in Greenwich, which is 10:00 in Brisbane.
        let start = s.event.window?.start ?? s.event.at, last = start.addingTimeInterval(-86_400)
        s.shade(at: CGPoint(x: middle.x, y: middle.y - 40 * u), 1_200 * u, 880 * u)
        let spot = CGPoint(x: middle.x + 130 * u, y: middle.y + 16 * u)
        let fresh = page(s, start), old = page(s, last)
        for (node, z) in [(fresh, CGFloat(2)), (old, CGFloat(3))] {
            node.zPosition = z
            node.anchorPoint = CGPoint(x: 0.5, y: 1)
            node.position = CGPoint(x: spot.x, y: spot.y + 132 * u)
            s.world.addChild(node)
        }
        s.at(0, for: 0.45, Ease.spring) { t in
            for node in [fresh, old] {
                node.setScale(mix(0.4, 1, t))
                node.alpha = min(1, CGFloat(t) * 1.5)
            }
        }
        // It lifts at the corner, comes loose, and sails off to the right.
        s.at(0.85, for: 0.3, Ease.inOut) { old.zRotation = 0.16 * CGFloat($0) }
        s.at(1.15, for: 1.1, Ease.into) { t in
            old.position = CGPoint(x: spot.x + 420 * u * CGFloat(t), y: spot.y + 132 * u + 90 * u * CGFloat(sin(t * .pi)) - size.height * 0.9 * CGFloat(t * t))
            old.zRotation = 0.16 - 1.9 * CGFloat(t)
        }
        s.confetti.burst(at: 1.25, from: spot, count: 78, spread: 6.28, speed: 450...1_400)
        s.confetti.rain(38, from: 1.3, to: 3.6)
        let feet = CGPoint(x: middle.x - 150 * u, y: middle.y - 116 * u)
        if s.event.provider == .copilot {
            let pilot = Actor(.copilot, height: 290 * u, at: feet)
            s.world.addChild(pilot.node)
            pilot.node.alpha = 0
            s.at(0.1, for: 0.4, Ease.spring) { t in
                pilot.node.setScale(mix(0.5, 1, t))
                pilot.node.alpha = min(1, CGFloat(t) * 1.5)
            }
            for i in 0..<3 { hop(s, pilot, from: feet, to: feet, height: 74 * u, at: 1.3 + Double(i) * 0.85, for: 0.62, crouch: 6, air: 7, landing: 6) }
            s.at(4.0) { _ in pilot.frame = 0 }
        } else {
            let coin = Art.coin(s.look.marks.first, 190 * u, s.look)
            let rest = CGPoint(x: feet.x, y: middle.y + 10 * u)
            coin.position = rest
            s.world.addChild(coin)
            s.at(0.1, for: 0.4, Ease.spring) { coin.setScale(mix(0.5, 1, $0)) }
            for i in 0..<3 { s.at(1.3 + Double(i) * 0.7, for: 0.55) { coin.position.y = rest.y + 60 * u * CGFloat(4 * $0 * (1 - $0)) } }
        }
        s.card(at: CGPoint(x: middle.x, y: middle.y - 200 * u), from: 0.6)
        s.end(at: 5)
    }

    private static func page(_ s: Stage, _ date: Date) -> SKSpriteNode {
        let u = s.u, formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_AU")
        formatter.dateFormat = "MMMM"
        let month = formatter.string(from: date).uppercased()
        formatter.dateFormat = "d"
        let day = formatter.string(from: date), tint = s.look.tint
        return Art.sprite("page \(month) \(day)", CGSize(width: 224 * u, height: 250 * u)) { context, box in
            let sheet = CGRect(origin: .zero, size: box).insetBy(dx: 3 * u, dy: 3 * u)
            context.setShadow(offset: CGSize(width: 0, height: -2 * u), blur: 8 * u, color: RGBA(0, 0, 0, 0.45).cgColor)
            context.addPath(CGPath(roundedRect: sheet, cornerWidth: 18 * u, cornerHeight: 18 * u, transform: nil))
            context.setFillColor(RGBA(0.98, 0.98, 0.97).cgColor)
            context.fillPath()
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.saveGState()
            context.addPath(CGPath(roundedRect: sheet, cornerWidth: 18 * u, cornerHeight: 18 * u, transform: nil))
            context.clip()
            context.setFillColor(tint.cgColor)
            context.fill(CGRect(x: 0, y: box.height - 66 * u, width: box.width, height: 66 * u))
            context.restoreGState()
            let top = Art.font(25 * u, .heavy), big = Art.font(118 * u, .bold)
            let a = Art.measure(month, top), b = Art.measure(day, big)
            Art.draw(month, top, tint.isPale ? RGBA(0, 0, 0) : RGBA(1, 1, 1), at: CGPoint(x: (box.width - a.width) / 2, y: box.height - 34 * u - a.height / 2), in: context)
            Art.draw(day, big, RGBA(0.1, 0.1, 0.13), at: CGPoint(x: (box.width - b.width) / 2, y: (box.height - 66 * u - b.height) / 2), in: context)
            for x in [0.27, 0.73] {
                context.setFillColor(RGBA(0.16, 0.16, 0.2).cgColor)
                context.fillEllipse(in: CGRect(x: box.width * x - 6 * u, y: box.height - 19 * u, width: 12 * u, height: 12 * u))
            }
        }
    }

    // MARK: Early

    /// A manual reset is a ticket: it gets stamped, and there is one fewer.
    static func ticket(_ s: Stage) {
        let u = s.u, size = s.size, middle = CGPoint(x: size.width / 2, y: size.height * 0.59), look = s.look
        s.shade(at: CGPoint(x: middle.x, y: middle.y - 40 * u), 1_250 * u, 880 * u)
        let box = CGSize(width: 500 * u, height: 196 * u), tear = box.width * 0.7, ink = look.tint.isPale ? RGBA(0.07, 0.07, 0.09) : RGBA(1, 1, 1)
        let held = s.event.creditsLeft.map { $0 + 1 }
        func half(_ stub: Bool) -> SKSpriteNode {
            Art.sprite("ticket \(stub) \(look.tint.quantized) \(held ?? 0)", CGSize(width: stub ? box.width - tear : tear, height: box.height)) { context, part in
                let edge = CGRect(origin: .zero, size: part).insetBy(dx: 2, dy: 2)
                context.addPath(CGPath(roundedRect: edge, cornerWidth: 18 * u, cornerHeight: 18 * u, transform: nil))
                context.setFillColor(look.tint.cgColor)
                context.fillPath()
                context.addPath(CGPath(roundedRect: edge.insetBy(dx: 9 * u, dy: 9 * u), cornerWidth: 11 * u, cornerHeight: 11 * u, transform: nil))
                context.setStrokeColor(ink.withAlpha(0.45).cgColor)
                context.setLineWidth(1.6 * u)
                context.setLineDash(phase: 0, lengths: [6 * u, 5 * u])
                context.strokePath()
                // Punched holes where the two parts meet.
                context.setBlendMode(.clear)
                for y in stride(from: 10 * u, to: part.height, by: 20 * u) {
                    context.fillEllipse(in: CGRect(x: (stub ? 0 : part.width) - 4.5 * u, y: y - 4.5 * u, width: 9 * u, height: 9 * u))
                }
                context.setBlendMode(.normal)
                if stub {
                    if let mark = look.marks.first { Art.fill(mark, in: CGRect(x: part.width / 2 - 34 * u, y: part.height / 2 - 34 * u, width: 68 * u, height: 68 * u), ink, context) }
                } else {
                    let top = Art.font(17 * u, .heavy), big = Art.font(43 * u, .heavy), foot = Art.font(15 * u, .semibold)
                    Art.draw("ADMIT ONE", top, ink.withAlpha(0.8), at: CGPoint(x: 34 * u, y: part.height - 58 * u), in: context)
                    Art.draw("Fresh start", big, ink, at: CGPoint(x: 33 * u, y: part.height / 2 - 28 * u), in: context)
                    Art.draw(held.map { "Manual reset · No. \($0)" } ?? "Manual reset", foot, ink.withAlpha(0.8), at: CGPoint(x: 34 * u, y: 32 * u), in: context)
                }
            }
        }
        let main = half(false), stub = half(true), whole = SKNode()
        main.position.x = -box.width / 2 + tear / 2
        stub.position.x = -box.width / 2 + tear + (box.width - tear) / 2
        whole.addChild(main)
        whole.addChild(stub)
        whole.zPosition = 3
        s.world.addChild(whole)
        s.at(0, for: 0.5, Ease.spring) { t in
            whole.position = CGPoint(x: middle.x + size.width * 0.6 * CGFloat(1 - t), y: middle.y + 40 * u)
            whole.zRotation = mix(-0.5, 0.05, t)
        }
        let hit = 0.95, red = RGBA(0.86, 0.1, 0.16)
        let stamp = Art.sprite("stamp \(ink.quantized)", CGSize(width: 214 * u, height: 92 * u)) { context, box in
            context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: box).insetBy(dx: 5 * u, dy: 5 * u), cornerWidth: 13 * u, cornerHeight: 13 * u, transform: nil))
            context.setFillColor(RGBA(1, 1, 1, 0.93).cgColor)
            context.setStrokeColor(red.cgColor)
            context.setLineWidth(7 * u)
            context.drawPath(using: .fillStroke)
            let font = Art.font(55 * u, .black), size = Art.measure("USED", font)
            Art.draw("USED", font, red, at: CGPoint(x: (box.width - size.width) / 2, y: (box.height - size.height) / 2), in: context)
        }
        stamp.zPosition = 5
        stamp.alpha = 0
        stamp.zRotation = 0.24
        stamp.position = CGPoint(x: 34 * u, y: -8 * u)
        main.addChild(stamp)
        s.at(hit - 0.13, for: 0.13, Ease.into) { t in
            stamp.alpha = min(1, CGFloat(t) * 2)
            stamp.setScale(mix(3.2, 1, t))
        }
        s.shake(at: hit, 15)
        s.wave(at: hit, CGPoint(x: middle.x, y: middle.y + 36 * u), to: 430 * u, red)
        // The stub comes off and falls; what's left of the resets is counted out below.
        let torn = 1.7, place = stub.position
        s.at(torn, for: 1.0, Ease.into) { t in
            stub.position = CGPoint(x: place.x + 190 * u * CGFloat(t), y: place.y + 60 * u * CGFloat(sin(t * .pi)) - size.height * CGFloat(t * t))
            stub.zRotation = -2.2 * CGFloat(t)
        }
        s.at(torn + 0.45, for: 0.35, Ease.into) { t in
            main.alpha = 1 - CGFloat(t)
            main.setScale(mix(1, 0.5, t))
        }
        // In exchange, the allowance fills up again.
        _ = gauge(s, at: CGPoint(x: middle.x, y: middle.y + 42 * u), radius: 100 * u, from: torn + 0.7, filling: (torn + 1.05)...(torn + 1.85), start: max(0, 1 - s.event.usedBefore))
        s.confetti.burst(at: torn, from: CGPoint(x: middle.x + 90 * u, y: middle.y + 40 * u), count: 74, spread: 6.28, speed: 450...1_400)
        s.confetti.rain(30, from: torn + 0.1, to: 3.7)
        if let held, (1...9).contains(held) {
            let step = 58 * u, y = middle.y - 104 * u
            for i in 0..<held {
                let small = Art.sprite("small ticket \(look.tint.quantized)", CGSize(width: 46 * u, height: 29 * u)) { context, box in
                    context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: box).insetBy(dx: 1, dy: 1), cornerWidth: 6 * u, cornerHeight: 6 * u, transform: nil))
                    context.setFillColor(look.tint.cgColor)
                    context.fillPath()
                    if let mark = look.marks.first { Art.fill(mark, in: CGRect(x: box.width / 2 - 9 * u, y: box.height / 2 - 9 * u, width: 18 * u, height: 18 * u), ink, context) }
                }
                let spot = CGPoint(x: middle.x + (CGFloat(i) - CGFloat(held - 1) / 2) * step, y: y)
                small.position = spot
                small.alpha = 0
                small.zPosition = 101
                s.front.addChild(small)
                s.at(0.45 + Double(i) * 0.07, for: 0.3, Ease.spring) { t in
                    small.alpha = min(1, CGFloat(t) * 1.5)
                    small.setScale(mix(0.4, 1, t))
                }
                if i == held - 1 {
                    s.at(torn, for: 0.8, Ease.into) { t in
                        small.position = CGPoint(x: spot.x + 30 * u * CGFloat(t), y: spot.y - 190 * u * CGFloat(t))
                        small.zRotation = -1.3 * CGFloat(t)
                        small.alpha = 1 - CGFloat(t)
                    }
                }
            }
        }
        s.card(at: CGPoint(x: middle.x, y: middle.y - 196 * u), from: 0.55)
        s.end(at: 5.6)
    }

    /// Everyone's Codex limits start over because somebody at OpenAI pressed the button. Usually it's Tibo.
    static func tibo(_ s: Stage) {
        let u = s.u, height = 455 * u, feet = CGPoint(x: s.size.width / 2 - 20 * u, y: s.size.height * 0.13)
        s.shade(at: CGPoint(x: s.size.width / 2, y: feet.y + 290 * u), 1_500 * u, 1_050 * u, 0.66)
        let man = Actor(.tibo, height: height, at: feet)
        s.world.addChild(man.node)
        let below = feet.y - height * 1.3
        s.at(0, for: 0.5, Ease.spring) { man.node.position.y = mix(below, feet.y, $0) }
        let press = 1.2, button = CGPoint(x: feet.x + 100 * man.scale, y: feet.y + 200 * man.scale)
        s.at(0.65) { _ in man.frame = 1 }
        s.at(press) { _ in man.frame = 2 }
        s.at(press + 0.13) { _ in man.frame = 3 }
        s.shake(at: press, 17)
        s.flash(at: press)
        s.wave(at: press, button, to: 760 * u, s.look.tint)
        s.confetti.burst(at: press + 0.02, from: button, count: 128, logos: 0.45, angle: .pi / 2, spread: 2.2, speed: 700...2_100)
        s.confetti.rain(44, from: press + 0.3, to: 4.0, logos: 0.4)
        s.orbit(CGPoint(x: feet.x - 20 * u, y: feet.y + height * 0.5), CGSize(width: 330 * u, height: 92 * u), count: 8, from: press + 0.35, to: 4.7)
        // Arms up, thumbs up, and once more.
        for (time, frame) in [(1.95, 4), (2.35, 5), (2.75, 4), (3.15, 5)] { s.at(time) { _ in man.frame = frame } }
        s.card(at: CGPoint(x: s.size.width / 2, y: min(feet.y + height + 84 * u, s.size.height - 92 * u)), from: press + 0.25)
        s.at(4.95, for: 0.4, Ease.into) { man.node.position.y = mix(feet.y, below, $0) }
        s.end(at: 5.5)
    }

    /// The same at Anthropic, where the critter does it.
    static func critterPresses(_ s: Stage) {
        let u = s.u, feet = CGPoint(x: s.size.width / 2 - 30 * u, y: s.size.height * 0.27)
        s.shade(at: CGPoint(x: s.size.width / 2, y: feet.y + 170 * u), 1_350 * u, 900 * u, 0.66)
        let critter = Actor(.critter, height: 300 * u, at: feet)
        s.world.addChild(critter.node)
        let up = Art.pixels("button up", Critter.button) { Critter.drawButton(pressed: false, in: $0) }
        let down = Art.pixels("button down", Critter.button) { Critter.drawButton(pressed: true, in: $0) }
        let button = SKSpriteNode(texture: up, size: CGSize(width: Critter.button.width * critter.scale, height: Critter.button.height * critter.scale))
        button.anchorPoint = CGPoint(x: 0.5, y: 0)
        button.zPosition = 1
        let place = CGPoint(x: feet.x + Critter.buttonOffset * critter.scale, y: feet.y)
        button.position = place
        s.world.addChild(button)
        s.at(0, for: 0.4, Ease.spring) { button.position.y = mix(place.y - 420 * u, place.y, $0) }
        let from = CGPoint(x: -160 * u, y: feet.y), step = (feet.x - from.x) / 3
        for i in 0..<3 {
            hop(s, critter, from: CGPoint(x: from.x + step * CGFloat(i), y: feet.y), to: CGPoint(x: from.x + step * CGFloat(i + 1), y: feet.y),
                height: 120 * u, at: 0.12 + Double(i) * 0.36, for: 0.27)
        }
        let press = 1.75, spark = CGPoint(x: place.x, y: place.y + 11 * critter.scale)
        s.at(1.35) { _ in critter.frame = 4 }
        s.at(press) { _ in
            critter.frame = 5
            button.texture = down
        }
        s.shake(at: press, 14)
        s.flash(at: press, 0.16)
        s.wave(at: press, spark, to: 700 * u, s.look.tint)
        s.confetti.burst(at: press + 0.02, from: spark, count: 118, logos: 0.4, angle: .pi / 2, spread: 2.3, speed: 650...1_950)
        s.confetti.rain(42, from: press + 0.3, to: 4.2, logos: 0.35)
        s.at(2.2) { _ in button.texture = up }
        // A step back from the button, then up and down.
        let free = CGPoint(x: feet.x - 52 * u, y: feet.y)
        for i in 0..<4 { hop(s, critter, from: i == 0 ? feet : free, to: free, height: 64 * u, at: 2.35 + Double(i) * 0.5, for: 0.36, landing: 3) }
        s.at(4.45) { _ in critter.frame = 7 }
        s.card(at: CGPoint(x: s.size.width / 2, y: feet.y + 330 * u), from: press + 0.25)
        s.end(at: 5.5)
    }

    // MARK: Nothing left

    /// GitHub Copilot has been here before.
    static func facePalm(_ s: Stage) {
        let u = s.u, height = 400 * u, feet = CGPoint(x: s.size.width / 2, y: s.size.height * 0.33)
        s.shade(at: CGPoint(x: feet.x, y: feet.y + 150 * u), 1_250 * u, 930 * u, 0.7)
        let pilot = Actor(.copilot, height: height, at: feet)
        pilot.node.alpha = 0
        s.world.addChild(pilot.node)
        s.at(0, for: 0.4, Ease.spring) { t in
            pilot.node.setScale(mix(0.6, 1, t))
            pilot.node.alpha = min(1, CGFloat(t) * 1.6)
        }
        let palm = 1.45
        for (time, frame) in [(0.75, 1), (1.25, 2), (palm, 3), (2.15, 4), (2.6, 5), (3.05, 4), (3.5, 5), (3.95, 3)] {
            s.at(time) { _ in pilot.frame = frame }
        }
        s.shake(at: palm, 7)
        // The head sinks a little into the hand.
        s.at(palm, for: 0.35) { pilot.node.yScale = 1 - 0.05 * CGFloat(sin($0 * .pi)) }
        let font = Art.font(40 * u, .black, .monospaced), words = "Out again.", size = Art.measure(words, font)
        let box = CGSize(width: size.width + 56 * u, height: 124 * u)
        let bubble = Art.sprite("bubble \(words)", box) { context, box in
            // Stepped corners, to match the pixels next to it.
            let p = 7 * u, body = CGRect(x: 0, y: 30 * u, width: box.width, height: box.height - 30 * u)
            func block(_ inset: CGFloat, _ colour: RGBA) {
                context.setFillColor(colour.cgColor)
                context.fill([body.insetBy(dx: p * 2 + inset, dy: inset), body.insetBy(dx: p + inset, dy: p + inset), body.insetBy(dx: inset, dy: p * 2 + inset)])
            }
            block(0, RGBA(0.05, 0.05, 0.08))
            block(p, RGBA(1, 1, 1))
            for (i, width) in [CGFloat(5), 4, 3, 2].enumerated() {
                let y = body.minY - CGFloat(i) * p
                context.setFillColor(RGBA(0.05, 0.05, 0.08).cgColor)
                context.fill(CGRect(x: 44 * u, y: y - p, width: width * p, height: p * 2))
                context.setFillColor(RGBA(1, 1, 1).cgColor)
                context.fill(CGRect(x: 44 * u + p, y: y - (i == 0 ? 0 : p) + p * 0, width: max(0, width - 2) * p, height: p * 2))
            }
            Art.draw(words, font, RGBA(0.05, 0.05, 0.08), at: CGPoint(x: (box.width - size.width) / 2, y: body.midY - size.height / 2), in: context)
        }
        bubble.anchorPoint = CGPoint(x: 0.16, y: 0)
        let tip = CGPoint(x: feet.x + 118 * u, y: feet.y + height * 0.8)
        bubble.position = tip
        bubble.zPosition = 101
        bubble.alpha = 0
        s.front.addChild(bubble)
        s.at(palm + 0.3, for: 0.4, Ease.spring) { t in
            bubble.alpha = min(1, CGFloat(t) * 2)
            bubble.setScale(mix(0.3, 1, t))
        }
        s.always { _, time in
            guard time > palm + 0.7 else { return }
            bubble.zRotation = 0.018 * CGFloat(sin((time - palm) * 5))
        }
        s.card(at: CGPoint(x: feet.x, y: feet.y - 92 * u), from: palm + 0.55)
        s.end(at: 5.2)
    }

    /// Claude is out: the critter goes to sleep until the reset.
    static func critterSleeps(_ s: Stage) {
        let u = s.u, feet = CGPoint(x: s.size.width / 2, y: s.size.height * 0.45)
        s.shade(at: CGPoint(x: feet.x, y: feet.y + 30 * u), 1_150 * u, 800 * u, 0.7)
        let critter = Actor(.critter, height: 300 * u, at: feet)
        critter.node.alpha = 0
        s.world.addChild(critter.node)
        let ring = Ring(radius: 176 * u, width: 15 * u, s.look.tint)
        ring.node.position = CGPoint(x: feet.x, y: feet.y + 66 * u)
        ring.node.zPosition = -1
        ring.level = 0.09
        s.world.addChild(ring.node)
        s.at(0, for: 0.4, Ease.spring) { t in
            for node in [critter.node, ring.node] {
                node.setScale(mix(0.6, 1, t))
                node.alpha = min(1, CGFloat(t) * 1.6)
            }
        }
        s.at(0.5, for: 0.9, Ease.inOut) { ring.level = 0.09 * (1 - $0) }
        s.at(1.45) { _ in critter.frame = 1 }
        s.at(1.8) { _ in critter.frame = 6 }
        s.always { _, time in
            guard time > 1.8 else { return }
            // Slow breathing.
            critter.node.yScale = 1 + 0.025 * CGFloat(sin((time - 1.8) * 2.6))
        }
        for i in 0..<4 {
            let start = 2.0 + Double(i) * 0.55
            let z = Art.text("z", Art.font((26 + CGFloat(i % 3) * 9) * u, .heavy), RGBA(1, 1, 1, 0.92))
            z.zPosition = 6
            z.alpha = 0
            s.world.addChild(z)
            s.at(start, for: 1.5) { t in
                z.position = CGPoint(x: feet.x + (74 + 66 * CGFloat(t)) * u + 12 * u * CGFloat(sin(t * 7)), y: feet.y + (112 + 150 * CGFloat(t)) * u)
                z.alpha = CGFloat(min(1, t * 5) * (1 - t * t * t))
                z.zRotation = 0.25 * CGFloat(sin(t * 5))
            }
        }
        s.card(at: CGPoint(x: feet.x, y: feet.y - 190 * u), from: 0.9)
        s.end(at: 5)
    }

    /// Everyone else: the ring runs dry and the lab's light goes out.
    static func powerOff(_ s: Stage) {
        let u = s.u, middle = CGPoint(x: s.size.width / 2, y: s.size.height * 0.57), off = 1.55
        s.shade(at: CGPoint(x: middle.x, y: middle.y - 40 * u), 1_100 * u, 840 * u, 0.7)
        let ring = Ring(radius: 124 * u, width: 24 * u, s.look.tint, count: true)
        ring.node.position = middle
        ring.node.zPosition = 3
        ring.level = 0.09
        s.world.addChild(ring.node)
        let lit = SKNode(), grey = SKNode()
        if let mark = s.look.marks.first {
            for (node, colour) in [(lit, s.look.tint), (grey, RGBA(0.42, 0.42, 0.47))] {
                let glyph = Art.glyph(mark, 92 * u, colour)
                node.addChild(glyph)
                node.position = CGPoint(x: 0, y: 24 * u)
                node.zPosition = 2
                ring.node.addChild(node)
            }
        }
        grey.alpha = 0
        s.at(0, for: 0.4, Ease.spring) { t in
            ring.node.setScale(mix(0.4, 1, t))
            ring.node.alpha = min(1, CGFloat(t) * 1.6)
        }
        s.at(0.45, for: 0.85, Ease.inOut) { ring.level = 0.09 * (1 - $0) }
        // A failing light: two dips, then dark.
        for (time, bright) in [(1.12, 0.35), (1.2, 1.0), (1.32, 0.25), (1.4, 0.85), (off, 0.0)] {
            s.at(time) { _ in
                lit.alpha = bright
                grey.alpha = 1 - bright
            }
        }
        switch s.event.provider {
        case .antigravity:
            // Gravity is back.
            let floor = -(middle.y - 60 * u)
            s.at(off + 0.1, for: 1.3) { t in
                // One fall and two bounces.
                let drop: Double = t < 0.45 ? pow(t / 0.45, 2) : t < 0.78 ? 1 - 0.32 * (1 - pow((t - 0.615) / 0.165, 2)) : 1 - 0.07 * max(0, 1 - pow((t - 0.89) / 0.11, 2))
                grey.position = CGPoint(x: 60 * u * CGFloat(t), y: mix(24 * u, floor, drop))
                grey.zRotation = -1.2 * CGFloat(Ease.out(t))
            }
        case .grok:
            // Into the black hole.
            s.confetti.swirl(around: CGPoint(x: middle.x, y: middle.y), count: 46, reach: 420 * u, from: 0.9, to: 2.4, release: false)
            s.at(off, for: 0.85, Ease.into) { t in
                grey.setScale(1 - CGFloat(t))
                grey.zRotation = -7 * CGFloat(t * t)
                grey.position.y = 24 * u * CGFloat(1 - t)
            }
        default:
            // An old screen switched off: a line, then a dot, then only the terminal is left.
            let line = SKSpriteNode(color: .white, size: CGSize(width: 300 * u, height: 4 * u))
            line.position = middle
            line.zPosition = 6
            line.alpha = 0
            s.world.addChild(line)
            s.at(off + 0.45, for: 0.16, Ease.into) { ring.node.yScale = mix(1, 0.012, $0) }
            s.at(off + 0.61, for: 0.24, Ease.into) { t in
                ring.node.alpha = 0
                line.alpha = 1
                line.xScale = mix(1, 0.012, t)
            }
            s.at(off + 0.85, for: 0.3) { line.alpha = 1 - CGFloat($0) }
            type(s, [("\(s.event.provider.lab.lowercased()):", s.look.tint), (" 0% left", RGBA(0.86, 0.86, 0.9))], at: middle, from: off + 1.05)
            return finish(5.2)
        }
        finish(4.6)
        func finish(_ end: TimeInterval) {
            s.card(at: CGPoint(x: middle.x, y: middle.y - 226 * u), from: 0.6)
            s.end(at: end)
        }
    }

    /// A line of terminal text, typed out, with a cursor that keeps blinking.
    private static func type(_ s: Stage, _ parts: [(text: String, colour: RGBA)], at middle: CGPoint, from start: TimeInterval) {
        let u = s.u, font = Art.font(40 * u, .bold, .monospaced), pace = 0.055
        let letters = parts.flatMap { part in part.text.map { (String($0), part.colour) } }
        let width = NSAttributedString(string: "0", attributes: [.font: font]).size().width, height = Art.measure("0", font).height
        let left = middle.x - width * CGFloat(letters.count + 1) / 2
        for (i, letter) in letters.enumerated() where letter.0 != " " {
            let node = Art.text(letter.0, font, letter.1)
            node.position = CGPoint(x: left + width * (CGFloat(i) + 0.5), y: middle.y)
            node.zPosition = 6
            node.alpha = 0
            s.world.addChild(node)
            s.at(start + Double(i) * pace) { _ in node.alpha = 1 }
        }
        let cursor = SKSpriteNode(color: parts.first?.colour.ns ?? .white, size: CGSize(width: width * 0.86, height: height * 0.78))
        cursor.zPosition = 6
        cursor.alpha = 0
        s.world.addChild(cursor)
        s.always { _, time in
            let typed = (time - start) / pace
            guard typed >= 0 else { return }
            cursor.position = CGPoint(x: left + width * (CGFloat(min(Double(letters.count), typed.rounded(.up))) + 0.5), y: middle.y)
            let done = time - start - Double(letters.count) * pace
            cursor.alpha = done < 0 || done.truncatingRemainder(dividingBy: 0.9) < 0.5 ? 1 : 0
        }
    }

    // MARK: Over pace

    /// A cloud with the lab's mark rains on a small part of the screen.
    static func storm(_ s: Stage) {
        let u = s.u, size = s.size, world = s.world
        let middle = CGPoint(x: size.width / 2, y: size.height * 0.74), box = CGSize(width: 330 * u, height: 176 * u)
        s.shade(at: CGPoint(x: middle.x, y: middle.y - 130 * u), 1_050 * u, 800 * u, 0.58)
        let cloud = Art.sprite("cloud", box) { context, box in
            context.setShadow(offset: CGSize(width: 0, height: -3 * u), blur: 10 * u, color: RGBA(0, 0, 0, 0.4).cgColor)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setFillColor(RGBA(0.66, 0.7, 0.78).cgColor)
            for (x, y, r) in [(0.24, 0.40, 0.17), (0.42, 0.58, 0.23), (0.64, 0.52, 0.20), (0.79, 0.38, 0.15)] {
                context.fillEllipse(in: CGRect(x: box.width * (x - r), y: box.height * y - box.width * r, width: box.width * r * 2, height: box.width * r * 2))
            }
            context.fill(CGRect(x: box.width * 0.24, y: box.height * 0.40 - box.width * 0.17, width: box.width * 0.55, height: box.width * 0.2))
            context.endTransparencyLayer()
        }
        let coin = Art.coin(s.look.marks.first, 84 * u, s.look)
        coin.position = CGPoint(x: 0, y: -4 * u)
        coin.zPosition = 1
        cloud.addChild(coin)
        cloud.zPosition = 4
        s.world.addChild(cloud)
        s.at(0, for: 0.55, Ease.spring) { cloud.position.y = mix(size.height + box.height, middle.y, $0) }
        s.always { _, time in cloud.position.x = middle.x + 13 * u * CGFloat(sin(time * 1.7)) }
        let drop = Art.texture("drop", CGSize(width: 5, height: 22)) { context, box in
            context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: box), cornerWidth: 2.4, cornerHeight: 2.4, transform: nil))
            context.setFillColor(RGBA(0.45, 0.72, 1).cgColor)
            context.fillPath()
        }
        var drops: [(node: SKSpriteNode, speed: CGFloat, floor: CGFloat)] = [], due = 0.0
        let random = s.random, look = s.look, amount = s.amount, floor = middle.y - 290 * u
        s.always { delta, time in
            if time > 0.5, time < 3.4 {
                due += delta * 74 * amount
                while due >= 1 {
                    due -= 1
                    let logo = random.bool(probability: 0.1) && !look.marks.isEmpty
                    let node = logo ? Art.coin(look.marks.first, 22 * u, look) : SKSpriteNode(texture: drop, size: CGSize(width: 4.4 * u, height: random.cgFloat(in: 15...25) * u))
                    node.position = CGPoint(x: cloud.position.x + random.cgFloat(in: -128...128) * u, y: middle.y - 62 * u)
                    node.zPosition = 3
                    world.addChild(node)
                    drops.append((node, random.cgFloat(in: 520...760) * u * (logo ? 0.6 : 1), floor))
                }
            }
            for item in drops {
                item.node.position.y -= item.speed * CGFloat(delta)
                item.node.alpha = min(1, max(0, (item.node.position.y - item.floor) / (60 * u)))
            }
            drops.removeAll { item in
                guard item.node.position.y <= item.floor else { return false }
                item.node.removeFromParent()
                return true
            }
        }
        s.card(at: CGPoint(x: middle.x, y: floor - 52 * u), from: 0.5)
        s.at(3.7, for: 0.5, Ease.into) { cloud.position.y = mix(middle.y, size.height + box.height, $0) }
        s.end(at: 4.3)
    }
}
