import Foundation
import MacReactions
import SpriteKit
import Synchronization
import Testing
@testable import RingBarCelebrations
@testable import RingBarCore
@testable import RingBarDashboard

// Most of these began as probes in the cross-lab review of 23 December 2026. Each failed before its fix.

/// Asking a CLI for its limits must cost nothing. When a reply says otherwise, the source stops for a day, whatever happens.
struct PauseTests {
    let now = ClaudeUsageTests().now
    static let day = 86_400.0

    static func working(_ counter: String, _ value: String) -> Data {
        Data(String(decoding: ClaudeUsageTests.reply(), as: UTF8.self).replacingOccurrences(of: "\"usage\":{", with: "\"usage\":{\"\(counter)\":\(value),").utf8)
    }

    @Test(arguments: [("thinking_tokens", "20"), ("reasoning_tokens", "1"), ("thinking_tokens", "\"7\""), ("thinking_tokens", "0.5")])
    func anyCounterInAnOtherwiseGoodClaudeReplyStopsTheSource(_ counter: String, _ value: String) async throws {
        let home = try TempHome(), data = Self.working(counter, value), calls = Mutex(0)
        let source = ClaudeUsageSource(binary: home.url, home: home.url) { _, _, _, _, _ in calls.withLock { $0 += 1 }; return data }
        guard case .revoked = await source.read(now: now) else { Issue.record("a reply with \(counter) was accepted"); return }
        await source.retry(manual: true)
        guard case .revoked = await source.read(now: now.addingTimeInterval(0.9 * Self.day)) else { Issue.record("asked again"); return }
        #expect(calls.withLock { $0 } == 1)
        guard case .revoked = await source.read(now: now.addingTimeInterval(1.1 * Self.day)) else { Issue.record("accepted the next day"); return }
        #expect(calls.withLock { $0 } == 2, "a new day, one new try")
    }

    @Test func aTotalOfZeroDoesNotClearAnAntigravityReply() async throws {
        let home = try TempHome(), fixture = AgySourceTests()
        let data = Data(fixture.captured.replacingOccurrences(of: "\"total_tokens\":0", with: "\"total_tokens\":0,\"output_tokens\":20").utf8)
        try #require(data.count > fixture.captured.utf8.count)
        let source = AgySource(binary: home.url, home: home.url, runner: { _, arguments, _, _, _ in arguments == ["--version"] ? Data("1.5.18".utf8) : data })
        guard case .revoked = await source.read(now: fixture.now) else { Issue.record("a reply with tokens in it was accepted"); return }
    }

    @Test func hugeCountersNeitherCrashNorPass() {
        let text = String(decoding: ClaudeUsageTests.reply(), as: UTF8.self).replacingOccurrences(of: "\"input_tokens\":0", with: "\"input_tokens\":-9223372036854775808")
            .replacingOccurrences(of: "\"cache_read_input_tokens\":0", with: "\"cache_read_input_tokens\":-1")
        #expect(throws: ClaudeUsage.Failure.unsafeReply) { try ClaudeUsage.reading(from: Data(text.utf8), now: now, label: "c") }
    }

    func coordinator(_ config: RingBarConfig, home: URL, pauses: Bool, calls: Counter) -> RefreshCoordinator {
        let time = now
        var env = RingBarEnvironment(home: home, clock: { time }, probesCLI: pauses)
        // The pause file is wanted here, the CLI that is installed on this Mac isn't.
        env.claudeProbe = nil
        return RefreshCoordinator(config: config, env: env, makeProvider: { sub, _, env in
            let source = ClaudeUsageSource(binary: env.home, home: env.home, pauses: env.pauses) { _, _, _, _, _ in calls.add(); return ClaudeUsageTests.reply(turns: 1) }
            return SourcedProvider(subscriptionID: sub.id, sources: [source], resetFallback: nil, clock: env.clock)
        }) { _ in }
    }

    final class Counter: Sendable {
        private let count = Mutex(0)
        func add() { count.withLock { $0 += 1 } }
        var value: Int { count.withLock { $0 } }
    }

