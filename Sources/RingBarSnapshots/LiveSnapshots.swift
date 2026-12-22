import AppKit
import SwiftUI
import RingBarCore
import RingBarUI
import RingBarDashboard

/// `RingBarSnapshots --live <config.json> [out-dir]`: the menu bar icon, dropdown and dashboard drawn from real data.
/// Each source is read once, exactly as `RingBar --dump` does (the vendor CLIs are asked for usage, read-only), and the
/// configured history file is opened read-only: nothing is recorded, scanned or migrated, and banked resets are never
/// touched. The output holds real usage numbers, so write it outside the repository.
/// `RINGBAR_LIVE_ONLY` narrows a run to the names it lists, such as "Burn,30d,dark".
@MainActor
func renderLiveSnapshots(configPath: String) async throws {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let loaded = ConfigStore(url: URL(fileURLWithPath: configPath), home: home).load(createIfMissing: false, lastGood: nil)
    for issue in loaded.issues { print("config \(issue)") }
    guard !loaded.usingFallback, !loaded.config.enabledRings.isEmpty else {
        print("live snapshots need a config that loads without errors")
        exit(1)
    }
    let config = loaded.config
    let env = RingBarEnvironment(home: home, probesCLI: true)
    let coordinator = RefreshCoordinator(config: config, env: env) { _ in }
    await coordinator.refreshNow()
    let now = env.clock()
    let states = await coordinator.states(now: now)
    let formatter = DisplayFormatter()
    // Every enabled ring, combined in one icon and one menu, as the default `combined` layout draws them.
    var chosenRings: [[SubscriptionState]] = []
    var sections: [MenuSection] = []
    for ring in config.trayRings {
        let ringStates = Attention.ringStates(ring, states: states, config: config, now: now)
        let chosen = Attention.iconSelection(for: ring, states: states, config: config, now: now, rates: RateStore.shared.rates)
        chosenRings.append(chosen)
        sections.append(MenuSection(title: ring.displayLabel, rows: Attention.menuOrder(ringStates).map { state in
            let inIcon = chosen.contains { $0.id == state.id }
            return config.insights.detailedMenu == true
                ? RowPresenter.present(state, now: now, formatter: formatter, inIcon: inIcon)
                : RowPresenter.glance(state, config: config, now: now, formatter: formatter, inIcon: inIcon)
        }))
        print("\(ring.displayLabel) icon shows: " + chosen.map(\.label).joined(separator: ", "))
    }

    let profile = config.insights.tray ?? .starred
    let members = Set(config.visibleRings(profile).flatMap(\.subscriptions).map(\.id))
    let followed = QuotaInsight.expand(config.enabledRings.flatMap { Attention.ringStates($0, states: states, config: config, now: now) },
                                       config: config, now: now)
        .filter { members.contains($0.account) && (profile == .starred ? config.follows($0) : !$0.short) }
    let header = GlanceHeaderView.Content(profile: profile, summary: PaceSummary(followed.map(PaceOutlook.init)))

    let pricing = Pricing(config: config)
    let history = ReadOnlyHistory(settings: config.history, home: home)
    // The announcements the app would show, kept in a scratch folder so the app's own cache stays untouched.
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("RingBarSnapshots-news")
    let news = ResetNews(home: scratch)
    if config.insights.resetNews != false { await news.refresh(Set(config.enabledRings.flatMap(\.subscriptions).map(\.provider)), now: now) }
    let posts = await news.posts
    let only = Set((ProcessInfo.processInfo.environment["RINGBAR_LIVE_ONLY"] ?? "").split(separator: ",").map { $0.lowercased() })
    let allRanges: [(DashboardRange, String)] = [(.month, "30d"), (.week, "7d"), (.day, "24h"), (.quarter, "90d")]
    let named = allRanges.filter { only.contains($0.1) }
    let ranges = named.isEmpty ? Array(allRanges.prefix(3)) : named
    let onlyPages = DashboardPage.allCases.filter { only.contains($0.rawValue.lowercased()) }
    let looks = Appearance.allCases.filter { only.contains($0.rawValue.lowercased()) }
    for a in looks.isEmpty ? Appearance.allCases : looks {
        let model = RingRenderModel(states: chosenRings, appearance: a, monochrome: config.monochrome, icon: config.icon)
        try write(menuBarStrip(model, scale: 6), "live-icon-\(a.rawValue).png")
        try write(MenuPanelRenderer.render(sections: sections, header: header, appearance: a), "live-dropdown-\(a.rawValue).png")
        for (range, name) in ranges {
            let data = DashboardModel(history: history, states: states, config: config, now: now, scope: config.insights.dashboard ?? .starred,
                                      price: { pricing.cost(of: $0) })
            data.range = range
            data.onRefresh = {}  // Draws the controls the app shows; nothing is refreshed or opened from a snapshot.
            data.onSignIn = { _ in }
            data.news = posts
            await data.load()
            let pages: [DashboardPage] = !onlyPages.isEmpty ? onlyPages : range == .month ? DashboardPage.allCases : [.limits]
            for page in pages {
                data.page = page
                try renderPage(data, appearance: a, name: "live-\(page.rawValue)-\(name)")
            }
        }
    }
}
