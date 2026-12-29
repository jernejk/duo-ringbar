import AppKit
import RingBarCore
import SpriteKit

/// SpriteKit looks down onto a tilted orbital plane. Positive depth faces the viewer.
/// Keep all bodies in that same space, including the mark on the surface of Sol.
struct LaunchOrbit {
    static let centreZ = 3.0
    static let tilt = 0.16
    static let flattening = 0.32
    static let inner = 255.0, outer = 343.0

    let position: CGPoint
    let z: Double
    let scale: Double

    init(_ family: ModelFamily, group: [ModelFamily], time: Double) {
        let many = group.count > 1
        let moon = family == .luna && group.contains(.terra)
        let size, phase, radius: Double
        switch family {
        case _ where !many:
            (size, phase, radius) = (1.18, 0, Self.inner)
        case .sol:
            (size, phase, radius) = (1.24, 0, 0)
        case .astra:
            (size, phase, radius) = (0.85, .pi, Self.outer)
        case .luna where moon:
            (size, phase, radius) = (0.25, 0, Self.inner)
        case .luna:
            (size, phase, radius) = (0.46, 1.6, Self.inner)
        default:
            (size, phase, radius) = (0.85, 0, Self.inner)
        }
        let angle = 5.9 * Ease.inOut(min(1, time / 4.6)) + time * 0.09 + phase
        var x = radius * cos(angle), y = radius * Self.flattening * sin(angle)
        var depth = -radius / Self.inner * sin(angle)
        var start = 0.18 * Double(group.firstIndex(of: family) ?? 0)
        if moon {
            // Centre the small orbit on Terra. The moon crosses in front below the
            // planet and is eclipsed above it. Neither ordering depends on launch order.
            let local = 3.7 * time, distance = 98.0
            let projected = distance * Self.magnification(depth)
            x += projected * cos(local)
            y += projected * Self.flattening * sin(local)
            depth -= distance / Self.inner * sin(local)
            start = 0.18 * Double(group.firstIndex(of: .terra) ?? 0) + 0.22
        }
        position = CGPoint(x: x * cos(Self.tilt) - y * sin(Self.tilt),
                           y: y * cos(Self.tilt) + x * sin(Self.tilt))
        z = Self.centreZ + depth
        let intro = max(0, min(1, (time - start) / 0.8))
        scale = size * Self.magnification(depth) * (moon ? Ease.out(intro) : Ease.spring(intro))
    }

    private static func magnification(_ depth: Double) -> Double { 1 / (1 - 0.155 * depth) }
}

extension Scenes {
    /// Each body has a place in the same system even if its siblings ship separately.
    static func launch(_ s: Stage) {
        guard let models = s.event.update?.models, !models.isEmpty else { return still(s) }
        let u = s.u, centre = CGPoint(x: s.size.width / 2, y: s.size.height * 0.57)
        s.shade(at: centre, 1_350 * u, 900 * u, 0.52)
        let cast = SKNode()
        cast.position = centre
        cast.setScale(u)
        s.world.addChild(cast)
        if s.event.provider == .codex { orrery(s, cast, models) }
        else { workshop(s, cast, models) }
        s.card(at: CGPoint(x: centre.x, y: centre.y - 245 * u), from: 0.62)
        s.end(at: 5.6, fade: 0.55)
    }

    private static func orrery(_ s: Stage, _ cast: SKNode, _ models: [ModelLaunch]) {
        let many = models.count > 1
        let paths = Art.sprite("launch orbits \(many)", CGSize(width: 880, height: 390)) { ctx, _ in
            ctx.translateBy(x: 440, y: 195)
            ctx.rotate(by: LaunchOrbit.tilt)
            ctx.setLineWidth(1.6)
            for r in many ? [LaunchOrbit.inner, LaunchOrbit.outer] : [LaunchOrbit.inner] {
                ctx.setStrokeColor(RGBA(0.72, 0.85, 1, 0.36).cgColor)
                let minor = r * LaunchOrbit.flattening
                ctx.strokeEllipse(in: .init(x: -r, y: -minor, width: r * 2, height: minor * 2))
            }
        }
        paths.alpha = 0
        cast.addChild(paths)
        s.at(0.15, for: 0.8, Ease.out) { paths.alpha = $0 }
        let sun = models.contains { $0.family == .sol } && many
        let mark = Art.glyph(.codex, sun ? 82 : 130, RGBA(1, 1, 1))
        mark.zPosition = LaunchOrbit.centreZ + 0.001
        mark.setScale(0)
        cast.addChild(mark)
        s.at(0, for: 0.67, Ease.spring) { mark.setScale($0) }

        let families = models.map(\.family)
        for family in families {
            let body = globe(family)
            body.setScale(0)
            cast.addChild(body)
            s.always { _, t in
                let orbit = LaunchOrbit(family, group: families, time: t)
                body.position = orbit.position
                body.zPosition = orbit.z
                body.setScale(orbit.scale)
                body.zRotation = t * (family == .sol ? 0.42 : 0.08) - 0.2
            }
        }
        sparks(s, cast, many ? 20 : 12)
    }

