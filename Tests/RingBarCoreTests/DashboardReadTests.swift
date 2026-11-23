import Foundation
import Testing
import RingBarCore
@testable import RingBarDashboard

@MainActor struct DashboardReadTests {
    @Test(arguments: [DashboardRange.day, .month, .all])
    func planValueAndCoverageFollowRange(range: DashboardRange) async {
        let ledger = FixtureHistory()
        var config = FixtureHistory.config
        config.rings[0].subscriptions[2].monthlyPrice = 999
        let m = DashboardModel(history: ledger, states: ledger.states, config: config,
                               now: ledger.end, price: { $0.provider == "codex" ? nil : 100 })
        m.range = range
        await m.load()
        let days = Double(range.days ?? 60)
        #expect(m.ready && m.days == days)
        #expect(abs(m.planCost - days * 300 / 30.44) < 1e-8)
        #expect(m.comparableValue == Double(m.buckets.filter { $0.provider == "claude" }.count) * 100)
        #expect(m.models.contains { $0.provider == "codex" && $0.unpriced })
        #expect(m.noLogs == ["Copilot Max", "SuperGrok Plus", "Antigravity"])
        #expect(!m.points.isEmpty && m.points.allSatisfy { $0.at >= m.from && $0.at < ledger.end })
        #expect(m.cards.first?.id == "codex")
        m.scope = .work
        await m.load()
        #expect(m.ready && m.cards.isEmpty && m.points.isEmpty && m.buckets.isEmpty && m.planCost == 0)
    }

    /// Review B finding 2: a subscription whose id differs from the token account (here "codex-personal" against the
    /// ledger's "codex") must count on both sides of the plan comparison, not only in the plan cost.
    @Test func planValueAttributesTokensWithTheSameMappingAsPlanCost() async throws {
        let ledger = FixtureHistory()
        var config = FixtureHistory.config
        let index = try #require(config.rings[0].subscriptions.firstIndex { $0.id == "codex" })
        config.rings[0].subscriptions[index].id = "codex-personal"
        let m = DashboardModel(history: ledger, states: ledger.states, config: config, now: ledger.end, price: FixtureHistory.price)
        m.range = .month
        await m.load()
        #expect(m.pricedSubscriptions.contains { $0.id == "codex-personal" })
        let codexValue = m.buckets.filter { $0.provider == "codex" }.compactMap { m.values[$0] }.reduce(0, +)
        #expect(codexValue > 0)
        let claudeValue = m.buckets.filter { $0.provider == "claude" }.compactMap { m.values[$0] }.reduce(0, +)
        #expect(abs(m.comparableValue - (codexValue + claudeValue)) < 0.01)
    }

    /// Review B finding 3: refreshing what's shown keeps it on screen; only a new scope or range shows the spinner.
    @Test func aRefreshKeepsTheLoadedDashboardOnScreen() async {
        let ledger = FixtureHistory()
        let m = DashboardModel(history: ledger, states: ledger.states, config: FixtureHistory.config, now: ledger.end,
                               price: FixtureHistory.price)
        await m.load()
        #expect(m.ready)
        m.update(states: ledger.states, config: FixtureHistory.config, now: ledger.end.addingTimeInterval(300))
        let refresh = Task { await m.load() }
        await Task.yield()  // let the refresh start and reach its first await
        #expect(m.ready)  // still showing the previous data while the refresh runs
        await refresh.value
        #expect(m.ready)
    }
}

