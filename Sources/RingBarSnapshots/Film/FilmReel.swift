import AppKit
import MacReactions
import RingBarCelebrations
import RingBarCore

/// Fixed-seed recordings. Each page owns only its current scenes, including the
/// eight optional MacReactions effects and the reduced-motion presentation.
@MainActor
final class Reel: Film {
    nonisolated let props = Props()
    nonisolated let length = 90.4
    nonisolated let titles = [
        "A solar system in one release", "Luna, Terra, Sol and Astra",
        "Haiku, Sonnet, Opus and Fable", "The whole workshop",
        "Small announcements", "Surprise resets", "Manual resets", "A fresh week",
        "Copilot and Reduce Motion", "Running out", "Over pace", "Over pace",
        "Far over pace", "Far over pace", "Optional effects", "Optional effects"
    ]
    nonisolated let groups: [[Int]] = [
        [35], [27,28,29,30], [31,32,33,34], [36],
        [37,38,39,10], [1,7], [2,8,19], [3,9,18,23],
        [14,15,0], [4,11,20,24], [5,12,16], [21,25],
        [6,13,17], [22,26], [-1,-2,-3,-4], [-5,-6,-7,-8]
    ]
    nonisolated let effects = ["confetti", "balloons", "fireworks", "rain", "lasers", "hearts", "thumbsUp", "thumbsDown"]
    nonisolated let events = CelebrationEvent.samples(now: FixtureHistoryDate)
    private var showing = -1
    private var cameras: [SceneCamera] = []

    init() {
        precondition(groups.flatMap { $0 }.filter { $0 > 0 }.sorted() == Array(1...events.count))
    }
    nonisolated private func frame(_ i: Int, _ n: Int) -> CGRect {
        if n == 1 { return CGRect(x: 220, y: 131, width: 1480, height: 888) }
        let y = n == 2 ? 310 : (i < 2 ? 136 : 600)
        return CGRect(x: n == 3 && i == 2 ? 510 : (i % 2 == 0 ? 48 : 972), y: y, width: 900, height: 430)
    }

    func scene(_ t: Double) -> CGImage? {
        let index = min(groups.count-1, Int(t / 5.65))
        let selection = groups[index], time = t - Double(index) * 5.65
        if showing != index {
            showing = index
            cameras = []
            LabEffect.clear()
            for id in selection {
                let event = events[max(0, id - 1)]
                let effect = id < 0 ? Reaction(id: effects[-id-1]) : nil
                let scale: CGFloat = selection.count == 1 ? 1 : event.short && id > 0 ? 1.3 : 0.6
                guard let camera = SceneCamera(event, size: CGSize(width: 1440, height: 900), scale: scale,
                                               now: FixtureHistoryDate, still: id == 0, effect: effect) else {
                    fatalError("Metal is required to record the animation gallery")
                }
                cameras.append(camera)
            }
        }
        guard let c = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 1920*4,
                                space: Canvas.space, bitmapInfo: Canvas.format) else { return nil }
        for (i, camera) in cameras.enumerated() {
            let id = selection[i], corner = id > 0 && events[id - 1].short
            let local = corner ? time * 0.62 : time
            while camera.isPlaying && camera.time + 1.0/120 < local { camera.advance(by: 1.0/60) }
            guard let picture = camera.picture() else { continue }
            let box = frame(i, selection.count)
            c.saveGState()
            c.translateBy(x: box.midX, y: 1080 - box.midY)
            c.clip(to: .init(x: -box.width/2,y: -box.height/2,width: box.width,height: box.height))
            let scale = corner ? 1.36 : box.width / 1440
            c.scaleBy(x: scale, y: scale)
            c.draw(picture, in: .init(x: corner ? -1150 : -720, y: corner ? -806 : -450, width: 1440, height: 900))
            c.restoreGState()
        }
        return c.makeImage()
    }

    nonisolated func draw(_ t: Double, on c: Canvas, scene: CGImage?) {
        c.wall(props)
        let index = min(groups.count-1, Int(t / 5.65)), selection = groups[index]
        let fade = shown(t, Double(index)*5.65, Double(index+1)*5.65, fade: 0.26)
        let mint = RGBA(0.45,0.94,0.82)
        c.text("RINGBAR    /    ANIMATIONS", 52, 78, size: 23, weight: .bold, mint, tracking: 0.08)
        c.text(String(format: "%02d   /   %02d",index+1,groups.count),1860,78,size: 24,weight: .medium,Canvas.soft,side: .right,mono: true)
        c.with(alpha: fade) {
            c.text(titles[index],960,87,size: 53,weight: .bold,side: .centre,tracking: -0.02)
            for (i,id) in selection.enumerated() {
                let box = frame(i,selection.count)
                c.box(box,RGBA(0.33,0.39,0.66,0.16),radius: 26)
                c.outline(box,RGBA(1,1,1,0.12),radius: 26,width: 1.5)
                let name: String
                if id < 0 { name = effects[-id-1].replacingOccurrences(of: "thumbs", with: "thumbs ").capitalized }
                else if id == 0 { name = "Reduce Motion" }
                else {
                    let event = events[id-1]
                    name = event.update?.title ?? event.provider.lab + "  ·  " + event.title
                }
                c.text(name,box.minX+24,box.minY+41,size: 24,weight: .medium,Canvas.soft)
            }
            if let scene { c.image(scene,in: CGRect(origin: .zero,size: Canvas.size)) }
        }
        c.box(CGRect(x: 48,y: 1054,width: 1824 * t/length,height: 4),mint,radius: 2)
    }
}

private let FixtureHistoryDate = Date(timeIntervalSince1970: 1_798_000_000)