    private static func globe(_ family: ModelFamily) -> SKSpriteNode {
        Art.sprite("globe \(family)", CGSize(width: 224, height: 224)) { c, _ in
            c.translateBy(x: 112, y: 112)
            let colours: [String] = switch family {
            case .terra: ["#BAFFFD", "#4599FA", "#1C3282"]
            case .sol: ["#FFFECB", "#FFBB32", "#E9571A"]
            case .astra: ["#F9D3FF", "#A375FF", "#392488"]
            default: ["#FFFFFF", "#CFDBF6", "#61799F"]
            }
            func belt(_ front: Bool) {
                c.saveGState()
                c.rotate(by: 0.32)
                c.clip(to: .init(x: -112, y: front ? -44 : 0, width: 224, height: 44))
                c.setStrokeColor(RGBA(0.94, 0.79, 1, 0.92).cgColor)
                c.setLineWidth(9)
                c.strokeEllipse(in: CGRect(x: -99, y: -23, width: 198, height: 46))
                c.restoreGState()
            }
            if family == .astra { belt(false) }
            if family == .sol {
                c.setFillColor(RGBA(1, 0.74, 0.18).cgColor)
                for i in 0..<24 {
                    c.rotate(by: .pi / 12)
                    c.move(to: .init(x: -6, y: 57))
                    c.addLine(to: .init(x: 0, y: i.isMultiple(of: 2) ? 100 : 80))
                    c.addLine(to: .init(x: 6, y: 57))
                    c.fillPath()
                }
            }
            let sphere = CGRect(x: -60, y: -60, width: 120, height: 120)
            c.saveGState()
            c.addEllipse(in: sphere)
            c.clip()
            let stops = colours.map { RGBA(hex: $0)!.cgColor }
            if let fill = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: stops as CFArray, locations: [0, 0.58, 1]) {
                c.drawRadialGradient(fill, startCenter: CGPoint(x: -22, y: 28), startRadius: 2, endCenter: .zero, endRadius: 62, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            if family == .luna {
                for (x,y,r): (CGFloat, CGFloat, CGFloat) in [(-29,17,12), (-8,37,6), (27,-18,16), (12,-37,5), (-35,-24,8)] {
                    c.setFillColor(RGBA(0.22, 0.27, 0.44, 0.28).cgColor)
                    c.fillEllipse(in: CGRect(x: x-r, y: y-r, width: 2*r, height: 2*r))
                }
            } else if family == .terra {
                c.setFillColor(RGBA(0.26, 0.88, 0.62).cgColor)
                for points: [(CGFloat, CGFloat)] in [[(-61,29),(-20,47),(-5,28),(-33,10),(-16,-2),(-43,3)], [(-18,2),(0,-9),(-4,-29),(-25,-50),(-29,-15)],[(30,49),(66,15),(44,-16),(24,-34),(30,-9),(9,14)]] {
                    c.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
                    c.fillPath()
                }
            }
            c.restoreGState()
            if family == .astra { belt(true) }
        }
    }

    private static func workshop(_ s: Stage, _ cast: SKNode, _ models: [ModelLaunch]) {
        let many = models.count > 1
        for (i, model) in models.enumerated() {
            let family = model.family
            let tone: RGBA = switch family {
            case .haiku: RGBA(0.96, 0.68, 0.30)
            case .sonnet: RGBA(0.87, 0.46, 0.33)
            case .opus: RGBA(0.95, 0.36, 0.23)
            default: RGBA(0.73, 0.49, 0.99)
            }
            let robot = SKNode()
            let scale: CGFloat = (many ? 1.12 : 1.75) * (family == .haiku ? 0.82 : family == .opus ? 1.14 : 1)
            let x = (CGFloat(i) - CGFloat(models.count - 1) / 2) * 224
            let start = 0.12 + Double(i) * 0.24
            let head = Art.sprite("robot \(family)", CGSize(width: 166, height: 176)) { c, _ in
                func block(_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ h: CGFloat,_ color: RGBA,_ r: CGFloat = 4) {
                    c.setFillColor(color.cgColor)
                    c.addPath(CGPath(roundedRect: .init(x: x,y: y,width: w,height: h), cornerWidth: r, cornerHeight: r, transform: nil))
                    c.fillPath()
                }
                let dark = RGBA(0.13,0.09,0.14), light = RGBA(1,0.95,0.81)
                if family == .opus {
                    for j in 0...2 { block(56 + CGFloat(j)*21, 133, 12, j == 1 ? 29 : 20, light) }
                    block(56,131,54,12,light)
                } else if family == .fable {
                    for j in 0...2 {
                        let y = CGFloat(j) * 6
                        block(8+y, 90+y, 65, 40, light)
                        block(93-y, 90+y, 65, 40, light)
                    }
                } else {
                    block(80,128,6,24,tone)
                    block(75,148,16,16,light,8)
                }
                block(49,12,19,36,tone)
                block(98,12,19,36,tone)
                block(41,10,28,12,light)
                block(97,10,28,12,light)
                block(44,36,78,52,tone,11)
                block(64,51,38,12,dark)
                for j in 0..<(family == .haiku ? 1 : family == .sonnet ? 2 : 3) { block(68 + CGFloat(j) * 11,54,7,6,light,2) }
                block(24,75,118,66,tone,19)
                block(30,85,106,48,dark,14)
                block(39,125,87,3,RGBA(1,1,1,0.28))
            }
            robot.addChild(head)
            for side: CGFloat in [-1, 1] {
                let eye = Art.sprite("lamp", CGSize(width: 12,height: 21)) { c, size in
                    c.setFillColor(RGBA(1,0.98,0.84).cgColor)
                    c.fill(CGRect(origin: .zero,size: size).insetBy(dx: 1, dy: 1))
                }
                eye.position = CGPoint(x: side * 23,y: 20)
                robot.addChild(eye)
                s.at(start + 1.52, for: 0.2) { eye.yScale = 1 - 0.9 * sin(.pi * $0) }
                let hand = Art.sprite("mitten \(family)", CGSize(width: 22,height: 46)) { c, size in
                    c.setFillColor(tone.cgColor)
                    c.addPath(CGPath(roundedRect: CGRect(origin: .zero,size: size),cornerWidth: 8,cornerHeight: 8,transform: nil))
                    c.fillPath()
                }
                hand.anchorPoint.y = 0.85
                hand.position = CGPoint(x: side * 46,y: -19)
                robot.addChild(hand)
                s.always { _, t in
                    let tt = max(0,t-start)
                    let wave = (side > 0 || family == .opus) ? (1.8 + 0.42 * sin(tt*10)) * sin(.pi * min(1, tt/3.8)) : 0
                    hand.zRotation = side * (0.3 + wave)
                }
            }
            cast.addChild(robot)
            robot.setScale(0)
            s.always { _, t in
                let tt = max(0,t-start)
                let hop = max(0, sin(min(1,tt/0.8) * .pi)) * 86
                let bob = family == .fable ? 24 + 12*sin(4*tt) : 4*sin(5*tt)
                robot.position = CGPoint(x: x, y: hop + bob + 78*scale - 105)
                robot.setScale(scale * Ease.spring(min(1, tt / 0.54)))
                robot.zRotation = 0.06 * sin(4*tt)
            }
        }
        sparks(s, cast, many ? 16 : 9)
    }

    private static func sparks(_ s: Stage, _ cast: SKNode, _ count: Int) {
        for i in 0..<count {
            let angle = Double(i) * 2.4
            let light = Art.text("✦", Art.font(23, .bold), RGBA(1, 0.92, 0.73))
            light.position = CGPoint(x: (285 + 47 * Double(i % 4)) * cos(angle), y: 30 + 198 * sin(angle))
            light.setScale(0)
            light.zPosition = -1
            cast.addChild(light)
            s.at(Double(i) * 0.11, for: 2.8) { t in
                light.setScale(pow(sin(t * .pi), 2))
                light.zRotation = t * .pi
            }
        }
    }
}
