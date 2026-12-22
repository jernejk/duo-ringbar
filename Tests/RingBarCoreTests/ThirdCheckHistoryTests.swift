import Foundation
import Testing
@testable import RingBarCore
@testable import RingBarDashboard

struct ThirdCheckHistoryTests {
    @Test func twoDropsOfOneLimitNeverShareACredit() async throws {
        let w = Watched(.codex), f = try HistoryFixture(), store = try f.store()
        for (t, used, end, count) in [(0.0, 0.8, 60.0, 2), (1.0, 0.01, 169.0, 1),
                                      (1.1, 0.45, 169.0, 1), (1.2, 0.01, 169.2, 1)] {
            try await store.record([ResetTruthTests.sample(w, at: t, observed: t, used, end: end)])
            try await store.recordCredits(["x": CreditMark(at: w.time(t), count: count)])
        }
        let events = try await store.resets(.unified, from: w.time(-1), to: w.time(2))
        #expect(events.map(\.title) == ["Surprise reset", "Manual reset used"])
    }

    @Test func cuttingTheRangeDoesNotChangeACause() async throws {
        let w = Watched(.codex), f = try HistoryFixture(), store = try f.store()
        for (t, used, end) in [(0.0, 0.8, 60.0), (1.0, 0.01, 169.0), (1.5, 0.45, 169.0), (2.0, 0.01, 170.0)] {
            try await store.record([ResetTruthTests.sample(w, at: t, observed: t, used, end: end)])
        }
        for (t, count) in [(0.0, 2), (2.0, 1)] {
            try await store.recordCredits(["x": CreditMark(at: w.time(t), count: count)])
        }
        let all = try await store.resets(.unified, from: w.time(-1), to: w.time(3))
        let first = try await store.resets(.unified, from: w.time(-1), to: w.time(1.4))
        try #require(all.count == 2 && first.count == 1)
        #expect(first[0].title == all[1].title)
    }

    @Test func lateCreditCountsKeepTheirPlaceInTime() async throws {
        let w = Watched(.codex), f = try HistoryFixture(), store = try f.store()
        try await store.record([ResetTruthTests.sample(w, at: 0, observed: 0, 0.8, end: 60),
                                ResetTruthTests.sample(w, at: 1, observed: 1, 0.01, end: 169)])
        for (t, count) in [(0.0, 2), (4.0, 2)] {
            try await store.recordCredits(["x": CreditMark(at: w.time(t), count: count)])
        }
        #expect(try await store.resets(.unified, from: w.time(-1), to: w.time(5)).map(\.title) == ["Surprise reset"])
        try await store.recordCredits(["x": CreditMark(at: w.time(3), count: 1)])
        let marks = try #require(try await store.creditMarks()["x"])
        #expect(marks.map(\.count) == [2, 1, 2])
        #expect(marks.map(\.at) == [w.time(0), w.time(3), w.time(4)])
        #expect(try await store.resets(.unified, from: w.time(-1), to: w.time(5)).map(\.title) == ["Manual reset used"])
    }

    @Test func repeatedCountsReadAsOneStretch() async throws {
        let w = Watched(.codex), f = try HistoryFixture(), store = try f.store()
        for i in 0..<200 { try await store.recordCredits(["x": CreditMark(at: w.time(Double(i) / 12), count: i < 150 ? 2 : 1, expiries: i % 3 == 0 ? [w.time(500)] : [])]) }
        // A late one that agrees with its neighbours changes nothing either.
        try await store.recordCredits(["x": CreditMark(at: w.time(1.01), count: 2)])
        let marks = try #require(try await store.creditMarks()["x"])
        #expect(marks.map(\.count) == [2, 1])
        #expect(marks.map(\.seen) == [w.time(149.0 / 12), w.time(199.0 / 12)])
    }

