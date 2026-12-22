import AppKit
import Foundation
import Synchronization
import Testing
@testable import RingBarCore
@testable import RingBarDashboard

// Most of these began as probes in the second cross-lab review of 23 December 2026. Each failed before its fix.

/// Personal plans only. What a team or a company pays for is neither shown as the user's own nor spent.
struct SharedPlanTests {
    static func reply(plan: String, now: Date) -> Data {
        let end = now.addingTimeInterval(48 * 3_600).timeIntervalSince1970
        return Data(#"{"rateLimits":{"limitId":"codex","planType":"\#(plan)","primary":{"usedPercent":99,"windowDurationMins":10080,"resetsAt":\#(end)}},"rateLimitResetCredits":{"availableCount":1,"credits":[{"id":"synthetic","status":"available"}]}}"#.utf8)
    }

    @Test(arguments: [("team", true), ("Business", true), ("enterprise", true), ("edu", true), ("self_serve_business_usage_based", true), ("k12", true),
                      ("plus", false), ("pro", false), ("prolite", false), ("free", false), ("SuperGrok Heavy", false)])
    func aPlanForSeveralPeopleIsToldByItsName(_ plan: String, _ shared: Bool) {
        #expect(SharedPlan.named(plan) == shared)
    }

    @Test func aTeamsCodexCreditsAreNeverSpent() async throws {
        let clock = TestClock(Banked.start)
        let snapshot = try AppServerWire.snapshot(from: Self.reply(plan: "team", now: clock.now), observedAt: clock.now)
        #expect(snapshot.weekly == nil && !snapshot.resetsCounted && snapshot.weeklyProblem == SharedPlan.refusal)
        let client = FakeResetClient(live: snapshot, clock: clock)
        let controller = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(controller, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        let events = await controller.useNow()
        #expect(await client.consumes.isEmpty)
        #expect(events.contains { if case .failed(let why) = $0 { why == SharedPlan.refusal } else { false } })
        // Even if the credits were still in the snapshot.
        var tempting = CodexAccountSnapshot(weekly: nil, availableResets: 2, credits: [ResetCredit(id: "a", status: "available", expiresAt: nil)], plan: "business")
        tempting.weekly = SourceReading(usedFraction: 0.99, window: .fixed(end: clock.now.addingTimeInterval(200_000), length: T.week), observedAt: clock.now, source: "x")
        #expect(BankedResetPolicy.spendProblem(tempting, now: clock.now) == SharedPlan.refusal)
    }

    @Test func aTeamsCodexLimitIsNobodysPersonalOne() async throws {
        let clock = TestClock(Banked.start)
        let personal = try AppServerWire.snapshot(from: Self.reply(plan: "pro", now: clock.now), observedAt: clock.now)
        #expect(personal.weekly?.usedFraction == 0.99 && personal.availableResets == 1)
        let source = CodexAppServerSource(client: FakeResetClient(live: try AppServerWire.snapshot(from: Self.reply(plan: "team", now: clock.now), observedAt: clock.now), clock: clock))
        #expect(await source.read(now: clock.now) == .unavailable(SharedPlan.refusal))
        #expect(await source.manualResets == nil)
    }

    static let ms = HistoryFixture.time.addingTimeInterval(3_600).timeIntervalSince1970 * 1_000

    @Test(arguments: [
        #"{"planName":"Team","planUsage":"team","usedPercent":42,"resetsAtMs":MS}"#,
        #"{"subscription_tier":"Grok Business","usage":{"usedPercent":42,"resetsAtMs":MS}}"#,
        #"{"usage":{"unifiedPlanName":"Grok Team","usedPercent":42,"resetsAtMs":MS}}"#,
        #"{"teamUsage":{"usedPercent":42,"resetsAtMs":MS}}"#,
    ])
    func aTeamsGrokPlanIsRefusedForGood(_ json: String) {
        let data = Data(json.replacingOccurrences(of: "MS", with: "\(Self.ms)").utf8)
        // Not "malformed": that would make RingBar ask for the same number in another way.
        #expect(throws: GrokUsage.Failure.noPersonalLimit(GrokOwner.teamRefusal)) { try GrokUsage.reading(from: data, now: HistoryFixture.time, label: "g") }
    }

    @Test func talkOfTeamsDoesNotMakeAPersonalPlanOne() throws {
        let json = #"{"explanation":"Grok Business has more","planName":"SuperGrok","planDescription":"One seat. Teams should look at Grok Business instead","workspace":{"name":"home"},"weekly":{"usedPercent":7,"resetsAtMs":\#(Self.ms)}}"#
        #expect(try GrokUsage.reading(from: Data(json.utf8), now: HistoryFixture.time, label: "g").usedFraction == 0.07)
        // An unknown format is asked for in another way, whatever else it mentions.
        #expect(throws: GrokUsage.Failure.malformed) {
            try GrokUsage.reading(from: Data(#"{"workspace":{"name":"home"},"weekly":{"share":7}}"#.utf8), now: HistoryFixture.time, label: "g")
        }
    }

    @Test func theOtherWaysToAskGrokRefuseATeamToo() {
        let now = HistoryFixture.time
        #expect(throws: GrokUsage.Failure.noPersonalLimit(GrokOwner.teamRefusal)) {
            try GrokBilling.reading(from: Data(#"{"managedByTeam":true,"subscription_tier":"team","config":{"creditUsagePercent":42}}"#.utf8), now: now, label: "g")
        }
        func cache(_ plan: String) -> Data {
            Data(#"{"value":{"kind":"present","reading":{"readAtMs":\#(Self.ms - 3_600_000),"usage":{"percentUsed":42,"nextResetMs":\#(Self.ms),"unifiedPlanName":"\#(plan)"}}}}"#.utf8)
        }
        #expect(GrokCache.parse(cache("Team")) == nil && GrokCache.parse(cache("SuperGrok"))?.usedFraction == 0.42)
    }

    @Test func aTeamsGrokSessionIsNotCounted() async throws {
        for (mark, tokens) in [(#""scope":"team","#, 0), (#""managedByTeam":true,"#, 0), (#""planName":"Grok Team","#, 0), (#""managedByTeam":false,"#, 100), ("", 100)] {
            let f = try HistoryFixture(), store = try f.store()
            f.config.rings[1].subscriptions.append(T.sub("g", provider: .grok))
            try f.write("usage.json", in: ".grok/sessions/project/s", lines: [
                #"{"sessionId":"s",\#(mark)"turns":[{"turnNumber":1,"endedAt":"2026-11-23T10:00:00Z","modelUsage":{"grok-a":{"inputTokens":100}}}]}"#,
            ])
            _ = try await f.scan(store)
            #expect(try await f.allTokens(store).map(\.total).reduce(0, +) == tokens, "\(mark)")
        }
    }

    @Test func theBankedResetsOfALinkedFolderAreNotShown() async throws {
        let home = try TempHome(), account = home.path(".codex").path
        try FileManager.default.createDirectory(at: home.path("Library/Application Support"), withIntermediateDirectories: true)
        try home.symlink("Library/Application Support/RingBar", to: home.path(".codex-client").path)
        try home.write(".codex-client/banked-resets.json", #"{"version":2,"accounts":{"\#(account)":{"availableResets":7}}}"#)
        let store = BankedResetStore(url: BankedResetStore.defaultURL(home: home.url))
        #expect(await store.cached(account: account)?.availableResets == nil)
    }
}

/// Asking for a limit costs nothing, and happens once per command and account.
struct SharedThrottleTests {
    let now = ClaudeUsageTests().now

    @Test(arguments: [("total_tokens", "20"), ("cost_usd", "0.02"), ("ephemeral_1h_input_tokens", "3"), ("cacheReadInputTokens", "9"), ("outputTokens", "1")])
    func everyWayToReportWorkStopsClaude(_ counter: String, _ value: String) async throws {
        let home = try TempHome()
        let source = ClaudeUsageSource(binary: home.url, home: home.url) { _, _, _, _, _ in PauseTests.working(counter, value) }
        guard case .revoked = await source.read(now: now) else { Issue.record("\(counter)=\(value) was accepted"); return }
    }

    @Test func aReplyThatCostSomethingStopsClaude() async throws {
        let home = try TempHome(), free = String(decoding: ClaudeUsageTests.reply(), as: UTF8.self)
        let paid = Data(free.replacingOccurrences(of: "\"total_cost_usd\":0", with: "\"total_cost_usd\":0.25").utf8)
        try #require((JSONSerialization.jsonObject(with: paid) as? [String: Any])?["total_cost_usd"] as? Double == 0.25)
        let source = ClaudeUsageSource(binary: home.url, home: home.url) { _, _, _, _, _ in paid }
        guard case .revoked = await source.read(now: now) else { Issue.record("a cost was accepted"); return }
        // The limits on what a turn may write, and how long the call took, are not work.
        let quiet = Data(free.replacingOccurrences(of: "\"usage\":{", with: "\"max_output_tokens\":32000,\"duration_ms\":812,\"usage\":{").utf8)
        guard case .reading = await ClaudeUsageSource(binary: home.url, home: home.url, runner: { _, _, _, _, _ in quiet }).read(now: now) else {
            Issue.record("a free reply was refused"); return
        }
    }

    @Test func whatAFailedAntigravityCallComplainsAboutCounts() async throws {
        let home = try TempHome(), time = HistoryFixture.time, commands = Mutex(0)
        let source = AgySource(binary: home.url, home: home.url, runner: { _, arguments, _, _, _ in
            if arguments == ["--version"] { return Data("1.6.2".utf8) }
            commands.withLock { $0 += 1 }
            throw CLIRunner.Exit(status: 1, output: Data(#"{"num_turns":1,"usage":{"output_tokens":20}}"#.utf8))
        })
        guard case .revoked = await source.read(now: time) else { Issue.record("work went unnoticed"); return }
        _ = await source.read(now: time.addingTimeInterval(1_801))
        #expect(commands.withLock { $0 } == 1, "the first call reports its own work, with no diagnostic call")
    }

    @Test func twoPausesAtOnceAreBothKept() throws {
        let home = try TempHome(), time = now, names = ["agy", "claude-cli", "app-server", "copilot-api", "grok-billing"]
        // Two processes, as an installed and a development build are.
        let ledgers = [PauseLedger(home: home.url), PauseLedger(home: home.url)]
        DispatchQueue.concurrentPerform(iterations: names.count) { i in
            ledgers[i % 2].begin(.init(since: time, until: time.addingTimeInterval(86_400), reason: "mock"), for: names[i])
        }
        let relaunched = PauseLedger(home: home.url)
        #expect(names.filter { relaunched.pause(of: $0, at: time) == nil }.isEmpty)
    }

    @Test func aSourceThatCannotBeLockedDoesNotRun() async throws {
        let home = try TempHome()
        try home.write("Library/Application Support/RingBar/paused", "in the way")
        let calls = PauseTests.Counter()
        let source = ClaudeUsageSource(binary: home.url, home: home.url, pauses: PauseLedger(home: home.url)) { _, _, _, _, _ in
            calls.add()
            return ClaudeUsageTests.reply(turns: 1)
        }
        guard case .unavailable(let reason) = await source.read(now: now) else { Issue.record("accepted"); return }
        #expect(reason.contains("could not lock"))
        _ = await source.read(now: now.addingTimeInterval(3_600))
        #expect(calls.value == 0)
    }

    /// Changed settings make the providers again. The commands behind them stay the same.
    func coordinator(_ config: RingBarConfig, home: URL, calls: PauseTests.Counter, reply: Data = ClaudeUsageTests.reply(), saves: Bool = false,
                     gate: CoordinatorRegressionTests.Gate? = nil) -> RefreshCoordinator {
        let time = now
        var env = RingBarEnvironment(home: home, clock: { time }, probesCLI: saves)
        env.claudeProbe = nil
        return RefreshCoordinator(config: config, env: env, makeProvider: { sub, _, env in
            let source = ClaudeUsageSource(binary: env.home, home: env.home, pauses: env.pauses) { _, _, _, _, _ in
                calls.add()
                await gate?.wait()
                return reply
            }
            return SourcedProvider(subscriptionID: sub.id, sources: [source], resetFallback: nil, clock: env.clock)
        }) { _ in }
    }

    @Test func aChangedSettingDoesNotAskAgain() async throws {
        let home = try TempHome(), calls = PauseTests.Counter()
        var config = T.config([T.sub("one", provider: .claude)])
        let coordinator = coordinator(config, home: home.url, calls: calls)
        await coordinator.refreshNow()
        config.maxAgeMinutes += 1
        await coordinator.apply(config: config)
        await coordinator.refreshNow()
        #expect(calls.value == 1)
        #expect(await coordinator.states(now: now).first?.used != nil, "and the reading is still there")
    }

    @Test func aChangedSettingDoesNotEndAPause() async throws {
        let home = try TempHome(), calls = PauseTests.Counter()
        var config = T.config([T.sub("one", provider: .claude)])
        let first = coordinator(config, home: home.url, calls: calls, reply: ClaudeUsageTests.reply(turns: 1), saves: true)
        await first.refreshNow()
        await first.refreshNow(manual: true)
        config.maxAgeMinutes += 1
        await first.apply(config: config)
        await first.refreshNow()
        await coordinator(config, home: home.url, calls: calls, saves: true).refreshNow(manual: true)
        #expect(calls.value == 1)
    }

    @Test func twoSubscriptionsOfOneAccountShareOneCall() async throws {
        let home = try TempHome(), calls = PauseTests.Counter(), gate = CoordinatorRegressionTests.Gate()
        let coordinator = coordinator(T.config([T.sub("one", provider: .claude), T.sub("two", provider: .claude)]), home: home.url, calls: calls, gate: gate)
        let poll = Task { await coordinator.refreshNow() }
        for _ in 0..<50 where calls.value < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        await gate.open()
        await poll.value
        #expect(calls.value == 1)
        #expect(await coordinator.states(now: now).allSatisfy { $0.used != nil })
    }

    /// Correcting a path must not leave the source silent for the rest of an hour's back-off.
    @Test func aSettingThatFixesAFailingSourceIsTriedAtOnce() async throws {
        let home = try TempHome(), calls = PauseTests.Counter(), clock = TestClock(now)
        var config = T.config([T.sub("one", provider: .claude)])
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: home.url, clock: { clock.now }), makeProvider: { sub, config, env in
            let works = config.maxAgeMinutes > 1_000
            let source = ClaudeUsageSource(binary: env.home, home: env.home, pauses: env.pauses) { _, _, _, _, _ in
                calls.add()
                guard works else { throw CLIRunner.Exit(status: 1, output: Data()) }
                return ClaudeUsageTests.reply()
            }
            return SourcedProvider(subscriptionID: sub.id, sources: [source], resetFallback: nil, clock: env.clock)
        }) { _ in }
        await coordinator.refreshNow()
        let failed = calls.value
        clock.advance(120)
        await coordinator.refreshNow()
        #expect(calls.value == failed, "it backs off")
        config.maxAgeMinutes = 2_000
        await coordinator.apply(config: config)
        await coordinator.refreshNow()
        #expect(calls.value > failed)
        #expect(await coordinator.states(now: clock.now).first?.used != nil)
    }

    @Test func aPauseThatBeganElsewhereAlsoEndsTheShortcut() async throws {
        let home = try TempHome(), ledger = PauseLedger()
        let source = ClaudeUsageSource(binary: home.url, home: home.url, pauses: ledger) { _, _, _, _, _ in ClaudeUsageTests.reply() }
        guard case .reading = await source.read(now: now) else { Issue.record("no reading to start from"); return }
        ledger.begin(.init(since: now, until: now.addingTimeInterval(86_400), reason: "cost"), for: "claude-cli")
        guard case .revoked = await source.read(now: now.addingTimeInterval(120), freshest: now) else { Issue.record("a paused source answered"); return }
    }

    /// The count of manual resets belongs to the account, not to the object that asked for it.
    @Test func theCountOfManualResetsOutlivesAChangedSetting() async throws {
        let ledger = PauseLedger(), account = URL(filePath: "/x/.codex"), clock = TestClock(Banked.start)
        let client = FakeResetClient(live: CodexAccountSnapshot(weekly: nil, availableResets: 2, credits: [], plan: "pro"), clock: clock)
        _ = await CodexAppServerSource(client: client, account: account, pauses: ledger).read(now: clock.now)
        let again = CodexAppServerSource(client: client, account: account, pauses: ledger)
        #expect(await again.manualResets?.active(at: clock.now)?.count == 2)
        #expect(await CodexAppServerSource(client: client, account: URL(filePath: "/x/other"), pauses: ledger).manualResets == nil)
    }
}

/// What the files say first is there to look at. Everything that lasts waits for the whole answer.
struct FirstLookTests {
    let start = HistoryFixture.time.addingTimeInterval(299)

    @Test func aFirstLookLeavesNoTrace() async throws {
        let h = try HistoryFixture(), clock = TestClock(start), start = start
        let gate = CoordinatorRegressionTests.Gate(), outputs = Mutex<[CoordinatorOutput]>([])
        var config = T.config([T.sub("x", provider: .claude)])
        config.history = h.config.history
        config.insights.critical = 90
        let week = UsageWindow.fixed(end: start.addingTimeInterval(84 * 3_600), length: T.week)
        let file = ProgressTests.Files(reading: SourceReading(usedFraction: 0.95, window: week, observedAt: start.addingTimeInterval(-60), source: "T3 logs"))
        let command = ProgressTests.Command(reading: SourceReading(usedFraction: 0.2, window: week, observedAt: start, source: "Claude Code /usage"), gate: gate)
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: h.home, clock: { clock.now }), makeProvider: { sub, _, env in
            SourcedProvider(subscriptionID: sub.id, sources: [file, command], resetFallback: nil, clock: env.clock)
        }) { value in outputs.withLock { $0.append(value) } }
        let poll = Task { await coordinator.refreshNow() }
        for _ in 0..<100 where outputs.withLock({ $0.isEmpty }) { try? await Task.sleep(for: .milliseconds(30)) }
        clock.advance(2)
        await gate.open()
        await poll.value
        let frames = outputs.withLock { $0 }
        try #require(frames.count >= 2)
        #expect(frames.first?.states.first?.used == 0.95 && frames.first?.states.first?.provisional == true)
        #expect(frames.last?.states.first?.used == 0.2 && frames.last?.states.first?.provisional == false)
        let recorder = HistoryRecorder(home: h.home)
        var detector = CelebrationDetector(), marks: [String: Double] = [:], alerts: [String] = [], events: [CelebrationKind] = []
        for (i, frame) in frames.enumerated() {
            let now = i == 0 ? start : clock.now
            await recorder.record(states: frame.states, config: config, now: now)
            let quotas = QuotaInsight.expand(frame.states, config: config, now: now)
            events += detector.events(for: quotas, now: now).map(\.kind)
            alerts += QuotaAlerts.evaluate(quotas, settings: config.insights, marks: &marks)
        }
        await recorder.cancel()
        let store = try h.store(), from = start.addingTimeInterval(-600), to = clock.now.addingTimeInterval(600)
        #expect(events.isEmpty && alerts.isEmpty)
        #expect(try await store.usage(.unified, from: from, to: to).map(\.used) == [0.2])
        #expect(try await store.resets(.unified, from: from, to: to).isEmpty)
    }

    /// Reads once, then the file is gone.
    actor VanishingFile: UsageSource {
        nonisolated let id = "statusline", label = "Claude statusline"
        private var read = false
        func read(now: Date) -> SourceOutcome {
            defer { read = true }
            return read ? .unavailable("missing") : .reading(SourceReading(usedFraction: 0.6, window: .fixed(end: now.addingTimeInterval(3 * 86_400), length: T.week),
                                                                           observedAt: now, source: label))
        }
    }

    @Test func theNumberNeverGoesBackInTime() async throws {
        let home = try TempHome(), now = HistoryFixture.time, gate = CoordinatorRegressionTests.Gate(), file = VanishingFile(), screen = ProgressTests.Screen()
        let older = SourceReading(usedFraction: 0.3, window: .fixed(end: now.addingTimeInterval(3 * 86_400), length: T.week), observedAt: now.addingTimeInterval(-1_200),
                                  source: "Claude Code /usage", quotas: [.init(key: "5h", title: "5h", used: 0.1, window: .fixed(end: now.addingTimeInterval(3_600), length: 18_000))])
        let command = ProgressTests.Command(reading: older, gate: gate)
        let coordinator = RefreshCoordinator(config: T.config([T.sub("x", provider: .claude)]), env: RingBarEnvironment(home: home.url, clock: { now }), makeProvider: { sub, _, env in
            SourcedProvider(subscriptionID: sub.id, sources: [file, command], resetFallback: nil, clock: env.clock)
        }) { screen.show($0) }
        let poll = Task { await coordinator.refreshNow() }
        #expect(await screen.waits(for: ["x": 0.6]))
        await gate.open()
        await poll.value
        let state = try #require(await coordinator.states(now: now).first)
        #expect(state.used == 0.6 && !state.provisional)
        #expect(state.snapshot?.sourceIssues.map(\.sourceID) == ["statusline"], "what went wrong is still told")
        #expect(state.snapshot?.quotas.first?.source == "Claude Code /usage" && state.snapshot?.quotas.first?.observedAt == older.observedAt)
        // Unless the source it came from was withdrawn meanwhile.
        var whole = UsageSnapshot(reading: older, fetchedAt: now)
        whole.revokedSources = ["Claude statusline"]
        var glance = T.snapshot(used: 0.6, elapsed: 0.5, at: now)
        glance.source = "Claude statusline"
        #expect(RefreshCoordinator.answer(whole, after: glance).usedFraction == 0.3)
    }

    @Test func aLimitKeepsItsSourceWhenTwoReadingsTie() async throws {
        let home = try TempHome(), now = HistoryFixture.time, config = T.config([T.sub("x", provider: .claude)])
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: home.url, clock: { now })) { _ in }
        var first = T.snapshot(used: 0.6, elapsed: 0.5, at: now)
        first.source = "Claude statusline"
        await coordinator.accept(first, for: "x")
        var other = first
        other.source = "usage-guard cache"
        other.quotas = [.init(key: "five_hour", title: "5h", used: 0.1, window: .fixed(end: now.addingTimeInterval(3_600), length: 18_000))]
        await coordinator.accept(other, for: "x")
        let limits = QuotaInsight.expand(await coordinator.states(now: now), config: config, now: now)
        #expect(limits.map { $0.state.snapshot?.source } == ["Claude statusline", "usage-guard cache"])
        var missing = UsageSnapshot.unknown(source: "none", fetchedAt: now, reason: "gone")
        missing.revokedSources = [other.source]
        await coordinator.accept(missing, for: "x")
        #expect(await coordinator.states(now: now).first?.snapshot?.quotas.isEmpty == true)
    }
}

/// A manual credit pays for one reset, and RingBar claims only what the counts show.
struct CreditTruthTests {
    @Test func oneCreditPaysForOneReset() async throws {
        let w = Watched(.codex), fixture = try HistoryFixture(), store = try fixture.store()
        try await store.record([ResetTruthTests.sample(w, at: 0, observed: 0, 0.8, end: 60), ResetTruthTests.sample(w, at: 1, observed: 1, 0.01, end: 169),
                                ResetTruthTests.sample(w, at: 1.5, observed: 1.5, 0.85, end: 169), ResetTruthTests.sample(w, at: 2, observed: 2, 0.01, end: 170)])
        for (hour, count) in [(0, 2), (1, 2), (1.5, 2), (2, 1)] { try await store.recordCredits(["x": CreditMark(at: w.time(hour), count: count)]) }
        let events = try await store.resets(.unified, from: w.time(-1), to: w.time(3))
        #expect(events.map(\.title) == ["Manual reset used", "Surprise reset"])
        // Looking at a shorter range doesn't change what each one was.
        #expect(try await store.resets(.unified, from: w.time(0.9), to: w.time(1.4)).map(\.cause) == [.early])
        // The first build noted changes only. One of the two was paid for; about the other nothing is known.
        let sparse = ResetLog.attribute(events.map { event in var event = event; event.cause = .early; event.creditsLeft = nil; return event },
                                        to: [CreditMark(at: w.time(0), count: 2), CreditMark(at: w.time(2), count: 1)])
        #expect(sparse.map(\.title) == ["Manual reset used", "Early reset"])
    }

    @Test func aWeekAndItsFiveHoursAreOneReset() throws {
        let w = Watched(.codex), week = try ResetTruthTests.early(w)
        let short = try #require(ResetLog.event("x:5h", provider: .codex, from: .init(at: w.time(0), used: 0.7, window: .fixed(end: w.time(4.5), length: 18_000)),
                                                to: .init(at: w.time(4), used: 0.02, window: .fixed(end: w.time(8.2), length: 18_000))))
        let both = ResetLog.attribute([short, week], to: [CreditMark(at: w.time(-1), count: 3, seen: w.time(2.5)), CreditMark(at: w.time(3.5), count: 2, seen: w.time(5))])
        #expect(both.map(\.cause) == [.credit, .credit] && both.map(\.creditsLeft) == [2, 2])
    }

    @Test func aCountWithoutAListKeepsWhatIsKnownAboutTheCredits() throws {
        let w = Watched(.codex), reset = try ResetTruthTests.early(w)
        let listed = CreditMark(at: w.time(0), count: 2, expiries: [w.time(1), w.time(2)])
        // Both lapsed by themselves.
        #expect(reset.checked(against: [listed, CreditMark(at: w.time(0.5), count: 2), CreditMark(at: w.time(4), count: 0)]).title == "Surprise reset")
        // One was spent the hour before, and nobody said which. The other has lapsed since, or it paid for this reset.
        let before = CreditMark(at: w.time(-2), count: 2, expiries: [w.time(1), w.time(200)])
        let unclear = reset.checked(against: [before, CreditMark(at: w.time(-1), count: 1), CreditMark(at: w.time(4), count: 0)])
        #expect(unclear.cause == .early && !unclear.creditsKnown && unclear.title == "Early reset")
        // The list named one of three. The others can only have lapsed after it.
        let partial = CreditMark(at: w.time(0), count: 3, expiries: [w.time(50)])
        #expect(partial.lapsed(by: w.time(4)) == 0...0 && partial.lapsed(by: w.time(60)) == 1...3)
        #expect(reset.checked(against: [partial, CreditMark(at: w.time(4), count: 2)]).cause == .credit)
    }

    @Test func aBalanceNotedByTheFirstBuildStillCounts() async throws {
        let fixture = try HistoryFixture(), store = try fixture.store(), database = try HistoryDatabase(url: store.url, readOnly: false, immutable: false)
        try database.execute("CREATE TABLE reset_credits(subscription_id TEXT NOT NULL,at REAL NOT NULL,count INTEGER NOT NULL,expiry REAL,PRIMARY KEY(subscription_id,at)) WITHOUT ROWID")
        try database.execute("INSERT INTO reset_credits VALUES ('x',1793538000,2,1793600000),('x',1793541600,1,NULL)")
        let marks = try #require(try await store.creditMarks()["x"])
        #expect(marks.map(\.count) == [2, 1] && marks.first?.expiries.count == 1)
        // The next count goes on from there.
        try await store.recordCredits(["x": CreditMark(at: Date(timeIntervalSince1970: 1_793_545_200), count: 1)])
        let later = try #require(try await store.creditMarks()["x"])
        #expect(later.map(\.count) == [2, 1] && later.last?.seen == Date(timeIntervalSince1970: 1_793_545_200))
    }

    @Test func aTurnThatWasFiledUnderAnotherModelCountsOnce() async throws {
        let f = try HistoryFixture(), store = try f.store()
        f.config.rings[1].subscriptions.append(T.sub("g", provider: .grok))
        func turn(_ number: Int, _ model: String) -> String {
            #"{"turnNumber":\#(number),"endedAt":"2026-11-23T1\#(number):00:00Z","modelUsage":{"\#(model)":{"inputTokens":100}}}"#
        }
        for model in ["grok-a", "grok-b"] {
            try f.write("usage.json", in: ".grok/sessions/project/s", lines: [#"{"sessionId":"s","turns":[\#(turn(1, "grok-a")),\#(turn(2, model))]}"#])
            _ = try await f.scan(store)
        }
        let tokens = try await f.allTokens(store)
        #expect(tokens.map(\.total).reduce(0, +) == 200 && Set(tokens.map(\.model)) == ["grok-a", "grok-b"])
    }

    @Test func theSmallMetersDoNotWaitForTheLongLogs() async throws {
        let f = try HistoryFixture(), store = try f.store()
        f.config.rings[1].subscriptions.append(T.sub("g", provider: .grok))
        for name in ["a.jsonl", "b.jsonl"] { try f.write(name, lines: [HistoryFixture.claude(id: name, request: name)]) }
        try f.write("usage.json", in: ".grok/sessions/project/s", lines: [
            #"{"sessionId":"s","turns":[{"turnNumber":1,"endedAt":"2026-11-23T11:00:00Z","modelUsage":{"grok-a":{"inputTokens":100}}}]}"#,
        ])
        // The first look stops after one step, with a second Claude log still to read.
        #expect(try await f.scan(store, stepLimit: 1).steps == 1)
        #expect(try await f.allTokens(store).filter { $0.provider == "grok" }.map(\.total) == [100])
    }

    @Test func oldNewsDoesNotWaitBehindALockedScreen() {
        var queue = CelebrationQueue()
        let now = HistoryFixture.time
        queue.add([CelebrationEvent(kind: .shortReset, quotaID: "x:5h", subscriptionID: "x", provider: .claude, at: now, window: .fixed(end: now, length: 18_000))], now: now)
        queue.prune(now: now.addingTimeInterval(1_000))
        #expect(!queue.isEmpty)
        queue.prune(now: now.addingTimeInterval(1_801))
        #expect(queue.isEmpty)
    }
}

/// Going back, forecasts and the dashboard's clock.
@MainActor
struct DashboardTruthTests {
    let navigation = NavigationTests()

    @Test func backFromALimitOpenedDirectlyIsTheEndOfTheWay() throws {
        let model = navigation.model()
        model.inspect(try #require(model.quotas.first))
        navigation.step(model) { $0.goBack() }
        #expect(model.selected == nil && !model.canGoBack)
        navigation.step(model) { $0.goBack() }
        #expect(model.selected == nil)
        // The next step is recorded again.
        navigation.step(model) { $0.open(.limits) }
        #expect(model.canGoBack)
    }

    @Test func backToALimitThatLostItsStarShowsIt() throws {
        let model = navigation.model()
        navigation.step(model) { $0.scope = .starred }
        let limit = try #require(model.quotas.first)
        navigation.step(model) { $0.inspect(limit) }
        navigation.step(model) { $0.open(.limits) }
        model.toggleStar(limit)
        navigation.step(model) { $0.goBack() }
        #expect(model.page == .burn && model.visibleQuotas.map(\.id) == [limit.id] && model.scope == .unified)
        // One that is gone for good is passed over.
        navigation.step(model) { $0.open(.limits) }
        model.states = model.states.filter { $0.id != limit.account }
        model.config.rings = model.config.rings.map { ring in
            var ring = ring
            ring.subscriptions.removeAll { $0.id == limit.account }
            return ring
        }
        navigation.step(model) { $0.goBack() }
        #expect(model.selected == nil)
    }

    @Test func theGraceThatWasConfiguredAlsoHoldsForecastsBack() {
        let sub = T.sub("x"), now = HistoryFixture.time
        var config = T.config([sub])
        config.pace.graceFraction = 0.1
        let state = StateBuilder.build(sub, snapshot: T.snapshot(used: 0.3, elapsed: 0.05, at: now), config: config, now: now)
        let outlook = PaceOutlook(QuotaInsight(state, config: config, now: now))
        #expect(state.pace?.projection == .tooEarly && outlook.unsure && outlook.forecast() == nil)
        #expect(PaceSummary([outlook]).detail == "Too early in the window to tell how it ends.")
    }

    @Test func theDashboardsClockStopsWithItsWindow() {
        let now = HistoryFixture.time, config = T.config([T.sub("x")])
        let history = ReadOnlyHistory(settings: HistorySettings(enabled: false), home: URL(filePath: "/nowhere"))
        let controller = DashboardWindowController(model: DashboardModel(history: history, states: [], config: config, now: now, price: { _ in nil }))
        #expect(!controller.isTicking)
        controller.startClock()
        #expect(controller.isTicking)
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        #expect(!controller.isTicking)
    }

    @Test func theLoginSwitchFollowsSystemSettings() {
        let now = HistoryFixture.time, config = T.config([T.sub("x")])
        let history = ReadOnlyHistory(settings: HistorySettings(enabled: false), home: URL(filePath: "/nowhere"))
        let model = DashboardModel(history: history, states: [], config: config, now: now, price: { _ in nil })
        let controller = DashboardWindowController(model: model)
        let front = { controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification)) }
        var allowed: Bool? = false
        model.onReadLogin = { allowed }
        model.onOpenAtLogin = { _ in "Allow it" }
        front()
        #expect(model.opensAtLogin == false && model.loginProblem == nil)
        model.openAtLogin(true)
        front()
        #expect(model.opensAtLogin == false && model.loginProblem == "Allow it", "macOS still waits for the approval")
        allowed = true
        front()
        #expect(model.opensAtLogin == true && model.loginProblem == nil)
        allowed = false
        front()
        #expect(model.opensAtLogin == false, "it was switched off in System Settings")
        allowed = nil
        front()
        #expect(model.opensAtLogin == nil, "this copy left Applications, so there is no switch")
    }
}