    @Test func aPauseOutlivesARefreshAReloadAndARelaunch() async throws {
        let home = try TempHome(), calls = Counter()
        var sub = T.sub("one", provider: .claude)
        let first = coordinator(T.config([sub]), home: home.url, pauses: true, calls: calls)
        await first.refreshNow()
        await first.refreshNow(manual: true)
        #expect(calls.value == 1)
        // A new colour keeps the provider; a new source list makes another one, which must know as well.
        sub.color = "#112233"
        await first.apply(config: T.config([sub]))
        await first.refreshNow()
        sub.sources = ["claude-cli"]
        await first.apply(config: T.config([sub]))
        await first.refreshNow()
        #expect(calls.value == 1)
        let relaunched = coordinator(T.config([sub]), home: home.url, pauses: true, calls: calls)
        await relaunched.refreshNow(manual: true)
        #expect(calls.value == 1)
        #expect(await relaunched.states(now: now).first?.snapshot?.sourceIssues.first?.kind == .revoked)
        let file = PauseLedger.file("claude-cli", home: home.url)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func aPauseEndsOnTimeAndAWrongClockCannotStretchIt() throws {
        let home = try TempHome(), ledger = PauseLedger(home: home.url)
        ledger.begin(.init(since: now, until: now.addingTimeInterval(Self.day), reason: "worked"), for: "agy")
        let other = PauseLedger(home: home.url)
        #expect(other.pause(of: "agy", at: now.addingTimeInterval(Self.day - 1))?.reason == "worked")
        #expect(other.pause(of: "agy", at: now.addingTimeInterval(-3_600)) != nil, "a clock set back an hour changes nothing")
        #expect(other.pause(of: "agy", at: now.addingTimeInterval(-9 * Self.day)) == nil, "it began while the clock was days ahead")
        #expect(other.pause(of: "claude-cli", at: now) == nil)
        #expect(PauseLedger(home: home.url).pause(of: "agy", at: now.addingTimeInterval(Self.day)) == nil)
    }

    @Test func onlyWhatAProviderIsMadeFromMakesANewOne() async throws {
        let home = try TempHome(), made = Counter(), time = now
        var one = T.sub("one"), config = T.config([one])
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: home.url, clock: { time }), makeProvider: { sub, _, env in
            made.add()
            return SourcedProvider(subscriptionID: sub.id, sources: [], resetFallback: nil, clock: env.clock)
        }) { _ in }
        #expect(made.value == 1)
        one.color = "#000000"
        one.label = "Renamed"
        config = T.config([one])
        config.icon.style = .mostUsed
        await coordinator.apply(config: config)
        #expect(made.value == 1)
        one.sources = ["fixture", "other"]
        await coordinator.apply(config: T.config([one]))
        #expect(made.value == 2)
        await coordinator.apply(config: T.config([one, T.sub("two")]))
        #expect(made.value == 3)
    }

    /// A reload can land in the middle of a call. The next poll waits for its answer instead of reporting that there is none.
    @Test func overlappingPollsShareOneCall() async throws {
        let calls = Counter(), throttle = ThrottledReading(minInterval: 900), time = now
        let ask: @Sendable () async -> SourceOutcome = {
            await throttle.read(now: time) {
                calls.add()
                try await Task.sleep(for: .milliseconds(80))
                return SourceMergeTests().reading(0.4, minutesAgo: 0)
            }
        }
        async let a = ask()
        async let b = ask()
        let both = await [a, b]
        #expect(calls.value == 1)
        for outcome in both { guard case .reading = outcome else { Issue.record("\(outcome)"); return } }
    }
}

/// CLIs replace themselves while RingBar runs, and Refresh Now has to mean now.
struct CLIDiscoveryTests {
    let now = ClaudeUsageTests().now

    @Test func refreshNowAsksEvenWhenAnotherSourceIsRecent() async throws {
        let home = try TempHome(), calls = Mutex(0)
        let source = ClaudeUsageSource(binary: home.url, home: home.url) { _, _, _, _, _ in calls.withLock { $0 += 1 }; return ClaudeUsageTests.reply() }
        _ = await source.read(now: now)
        _ = await source.read(now: now.addingTimeInterval(1_200), freshest: now.addingTimeInterval(1_150))
        #expect(calls.withLock { $0 } == 1, "nobody asked, and the other source is recent")
        await source.retry(manual: true)
        _ = await source.read(now: now.addingTimeInterval(1_200), freshest: now.addingTimeInterval(1_150))
        #expect(calls.withLock { $0 } == 2)
        await source.retry(manual: true)
        _ = await source.read(now: now.addingTimeInterval(1_210), freshest: now.addingTimeInterval(1_150))
        #expect(calls.withLock { $0 } == 2, "not twice within a minute")
    }

    @Test func aCLIIsFoundOnceItIsInstalledAndAfterItReplacedItself() async throws {
        let home = try TempHome(), link = home.path("bin/gh")
        let source = CopilotAPISource(locate: { CLIRunner.executable(at: link.path) }, home: home.url, timeout: 10)
        #expect(await source.read(now: now) == .unavailable("no gh binary found"))

        func install(_ version: String, left: Int) throws {
            let file = try home.write("versions/\(version)/gh", """
                #!/bin/sh
                echo '{"copilot_plan":"pro","quota_reset_date":"2027-01-01","quota_snapshots":{"premium_interactions":{"entitlement":100,"remaining":\(left)}}}'
                """)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        }
        try install("1", left: 60)
        // The very next poll finds it: a missing command is no reason to back off.
        guard case .reading(let first) = await source.read(now: now.addingTimeInterval(60)) else { Issue.record("not found after installing"); return }
        #expect(abs(first.usedFraction - 0.4) < 0.001)
        try install("2", left: 50)
        try FileManager.default.removeItem(at: home.path("versions/1"))
        guard case .reading(let second) = await source.read(now: now.addingTimeInterval(1_000)) else { Issue.record("lost after an update"); return }
        #expect(abs(second.usedFraction - 0.5) < 0.001 && second.note == nil)
    }
}

