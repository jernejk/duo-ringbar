import Foundation
import Testing
import RingBarCore
@testable import RingBarDashboard

struct TheoreticalSpendTests {
    let start = T.date(2026, 11, 1)

    func point(_ offset: Double, _ used: Double, window: Double = 0, stale: Bool = false) -> UsagePoint {
        UsagePoint(subscriptionID: "s", at: start.addingTimeInterval(offset), used: used,
                   windowStart: start.addingTimeInterval(window), windowEnd: start.addingTimeInterval(window + T.week),
                   stale: stale)
    }

    @Test func skipsCorrectionsAndAddsResetsOnce() throws {
        let points = [point(600, 0.3), point(900, 0.55), point(1200, 0.5), point(1500, 0.55, window: 20),
                      point(1800, 0.95, stale: true), point(2100, 0.7),
                      point(T.week + 3600, 0.2, window: T.week), point(T.week + 4500, 0.35, window: T.week)]
        let to = start.addingTimeInterval(T.week * 2)
        let partial = TheoreticalSpend.totals(points, from: start.addingTimeInterval(300), to: to)
        let full = TheoreticalSpend.totals(points, from: start, to: to)
        #expect(abs(try #require(partial["s"]) - 0.75) < 1e-8)
        #expect(abs(try #require(full["s"]) - 1.05) < 1e-8)
    }

    @Test func ignoresUnusableAndRepeatedObservations() {
        let first = point(600, 0.6)
        var repeated = point(900, 0.6)
        repeated.observedAt = first.observedAt
        var short = point(1200, 0.9)
        short.windowEnd = start.addingTimeInterval(18000)
        let rows = [first, repeated, short, point(1500, .nan), point(1800, 0.7, stale: true), point(3600, 1)]
        #expect(TheoreticalSpend.totals(rows, from: start.addingTimeInterval(60), to: start.addingTimeInterval(3600)).isEmpty)
    }

    @Test func rangesScaleAndExcludeMissingUsage() {
        let first = TheoreticalSpend(id: "a", label: "A", weeklyUnits: 1.5, fullWeek: 100...200)
        let next = TheoreticalSpend(id: "b", label: "B", weeklyUnits: 0.25, fullWeek: 80...120)
        let missing = TheoreticalSpend(id: "c", label: "C", weeklyUnits: nil, fullWeek: 100...400)
        #expect(TheoreticalSpend.sum([first, next, missing]) == 170...330)
        #expect(TheoreticalSpend.sum([missing]) == nil)
    }

    @MainActor @Test func longRangeMatchesRawHistoryAcrossChunks() async throws {
        let history = FixtureHistory()
        let model = DashboardModel(history: history, states: history.states, config: FixtureHistory.config,
                                   now: history.end, price: FixtureHistory.price)
        model.range = .all
        model.page = .cost
        await model.load()
        let raw = try await history.usage(.personal, from: model.from, to: model.now, resolution: 300)
        #expect(model.recordedTotals == TheoreticalSpend.totals(raw, from: model.from, to: model.now))
        model.providerFilter = "codex"
        #expect(model.theoreticalSpend(for: model.leverage.plans).map(\.id) == ["codex"])
    }
}
