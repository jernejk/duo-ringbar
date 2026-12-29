import AppKit
import RingBarCore
import RingBarDashboard
import RingBarUI

/// Draw only fixture pages from --pages. An old and a new build can be compared
/// at the same zoom without installing either one or opening a personal window.
@MainActor
final class Highlights: Film {
    private struct Shot: Sendable {
        let source: String
        let title, notes: [String]
        let start, finish: CGRect
        init(_ source: String, _ title: [String], _ notes: [String], _ from: CGRect, _ to: CGRect? = nil) {
            self.source = source
            self.title = title
            self.notes = notes
            self.start = from
            self.finish = to ?? from
        }
    }
    private nonisolated let props = Props()
    private nonisolated let shots: [Shot]
    private nonisolated let pages: [String: Sheet]
    private nonisolated let ring: RingRenderModel
    private nonisolated let changes: Bool
    private nonisolated let beat = 5.65
    nonisolated var length: Double { Double(shots.count) * beat }
    private var camera: SceneCamera?
    private var current = -1

    init(folder: URL, changes: Bool) throws {
        self.changes = changes
        let whole = Stage.view(0,0,width: 1160), page = Stage.view(183,0,width: 971)
        let pace = Stage.view(183,194,width: 971), compare = Stage.view(197,419,width: 946)
        let work = Stage.view(185,1290,width: 700)
        let chart = Stage.view(184,42,width: 970)
        let old = Shot("before/Overview-light", ["One reset","to plan","around."], ["Before this update, pace","only used the date on","your account."],whole, pace)
        let overview = Shot("after/Overview-dark", ["Will it last","the week?"], ["The bar shows what’s left.","The tick marks even pace.","Dots project future use."], whole, page)
        let plan = Shot("after/Overview-light", ["What if","it resets","early?"], ["Compare hourly budgets.","See how much you risk","if the date slips."],pace, compare)
        let boosts = Shot("after/Overview-light", ["A little","more room."], ["Temporary increases have","an end date. Your actual","readings stay intact."],Stage.view(183,576,width: 970),Stage.view(183,748,width: 970))
        let burn = Shot("after/Burn-dark",["All limits,","one view."],["Open Burn to compare","plans. Follow each line","across real resets."],whole,chart)
        let resets = Shot("after/Resets-dark",["Where did","it reset?"],["See scheduled, manual","and early resets in the","same timeline."],whole,Stage.view(185,18,width: 970))
        let news = Shot("after/Resets-dark",["Big news,","quietly."],["Only major launches and","selected announcements.","Open the source to check."],Stage.view(380,596,width: 774),Stage.view(744,885,width: 405))
        let tokens = Shot("after/Tokens-light",["Cached","or new?"],["The small number includes","fresh input and output.","The ring splits all three."],page,Stage.view(183,140,width: 967))
        let cost = Shot("after/Cost-light",["The value","of a hit."],["See the API estimate and","what the same reads would","cost at full input prices."],Stage.view(182,220,width: 968),Stage.view(182,393,width: 968))
        let leverage = Shot("after/Overview-light",["Worth","the fee?"],["See each plan and the","combined API value per","dollar of subscription."],work,Stage.view(181,1435,width: 505))
        let sky = Shot("codex",["One launch","or four."],["Each Codex family gets","its own place in orbit."],whole)
        let bots = Shot("claude",["A shared","debut."],["Claude families arrive","together in a single scene."],whole)
        let end = Shot("end",[],[],whole)
        if changes {
            shots = [old, plan, boosts, burn, tokens, cost, leverage, news, sky, bots, end]
        } else {
            shots = [Shot("title",[],[],whole),
                     Shot("menu",["Up in the","menu bar."],["One click shows the next","reset and the plan most","likely to run out."],whole),
                     overview, burn, plan, resets, tokens, cost, leverage, sky, bots, end]
        }
        let f = FixtureHistory(), config = FixtureHistory.config
        var icon = config.icon
        icon.style = .nested
        ring = RingRenderModel(rings: [f.states.map(SegmentModel.init(state:))], appearance: .dark, monochrome: false, icon: icon)
        var pictures: [String: Sheet] = [:]
        for key in Set(shots.map(\.source)) where key.contains("/") {
            let file = folder.appendingPathComponent(key + ".png")
            guard let picture = Sheet(contentsOf: file, scale: 1.5) else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey:file.path]) }
            pictures[key] = picture
        }
        if !changes {
            let pinned = Attention.iconSelection(for: config.rings[0], states: f.states, config: config, now: f.end)
            let rows = Attention.menuOrder(f.states).map { state in
                RowPresenter.glance(state, config: config, now: f.end, formatter: DisplayFormatter(), inIcon: pinned.contains { $0.id == state.id })
            }
            let limits = QuotaInsight.expand(f.states,config: config,now: f.end).filter { config.follows($0) }
            let header = GlanceHeaderView.Content(profile: .starred, summary: PaceSummary(limits.map(PaceOutlook.init)))
            guard let menu = MenuPanelRenderer.render(sections: [.init(title: "Personal", rows: rows)], header: header,
                                                      appearance: .dark, scale: 3) else { throw CocoaError(.fileWriteUnknown) }
            pictures["menu"] = Sheet(menu,scale: 3)
        }
        pages = pictures
    }

    func scene(_ t: Double) -> CGImage? {
        let i = min(shots.count - 1, Int(t / beat)), source = shots[i].source
        guard source == "claude" || source == "codex" else { return nil }
        if current != i {
            current = i
            let now = FixtureHistory.reference
            let event = CelebrationEvent.samples(now: now).first { $0.provider.rawValue == source && $0.update?.models.count == 4 }!
            camera = SceneCamera(event, size: CGSize(width: 1440,height: 900), scale: 1, now: now)
        }
        guard let camera else { fatalError("Metal is required for the launch scenes") }
        while camera.isPlaying && camera.time + 1/120 < t - Double(i) * beat { camera.advance(by: 1/60) }
        return camera.picture()
    }

    nonisolated func draw(_ t: Double, on c: Canvas, scene: CGImage?) {
        c.wall(props)
        let i = min(shots.count - 1, Int(t / beat)), shot = shots[i]
        let begin = Double(i)*beat, finish = begin+beat, local = t-begin
        let mint = RGBA(0.40,0.92,0.79), alpha = shown(t,begin,finish,fade: 0.34)
        if ["title","end"].contains(shot.source) {
            let incoming = settled(part(local,0,0.96))
            c.with(alpha: alpha) {
                c.ring(ring,centre: .init(x:960,y:340),size: 330*incoming)
                c.text("RingBar",960,668 + (1-incoming)*45,size: 152,weight: .bold,Canvas.white,side: .centre,tracking: -0.04)
                c.text(shot.source == "title" ? "How much can you use today?" : "Your week, at a glance.",960,795,
                       size: 62,weight: .medium,side: .centre,tracking: -0.02)
                c.text(shot.source == "title" ? "macOS    /    Sample data" : "github.com/jernejk/duo-ringbar",
                       960,950,size: 33,weight: .medium,mint,side: .centre)
            }
            return
        }
        c.with(alpha: alpha) {
            c.ring(ring,centre: .init(x:118,y:119),size: 56)
            c.text(changes ? "RINGBAR    /    29 DEC 2026" : "RINGBAR    /    MACOS",167,129,size: 24,weight: .bold, mint,tracking: 0.05)
            c.text(shot.source.hasPrefix("before") ? "BEFORE   •   SAMPLE DATA" : "SAMPLE DATA",96,975,size: 23,weight: .semibold,Canvas.soft,tracking: 0.09)
        }
        c.words(t,from: begin,to: finish,shot.title,shot.notes,middle: 544)
        if let scene {
            c.image(scene,in: CGRect(x: 432,y: 73,width: 1488,height: 930))
        } else if let sheet = pages[shot.source] {
            if shot.source == "menu" {
                let zoom = 1.64 + 0.15*eased(part(local,1.3,3.5))
                let size = CGSize(width:sheet.size.width*zoom,height:sheet.size.height*zoom)
                let origin = CGPoint(x: Stage.box.midX-size.width/2, y: Stage.box.midY-size.height/2+42*(1-settled(part(local,0,0.72))))
                c.with(alpha: alpha) {
                    c.box(CGRect(origin: origin,size: size), RGBA(0.15,0.15,0.18),radius: 17)
                    c.picture(sheet,at:origin,scale: zoom)
                }
            } else {
                let view = mix(shot.start,shot.finish,eased(part(local,1.03,2.65)))
                c.stage(props,t,from: begin,to: finish-0.3,view: view) { $0.picture(sheet) }
            }
        }
        c.box(CGRect(x: 96,y: 1000,width: 433*t/length,height: 4),mint,radius: 2)
    }
}