/// Sign In has to reach the account and the executable that RingBar polls, whatever the user's shell is set up for.
struct SignInScriptTests {
    static func settings(_ codex: URL) -> BankedResetSettings {
        var settings = BankedResetSettings()
        settings.codexBinary = codex.path
        return settings
    }

    @Test func theScriptRunsThePolledCLIInACleanEnvironment() throws {
        let home = try TempHome(), report = home.path("report.txt")
        let tool = try home.write("it's here/codex", """
            #!/bin/sh
            { echo "$0 $*"; pwd; /usr/bin/env; } > '\(report.path)'
            """)
        let decoy = try home.write(".local/bin/codex", "#!/bin/sh\necho decoy > '\(report.path)'\n")
        for file in [tool, decoy] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path) }
        var sub = T.sub("codex", provider: .codex)
        sub.bankedResets = Self.settings(tool)
        let script = try #require(SignIn.command(for: .codex)).prepare(for: sub, home: home.url)
        #expect(try FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? Int == 0o700)

        let run = Process()
        run.executableURL = script
        run.environment = ["HOME": home.path(".codex-client").path, "CODEX_HOME": home.path(".codex-client").path, "CLAUDE_CONFIG_DIR": "/elsewhere",
                           "PATH": decoy.deletingLastPathComponent().path + ":/usr/bin:/bin", "TERM": "dumb"]
        run.standardOutput = FileHandle.nullDevice
        run.standardError = FileHandle.nullDevice
        try run.run()
        run.waitUntilExit()
        let lines = try String(contentsOf: report, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.first == tool.path + " login")
        #expect(lines.dropFirst().first.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() } == home.path(".codex"))
        #expect(lines.contains("HOME=" + home.url.path) && lines.contains("CODEX_HOME=" + home.path(".codex").path) && lines.contains("TERM=dumb"))
        #expect(!lines.contains { $0.contains("elsewhere") || $0.contains("codex-client") })
    }

    @Test func aMissingCLIOrAForeignFolderIsSaidPlainly() throws {
        let home = try TempHome(), signIn = try #require(SignIn.command(for: .codex))
        var sub = T.sub("codex", provider: .codex)
        sub.bankedResets = Self.settings(home.path("bin/codex"))
        // Only a machine without Codex in its usual place can show the missing case.
        if CodexAppServerClient.defaultBinary(home: home.url, configured: nil) == nil {
            #expect(throws: SignIn.Failure.notInstalled("codex")) { try signIn.script(for: sub, home: home.url) }
        }
        let tool = try home.write("bin/codex", "#!/bin/sh\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        sub.codexHome = "~/.codex-client"
        #expect(throws: SignIn.Failure.notPersonal("~/.codex")) { try signIn.script(for: sub, home: home.url) }
    }

    @Test func aLinkedSupportFolderCarriesNothingIntoAnotherAccount() async throws {
        let home = try TempHome(), client = home.path(".claude-client")
        let library = home.path("Library/Application Support")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: library.appendingPathComponent("RingBar"), withDestinationURL: client)
        try home.write(".claude-client/reset-news.json", #"{"posts":[{"id":"1","provider":"codex","url":"https://x.com/i/status/1","postedAt":0}],"checked":{}}"#)
        #expect(ResetNews.cached(home: home.url).isEmpty)

        let file = home.path("Library/Application Support/RingBar/sign-in/codex.command")
        #expect(throws: FileWrite.Failure.self) { try FileWrite.replace(file, with: Data("x".utf8), under: home.url) }
        let feed = ResetNewsTests.Feed()
        feed.set([ResetNewsTests.row("11111", "2026-12-12T00:00:00Z")])
        let news = ResetNews(home: home.url) { _ in try feed.answer() }
        await news.refresh([.codex], now: ResetNewsTests.now)
        PauseLedger(home: home.url).begin(.init(since: ResetNewsTests.now, until: ResetNewsTests.now.addingTimeInterval(60), reason: "r"), for: "agy")
        #expect(try FileManager.default.contentsOfDirectory(atPath: client.path) == ["reset-news.json"])
        #expect(try String(contentsOf: client.appendingPathComponent("reset-news.json"), encoding: .utf8).contains("status/1\""))
        #expect(throws: FileWrite.Failure.outside) { try FileWrite.replace(home.path("a/../b"), with: Data(), under: home.path("a")) }
    }
}

