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
}
