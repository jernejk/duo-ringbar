import AppKit
import SwiftUI
import RingBarCore
import RingBarUI
import RingBarDashboard

/// `RingBarSnapshots --live <config.json> [out-dir]`: the menu bar icon, dropdown and dashboard drawn from real data.
/// Each source is read once, exactly as `RingBar --dump` does (the vendor CLIs are asked for usage, read-only), and the
/// configured history file is opened read-only: nothing is recorded, scanned or migrated, and banked resets are never
/// touched. The output holds real usage numbers, so write it outside the repository.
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
            RowPresenter.present(state, now: now, formatter: formatter, inIcon: chosen.contains { $0.id == state.id })
        }))
        print("\(ring.displayLabel) icon shows: " + chosen.map(\.label).joined(separator: ", "))
    }

    let pricing = Pricing(config: config)
    let history = ReadOnlyHistory(settings: config.history, home: home)
    let ranges: [(DashboardRange, String)] = [(.month, "30d"), (.week, "7d"), (.day, "24h")]
    for a in Appearance.allCases {
        let model = RingRenderModel(states: chosenRings, appearance: a, monochrome: config.monochrome, icon: config.icon)
        try write(menuBarStrip(model, scale: 6), "live-icon-\(a.rawValue).png")
        try write(MenuPanelRenderer.render(sections: sections, appearance: a), "live-dropdown-\(a.rawValue).png")
        for (range, name) in ranges {
            let data = DashboardModel(history: history, states: states, config: config, now: now, scope: .personal,
                                      price: { pricing.cost(of: $0) })
            data.range = range
            data.onRefresh = {}  // Draws the Retry control the app shows; nothing is refreshed from a snapshot.
            await data.load()
            let pages: [DashboardPage] = range == .month ? DashboardPage.allCases : [.limits]
            for page in pages {
                data.page = page
                try renderPage(data, appearance: a, name: "live-\(page.rawValue)-\(name)")
            }
        }
    }
}