/// Every number keeps the name of the source it came from.
struct ProvenanceTests {
    let helper = SourceMergeTests()

    func merged(_ best: String, _ other: String, key: String = "five_hour") -> SourceReading {
        var first = helper.reading(0.4, minutesAgo: 1)
        first.source = best
        var second = helper.reading(0.38, minutesAgo: 5, quotas: [
            .init(key: key, title: "Other", used: 0.11, window: .fixed(end: helper.now.addingTimeInterval(7_200), length: 18_000)),
        ])
        second.source = other
        first.quotas = SourcedProvider.quotas(first, others: [second], now: helper.now)
        return first
    }

    @Test func aMergedLimitNamesItsOwnSource() {
        let sub = T.sub("one", provider: .claude), config = T.config([sub])
        let base = StateBuilder.build(sub, snapshot: UsageSnapshot(reading: merged("T3 logs", "Claude Code /usage"), fetchedAt: helper.now), config: config, now: helper.now)
        let limits = QuotaInsight.expand([base], config: config, now: helper.now)
        #expect(limits.map { $0.state.snapshot?.source } == ["T3 logs", "Claude Code /usage"])
    }

    @Test func aWithdrawnSourceTakesItsLimitsAlong() async throws {
        let home = try TempHome(), time = helper.now, sub = T.sub("one", provider: .claude), config = T.config([sub])
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: home.url, clock: { time }),
                                             makeProvider: { _, _, _ in StubProvider(subscriptionID: "one", reason: "test", clock: { time }) }) { _ in }
        await coordinator.accept(UsageSnapshot(reading: merged("Claude Code /usage", "T3 logs"), fetchedAt: time), for: "one")
        #expect(await coordinator.states(now: time).first?.snapshot?.quotas.count == 1)
        var missing = UsageSnapshot.unknown(source: "none", fetchedAt: time, reason: "missing")
        missing.revokedSources = ["T3 logs"]
        await coordinator.accept(missing, for: "one")
        let state = try #require(await coordinator.states(now: time).first)
        #expect(state.snapshot?.quotas.isEmpty == true && state.snapshot?.usedFraction == 0.4, "the headline came from a source that still stands")
    }

    @Test(arguments: [
        #"{"planUsage":"managedByTeam","team":{"period":"weekly","usedPercent":42,"resetsAtMs":1797995040000}}"#,
        #"{"team":{"period":"weekly","usedPercent":42,"resetsAtMs":1797995040000}}"#,
        #"{"usage":{"scope":"organization","period":"weekly","usedPercent":42,"resetsAtMs":1797995040000}}"#,
        #"{"planUsage":{"period":"weekly","usedPercent":42,"resetsAtMs":1797995040000},"billing":{"managed_by_team":true}}"#,
        #"{"apiKey":{"name":"k"},"usedPercent":42,"resetsAtMs":1797995040000}"#,
    ])
    func aTeamsGrokLimitIsNobodysPersonalOne(_ json: String) {
        #expect(throws: GrokUsage.Failure.self) { try GrokUsage.reading(from: Data(json.utf8), now: helper.now, label: "Grok") }
    }

    @Test func thePersonalGrokLimitIsFoundNextToATeams() throws {
        let json = #"{"managedByTeam":false,"apiKey":null,"team":{"usedPercent":42,"resetsAtMs":1797995040000},"zPlan":{"period":"weekly","usedPercent":7,"resetsAtMs":1797995040000}}"#
        #expect(try GrokUsage.reading(from: Data(json.utf8), now: helper.now, label: "Grok").usedFraction == 0.07)
    }
}

/// What kind of reset it was must not depend on when RingBar happened to look.
struct ResetTruthTests {
    static func early(_ w: Watched) throws -> ResetEvent {
        let a = ResetLog.Mark(at: w.time(0), used: 0.8, window: .fixed(end: w.time(60), length: T.week))
        let b = ResetLog.Mark(at: w.time(4), used: 0.01, window: .fixed(end: w.time(171), length: T.week))
        return try #require(ResetLog.event("x", provider: .codex, from: a, to: b))
    }

    @Test func aManualResetMinutesAfterTheLastCountIsStillAManualOne() {
        var w = Watched(.codex)
        _ = w.see(0, used: 0.9, end: 60, manual: 2)
        #expect(w.see(0.05, used: 0.01, end: 168.05, manual: 1).map(\.kind) == [.bankedReset])
    }

    @Test func anEarlyResetSeenAfterTheOldDueTimeIsStillEarly() {
        var manual = Watched(.codex)
        _ = manual.see(0, used: 0.9, end: 4, manual: 2)
        #expect(manual.see(5, used: 0.01, end: 169, manual: 1).map(\.kind) == [.bankedReset])
        var regular = Watched(.codex)
        _ = regular.see(0, used: 0.9, end: 4, manual: 2)
        #expect(regular.see(5, used: 0.01, end: 172.5, manual: 2).map(\.kind) == [.weeklyReset], "this window began after the old one had ended")
    }

