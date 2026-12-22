import Foundation
import Testing
import RingBarCore
@testable import RingBarDashboard

@MainActor struct DashboardDesignTests {
    func monthOfTokens() async throws -> [TokenBucket] {
        let ledger = FixtureHistory()
        return try await ledger.tokens(.personal, from: ledger.end.addingTimeInterval(-30 * 86_400), to: ledger.end,
                                       granularity: .day)
    }

    @Test func fixtureModelMixLooksLikeRealUse() async throws {
        let buckets = try await monthOfTokens()
        func total(_ model: String) -> Int64 { buckets.filter { $0.model == model }.reduce(0) { $0 + $1.total } }
        let opus = total("claude-opus-5-5"), sonnet = total("claude-sonnet-5-5"), haiku = total("claude-haiku-5-5")
        #expect(opus > 2 * sonnet && sonnet > 2 * haiku && haiku > 0)
        let sol = total("gpt-6.2-sol"), astra = total("gpt-6.2-astra")
        #expect(sol > 2 * astra && astra > 0)
        // Token types: cache reads dominate, then cache writes and input; output is the smallest.
        let read = buckets.reduce(0) { $0 + $1.cacheRead }, write = buckets.reduce(0) { $0 + $1.cacheWrite }
        let input = buckets.reduce(0) { $0 + $1.input }, output = buckets.reduce(0) { $0 + $1.output }
        #expect(read > 5 * (write + input) && output < write && output < input)
    }

    @Test func fixtureVolumeVariesWithQuietWeekends() async throws {
        let buckets = try await monthOfTokens()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Brisbane")!
        let days = Dictionary(grouping: buckets, by: \.start).mapValues { $0.reduce(0) { $0 + Double($1.total) } }
        let weekend = days.filter { calendar.isDateInWeekend($0.key) }.map(\.value)
        let weekday = days.filter { !calendar.isDateInWeekend($0.key) }.map(\.value)
        func mean(_ v: [Double]) -> Double { v.reduce(0, +) / Double(max(v.count, 1)) }
        #expect(!weekend.isEmpty && mean(weekend) < 0.45 * mean(weekday))
        let m = mean(weekday)
        let spread = (weekday.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(weekday.count)).squareRoot() / m
        #expect(spread > 0.15, "weekday totals should not all look the same")
    }

    @Test func eachWindowGetsItsOwnEvenPaceDiagonal() async throws {
        let ledger = FixtureHistory()
        let m = DashboardModel(history: ledger, states: ledger.states, config: FixtureHistory.config, now: ledger.end,
                               price: FixtureHistory.price)
        m.range = .month
        await m.load()
        let view = DashboardView(model: m)
        let groups = Dictionary(grouping: m.points, by: \.subscriptionID)
        let copilot = view.paceSegments(groups["copilot"] ?? [])
        let codex = view.paceSegments(groups["codex"] ?? [])
        // 30 days: the monthly plan shows one or two long diagonals, weekly plans about five.
        #expect((1...2).contains(copilot.count))
        #expect((4...6).contains(codex.count))
        for segment in copilot + codex {
            #expect(segment.start >= m.from && segment.end <= m.now && segment.from < segment.to)
            #expect(segment.from >= 0 && segment.to <= 1)
        }
        // A window wholly inside the range runs from 0 % at its start to 100 % at its reset.
        #expect(codex.contains { abs($0.from) < 1e-9 && abs($0.to - 1) < 1e-9 })
    }

    @Test func statusTextClearsAAOnTheMenu() {
        let menu: [(Appearance, RGBA)] = [(.dark, RGBA(0.17, 0.17, 0.17)), (.light, RGBA(0.965, 0.965, 0.965))]
        for (appearance, background) in menu {
            #expect(RGBA.contrast(IndicatorInk.overText(appearance), background) >= 4.5, "\(appearance)")
            #expect(RGBA.contrast(IndicatorInk.burnText(appearance), background) >= 4.5, "\(appearance)")
        }
    }
}
