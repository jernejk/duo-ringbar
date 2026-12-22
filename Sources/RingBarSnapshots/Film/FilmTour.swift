import AppKit
import RingBarCelebrations
import RingBarCore
import RingBarDashboard
import RingBarUI

/// The README's tour: what RingBar answers, shown in the app itself with sample data. It's cut to "Electric Dreams" by
/// Scott Buckley: a beat is 0.8 s, bar n starts at 0.85 + 3.2 n, and the last chord comes at 84.05.
@MainActor
final class Tour: Film {
    nonisolated static func bar(_ n: Double) -> Double { 0.85 + 3.2 * n }
    nonisolated var length: Double { 90.4 }

    nonisolated let props = Props()
    nonisolated let pages: [DashboardPage: Sheet], light: [DashboardPage: Sheet]
    nonisolated let limitsBefore: Sheet, limitsAfter: Sheet, detail: Sheet
    nonisolated let menu: Sheet, barIdle: Sheet, barOpen: Sheet, ringX: CGFloat
    nonisolated let segments: [SegmentModel]
    private let events: [CelebrationEvent], today = Date(timeIntervalSince1970: 1_798_000_000)
    private var cameras: [String: SceneCamera] = [:]

    init() async throws {
        let fixture = FixtureHistory(), states = fixture.states
        var config = FixtureHistory.config
        config.icon.style = .nested
        func model(_ config: RingBarConfig, _ scope: ScopeFilter = .starred) async -> DashboardModel {
            let made = DashboardModel(history: fixture, states: states, config: config, now: fixture.end, scope: scope, price: FixtureHistory.price)
            made.news = fixture.posts
            await made.load()
            return made
        }
        let main = await model(config)
        var dark: [DashboardPage: Sheet] = [:], bright: [DashboardPage: Sheet] = [:]
        for page in DashboardPage.listed {
            main.page = page
            dark[page] = try Capture.page(main)
        }
        for page in [DashboardPage.pace, .history] {
            main.page = page
            bright[page] = try Capture.page(main, appearance: .light)
        }
        pages = dark
        light = bright
        main.page = .burn
        main.selected = "copilot"
        detail = try Capture.page(main)
        // One limit isn't followed yet.
        var fewer = config
        fewer.insights.starred = ["claude", "codex", "copilot", "grok"]
        let choosing = await model(fewer, .personal)
        choosing.page = .limits
        limitsBefore = try Capture.page(choosing)
        let chosen = await model(config, .personal)
        chosen.page = .limits
        limitsAfter = try Capture.page(chosen)

        let formatter = DisplayFormatter(timeZone: TimeZone(identifier: "Australia/Brisbane")!), end = fixture.end
        let icon = Attention.iconSelection(for: config.rings[0], states: states, config: config, now: end)
        let rows = Attention.menuOrder(states).map { state in
            RowPresenter.glance(state, config: config, now: end, formatter: formatter, inIcon: icon.contains { $0.id == state.id })
        }
        let followed = QuotaInsight.expand(states, config: config, now: end).filter { config.follows($0) }
        let header = GlanceHeaderView.Content(profile: .starred, summary: PaceSummary(followed.map(PaceOutlook.init)))
        guard let panel = MenuPanelRenderer.render(sections: [.init(title: "Personal", rows: rows)], header: header, appearance: .dark, scale: 4) else { throw CocoaError(.fileWriteUnknown) }
        menu = Sheet(panel, scale: 4)
        segments = states.map(SegmentModel.init(state:))
        let model = RingRenderModel(rings: [icon.map(SegmentModel.init(state:))], appearance: .dark, monochrome: false, icon: config.icon)
        var x: CGFloat = 0
        let bars = [false, true].map { open in
            canvas(width: Tour.desk.width, height: 24, scale: 8) { _ in x = drawMenuBar(model, width: Tour.desk.width, highlighted: open, clock: "Tue 24 Nov  00:00").ringX }
        }
        guard let idle = bars[0], let open = bars[1] else { throw CocoaError(.fileWriteUnknown) }
        barIdle = Sheet(idle, scale: 8)
        barOpen = Sheet(open, scale: 8)
        ringX = x
        events = CelebrationEvent.samples(now: today)
    }

    // MARK: Celebrations, which only the main thread can draw

    /// The scenes in the grid: when each begins, and which.
    nonisolated static let grid: [(start: Double, kind: CelebrationKind, provider: ProviderKind)] = [
        (59.43, .weeklyReset, .claude), (59.83, .weeklyReset, .antigravity), (60.40, .monthlyReset, .copilot), (61.10, .bankedReset, .codex),
    ]