    @Test func aWindowThatRollsOverMinutesEarlyIsOnTime() {
        var w = Watched(.claude)
        _ = w.see(0, used: 0.4, end: 84, short: (0.1, 1.05))
        #expect(w.see(1, used: 0.4, end: 84, short: (0.01, 6)).isEmpty, "a regular reset of a barely used window is no news")
    }

    @Test func creditsThatLapseTogetherWereNotSpent() throws {
        let w = Watched(.codex), reset = try Self.early(w)
        let credits = (1...2).map { ResetCredit(id: "\($0)", status: "available", expiresAt: w.time(Double($0))) }
        let before = try #require(ManualResetBalance(CodexAccountSnapshot(weekly: nil, availableResets: 2, credits: credits, plan: nil), checkedAt: w.time(0)))
        let after = try #require(ManualResetBalance(CodexAccountSnapshot(weekly: nil, availableResets: 0, credits: [], plan: nil), checkedAt: w.time(4)))
        #expect(before.mark.expiries.count == 2)
        #expect(reset.checked(against: [before.mark, after.mark]).cause == .early)
        // One lapsed and one was spent.
        let three = CreditMark(at: w.time(0), count: 3, expiries: [w.time(1), w.time(200), w.time(300)])
        #expect(reset.checked(against: [three, CreditMark(at: w.time(4), count: 1, expiries: [w.time(300)])]).cause == .credit)
        #expect(reset.checked(against: [three, CreditMark(at: w.time(2), count: 2), CreditMark(at: w.time(4), count: 1)]).creditsLeft == 1)
    }

