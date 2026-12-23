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
        #expect(other.manualResets(at: now)?.count == 2, "a count belongs to whichever lab reported it")
    }

    @Test func everySubscriptionHasSomethingToSay() {
        func status(_ provider: ProviderKind, _ balance: ManualResetBalance?) -> ManualResetStatus {
            var snapshot = T.snapshot(used: 0.1, elapsed: 0.5, at: now)
            snapshot.manualResets = balance
            return StateBuilder.build(T.sub("x", provider: provider), snapshot: snapshot, config: config, now: now).manualResetStatus(at: now)
        }
        for provider in ProviderKind.allCases {
            #expect(!provider.manualResetHint.isEmpty)
            #expect(status(provider, nil) == (provider.hasManualResets ? .notReported : .notOffered))
            #expect(status(provider, ManualResetBalance(count: 0, checkedAt: now)) == .none(checkedAt: now))
            guard case .held(let held) = status(provider, ManualResetBalance(count: 2, expiries: [last, first], checkedAt: now)) else {
                Issue.record("\(provider) lost its count")
                continue
            }
            #expect(held.count == 2 && held.expiries == [first, last])
        }
        #expect(status(.claude, ManualResetBalance(count: 1, expiries: [now], checkedAt: now.addingTimeInterval(-60))) == .none(checkedAt: now.addingTimeInterval(-60)),
                "the only one has lapsed")
    }

    /// Texts in the shape of Claude Code 2.1.345's own.
    @Test func claudeCountsOnlyResetsThatAreHeld() throws {
        let brisbane = T.date(2026, 12, 27, 10)
        let held = try #require(ClaudeUsage.heldResets("/limit-reset · 2 weekly resets · first expires Dec 27 at 10am (Australia/Brisbane)", now: now))
        #expect(held.active(at: now)?.count == 2 && held.active(at: now)?.expiries == [brisbane])
        #expect(ClaudeUsage.heldResets("  /limit-reset · 1 reset", now: now)?.active(at: now)?.count == 1)
        for other in ["/limit-reset to reset your 5-hour limit now · uses weekly limit · 1/week", "Current week (all models): 40% used · resets Dec 27 at 10am (Australia/Brisbane)",
                      "Run /limit-reset · 3 resets", "/limit-reset · resets kept"] {
            #expect(ClaudeUsage.heldResets(other, now: now) == nil, "\(other)")
        }
    }

    @Test func claudeNamesASingleResetInAnotherWay() throws {
        let one = try #require(ClaudeUsage.heldResets("/limit-reset to use your weekly reset · 1 left · use by Dec 27 at 10am (Australia/Brisbane)", now: now))
        #expect(one.active(at: now)?.count == 1 && one.active(at: now)?.expiries == [T.date(2026, 12, 27, 10)])
        let usage = "Current week (all models): 40% used · day 3 of 7 · resets Dec 27 at 10am (Australia/Brisbane)\n"
        #expect(ClaudeUsage.heldResets(in: usage, now: now) == .omitted)
        #expect(ClaudeUsage.heldResets(in: usage + "/limit-reset · 2 weekly resets", now: now) == .counted(.init(count: 2, checkedAt: now)))
        // A new wording, or the weekly offer in its place, is no proof that there are none.
        for line in ["/limit-reset · resets kept", "/limit-reset · 200 resets", "You have 2 weekly resets to use",
                     "Weekly resets remaining: 2", "Banked resets: two",
                     "/limit-reset to reset your 5-hour limit now · uses weekly limit · 1/week"] {
            #expect(ClaudeUsage.heldResets(in: usage + line, now: now) == .unreadable, "\(line)")
        }
    }

    /// What a throttled source makes of one reply after another.
    @Test func aMissingCountMeansNoneOnlyOnceOneWasSeen() async {
        let throttle = ThrottledReading(minInterval: 1)
        var time = now
        func see(_ report: ManualResetReport) async -> ManualResetBalance? {
            time += 60
            let at = time
            guard case .reading(let reading) = await throttle.read(now: at, fetch: {
                var reading = SourceReading(usedFraction: 0, window: nil, observedAt: at, source: "test", windowPending: true)
                reading.note(report)
                return reading
            }) else { return nil }
            return reading.manualResets
        }
        #expect(await see(.omitted) == nil)
        #expect(await see(.unreadable) == nil)
        let one = ManualResetBalance(count: 1, checkedAt: now)
        #expect(await see(.counted(one)) == one)
        #expect(await see(.unreadable) == one, "the last count stands, with the time it was made")
        #expect(await see(.omitted) == ManualResetBalance(count: 0, checkedAt: time))
        // After a launch only the history knows.
        let relaunched = ThrottledReading(minInterval: 1)
        await relaunched.recallResets()
        let at = now
        guard case .reading(let reading) = await relaunched.read(now: at, fetch: {
            var reading = SourceReading(usedFraction: 0, window: nil, observedAt: at, source: "test", windowPending: true)
            reading.note(.omitted)
            return reading
        }) else {
            Issue.record("no reading")
            return
        }
        #expect(reading.manualResets == ManualResetBalance(count: 0, checkedAt: now))
    }

    @Test func aCheckFromTheFutureSaysNothing() {
        var snapshot = T.snapshot(used: 0.1, elapsed: 0.5, at: now)
        snapshot.manualResets = ManualResetBalance(count: 2, checkedAt: now.addingTimeInterval(600))
        let state = StateBuilder.build(T.sub("x", provider: .claude), snapshot: snapshot, config: config, now: now)
        #expect(state.manualResetStatus(at: now) == .notReported)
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