    func scene(_ t: Double) -> CGImage? {
        if t >= Tour.bar(17) - 0.4, t < Tour.bar(18.5) + 0.3 { return play("tibo", .surpriseReset, .codex, from: Tour.bar(17) - 0.4, t, full: true) }
        if t >= Tour.bar(19.5), t < Tour.bar(21) + 0.3 { return play("palm", .out, .copilot, from: Tour.bar(20) - 1.45, t, full: true) }
        guard t >= Tour.bar(18.5) - 0.1, t < Tour.bar(19.5) + 0.3 else { return nil }
        let size = CGSize(width: 1_920, height: 1_080), c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: Canvas.space, bitmapInfo: Canvas.format)
        for (i, cell) in Tour.grid.enumerated() {
            guard let picture = play("grid\(i)", cell.kind, cell.provider, from: cell.start, t, full: false) else { continue }
            c?.draw(picture, in: CGRect(x: CGFloat(i % 2) * 960, y: CGFloat(1 - i / 2) * 540, width: 960, height: 540))
        }
        return c?.makeImage()
    }

    private func play(_ name: String, _ kind: CelebrationKind, _ provider: ProviderKind, from start: Double, _ t: Double, full: Bool) -> CGImage? {
        let local = t - start
        guard local >= 0, let event = events.first(where: { $0.kind == kind && $0.provider == provider }) else { return nil }
        if cameras[name] == nil || cameras[name]!.time > local + 0.001 {
            cameras[name] = SceneCamera(event, size: full ? CGSize(width: 1_600, height: 900) : CGSize(width: 1_440, height: 810), scale: full ? 1.6 : 0.9, now: today)
        }
        guard let camera = cameras[name] else { return nil }
        while camera.isPlaying, camera.time + 1 / 120 < local { camera.advance(by: 1 / 60) }
        return camera.picture()
    }

    // MARK: The film

    nonisolated func draw(_ t: Double, on c: Canvas, scene: CGImage?) {
        c.wall(props)
        title(t, c)
        week(t, c)
        menuScene(t, c)
        overview(t, c)
        stars(t, c)
        burn(t, c)
        resets(t, c)
        celebrations(t, c, scene)
        worth(t, c)
        sources(t, c)
        keys(t, c)
        ending(t, c)
        let dark = 1 - eased(part(t, 0, 0.5)) + eased(part(t, length - 0.9, 0.85))
        if dark > 0.002 { c.box(CGRect(origin: .zero, size: Canvas.size), RGBA(0, 0, 0, min(1, dark))) }
    }

    nonisolated private func ringModel(_ parts: [SegmentModel], _ grow: (Int) -> Double) -> RingRenderModel {
        var icon = IconSettings()
        icon.style = .nested
        let drawn = parts.enumerated().map { i, part in
            var next = part
            next.remaining = Int(Double(part.remaining) * grow(i))
            next.hasRemainder = next.remaining > 0
            return next
        }
        return RingRenderModel(rings: [drawn], appearance: .dark, monochrome: false, icon: icon)
    }

    nonisolated private func title(_ t: Double, _ c: Canvas) {
        let end = Tour.bar(1)
        guard t < end + 0.3 else { return }
        c.layer(alpha: 1 - eased(part(t, end - 0.1, 0.35)), in: CGRect(origin: .zero, size: Canvas.size)) {
            c.ring(ringModel(segments) { settled(part(t, 0.25 + 0.13 * Double($0), 1.5)) }, centre: CGPoint(x: 960, y: 360), size: 380)
            let x = part(t, Tour.bar(0) - 0.1, 0.7), y = part(t, 1.55, 0.7)
            c.with(alpha: eased(min(1, x * 1.6))) { _ = c.text("RingBar", 960, 730 + 40 * (1 - settled(x)), size: 150, weight: .bold, Canvas.white, side: .centre, tracking: -0.03) }
            c.with(alpha: eased(min(1, y * 1.6))) { _ = c.text("Will your AI plans last the week?", 960, 842 + 30 * (1 - settled(y)), size: 60, weight: .medium, Canvas.soft, side: .centre, tracking: -0.01) }
        }
    }

    /// One line sweeps over a week. A busy plan is ahead of it and runs dry, a quiet one leaves allowance behind.
    nonisolated private func week(_ t: Double, _ c: Canvas) {
        let start = Tour.bar(1), stop = Tour.bar(2), end = Tour.bar(4)
        guard t > start - 0.05, t < end + 0.3 else { return }
        let page = CGRect(origin: .zero, size: Canvas.size)
        c.layer(alpha: eased(part(t, start, 0.4)) * (1 - eased(part(t, end - 0.05, 0.3))), in: page) {
            let left: CGFloat = 330, width: CGFloat = 1_400, day = width / 7, height: CGFloat = 96
            let thursday = 3.9 / 7
            // Monday to Thursday, a pause to read, then on to the reset.
            let clock = thursday * eased(part(t, start + 0.8, 2.4)) + (1 - thursday) * eased(part(t, Tour.bar(2.5), 1.6))
            func wobble(_ x: Double, _ k: Double) -> Double { 0.012 * sin(x * 43 + k) * sin(.pi * min(1, x * 1.02)) }
            let busy = min(1, clock / thursday + wobble(clock, 0.4) * (clock < thursday ? 1 : 0)), quiet = 0.55 * clock + wobble(clock, 2)
            let claude = RGBA(hex: "#E08A6B")!, codex = RGBA(hex: "#5BB894")!, now = left + width * clock
            let out = eased(part(t, stop - 0.05, 0.35)), reset = part(t, Tour.bar(3), 0.6)
            for (i, name) in ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].enumerated() {
                let on = clock * 7 >= Double(i) && clock * 7 < Double(i + 1)
                c.text(name, left + day * (CGFloat(i) + 0.5), 905, size: 36, weight: on ? .semibold : .regular, on ? Canvas.white : Canvas.faint, side: .centre)
                if i > 0 { c.box(CGRect(x: left + day * CGFloat(i) - 1, y: 385, width: 2, height: 470), RGBA(1, 1, 1, 0.06)) }
            }
            for (y, mark, colour, used) in [(430.0, BrandMark.claude, claude, busy), (680.0, .openai, codex, quiet)] {
                let track = CGRect(x: left, y: y, width: width, height: height)
                c.mark(mark, centre: CGPoint(x: left - 88, y: track.midY), size: 74, colour)
                c.box(track, RGBA(1, 1, 1, 0.075), radius: 22)
                c.c.saveGState()
                c.c.addPath(Canvas.rounded(track, 22))
                c.c.clip()
                c.box(CGRect(x: left, y: y, width: width * used, height: height), colour)
                if mark == .claude, out > 0 {
                    // The days that are left without anything to use.
                    let dry = CGRect(x: left + width * thursday, y: y, width: width * (1 - thursday), height: height)
                    c.box(track, RGBA(0.85, 0.24, 0.30, 0.55 * out))
                    c.c.clip(to: dry)
                    c.c.setStrokeColor(RGBA(1, 0.55, 0.58, 0.5 * out).cgColor)
                    c.c.setLineWidth(5)
                    for k in stride(from: dry.minX - 100, to: dry.maxX + 100, by: 26) { c.c.move(to: CGPoint(x: k, y: dry.maxY)); c.c.addLine(to: CGPoint(x: k + 90, y: dry.minY)) }
                    c.c.strokePath()
                }
                if mark == .openai, reset > 0 {
                    // What the reset takes away.
                    let rest = CGRect(x: left + width * quiet, y: y, width: width * (1 - quiet), height: height)
                    c.box(rest, RGBA(0.98, 0.76, 0.36, 0.85 * sin(.pi * min(1, reset * 1.1 + 0.12)) + 0.16))
                }
                c.c.restoreGState()
            }
            c.with(alpha: out) {
                c.text("Out", left + 26, 497, size: 52, weight: .bold, Canvas.white)
                c.text("3 days with nothing left", left + width * (thursday + (1 - thursday) / 2), 495, size: 44, weight: .semibold, Canvas.white, side: .centre)
            }
            if t < stop { c.text("\(Int((busy * 100).rounded()))% used", max(left + 26, left + width * busy - 26), 495, size: 44, weight: .semibold, RGBA(0.13, 0.06, 0.04, min(1, busy * 5)), side: busy > 0.2 ? .right : .left, mono: true) }
            c.text("\(Int((quiet * 100).rounded()))% used", left + width * quiet - 26, 745, size: 44, weight: .semibold, RGBA(0.03, 0.12, 0.09, min(1, max(0, quiet * 7 - 1))), side: .right, mono: true)
            c.with(alpha: eased(part(t, Tour.bar(3) + 0.15, 0.4))) { _ = c.text("45% gone at the reset", left + width * (1 + quiet) / 2, 744, size: 44, weight: .semibold, RGBA(1, 0.90, 0.68), side: .centre) }
            // Now.
            c.box(CGRect(x: now - 4, y: 372, width: 8, height: 474), Canvas.white, radius: 4)
            c.box(CGRect(x: now - 58, y: 322, width: 116, height: 54), Canvas.white, radius: 27)
            c.text(clock >= 1 ? "Reset" : "Now", now, 360, size: 33, weight: .bold, RGBA(0.07, 0.08, 0.13), side: .centre)
        }
        for (from, to, line) in [(start + 0.1, stop - 0.1, "One week. One allowance."), (stop, Tour.bar(3) - 0.15, "Too fast, and Thursday is the end."), (Tour.bar(3), end, "Too slow, and the rest is gone.")] {
            guard t >= from, t <= to else { continue }
            let x = part(t, from, 0.55), gone = eased(part(t, to - 0.22, 0.22))
            c.with(alpha: eased(min(1, x * 1.6)) * (1 - gone)) { _ = c.text(line, 960, 212 + 36 * (1 - settled(x)) - 14 * gone, size: 92, weight: .bold, Canvas.ink, side: .centre, tracking: -0.022) }
        }
    }

    // MARK: The menu

    nonisolated static let desk = CGSize(width: 740, height: 569)

    nonisolated private func menuScene(_ t: Double, _ c: Canvas) {
        let start = Tour.bar(4), end = Tour.bar(7)
        guard t > start - 0.05, t < end + 0.35 else { return }
        let ring = CGPoint(x: ringX + 9, y: 12), x = min(ringX - 8, Tour.desk.width - menu.size.width - 8), top: CGFloat = 28
        let camera = Camera(keys: [(start, Stage.view(centre: CGPoint(x: ring.x - 4, y: 46), width: 172), 0),
                                   (start + 1.0, Stage.view(0, 0, width: Tour.desk.width), 1.1),
                                   (Tour.bar(5) - 0.2, Stage.view(x - 16, 20, width: 398), 1.2),
                                   (Tour.bar(6) - 0.2, Stage.view(x - 16, 176, width: 398), 1.2)])
        let view = camera.at(t), clicked = start + 0.8, open = part(t, clicked + 0.05, 0.22)
        c.stage(props, t, from: start, to: end, view: view, fill: RGBA(0.16, 0.16, 0.30)) { c in
            let desk = CGRect(x: -60, y: 0, width: Tour.desk.width + 120, height: Tour.desk.height + 60)
            let colours = CGGradient(colorsSpace: Canvas.space, colors: [RGBA(0.13, 0.17, 0.30).cgColor, RGBA(0.30, 0.22, 0.42).cgColor, RGBA(0.60, 0.36, 0.42).cgColor] as CFArray, locations: [0, 0.6, 1])!
            c.c.saveGState()
            c.c.clip(to: desk)
            c.c.drawLinearGradient(colours, start: desk.origin, end: CGPoint(x: desk.maxX, y: desk.maxY), options: [])
            c.c.restoreGState()
            c.picture(t > clicked ? barOpen : barIdle)
            if open > 0 {
                c.with(alpha: open) {
                    c.c.setShadow(offset: CGSize(width: 0, height: -14 * c.c.ctm.a), blur: 30 * c.c.ctm.a, color: CGColor(gray: 0, alpha: 0.6))
                    c.box(CGRect(x: x + 1, y: top + 1, width: menu.size.width - 2, height: menu.size.height - 2), RGBA(0.17, 0.17, 0.17), radius: 10)
                    c.c.setShadow(offset: .zero, blur: 0, color: nil)
                    c.picture(menu, at: CGPoint(x: x, y: top))
                }
            }
            // First the sentence, then the one that runs out.
            let s = x + 8, w = menu.size.width - 16
            c.spotlight(CGRect(x: s, y: top + 44, width: w, height: 52), in: view, shown(t, Tour.bar(5) + 0.9, Tour.bar(6) - 0.2))
            c.spotlight(CGRect(x: s, y: top + 224, width: w, height: 52), in: view, shown(t, Tour.bar(6) + 0.9, Tour.bar(6) + 2.0))
        }
        c.words(t, from: start + 0.1, to: Tour.bar(6), ["The", "answer", "first."], ["Who is over pace, who runs", "out first, and where you", "still have room."])
        c.words(t, from: Tour.bar(6) + 0.05, to: end, ["Out", "tomorrow", "at 22:57."], ["Almost a week before it", "resets. Now you know."], accent: RGBA(1, 0.52, 0.55))
        // The pointer comes in, opens the menu, waits, and goes to the dashboard.
        let link = CGPoint(x: x + 90, y: top + 424)
        let begin = CGPoint(x: Stage.box.midX + 330, y: Stage.box.midY + 260), target = camera.place(ring, clicked), later = camera.place(link, t)
        let go = eased(part(t, start + 0.05, 0.7)), down = eased(part(t, Tour.bar(6) + 1.7, 0.8)), click = Tour.bar(6) + 2.7
        var at = CGPoint(x: mix(begin.x, target.x, go), y: mix(begin.y, target.y, go))
        if t > clicked + 0.2 { let rest = camera.place(ring, t); at = CGPoint(x: mix(rest.x, later.x, down), y: mix(rest.y, later.y, down)) }
        let visible = shown(t, start + 0.1, clicked + 0.75, fade: 0.25) + shown(t, Tour.bar(6) + 1.6, end + 0.25, fade: 0.25)
        c.click(at: camera.place(ring, clicked), part(t, clicked, 0.55))
        c.click(at: camera.place(link, click), part(t, click, 0.55))
        c.with(alpha: visible) { c.pointer(at: at, size: 1.5, press: shown(t, clicked - 0.08, clicked + 0.12, fade: 0.08) + shown(t, click - 0.08, click + 0.12, fade: 0.08)) }
    }

    // MARK: The dashboard

    nonisolated private func overview(_ t: Double, _ c: Canvas) {
        let start = Tour.bar(7), end = Tour.bar(10), ahead = Tour.bar(9)
        guard t > start - 0.05, t < end + 0.35, let page = pages[.overview] else { return }
        let camera = Camera(keys: [(start, Stage.view(0, 0, width: 1_160), 0), (start + 1.5, Stage.view(184, 62, width: 960), 1.3), (Tour.bar(8) + 0.4, Stage.view(560, 250, width: 590), 1.4),
                                   (ahead - 0.7, Stage.view(190, 530, width: 850), 1.5)])
        let view = camera.at(t)
        c.stage(props, t, from: start, to: end, view: view) { c in
            c.picture(page)
            // The week fills in from today.
            let chart = CGRect(x: 384, y: 766, width: 736, height: 156), x = eased(part(t, ahead + 0.35, 1.7))
            if x < 1 {
                c.box(CGRect(x: chart.minX + chart.width * x, y: chart.minY, width: chart.width * (1 - x), height: chart.height), RGBA(0.114, 0.122, 0.176))
                if x > 0 { c.box(CGRect(x: chart.minX + chart.width * x - 1, y: chart.minY - 4, width: 2, height: chart.height + 8), RGBA(1, 1, 1, 0.8)) }
            }
            c.spotlight(CGRect(x: 200, y: 767, width: 926, height: 30), in: view, radius: 8, shown(t, ahead + 2.15, end))
        }
        c.words(t, from: start + 0.1, to: ahead - 0.45, ["Every plan", "on one", "page."], ["The bar is what's left. The", "white line is where an even", "week would be. Dots are", "what you'll still use."])
        c.words(t, from: ahead - 0.3, to: end, ["See the", "week", "ahead."], ["Who runs out, and when", "each limit comes back."])
    }

    nonisolated private func stars(_ t: Double, _ c: Canvas) {
        let start = Tour.bar(10), end = Tour.bar(12), click = Tour.bar(10.75)
        guard t > start - 0.05, t < end + 0.35 else { return }
        let camera = Camera(keys: [(start, Stage.view(0, 0, width: 1_160), 0), (start + 0.5, Stage.view(186, 268, width: 690), 1.3)]), star = CGPoint(x: 220, y: 526)
        c.stage(props, t, from: start, to: end, view: camera.at(t)) { c in
            c.picture(t < click ? limitsBefore : limitsAfter)
            let pop = part(t, click, 0.5)
            if pop > 0, pop < 1 {
                for i in 0..<8 {
                    let a = Double(i) / 8 * 2 * .pi, r = 9 + 15 * settled(pop)
                    c.box(CGRect(x: star.x + r * cos(a) - 1.6 * (1 - pop), y: star.y + r * sin(a) - 1.6 * (1 - pop), width: 3.2 * (1 - pop), height: 3.2 * (1 - pop)), RGBA(0.98, 0.80, 0.42), radius: 2)
                }
            }
        }
        // The ring in the menu bar follows.
        let show = part(t, start + 1.2, 0.6), leave = eased(part(t, end - 0.05, 0.3)), box = CGRect(x: 1_440, y: 640 + 60 * (1 - settled(show)), width: 330, height: 306)
        c.layer(alpha: eased(show) * (1 - leave), in: box.insetBy(dx: -60, dy: -60)) {
            c.c.saveGState()
            c.c.setShadow(offset: CGSize(width: 0, height: -10), blur: 40, color: CGColor(gray: 0, alpha: 0.8))
            c.box(box, RGBA(0.10, 0.105, 0.155), radius: 34)
            c.c.restoreGState()
            c.outline(box, RGBA(1, 1, 1, 0.16), radius: 34, width: 1.5)
            let grow = settled(part(t, click + 0.15, 1.1)), four = [segments[0], segments[1], segments[2], segments[3]]
            c.ring(t < click + 0.15 ? ringModel(four) { _ in 1 } : ringModel(segments) { $0 == 4 ? grow : 1 }, centre: CGPoint(x: box.midX, y: box.minY + 130), size: 210)
            c.text("Menu bar", box.midX, box.maxY - 30, size: 30, weight: .medium, Canvas.soft, side: .centre)
        }
        c.words(t, from: start + 0.1, to: end, ["Star what", "matters."], ["The ring, the menu and", "every page follow the", "same stars."])
        let begin = CGPoint(x: Stage.box.midX + 200, y: Stage.box.maxY - 60), go = eased(part(t, start + 0.9, 1.35)), goal = camera.place(star, t)
        c.click(at: goal, part(t, click, 0.55), RGBA(0.98, 0.80, 0.42))
        c.with(alpha: shown(t, start + 0.8, click + 1.4, fade: 0.25)) {
            let away = eased(part(t, click + 0.5, 0.9))
            c.pointer(at: CGPoint(x: mix(begin.x, goal.x + 4, go) + 90 * away, y: mix(begin.y, goal.y + 4, go) + 120 * away), size: 1.5, press: shown(t, click - 0.08, click + 0.12, fade: 0.08))
        }
    }

    nonisolated private func burn(_ t: Double, _ c: Canvas) {
        let start = Tour.bar(12), turn = Tour.bar(14), end = Tour.bar(15)
        guard t > start - 0.05, t < end + 0.35, let page = pages[.burn] else { return }
        let camera = Camera(keys: [(start, Stage.view(0, 0, width: 1_160), 0), (start + 1.3, Stage.view(496, 178, width: 420), 1.5), (turn - 1.6, Stage.view(0, 0, width: 1_160), 1.3)])
        let view = camera.at(t)
        c.stage(props, t, from: start, to: turn, view: view) { c in
            c.picture(page)
            // The lines draw themselves from left to right.
            let chart = CGRect(x: 246, y: 226, width: 882, height: 236), x = eased(part(t, start + 0.25, 1.9))
            if x < 1 { c.box(CGRect(x: chart.minX + chart.width * x, y: chart.minY, width: chart.width * (1 - x), height: chart.height), RGBA(0.114, 0.122, 0.176)) }
        }
        let zoom = Camera(keys: [(turn, Stage.view(0, 0, width: 1_160), 0), (turn + 1.1, Stage.view(180, 60, width: 965), 1.3)])
        c.stage(props, t, from: turn, to: end, view: zoom.at(t)) { $0.picture(detail) }
        c.words(t, from: start + 0.1, to: turn - 0.35, ["Dots,", "not gaps."], ["Your laptop slept? Dots", "bridge the hours without", "a reading."])
        c.words(t, from: turn - 0.2, to: end, ["One click", "deeper."], ["When it runs out, and the", "daily budget that makes", "it last."])
        let row = CGPoint(x: 520, y: 683), click = turn - 0.12, go = eased(part(t, turn - 1.3, 1.0))
        let begin = CGPoint(x: Stage.box.midX + 420, y: Stage.box.maxY - 20), goal = camera.place(row, t)
        c.click(at: camera.place(row, click), part(t, click, 0.55))
        c.with(alpha: shown(t, turn - 1.35, turn + 0.35, fade: 0.25)) {
            c.pointer(at: CGPoint(x: mix(begin.x, goal.x, go), y: mix(begin.y, goal.y, go)), size: 1.5, press: shown(t, click - 0.08, click + 0.12, fade: 0.08))
        }
    }

    nonisolated private func resets(_ t: Double, _ c: Canvas) {
        let start = Tour.bar(15), end = Tour.bar(17)
        guard t > start - 0.05, t < end + 0.35, let page = pages[.resets] else { return }
        let camera = Camera(keys: [(start, Stage.view(0, 0, width: 1_160), 0), (start + 0.8, Stage.view(184, 186, width: 960), 1.2), (Tour.bar(16) + 0.1, Stage.view(184, 574, width: 960), 1.4)])
        c.stage(props, t, from: start, to: end - 0.1, view: camera.at(t)) { c in
            c.picture(page)
            let chart = CGRect(x: 366, y: 244, width: 756, height: 258), x = eased(part(t, start + 0.4, 1.7))
            if x < 1 { c.box(CGRect(x: chart.minX + chart.width * x, y: chart.minY, width: chart.width * (1 - x), height: chart.height), RGBA(0.114, 0.122, 0.176)) }
        }
        c.words(t, from: start + 0.1, to: end - 0.1, ["Every reset,", "and why."], ["On time, early, by hand, or", "announced for everyone."])
    }

    // MARK: Celebrations

    nonisolated private func celebrations(_ t: Double, _ c: Canvas, _ scene: CGImage?) {
        let start = Tour.bar(17), grid = Tour.bar(18.5), palm = Tour.bar(19.5), end = Tour.bar(21), all = CGRect(origin: .zero, size: Canvas.size)
        guard t > start - 0.15, t < end + 0.3 else { return }
        c.layer(alpha: eased(part(t, start - 0.15, 0.25)) * (1 - eased(part(t, end, 0.3))), in: all) {
            desktop(c, all)
            if t < grid || t >= palm {
                if let scene { c.image(scene, in: all) }
            } else {
                for i in 0..<4 {
                    let on = part(t, max(grid - 0.05, Tour.grid[i].start), 0.3), box = CGRect(x: CGFloat(i % 2) * 960, y: CGFloat(i / 2) * 540, width: 960, height: 540).insetBy(dx: 7, dy: 7)
                    c.c.saveGState()
                    c.c.addPath(Canvas.rounded(box, 26))
                    c.c.clip()
                    desktop(c, box)
                    c.with(alpha: eased(on)) { if let scene { c.image(scene, in: all) } }
                    c.c.restoreGState()
                }
            }
            let line = t < grid ? "An early reset gets a proper party." : t < palm ? "Every lab, and every reason, has its own." : "Out of Copilot. Again."
            let from = t < grid ? start : t < palm ? grid : palm, to = t < grid ? grid : t < palm ? palm : end, x = part(t, from + 0.05, 0.5)
            let width = Lettering.shared.line(line, size: 60, weight: .bold, tracking: -0.02, mono: false).width
            c.with(alpha: eased(min(1, x * 1.6)) * (1 - eased(part(t, to - 0.2, 0.2)))) {
                let y = (t < palm && t >= grid ? 540 : 1_006) + 30 * (1 - settled(x))
                c.box(CGRect(x: 960 - width / 2 - 46, y: y - 56, width: width + 92, height: 112), RGBA(0.05, 0.055, 0.09, 0.9), radius: 56)
                c.text(line, 960, y + 21, size: 60, weight: .bold, Canvas.white, side: .centre, tracking: -0.02)
            }
        }
    }

    nonisolated private func desktop(_ c: Canvas, _ box: CGRect) {
        c.c.saveGState()
        c.c.clip(to: box)
        let colours = CGGradient(colorsSpace: Canvas.space, colors: [RGBA(0.13, 0.17, 0.30).cgColor, RGBA(0.30, 0.22, 0.42).cgColor, RGBA(0.60, 0.36, 0.42).cgColor] as CFArray, locations: [0, 0.6, 1])!
        c.c.drawLinearGradient(colours, start: box.origin, end: CGPoint(x: box.maxX, y: box.maxY), options: [])
        c.box(CGRect(x: box.minX, y: box.minY, width: box.width, height: 40 * box.width / 1_920), RGBA(0, 0, 0, 0.35))
        c.c.restoreGState()
    }

    // MARK: What it's worth, and where it comes from

    nonisolated private func worth(_ t: Double, _ c: Canvas) {
        let start = Tour.bar(21), end = Tour.bar(23), turn = Tour.bar(22)
        guard t > start - 0.05, t < end + 0.35, let tokens = pages[.tokens], let cost = pages[.cost] else { return }
        let camera = Camera(keys: [(start, Stage.view(184, 60, width: 965), 0), (start + 1.6, Stage.view(184, 60, width: 900), 1.6)])
        c.stage(props, t, from: start, to: turn, view: camera.at(t)) { c in
            c.picture(tokens)
            // The columns grow.
            let chart = CGRect(x: 270, y: 166, width: 856, height: 199), x = settled(part(t, start + 0.3, 1.4))
            if x < 1 { c.box(CGRect(x: chart.minX, y: chart.minY, width: chart.width, height: chart.height * (1 - x)), RGBA(0.114, 0.122, 0.176)) }
        }
        let zoom = Camera(keys: [(turn, Stage.view(184, 566, width: 965), 0), (turn + 0.7, Stage.view(190, 572, width: 640), 1.4)])
        let view = zoom.at(t)
        c.stage(props, t, from: turn, to: end, view: view) { c in
            c.picture(cost)
            c.spotlight(CGRect(x: 200, y: 622, width: 620, height: 66), in: view, shown(t, turn + 1.4, end))
        }
        c.words(t, from: start + 0.1, to: turn - 0.1, ["Every", "token", "counted."], ["Claude, Codex, Grok and", "Antigravity, from the logs", "on your Mac."])
        c.words(t, from: turn + 0.05, to: end, ["Worth", "the fee?"], ["What the same work costs", "at API prices, per dollar", "of subscription."])
    }

    /// Five labs flow into one file.
    nonisolated private func sources(_ t: Double, _ c: Canvas) {
        let start = Tour.bar(23), end = Tour.bar(25)
        guard t > start - 0.05, t < end + 0.3 else { return }
        c.layer(alpha: eased(part(t, start, 0.35)) * (1 - eased(part(t, end - 0.05, 0.3))), in: CGRect(origin: .zero, size: Canvas.size)) {
            let rows: [(BrandMark, String, String, String)] = [
                (.claude, "Claude", "the CLI's own usage", "#E08A6B"), (.openai, "Codex", "the app server and session files", "#5BB894"),
                (.copilot, "Copilot", "GitHub's quota API", "#A98BF5"), (.grok, "Grok", "Grok Bot and the CLI", "#E6E7EC"), (.antigravity, "Antigravity", "the agy CLI", "#7AA5FF"),
            ]
            let store = CGRect(x: 1_330, y: 380, width: 380, height: 390)
            for (i, row) in rows.enumerated() {
                let y = 330 + CGFloat(i) * 124, x = part(t, start + 0.15 + 0.12 * Double(i), 0.55), colour = RGBA(hex: row.3)!, shift = -60 * (1 - settled(x))
                let from = CGPoint(x: 860, y: y), to = CGPoint(x: store.minX, y: 470 + CGFloat(i) * 52)
                let a = CGPoint(x: from.x + 220, y: from.y), b = CGPoint(x: to.x - 220, y: to.y)
                c.with(alpha: eased(min(1, x * 1.5))) {
                    c.box(CGRect(x: 180 + shift, y: y - 48, width: 96, height: 96), colour.withAlpha(0.16), radius: 26)
                    c.mark(row.0, centre: CGPoint(x: 228 + shift, y: y), size: 56, colour)
                    c.text(row.1, 306 + shift, y - 4, size: 44, weight: .semibold, Canvas.white, tracking: -0.01)
                    c.text(row.2, 306 + shift, y + 38, size: 30, weight: .regular, Canvas.soft)
                    let line = CGMutablePath()
                    line.move(to: from)
                    line.addCurve(to: to, control1: a, control2: b)
                    c.c.setStrokeColor(colour.withAlpha(0.30).cgColor)
                    c.c.setLineWidth(4)
                    c.c.addPath(line)
                    c.c.strokePath()
                }
                // Readings on their way.
                for k in 0..<5 {
                    let p = ((t - start - 0.7) * 0.42 + Double(k) / 5 + Double(i) * 0.13).truncatingRemainder(dividingBy: 1)
                    guard t > start + 0.7 + 0.1 * Double(i), p > 0 else { continue }
                    let q = 1 - p, px = q * q * q * from.x + 3 * q * q * p * a.x + 3 * q * p * p * b.x + p * p * p * to.x
                    let py = q * q * q * from.y + 3 * q * q * p * a.y + 3 * q * p * p * b.y + p * p * p * to.y, r = 8.0
                    c.box(CGRect(x: px - r, y: py - r, width: 2 * r, height: 2 * r), colour.withAlpha(sin(.pi * p)), radius: r)
                }
            }
            let s = part(t, start + 0.35, 0.6)
            c.with(alpha: eased(s)) {
                // A disk drum: the history file.
                let top: CGFloat = 46, side = RGBA(0.15, 0.16, 0.25), lid = RGBA(0.22, 0.235, 0.36)
                let body = CGMutablePath()
                body.move(to: CGPoint(x: store.minX, y: store.minY + top))
                body.addLine(to: CGPoint(x: store.minX, y: store.maxY - top))
                body.addCurve(to: CGPoint(x: store.maxX, y: store.maxY - top), control1: CGPoint(x: store.minX, y: store.maxY + 16), control2: CGPoint(x: store.maxX, y: store.maxY + 16))
                body.addLine(to: CGPoint(x: store.maxX, y: store.minY + top))
                body.closeSubpath()
                c.c.setFillColor(side.cgColor)
                c.c.addPath(body)
                c.c.fillPath()
                c.c.setFillColor(lid.cgColor)
                c.c.fillEllipse(in: CGRect(x: store.minX, y: store.minY, width: store.width, height: 2 * top))
                c.c.setStrokeColor(RGBA(1, 1, 1, 0.13).cgColor)
                c.c.setLineWidth(2)
                c.c.strokeEllipse(in: CGRect(x: store.minX, y: store.minY, width: store.width, height: 2 * top))
                c.text("Your Mac", store.midX, store.midY + 48, size: 60, weight: .bold, Canvas.white, side: .centre, tracking: -0.02)
                c.text("history.sqlite", store.midX, store.midY + 98, size: 32, weight: .medium, Canvas.soft, side: .centre)
            }
            let x = part(t, start + 0.1, 0.55)
            c.with(alpha: eased(min(1, x * 1.6))) { _ = c.text("Read here. Recorded here.", 960, 190 + 36 * (1 - settled(x)), size: 92, weight: .bold, Canvas.ink, side: .centre, tracking: -0.022) }
            c.with(alpha: eased(part(t, start + 1.6, 0.5))) { _ = c.text("Personal plans only. Your history stays on your Mac.", 960, 1_000, size: 40, weight: .medium, Canvas.soft, side: .centre) }
        }
    }

    /// ⌘1 to ⌘8, one page on every half beat.
    nonisolated private func keys(_ t: Double, _ c: Canvas) {
        let start = Tour.bar(25), end = Tour.bar(26), step = 0.4
        guard t > start - 0.05, t < end + 0.3 else { return }
        let index = min(7, max(0, Int((t - start) / step))), page = DashboardPage.listed[index], since = t - start - Double(index) * step
        let bright = page == .pace || page == .history, sheet = (bright ? light[page] : pages[page]) ?? limitsAfter
        c.stage(props, t, from: start, to: end - 0.02, view: Stage.view(0, 0, width: 1_160), fill: bright ? RGBA(0.96, 0.96, 0.98) : Stage.page) { $0.picture(sheet) }
        c.words(t, from: start + 0.05, to: end, ["All of it", "on keys."], [], middle: 380)
        c.with(alpha: shown(t, start + 0.05, end + 0.1, fade: 0.25)) {
            let press = max(0, 1 - since / 0.3)
            c.key("⌘", centre: CGPoint(x: 176, y: 640), size: 148, press: 0.55)
            c.key("\(index + 1)", centre: CGPoint(x: 350, y: 640), size: 148, press: press)
            c.text(page.rawValue, 100, 800, size: 46, weight: .semibold, Canvas.white, tracking: -0.01)
        }
    }

    nonisolated private func ending(_ t: Double, _ c: Canvas) {
        let start = Tour.bar(26)
        guard t > start - 0.02 else { return }
        c.layer(alpha: eased(part(t, start, 0.12)), in: CGRect(origin: .zero, size: Canvas.size)) {
            c.ring(ringModel(segments) { settled(part(t, start + 0.06 * Double($0), 1.1)) }, centre: CGPoint(x: 960, y: 330), size: 330 + 26 * (1 - settled(part(t, start, 0.9))))
            c.text("RingBar", 960, 652, size: 132, weight: .bold, Canvas.white, side: .centre, tracking: -0.03)
            let x = part(t, start + 0.8, 0.7)
            c.with(alpha: eased(min(1, x * 1.6))) { _ = c.text("Know on Monday if you'll run out on Thursday.", 960, 762 + 26 * (1 - settled(x)), size: 58, weight: .medium, Canvas.ink, side: .centre, tracking: -0.012) }
            c.with(alpha: eased(part(t, start + 1.8, 0.7))) {
                c.text("All numbers in this film are sample data.", 960, 950, size: 30, weight: .regular, Canvas.soft, side: .centre)
                c.text("Music: “Electric Dreams” by Scott Buckley, CC BY 4.0, shortened. www.scottbuckley.com.au", 960, 996, size: 30, weight: .regular, Canvas.soft, side: .centre)
            }
        }
    }
}