    @Test func aReplyWithoutACountIsNotACountOfZero() async throws {
        let w = Watched(.codex)
        let reply = try AppServerWire.snapshot(from: Data(#"{"rateLimits":{"limitId":"codex","primary":{"usedPercent":1,"windowDurationMins":10080}}}"#.utf8), observedAt: w.time(4))
        #expect(!reply.resetsCounted && reply.availableResets == 0 && ManualResetBalance(reply, checkedAt: w.time(4)) == nil)
        let counted = CodexAccountSnapshot(weekly: nil, availableResets: 2, credits: [], plan: nil)
        let client = FakeResetClient(live: counted, clock: TestClock(w.time(0)))
        let source = CodexAppServerSource(client: client)
        _ = await source.read(now: w.time(0))
        #expect(await source.manualResets?.active(at: w.time(0))?.count == 2)
        let mute = CodexAppServerSource(client: FakeResetClient(live: reply, clock: TestClock(w.time(0))))
        _ = await mute.read(now: w.time(0))
        #expect(await mute.manualResets == nil)
    }

    @Test func aGapWithoutACountBeforeItProvesNothing() throws {
        let w = Watched(.codex), reset = try Self.early(w)
        let unknown = reset.checked(against: [CreditMark(at: w.time(3), count: 1)])
        #expect(unknown.cause == .early && !unknown.creditsKnown && unknown.title == "Early reset")
        let unconfirmed = reset.checked(against: [CreditMark(at: w.time(0), count: 1)])
        #expect(!unconfirmed.creditsKnown, "nobody has looked since")
        #expect(reset.checked(against: [CreditMark(at: w.time(1), count: 2), CreditMark(at: w.time(3.5), count: 1)]).cause == .credit)
    }

    /// Claude's and Antigravity's resets leave the window where it was, so nothing says when the allowance came back.
    @Test func aLaterSpendDoesNotPayForAnEarlierFall() throws {
        let w = Watched(.claude), window = UsageWindow.fixed(end: w.time(60), length: T.week)
        func fall(_ from: Double, _ to: Double) throws -> ResetEvent {
            try #require(ResetLog.event("x", provider: .claude, from: .init(at: w.time(from), used: 0.8, window: window), to: .init(at: w.time(to), used: 0, window: window)))
        }
        let first = try fall(0, 0.25), counts = [CreditMark(at: w.time(0), count: 2), CreditMark(at: w.time(0.25), count: 2), CreditMark(at: w.time(0.5), count: 1)]
        let gift = first.checked(against: counts)
        #expect(gift.cause == .early && gift.creditsKnown && gift.title == "Surprise reset", "two before and two after")
        #expect(try fall(0.25, 0.5).checked(against: counts).cause == .credit)
        let both = ResetLog.attribute([first, try fall(0.25, 0.5)], to: counts)
        #expect(both.map(\.cause) == [.early, .credit])
    }

    @Test func oneCountIsNotBothBeforeAndAfter() throws {
        let w = Watched(.claude), window = UsageWindow.fixed(end: w.time(60), length: T.week), second = 1.0 / 3_600
        let quick = try #require(ResetLog.event("x", provider: .claude, from: .init(at: w.time(0), used: 0.8, window: window), to: .init(at: w.time(4 * second), used: 0, window: window)))
        #expect(!quick.checked(against: [CreditMark(at: w.time(2 * second), count: 1)]).creditsKnown)
        #expect(quick.checked(against: [CreditMark(at: w.time(0), count: 1), CreditMark(at: w.time(4 * second), count: 1)]).creditsKnown)
        #expect(quick.checked(against: [CreditMark(at: w.time(-1), count: 1, seen: w.time(1))]).creditsKnown, "both ends of a joined mark were counted")
    }

    @Test func fallsThatCannotHaveHappenedTogetherAreTwo() throws {
        let w = Watched(.claude), window = UsageWindow.fixed(end: w.time(60), length: T.week), minute = 1.0 / 60
        func fall(_ id: String, _ from: Double, _ to: Double) throws -> ResetEvent {
            try #require(ResetLog.event(id, provider: .claude, from: .init(at: w.time(from), used: 0.8, window: window), to: .init(at: w.time(to), used: 0, window: window)))
        }
        let counts = [CreditMark(at: w.time(0), count: 2), CreditMark(at: w.time(0.25), count: 2), CreditMark(at: w.time(0.25 + minute), count: 1)]
        let told = ResetLog.attribute([try fall("a", 0, 0.25), try fall("b", 0.25, 0.25 + minute)], to: counts)
        #expect(told.map(\.title) == ["Surprise reset", "Manual reset used"])
        let together = ResetLog.attribute([try fall("a", 0.25, 0.25 + minute), try fall("b", 0.24, 0.25 + minute)], to: counts)
        #expect(together.map(\.cause) == [.credit, .credit], "one credit gave both back")
    }

    @Test func twoCountsBeforeAQuickFallProveNothing() throws {
        let w = Watched(.claude), window = UsageWindow.fixed(end: w.time(60), length: T.week), second = 1.0 / 3_600
        let quick = try #require(ResetLog.event("x", provider: .claude, from: .init(at: w.time(0), used: 0.8, window: window), to: .init(at: w.time(4 * second), used: 0, window: window)))
        #expect(!quick.checked(against: [CreditMark(at: w.time(-0.25), count: 1), CreditMark(at: w.time(0), count: 1)]).creditsKnown)
        // The detector waits for a count from after it as well.
        var live = Watched(.claude)
        _ = live.see(-0.25, used: 0.8, end: 60, age: 0, manual: 1)
        _ = live.see(0, used: 0.8, end: 60, age: 0, manual: 1)
        #expect(live.see(4 * second, used: 0, end: 60, age: 0).isEmpty && live.detector.isWaiting)
        #expect(live.see(30 * second, used: 0, end: 60, age: 0, manual: 0).map(\.kind) == [.bankedReset])
    }

    static func sample(_ w: Watched, at: Double, observed: Double, _ used: Double, end: Double) -> HistorySample {
        HistorySample(point: .init(subscriptionID: "x", at: HistorySample.slot(w.time(at)), observedAt: w.time(observed), used: used,
                                   windowStart: w.time(end - 168), windowEnd: w.time(end), stale: observed < at),
                      recordedAt: w.time(at), provider: .codex, scope: .personal, source: "app-server", plan: nil, catchUp: nil)
    }

    @Test func aRestartNeitherReplaysAResetNorHidesItLater() async throws {
        let fixture = try HistoryFixture(), store = try fixture.store(), w = Watched(.codex)
        // Right after a launch the older reading was noted once more.
        try await store.record([Self.sample(w, at: 0, observed: 0, 0.8, end: 60), Self.sample(w, at: 1, observed: 1, 0.01, end: 169),
                                Self.sample(w, at: 2, observed: 0, 0.8, end: 60)])
        var restarted = Watched(.codex)
        restarted.detector.seed(try await store.latestMarks(since: w.time(-1)))
        #expect(restarted.see(2.25, used: 0.03, end: 169).isEmpty)
        // A whole week's worth in half a day is unusual, but the window moved, so the reset was real.
        try await store.record([Self.sample(w, at: 12, observed: 12, 0.82, end: 169)])
        #expect(try await store.resets(.unified, from: w.time(-1), to: w.time(13)).count == 1)
    }

    @Test func onlyAReadingThatIsTakenBackIsAMisread() throws {
        let w = Watched(.codex)
        let before = ResetLog.Mark(at: w.time(0), used: 0.8, window: .fixed(end: w.time(60), length: T.week))
        func event(_ end: Double) throws -> ResetEvent {
            try #require(ResetLog.event("x", provider: .codex, from: before, to: .init(at: w.time(1), used: 0.01, window: .fixed(end: w.time(end), length: T.week))))
        }
        let moved = try event(169), same = try event(60)
        #expect(ResetLog.isMisread(moved, from: before, next: (w.time(30), 0.8, w.time(60))), "a window can't move back, however late that shows")
        #expect(!ResetLog.isMisread(moved, from: before, next: (w.time(30), 0.8, w.time(169))))
        #expect(ResetLog.isMisread(same, from: before, next: (w.time(1.2), 0.8, w.time(60))))
        #expect(!ResetLog.isMisread(same, from: before, next: (w.time(30), 0.8, w.time(60))), "a day later it can be honest use")
    }
}

/// One slow command must not keep the other accounts, or its own account's files, waiting.
struct ProgressTests {
    let now = HistoryFixture.time

    struct Files: UsageSource {
        let id = "files", label = "Files"
        let reading: SourceReading
        func read(now: Date) async -> SourceOutcome { .reading(reading) }
    }

    struct Command: UsageSource {
        let id = "command", label = "Command", launchesCommand = true
        let reading: SourceReading
        let gate: CoordinatorRegressionTests.Gate
        func read(now: Date) async -> SourceOutcome {
            await gate.wait()
            return .reading(reading)
        }
    }

    final class Screen: Sendable {
        private let seen = Mutex<[[String: Double]]>([])
        func show(_ output: CoordinatorOutput) {
            let used = Dictionary(uniqueKeysWithValues: output.states.compactMap { s in s.used.map { (s.id, $0) } })
            seen.withLock { $0.append(used) }
        }
        var now: [String: Double] { seen.withLock { $0.last ?? [:] } }
        /// Waits for a picture, for up to five seconds.
        func waits(for wanted: [String: Double]) async -> Bool {
            for _ in 0..<100 where now != wanted { try? await Task.sleep(for: .milliseconds(50)) }
            return now == wanted
        }
    }

    func reading(_ used: Double, age: Double, elapsed: Double = 0.5) -> SourceReading {
        let snapshot = T.snapshot(used: used, elapsed: elapsed, at: now.addingTimeInterval(-age))
        return SourceReading(usedFraction: used, window: snapshot.window, observedAt: snapshot.observedAt!, source: "test")
    }

    @Test func whatIsKnownShowsWhileACommandStillRuns() async throws {
        let home = try TempHome(), gate = CoordinatorRegressionTests.Gate(), screen = Screen(), time = now
        let quick = Files(reading: reading(0.3, age: 60)), older = Files(reading: reading(0.6, age: 4 * 3_600))
        // Fresher, and lower than the file said: a first reading, so nothing to confirm.
        let slow = Command(reading: reading(0.2, age: 0), gate: gate)
        let coordinator = RefreshCoordinator(config: T.config([T.sub("quick"), T.sub("slow")]), env: RingBarEnvironment(home: home.url, clock: { time }),
                                             makeProvider: { sub, _, env in
            SourcedProvider(subscriptionID: sub.id, sources: sub.id == "quick" ? [quick] : [slow, older], resetFallback: nil, clock: env.clock)
        }) { screen.show($0) }
        let refresh = Task { await coordinator.refreshNow() }
        #expect(await screen.waits(for: ["quick": 0.3, "slow": 0.6]), "\(screen.now)")
        await gate.open()
        await refresh.value
        #expect(screen.now == ["quick": 0.3, "slow": 0.2])
        #expect(await coordinator.states(now: now).allSatisfy { $0.hold == nil })
    }

    @Test func onlySourcesWithFilesHaveAGlance() async {
        let gate = CoordinatorRegressionTests.Gate(), time = now
        let files = Files(reading: reading(0.3, age: 60)), command = Command(reading: reading(0.4, age: 0), gate: gate)
        func glance(_ sources: [any UsageSource]) async -> Double? {
            await SourcedProvider(subscriptionID: "s", sources: sources, resetFallback: nil, clock: { time }).glance()?.usedFraction
        }
        #expect(await glance([command, files]) == 0.3)
        #expect(await glance([command]) == nil)
        #expect(await glance([files]) == nil, "the whole answer is just as quick")
        let real: [any UsageSource] = [AgySource(binary: URL(filePath: "/x"), home: URL(filePath: "/x")), ClaudeUsageSource(binary: URL(filePath: "/x"), home: URL(filePath: "/x")),
                                       GrokBillingSource(grok: URL(filePath: "/x"), home: URL(filePath: "/x"))]
        #expect(!real.map(\.launchesCommand).contains(false))
    }
}

struct HonestForecastTests {
    let helper = PaceOutlookTests()

    @Test func anOldReadingForecastsNothing() {
        let old = helper.outlook(used: 0.7, elapsed: 0.5, age: 15 * 3_600)
        #expect(old.atLeast && old.runout == nil && old.forecast() == nil && old.verdict == .over)
        #expect(!PaceSummary([old]).detail.contains("runs out"))
    }

    @Test func aYoungWindowIsTooEarlyToTell() {
        let young = helper.outlook(used: 0.1, elapsed: 0.01), calm = helper.outlook(used: 0.4, elapsed: 0.5)
        #expect(PaceSummary([young]).detail == "Too early in the window to tell how it ends.")
        #expect(PaceSummary([calm]).detail.hasPrefix("Nothing runs out") || PaceSummary([calm]).detail.hasPrefix("Most room"))
        #expect(!PaceSummary([young, helper.outlook(used: 0.5, elapsed: 0.5)]).detail.hasPrefix("Nothing"))
    }

    @Test func anOldReadingIsNotRecommended() {
        let old = helper.outlook("old", used: 0.1, elapsed: 0.6, age: 15 * 3_600), fresh = helper.outlook("fresh", used: 0.4, elapsed: 0.6)
        #expect(old.atLeast && (old.lead ?? 0) < (fresh.lead ?? 0))
        #expect(PaceSummary([old, fresh]).detail.hasPrefix("Most room: fresh, "))
        #expect(PaceSummary([old]).detail == "No recent reading to tell how it ends.")
    }

    /// The projected run-out passed between two readings: nothing may promise that the limit lasts.
    @Test func aRunOutThatHasPassedIsNotCalledClose() {
        let gone = helper.outlook("gone", used: 0.995, elapsed: 0.5, age: 300, length: 18_000), later = helper.outlook("later", used: 0.7, elapsed: 0.5)
        #expect(gone.overdue && gone.runout == nil && gone.forecast() == "may be out by now" && gone.forecast(brief: true) == "may be out")
        #expect(!later.overdue && !helper.outlook(used: 0.995, elapsed: 0.5, age: 60).overdue)
        #expect(PaceSummary([gone]).detail == "gone may be used up by now.")
        #expect(PaceSummary([later, gone]).detail.contains("runs out next, "))
        #expect(PaceOutlook.ranked([later, gone]).map(\.id) == ["gone", "later"])
    }

    @Test func theMostUsedIconRanksStarredLimitsUnderTheirOwnNames() {
        let stars = StarredLimitTests(), sub = T.sub("one", provider: .claude)
        var config = T.config([sub])
        config.insights.starred = ["one:opus"]
        config.icon.style = .mostUsed
        let states = [stars.state(config, sub)]
        #expect(Attention.iconSelection(for: config.trayRings[0], states: states, config: config, now: stars.now).map(\.used) == [0.9])
        // The next refresh still knows whose segment that was.
        var memory = Attention.SelectionMemory()
        #expect(memory.select(for: config.trayRings[0], states: states, config: config, now: stars.now).map(\.id) == ["one:opus"])
        #expect(memory.shown == ["one"])
    }

    @Test @MainActor func aLimitOutsideTheProfileCanBeOpened() throws {
        let stars = StarredLimitTests(), sub = T.sub("one", provider: .claude), config = T.config([sub])
        let model = DashboardModel(history: FixtureHistory(), states: [stars.state(config, sub)], config: config, now: stars.now, scope: .starred, price: FixtureHistory.price)
        let short = try #require(model.allQuotas.first { $0.short })
        #expect(!model.quotas.contains { $0.id == short.id })
        model.inspect(short)
        #expect(model.page == .burn && model.visibleQuotas.map(\.id) == [short.id])
    }
}

@MainActor
struct CelebrationMemoryTests {
    /// Plays a scene for `seconds` and says whether its nodes are still there afterwards.
    func survives(_ event: CelebrationEvent, seconds: Double) -> Bool {
        LabEffect.register()
        weak var container: SKNode?
        autoreleasepool {
            LabEffect.next = .init(event: event, caption: CelebrationCaption(event, now: CelebrationSceneTests.now))
            let scene = ReactionScene(size: CGSize(width: 800, height: 500))
            scene.begin(token: ReactionToken(), reaction: LabEffect.reaction, configuration: .init(reduceMotion: .ignore, seed: 3)) {}
            container = scene.children.first
            #expect(container != nil)
            for _ in 0..<Int(seconds * 30) { scene.advance(by: 1 / 30) }
            LabEffect.clear()
        }
        return container != nil
    }

    @Test(arguments: CelebrationEvent.samples(now: CelebrationSceneTests.now).indices)
    func aSceneLeavesNothingBehind(_ index: Int) {
        let event = CelebrationEvent.samples(now: CelebrationSceneTests.now)[index]
        #expect(!survives(event, seconds: 7), "\(event.kind) \(event.provider) after it ended")
        #expect(!survives(event, seconds: 1.5), "\(event.kind) \(event.provider) when its display goes away")
    }
}