    /// The counts in the order in which they arrived, as hours. The reset is at hour 3, seen between hours 0 and 4.
    private func checked(_ counts: [(Double, Int, [Double])]) async throws -> (reset: ResetEvent, marks: [CreditMark]) {
        let w = Watched(.codex), f = try HistoryFixture(), store = try f.store()
        for (hour, count, expiries) in counts {
            try await store.recordCredits(["x": CreditMark(at: w.time(hour), count: count, expiries: expiries.map(w.time))])
        }
        let marks = try #require(try await store.creditMarks()["x"])
        return (try ResetTruthTests.early(w).checked(against: marks), marks)
    }

    @Test func aCountThatRulesACreditOutStillDoesAfterALateOne() async throws {
        // At 3:15 none had been spent, so the one that was missing at 3:30 didn't pay for the reset at 3:00.
        let late = try await checked([(0, 2, []), (3.25, 2, []), (4, 2, []), (3.5, 1, [])])
        #expect(late.marks.map(\.count) == [2, 1, 2])
        #expect(late.reset.cause == .early)
    }

    @Test func aLateCountDoesNotMoveALaterDrop() async throws {
        let w = Watched(.codex)
        let late = try await checked([(0, 2, []), (2, 2, []), (1, 1, []), (2.5, 1, []), (4, 1, [])])
        #expect(late.marks.map(\.count) == [2, 1, 2, 1])
        #expect(late.marks.map(\.at) == [0, 1, 2, 2.5].map(w.time))
        #expect(late.reset.cause == .early)
    }

    @Test func aLateZeroEndsWhatWasKnownAboutTheCreditsBefore() async throws {
        // The credit that lapses at 3:30 was gone at 1:00. The one at 2:00 is another, and its end isn't known.
        let late = try await checked([(0, 1, [3.5]), (2, 1, []), (1, 0, []), (4, 0, [])])
        #expect(late.marks.map(\.count) == [1, 0, 1, 0])
        #expect(late.marks[2].expiries.isEmpty)
        #expect(late.reset.cause == .credit)
    }

    @Test func aWeekAndFiveHoursThatRestartSecondsApartShareOneCredit() throws {
        let w = Watched(.codex), reset = try ResetTruthTests.early(w)
        var short = reset
        short.quotaID = "x:5h"
        short.at = reset.at.addingTimeInterval(20)
        short.before = reset.before.addingTimeInterval(300)
        let events = ResetLog.attribute([reset, short], to: [CreditMark(at: w.time(0), count: 2), CreditMark(at: w.time(4), count: 1)])
        #expect(events.map(\.cause) == [.credit, .credit])
    }

    @Test func aFirstLookMayForecast() {
        let now = HistoryFixture.time, sub = T.sub("x"), config = T.config([sub])
        var state = StateBuilder.build(sub, snapshot: T.snapshot(used: 0.2, elapsed: 0.5, at: now), config: config, now: now)
        state.provisional = true
        #expect(PaceOutlook(QuotaInsight(state, config: config, now: now)).projected != nil)
    }

    @Test func lateEvidenceSplitsAnOlderJoinedCount() {
        let w = Watched(.codex)
        let marks = CreditMark.log([CreditMark(at: w.time(0), count: 2, seen: w.time(4)),
                                    CreditMark(at: w.time(3), count: 1)])
        #expect(marks.map(\.count) == [2, 1, 2])
        let repeats = CreditMark.log(marks + [CreditMark(at: w.time(5), count: 2)])
        #expect(repeats.map(\.count) == [2, 1, 2])
        #expect(repeats.last?.seen == w.time(5))
    }

    @Test func aCreditSpentBeforeAKnownResetDoesNotPayForIt() throws {
        let w = Watched(.codex), reset = try ResetTruthTests.early(w)
        try #require(reset.at == w.time(3))
        let marks = [CreditMark(at: w.time(0), count: 2), CreditMark(at: w.time(0.5), count: 1, seen: w.time(4))]
        #expect(reset.checked(against: marks).cause != .credit)
        var seenAtTheStart = reset
        seenAtTheStart.after = reset.at
        #expect(seenAtTheStart.checked(against: marks).cause != .credit)
    }

