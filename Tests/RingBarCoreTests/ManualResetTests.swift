import Foundation
import Testing
@testable import RingBarCore
@testable import RingBarDashboard

struct ManualResetTests {
    let now = T.date(2026, 12, 12, 20, 37)
    let first = T.date(2026, 12, 13, 8, 37)
    let last = T.date(2026, 12, 26, 16, 9)
    let sub = T.sub("codex", provider: .codex)
    var config: RingBarConfig { T.config([sub]) }

    var account: CodexAccountSnapshot {
        var live = Banked.live(used: 0.21, resetIn: 160, available: 2, now: now)
        live.credits = [
            ResetCredit(id: "later", status: "available", expiresAt: last),
            ResetCredit(id: "gone", status: "consumed", expiresAt: now.addingTimeInterval(5)),
            ResetCredit(id: "soon", status: "available", expiresAt: first)
        ]
        return live
    }

    func row(_ state: SubscriptionState, at date: Date) -> RowPresentation {
        RowPresenter.present(state, now: date, formatter: DisplayFormatter(timeZone: T.brisbane))
    }

    struct Rollout: UsageSource {
        let id = "rollouts"
        let label = "Codex rollouts"
        func read(now: Date) async -> SourceOutcome {
            .reading(.init(usedFraction: 0.25, window: .fixed(end: now.addingTimeInterval(6 * 86400), length: T.week),
                           observedAt: now, source: label))
        }
    }

    @Test func newerRolloutStillShowsManualDeadlineWithSpendingOff() async throws {
        let clock = TestClock(now)
        let fake = FakeResetClient(live: account, clock: clock)
        let source = CodexAppServerSource(client: fake)
        _ = await source.read(now: now)
        clock.advance(60)
        let provider = SourcedProvider(subscriptionID: sub.id, sources: [source, Rollout()], resetFallback: nil,
                                       clock: { clock.now })
        let snapshot = await provider.fetch()
        #expect(snapshot.source == "Codex rollouts")
        #expect(snapshot.usedFraction == 0.25)
        #expect(snapshot.manualResets?.checkedAt == now)
        #expect(await fake.reads == 1)
        #expect(await fake.consumes.isEmpty)
        let state = StateBuilder.build(sub, snapshot: snapshot, config: config, now: clock.now)
        let presentation = row(state, at: clock.now)
        let deadline = try #require(presentation.lines.first)
        #expect(deadline.isDeadline && deadline.tone == .warning)
        #expect(deadline.text == "Manual reset expires in 11h 59m\nSun 13 Dec 08:37 · 2 available")
        #expect(presentation.lines.contains { $0.text.hasPrefix("Weekly reset ") })
        #expect(presentation.accessibilityLabel.contains(deadline.text))
        #expect(StatusSummary.lines([state], now: clock.now)[0].contains("Manual reset expires"))
        let usedUp = StateBuilder.build(T.sub("other"), snapshot: T.snapshot(used: 1, elapsed: 0.5, at: now),
                                        config: config, now: clock.now)
        #expect(Attention.menuOrder([usedUp, state], now: clock.now).first?.id == sub.id)
        #expect(Attention.menuOrder([state, usedUp], now: first).first?.id == usedUp.id)
    }

    @Test func creditClockAdvancesIndependentlyAndExpiresAtTheBoundary() throws {
        let balance = try #require(ManualResetBalance(account, checkedAt: now))
        #expect(balance.active(at: now)?.expiries == [first, last])
        #expect(balance.active(at: first.addingTimeInterval(-1))?.count == 2)
        let remaining = try #require(balance.active(at: first))
        #expect(remaining.count == 1)
        #expect(remaining.next == last)
        #expect(!remaining.urgent(at: last.addingTimeInterval(-86401)))
        #expect(remaining.urgent(at: last.addingTimeInterval(-86400)))
        #expect(balance.active(at: last) == nil)
        #expect(balance.active(at: now.addingTimeInterval(-121)) == nil)
    }

    @Test func noWeeklyReadingStillShowsFinalHourAndDropsExpiredDeadline() async {
        var live = account
        live.weekly = nil
        let source = CodexAppServerSource(client: FakeResetClient(live: live, clock: TestClock(now)))
        let time = now
        let provider = SourcedProvider(subscriptionID: sub.id, sources: [source], resetFallback: nil, clock: { time })
        let snapshot = await provider.fetch()
        let state = StateBuilder.build(sub, snapshot: snapshot, config: config, now: now)
        #expect(state.freshness == .unknown)
        let finalHour = row(state, at: first.addingTimeInterval(-3600))
        #expect(finalHour.lines.first?.tone == .critical)
        #expect(finalHour.lines.first?.text.contains("checked ") == true)
        #expect(row(state, at: first.addingTimeInterval(-1)).lines.first?.text.contains("<1m") == true)
        #expect(row(state, at: first).lines.first?.text.hasPrefix("1 manual reset · expires Sat 26 Dec 16:09") == true)
        #expect(!row(state, at: last).accessibilityLabel.contains("manual reset"))
    }

    @Test func undatedCreditsNeverBorrowTheWeeklyDeadline() {
        var live = account
        live.credits = []
        var snapshot = T.snapshot(used: 0.1, elapsed: 0.99, at: now)
        snapshot.manualResets = ManualResetBalance(live, checkedAt: now)
        let state = StateBuilder.build(sub, snapshot: snapshot, config: config, now: now)
        #expect(row(state, at: now).lines.first?.text == "2 manual resets available")
        #expect(state.manualResets(at: now)?.next == nil)
        let other = StateBuilder.build(T.sub("other", provider: .claude), snapshot: snapshot, config: config, now: now)
        #expect(other.manualResets(at: now) == nil)
    }

