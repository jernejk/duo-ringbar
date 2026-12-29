import AppKit
import Testing
@testable import RingBarCore
@testable import RingBarDashboard

@MainActor
struct NavigationTests {
    func model() -> DashboardModel {
        let fixture = FixtureHistory(end: HistoryFixture.time)
        return DashboardModel(history: fixture, states: fixture.states, config: FixtureHistory.config, now: fixture.end, price: FixtureHistory.price)
    }

    /// Makes one change the way a click does, and reports it the way the view does.
    func step(_ model: DashboardModel, _ change: (DashboardModel) -> Void) {
        let old = model.place
        change(model)
        if model.place != old { model.left(old) }
    }

    @Test func backReturnsThroughEveryPlace() throws {
        let model = model(), start = model.place
        #expect(start.page == .overview && !model.canGoBack)
        step(model) { $0.open(.limits) }
        model.offsets[model.place] = 240
        let limits = model.place, quota = try #require(model.quotas.first)
        step(model) { $0.inspect(quota) }
        #expect(model.page == .burn && model.selected == quota.id && model.canGoBack)
        step(model) { $0.goBack() }
        #expect(model.place == limits && model.takeReturnOffset() == 240)
        #expect(model.takeReturnOffset() == 0, "a place scrolls once")
        step(model) { $0.goBack() }
        #expect(model.place == start && !model.canGoBack)
    }

    /// `inspect` switches to All for a limit outside the profile. Back restores the profile too.
    @Test func backRestoresTheProfile() throws {
        let model = model()
        step(model) { $0.scope = .starred }
        let hidden = try #require(model.quotas.last)
        model.toggleStar(hidden)
        #expect(!model.quotas.contains { $0.id == hidden.id })
        step(model) { $0.inspect(hidden) }
        #expect(model.scope == .unified && model.selected == hidden.id)
        step(model) { $0.goBack() }
        #expect(model.scope == .starred && model.page == .overview && model.selected == nil)
    }

    @Test func aLimitOpenedDirectlyLeadsBackToAllOfThem() throws {
        let model = model()
        model.inspect(try #require(model.quotas.first))
        #expect(model.trail.isEmpty && model.canGoBack)
        step(model) { $0.goBack() }
        #expect(model.page == .burn && model.selected == nil)
        step(model) { $0.inspect($0.quotas[0]) }
        step(model) { $0.open(.burn) }
        #expect(model.selected == nil, "Burn again leaves the detail")
    }

    @Test func burnAfterAccountDeepLinkShowsAllStarredLimits() throws {
        let model = model()
        model.scope = .starred
        let i = try #require(model.states.firstIndex { $0.provider == .antigravity })
        model.states[i].snapshot?.quotas = [.init(key: "gemini-week", title: "Gemini", used: 0.2,
            window: .fixed(end: model.now.addingTimeInterval(90_000), length: 604_800))]
        model.reveal("antigravity")
        #expect(model.accountFilter == "antigravity" && model.visibleQuotas.count == 1)
        #expect(model.canGoBack)
        model.open(.burn)
        #expect(model.accountFilter == nil && model.visibleQuotas.count == 5)
        model.reveal("antigravity")
        model.open(.overview)
        model.open(.burn)
        #expect(model.visibleQuotas.count == 5)
    }

    @Test func theMenuHasOneActionPerShortcut() throws {
        let model = model()
        var focused = true, opened = 0, refreshed = 0
        let main = MainMenu(dashboard: { focused ? model : nil }, settings: { opened += 1 }, refresh: { refreshed += 1 })
        let items = main.menu.items.flatMap { $0.submenu?.items ?? [] }.filter { !$0.keyEquivalent.isEmpty }
        let keys = items.map { "\($0.keyEquivalentModifierMask.rawValue) \($0.keyEquivalent)" }
        #expect(Set(keys).count == keys.count)
        #expect(["x", "c", "v", "a", "z", "w", "q"].allSatisfy { key in items.contains { $0.keyEquivalent == key } })
        func item(_ title: String) throws -> NSMenuItem { try #require(items.first { $0.title == title }) }
        func perform(_ item: NSMenuItem) { _ = main.perform(item.action, with: item) }
        for page in DashboardPage.listed {
            let entry = try item(page.rawValue)
            #expect(main.validateMenuItem(entry))
            perform(entry)
            #expect(model.page == page)
        }
        perform(try item("Work"))
        #expect(model.scope == .work)
        perform(try item("Settings…"))
        perform(try item("Refresh Now"))
        #expect(opened == 1 && refreshed == 1)
        let back = try item("Back")
        #expect(!main.validateMenuItem(back), "nowhere to go yet")
        focused = false
        let limits = try item("Limits"), settings = try item("Settings…")
        #expect(!main.validateMenuItem(limits) && main.validateMenuItem(settings))
    }
}