    @Test func spendingAndExpiryInOneIntervalLeaveTheCauseOpen() throws {
        let w = Watched(.codex), reset = try ResetTruthTests.early(w)
        let held = CreditMark(at: w.time(0), count: 1, expiries: [w.time(3.5)])
        #expect(reset.checked(against: [held, CreditMark(at: w.time(4), count: 0)]).title == "Early reset")
    }

    @Test func simultaneousLimitsShareOneCredit() throws {
        let w = Watched(.codex), reset = try ResetTruthTests.early(w)
        var short = reset
        short.quotaID = "x:5h"
        let events = ResetLog.attribute([reset, short], to: [CreditMark(at: w.time(0), count: 2), CreditMark(at: w.time(4), count: 1)])
        #expect(events.map(\.cause) == [.credit, .credit])
        #expect(events.map(\.creditsLeft) == [1, 1])
    }

    @Test func anInvalidReplacementKeepsTheWholeTurnAndScanStamp() async throws {
        let f = try HistoryFixture(), store = try f.store()
        let file = MeterEvent.hash("file")
        let original = TokenBucket(start: HistoryFixture.time, provider: "grok", account: "g", scope: .personal, model: "grok-a", input: 100)
        try await store.importEvents([MeterEvent(group: "turn", original)], file: file, stamp: "before")
        var valid = original
        valid.model = "grok-b"
        var invalid = original
        invalid.model = "grok-c"
        invalid.start = try #require(ISOTime.parse("2101-11-23T10:00:00Z"))
        try await store.importEvents([MeterEvent(group: "turn", valid), MeterEvent(group: "turn", invalid)], file: file, stamp: "rejected")
        let rows = try await f.allTokens(store)
        #expect(rows.map(\.model) == ["grok-a"])
        #expect(rows.map(\.total) == [100])
        #expect(try await store.stamp(for: file) == "before")
    }

    @Test func anInvalidGrokDateDoesNotDeleteItsEarlierModel() async throws {
        let f = try HistoryFixture(), store = try f.store()
        f.config.rings[1].subscriptions.append(T.sub("g", provider: .grok))
        for (year, model) in [(2026, "grok-a"), (2101, "grok-b")] {
            let line = #"{"sessionId":"s","turns":[{"turnNumber":1,"endedAt":"\#(year)-11-23T10:00:00Z","modelUsage":{"\#(model)":{"inputTokens":100}}}]}"#
            try f.write("usage.json", in: ".grok/sessions/project/s", lines: [line])
            _ = try await f.scan(store)
            #expect(try await f.allTokens(store).map(\.total).reduce(0, +) == 100)
        }
    }

    @Test func aZeroCorrectionRemovesTheTurnWithoutWritingARow() async throws {
        let f = try HistoryFixture(), store = try f.store()
        var bucket = TokenBucket(start: HistoryFixture.time, provider: "grok", account: "g", scope: .personal, model: "grok-a", input: 100)
        try await store.importEvents([MeterEvent(group: "turn", bucket)])
        bucket.input = 0
        bucket.model = "grok-b"
        try await store.importEvents([MeterEvent(group: "turn", bucket)])
        #expect(try await f.allTokens(store).isEmpty)
    }

    @Test func aChangedModelKeepsItsOriginalAccountAndScope() async throws {
        let f = try HistoryFixture(), store = try f.store()
        var bucket = TokenBucket(start: HistoryFixture.time, provider: "grok", account: "personal-grok", scope: .personal, model: "grok-a", input: 100)
        try await store.importEvents([MeterEvent(group: "turn", bucket)])
        bucket.model = "grok-b"
        bucket.account = "work-grok"
        bucket.scope = .work
        try await store.importEvents([MeterEvent(group: "turn", bucket)])
        let rows = try await f.allTokens(store)
        #expect(rows.map(\.model) == ["grok-b"])
        #expect(rows.map(\.account) == ["personal-grok"])
        #expect(rows.map(\.scope) == [.personal])
    }