    @Test func newerBalanceWinsEvenWhenUsageWasHeldOrCached() async throws {
        let home = try TempHome()
        let clock = TestClock(now)
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: home.url, clock: { clock.now })) { _ in }
        let usage = T.snapshot(used: 0.25, elapsed: 0.03, at: now)
        await coordinator.accept(usage, for: sub.id)
        clock.advance(10)
        var cached = UsageSnapshot.unknown(source: "CLI", fetchedAt: clock.now, reason: "No week")
        cached.manualResets = ManualResetBalance(account, checkedAt: clock.now)
        await coordinator.accept(cached, for: sub.id)
        let combined = await coordinator.states(now: clock.now).first
        #expect(combined?.used == 0.25)
        #expect(combined?.manualResets(at: clock.now)?.count == 2)
        clock.advance(10)
        var empty = account
        empty.availableResets = 0
        empty.weekly = nil
        await coordinator.injectAccount(empty, afterReset: false, expecting: sub)
        await coordinator.accept(cached, for: sub.id)
        let updated = await coordinator.states(now: clock.now).first
        #expect(updated?.manualResets(at: clock.now) == nil)
        #expect(updated?.used == 0.25)
        await coordinator.apply(config: config)
        let cleared = await coordinator.states(now: clock.now).first
        #expect(cleared?.snapshot == nil)
    }

    @Test func schedulerWakesAtWarningAndExpiryEvenWithNoWeeklyWindow() async throws {
        let home = try TempHome()
        let clock = TestClock(first.addingTimeInterval(-86_410))
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: home.url, clock: { clock.now })) { _ in }
        var live = account
        live.weekly = nil
        await coordinator.injectAccount(live, afterReset: false, expecting: sub)
        let warning = await coordinator.nextWake(now: clock.now)
        #expect(warning.delay == 11)
        clock.advance(86_400)
        let expiry = await coordinator.nextWake(now: clock.now)
        #expect(expiry.delay == 11)
        let cached = await coordinator.states(now: clock.now).first?.snapshot
        clock.advance(1)
        let cleared = Banked.live(used: 0, resetIn: 168, available: 0, now: clock.now)
        await coordinator.injectAccount(cleared, afterReset: true, expecting: sub)
        if let cached { await coordinator.accept(cached, for: sub.id) }
        let refreshed = await coordinator.states(now: clock.now).first
        #expect(refreshed?.used == 0)
        #expect(refreshed?.manualResets(at: clock.now) == nil)
    }

    @Test func savingReminderLeavesSpendingOff() throws {
        let home = try TempHome()
        let url = try home.write("config.json", RingBarConfig.defaultJSON)
        let store = ConfigStore(url: url, home: home.url)
        let loaded = store.load(createIfMissing: false, lastGood: nil)
        var edited = loaded.config
        edited.insights.manualResetExpiry = true
        try store.saveSettings(edited, expected: loaded.stamp).get()
        let saved = store.load(createIfMissing: false, lastGood: nil).config
        #expect(saved.insights.manualResetExpiry == true)
        #expect(saved.rings == loaded.config.rings)
        let codex = try #require(saved.rings.flatMap(\.subscriptions).first { $0.provider == .codex })
        #expect(codex.bankedResets?.mode == .off)
    }

    @Test func remindersAreOptInAndFireOncePerDeadlineEvenWithoutWeeklyUsage() {
        var snapshot = UsageSnapshot.unknown(source: "CLI", fetchedAt: now, reason: "No week")
        snapshot.manualResets = ManualResetBalance(account, checkedAt: now)
        let state = StateBuilder.build(sub, snapshot: snapshot, config: config, now: now)
        var settings = InsightsSettings()
        var marks: [String: Double] = [:]
        func alerts(_ date: Date) -> [String] {
            QuotaAlerts.evaluate(QuotaInsight.expand([state], config: config, now: date), settings: settings, marks: &marks)
        }
        #expect(alerts(now).isEmpty)
        #expect(marks.isEmpty)
        settings.manualResetExpiry = true
        #expect(alerts(now).first?.contains("Manual reset expires in 12h") == true)
        #expect(alerts(now.addingTimeInterval(60)).isEmpty)
        #expect(alerts(first).isEmpty)
        #expect(alerts(last.addingTimeInterval(-86_400)).count == 1)
        #expect(alerts(last.addingTimeInterval(-1)).isEmpty)
        #expect(alerts(last).isEmpty)
    }

    @MainActor @Test func deadlinesStayInTheirProfile() {
        var snapshot = T.snapshot(used: 0.25, elapsed: 0.03, at: now)
        snapshot.manualResets = ManualResetBalance(account, checkedAt: now)
        let state = StateBuilder.build(sub, snapshot: snapshot, config: config, now: now)
        let model = DashboardModel(history: FixtureHistory(end: now), states: [state], config: config,
                                   now: now, scope: .personal, price: FixtureHistory.price)
        #expect(model.cards.first?.manualResets(at: now)?.expiries == [first, last])
        model.scope = .work
        #expect(model.cards.isEmpty)
    }
}
