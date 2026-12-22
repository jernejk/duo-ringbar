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
        #expect(abs((m.leverage.fees ?? 0) - days * 1299 / 30.44) < 1e-8)
        #expect(m.leverage.value == Double(m.buckets.filter { $0.provider == "claude" }.count) * 100)
        #expect(m.models.contains { $0.provider == "codex" && $0.unpriced })
        #expect(m.noLogs == ["Copilot Max", "SuperGrok Plus", "Antigravity"])
        #expect(!m.points.isEmpty && m.points.allSatisfy { $0.at >= m.from && $0.at < ledger.end })
        let mostUrgent = Attention.menuOrder(ledger.states).first?.id
        #expect(mostUrgent != ledger.states.first?.id && m.cards.first?.id == mostUrgent)
        m.scope = .work
        await m.load()
        #expect(m.ready && m.cards.isEmpty && m.points.isEmpty && m.buckets.isEmpty && m.leverage.fees == 0)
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
        #expect(m.leverage.plans.contains { $0.id == "codex-personal" && $0.value != nil })
        let codexValue = m.buckets.filter { $0.provider == "codex" }.compactMap { m.values[$0] }.reduce(0, +)
        #expect(codexValue > 0)
        let claudeValue = m.buckets.filter { $0.provider == "claude" }.compactMap { m.values[$0] }.reduce(0, +)
        #expect(abs((m.leverage.value ?? 0) - (codexValue + claudeValue)) < 0.01)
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

    /// Re-check R10: in Unified, a Personal bucket is never charged to a Work plan.
    @Test func unifiedPlanValueStaysWithinTheBucketsScope() async throws {
        let ledger = FixtureHistory()
        var config = FixtureHistory.config
        let index = try #require(config.rings[0].subscriptions.firstIndex { $0.id == "codex" })
        var work = config.rings[0].subscriptions.remove(at: index)
        work.id = "codex-work"
        config.rings.append(RingConfig(id: "work", label: "Work", scope: .work, subscriptions: [work]))
        let m = DashboardModel(history: ledger, states: ledger.states, config: config, now: ledger.end, scope: .unified,
                               price: FixtureHistory.price)
        await m.load()
        let personalCodex = try #require(m.buckets.first { $0.provider == "codex" && $0.scope == .personal })
        #expect(m.subscriptionID(for: personalCodex) == nil)
        #expect(m.leverage.plans.contains { $0.id == "codex-work" && $0.value == nil })
    }

    /// Re-check R13: coming back to the loaded scope after a cancelled detour shows its data at once.
    @Test func returningToTheLoadedScopeAfterACancelledSwitchIsNotBlank() async {
        let ledger = FixtureHistory()
        let m = DashboardModel(history: GatedHistory(base: ledger), states: ledger.states, config: FixtureHistory.config,
                               now: ledger.end, price: FixtureHistory.price)
        await m.load()
        #expect(m.ready)
        m.scope = .work
        let detour = Task { await m.load() }
        for _ in 0..<20 { await Task.yield() }
        #expect(!m.ready)
        m.scope = .personal
        detour.cancel()
        let back = Task { await m.load() }
        for _ in 0..<5 { await Task.yield() }
        #expect(m.ready)
        await back.value
        await detour.value
        #expect(m.ready)
    }
}

extension DashboardReadTests {
    /// Cross-check: an account id only matches a subscription of the bucket's own provider (a Codex bucket with the
    /// fallback account "codex" is never credited to a Claude plan whose id happens to be "codex").
    @Test func accountIDsMatchOnlyTheBucketsProvider() async throws {
        let ledger = FixtureHistory()
        var config = FixtureHistory.config
        let claude = try #require(config.rings[0].subscriptions.firstIndex { $0.provider == .claude })
        let codex = try #require(config.rings[0].subscriptions.firstIndex { $0.provider == .codex })
        config.rings[0].subscriptions[codex].id = "codex-personal"
        config.rings[0].subscriptions[claude].id = "codex"
        let m = DashboardModel(history: ledger, states: ledger.states, config: config, now: ledger.end, price: FixtureHistory.price)
        let bucket = TokenBucket(start: ledger.end, provider: "codex", account: "codex", scope: .personal, model: "gpt-6.2-sol")
        #expect(m.subscriptionID(for: bucket) == "codex-personal")
    }
}

/// A history whose Work queries wait until cancelled, to hold a load mid-flight.
struct GatedHistory: HistoryReading {
    let base: FixtureHistory
    func gate(_ filter: ScopeFilter) async throws {
        if filter == .work { try await Task.sleep(for: .seconds(60)) }
    }
    func usage(_ filter: ScopeFilter, from: Date, to: Date, resolution: TimeInterval?) async throws -> [UsagePoint] {
        try await gate(filter)
        return try await base.usage(filter, from: from, to: to, resolution: resolution)
    }
    func tokens(_ filter: ScopeFilter, from: Date, to: Date, granularity: TokenGranularity) async throws -> [TokenBucket] {
        try await gate(filter)
        return try await base.tokens(filter, from: from, to: to, granularity: granularity)
    }
    func resets(_ filter: ScopeFilter, from: Date, to: Date) async throws -> [ResetEvent] { [] }
    func windowOutcomes(_ filter: ScopeFilter, limit: Int, now: Date) async throws -> [WindowOutcome] {
        try await gate(filter)
        return try await base.windowOutcomes(filter, limit: limit, now: now)
    }
    func coverage(_ filter: ScopeFilter) async throws -> HistoryCoverage {
        try await gate(filter)
        return try await base.coverage(filter)
    }
}