    @Test func aSubscriptionIDWithAColonKeepsItsCreditMatch() async throws {
        let f = try HistoryFixture(), store = try f.store(), w = Watched(.codex)
        let id = "codex:personal", config = T.config([T.sub("codex:personal", provider: .codex)])
        #expect(ConfigValidator.validate(config, home: f.home).filter(\.isError).isEmpty)
        for (t, used, end, count) in [(0.0, 0.8, 60.0, 2), (1.0, 0.01, 169.0, 1)] {
            var point = ResetTruthTests.sample(w, at: t, observed: t, used, end: end).point
            point.subscriptionID = id
            try await store.record([HistorySample(point: point, recordedAt: w.time(t), provider: .codex, scope: .personal,
                                                   source: "app-server", plan: nil, catchUp: nil)])
            try await store.recordCredits([id: CreditMark(at: w.time(t), count: count)])
        }
        #expect(try await store.resets(.unified, from: w.time(-1), to: w.time(2)).map(\.title) == ["Manual reset used"])
    }

    @Test func aResetWithinTheDueTimeSlackIsScheduled() throws {
        var w = Watched(.codex)
        _ = w.see(0, used: 0.8, end: 1, manual: 2)
        let event = try #require(w.see(0.95, used: 0.01, end: 168.95, manual: 2).first)
        #expect(!event.early)
    }

    actor Waking: UsageProvider {
        nonisolated let subscriptionID = "x"
        let gate = CoordinatorRegressionTests.Gate()
        var looks = 0
        func glance() -> UsageSnapshot? {
            looks += 1
            return looks == 1 ? T.snapshot(used: 0.95, elapsed: 0.5, at: HistoryFixture.time) : nil
        }
        func fetch() async -> UsageSnapshot {
            await gate.wait()
            return .unknown(source: "test", fetchedAt: HistoryFixture.time, reason: "missing files")
        }
    }

    @Test func wakingCannotAcceptACancelledFirstLook() async throws {
        let h = try HistoryFixture(), provider = Waking(), now = HistoryFixture.time, screen = ProgressTests.Screen()
        var config = T.config([T.sub("x", provider: .claude)])
        config.insights.critical = 90
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: h.home, clock: { now }),
                                             makeProvider: { _, _, _ in provider }) { screen.show($0) }
        let first = Task { await coordinator.refreshNow() }
        let displayed = await screen.waits(for: ["x": 0.95])
        await coordinator.systemDidWake()
        await provider.gate.open()
        await first.value
        try #require(displayed)
        for _ in 0..<140 where await provider.looks < 2 { try await Task.sleep(for: .milliseconds(50)) }
        try #require(await provider.looks >= 2)
        try await Task.sleep(for: .milliseconds(100))
        let states = await coordinator.states(now: now)
        await coordinator.stop()
        var marks: [String: Double] = [:]
        #expect(states.first?.used == nil)
        #expect(QuotaAlerts.evaluate(QuotaInsight.expand(states, config: config, now: now), settings: config.insights, marks: &marks).isEmpty)
    }

    @Test func aNewInjectionCannotBeReplacedByAnOldFirstLook() async throws {
        let h = try TempHome(), provider = Waking(), now = HistoryFixture.time, screen = ProgressTests.Screen()
        let coordinator = RefreshCoordinator(config: T.config([T.sub("x")]), env: RingBarEnvironment(home: h.url, clock: { now }),
                                             makeProvider: { _, _, _ in provider }) { screen.show($0) }
        let first = Task { await coordinator.refreshNow() }
        let displayed = await screen.waits(for: ["x": 0.95])
        await coordinator.inject(T.snapshot(used: 0.2, elapsed: 0.5, at: now.addingTimeInterval(2)), for: "x", trusted: true)
        await provider.gate.open()
        await first.value
        #expect(displayed)
        #expect(await coordinator.states(now: now).first?.used == 0.2)
        await coordinator.stop()
    }

    @Test func aFirstLookCannotRecordCreditEvidence() async throws {
        let fixture = try HistoryFixture(), now = HistoryFixture.time
        let sub = fixture.config.rings[0].subscriptions[0]
        var snapshot = T.snapshot(used: 0.95, elapsed: 0.5, at: now)
        snapshot.manualResets = ManualResetBalance(CodexAccountSnapshot(weekly: nil, availableResets: 2, credits: [], plan: nil), checkedAt: now)
        var state = StateBuilder.build(sub, snapshot: snapshot, config: fixture.config, now: now)
        state.provisional = true
        let recorder = HistoryRecorder(home: fixture.home)
        await recorder.record(states: [state], config: fixture.config, now: now)
        await recorder.cancel()
        let store = try fixture.store()
        #expect(try await store.creditMarks().isEmpty)
        #expect(try await store.usage(.unified, from: now, to: now.addingTimeInterval(1), resolution: nil).isEmpty)
    }

    @Test func staleReadingsMakeNoForecast() {
        let now = HistoryFixture.time, sub = T.sub("x"), config = T.config([sub])
        let snapshot = T.snapshot(used: 0.2, elapsed: 0.5, at: now.addingTimeInterval(-2700))
        let state = StateBuilder.build(sub, snapshot: snapshot, config: config, now: now)
        let quota = QuotaInsight(state, config: config, now: now), outlook = PaceOutlook(quota)
        #expect(state.freshness == .stale && !quota.confirmed)
        #expect(outlook.forecast() == nil && outlook.projected == nil && outlook.runout == nil && !outlook.overdue)
    }

    @Test func everyForecastWaitsForTheConfiguredGrace() {
        let now = HistoryFixture.time, sub = T.sub("x")
        var config = T.config([sub])
        config.pace.graceFraction = 0.1
        for used in [0.01, 0.1, 0.3] {
            let state = StateBuilder.build(sub, snapshot: T.snapshot(used: used, elapsed: 0.05, at: now), config: config, now: now)
            let outlook = PaceOutlook(QuotaInsight(state, config: config, now: now))
            #expect(!PaceSummary([outlook]).detail.contains("will be close"))
            #expect(outlook.forecast() == nil && outlook.projected == nil && outlook.runout == nil)
        }
    }

    @Test @MainActor func backToLimitsIgnoresAHiddenLimitSelection() throws {
        let nav = NavigationTests(), model = nav.model()
        nav.step(model) { $0.scope = .starred }
        let quota = try #require(model.quotas.first)
        nav.step(model) { $0.inspect(quota) }
        nav.step(model) { $0.open(.limits) }
        model.toggleStar(quota)
        nav.step(model) { $0.open(.settings) }
        nav.step(model) { $0.goBack() }
        #expect(model.page == .limits && model.scope == .starred)
    }

    @Test func queuedScenesAgeFromTheEventTime() {
        let now = HistoryFixture.time
        var queue = CelebrationQueue()
        queue.add([CelebrationEvent(kind: .weeklyReset, quotaID: "x", subscriptionID: "x", provider: .codex,
                                    at: now.addingTimeInterval(-11 * 3600))], now: now)
        queue.prune(now: now.addingTimeInterval(2 * 3600))
        #expect(queue.isEmpty)
    }

    @Test func expiredScenesLeaveBeforeTheQueueCapApplies() {
        let now = HistoryFixture.time
        var queue = CelebrationQueue()
        for id in ["a", "b", "c"] {
            queue.add([CelebrationEvent(kind: .surpriseReset, quotaID: id, subscriptionID: id, provider: .codex, at: now)], now: now)
        }
        let later = now.addingTimeInterval(13 * 3600)
        queue.add([CelebrationEvent(kind: .weeklyReset, quotaID: "d", subscriptionID: "d", provider: .claude, at: later)], now: later)
        queue.prune(now: later)
        #expect(queue.next(now: later)?.quotaID == "d")
    }
}
