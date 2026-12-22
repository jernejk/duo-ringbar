import Foundation
import Testing
@testable import RingBarCore

struct ThirdCheckOwnershipTests {
    let now = HistoryFixture.time
    let ms = SharedPlanTests.ms

    @Test func personalPlansStillRead() throws {
        for name in ["free", "go", "plus", "pro", "pro lite", "prolite", "max", "SuperGrok", "SuperGrok Heavy", "X Premium"] {
            let live = try AppServerWire.snapshot(from: SharedPlanTests.reply(plan: name, now: now), observedAt: now)
            #expect(live.weekly?.usedFraction == 0.99 && live.availableResets == 1)
            let data = Data(#"{"planName":"\#(name)","usedPercent":42,"resetsAtMs":\#(ms)}"#.utf8)
            #expect(try GrokUsage.reading(from: data, now: now, label: "g").usedFraction == 0.42)
        }
    }

    @Test func rootAndCompactSharedCodexPlansCannotSpend() async throws {
        let reply = String(decoding: SharedPlanTests.reply(plan: "team", now: Banked.start), as: UTF8.self)
        for input in [reply.replacingOccurrences(of: #""planType":"team","#, with: "")
            .replacingOccurrences(of: #"{"rateLimits":"#, with: #"{"planType":"team","rateLimits":"#),
                      reply.replacingOccurrences(of: "team", with: "ChatGPTEdu")] {
            let clock = TestClock(Banked.start)
            let live = try AppServerWire.snapshot(from: Data(input.utf8), observedAt: clock.now)
            let client = FakeResetClient(live: live, clock: clock)
            let controller = Banked.controller(Banked.settings(.auto), client: client, clock: clock,
                                               store: await Banked.ready(clock: clock))
            _ = await Banked.confirmLow(controller, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
            #expect(await client.consumes.isEmpty)
        }
    }

    @Test func unknownCodexPlansReadButCannotSpend() throws {
        for plan in ["", "future-personal"] {
            let live = try AppServerWire.snapshot(from: SharedPlanTests.reply(plan: plan, now: now), observedAt: now)
            #expect(live.weekly != nil)
            #expect(BankedResetPolicy.spendProblem(live, now: now) == "the plan is missing or is not a known personal Codex plan")
        }
        for plan in ["free", "go", "plus", "pro", "pro_lite", "ProLite", "ChatGPT Pro Lite", "max"] {
            #expect(SharedPlan.personalCodex(plan))
        }
    }

    @Test func manualSpendNeedsAKnownWeeklyWindow() async throws {
        let clock = TestClock(Banked.start)
        var live = Banked.live(used: 0.99, resetIn: 48, available: 1, now: clock.now)
        live.weekly = nil
        let client = FakeResetClient(live: live, clock: clock)
        let controller = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await controller.useNow()
        #expect(await client.consumes.isEmpty)
    }

    @Test func sharedRolloutTokensAdvanceWithoutBeingCharged() async throws {
        let fixture = try HistoryFixture(), store = try fixture.store()
        let limits = #","rate_limits":{"plan_type":"team","limit_id":"codex","primary":{"used_percent":42,"window_minutes":10080,"resets_at":\#(ms / 1000)}}"#
        let shared = HistoryFixture.codex(input: 100, cached: 0, output: 20, limits: limits)
        #expect(RolloutLine.reading(line: Data(shared.utf8), label: "rollouts", now: now) == nil)
        try fixture.write("rollout-probe.jsonl", in: ".codex/sessions", lines: [
            HistoryFixture.meta(), HistoryFixture.context("gpt-5"), shared,
        ])
        _ = try await fixture.scan(store)
        #expect(try await fixture.allTokens(store).map(\.total).reduce(0, +) == 0)
        try fixture.write("rollout-probe.jsonl", in: ".codex/sessions", lines: [
            HistoryFixture.meta(), HistoryFixture.context("gpt-5"), shared,
            HistoryFixture.codex(input: 110, cached: 0, output: 25),
        ])
        _ = try await fixture.scan(store)
        #expect(try await fixture.allTokens(store).map(\.total).reduce(0, +) == 15)
    }

    @Test func sharedGuardAndLiveRefusalHideOlderReadings() async throws {
        let home = try TempHome(), clock = TestClock(now)
        try home.write(".claude/usage-guard/state.json", #"{"codex":{"plan_type":"team","observed_at":\#(now.timeIntervalSince1970),"seven_day":{"pct":42,"resets_at":\#(ms / 1000)}}}"#)
        let guardSource = UsageGuardSource(lane: .codex, home: home.url)
        #expect(await guardSource.read(now: now) == .revoked(SharedPlan.refusal))
        let shared = try AppServerWire.snapshot(from: SharedPlanTests.reply(plan: "team", now: now), observedAt: now)
        let cli = CodexAppServerSource(client: FakeResetClient(live: shared, clock: clock))
        let older = FixtureSource(settings: FixtureSettings(used: 0.42, elapsed: 0.5))
        let provider = SourcedProvider(subscriptionID: "x", sources: [guardSource, older, cli], resetFallback: nil, clock: { clock.now })
        let snapshot = await provider.fetch()
        #expect(snapshot.usedFraction == nil && snapshot.manualResets == nil)
        #expect(snapshot.revokedSources.contains(older.label))
        let personal = try AppServerWire.snapshot(from: SharedPlanTests.reply(plan: "pro", now: now), observedAt: now)
        let personalCLI = CodexAppServerSource(client: FakeResetClient(live: personal, clock: clock))
        let switchedBack = SourcedProvider(subscriptionID: "x", sources: [guardSource, personalCLI], resetFallback: nil, clock: { clock.now })
        #expect(await switchedBack.fetch().usedFraction == 0.99)
    }

    @Test func switchingToTeamWithdrawsUsageAndCredits() async throws {
        let clock = TestClock(now)
        let personal = try AppServerWire.snapshot(from: SharedPlanTests.reply(plan: "pro", now: now), observedAt: now)
        let client = FakeResetClient(live: personal, clock: clock)
        let source = CodexAppServerSource(client: client)
        let provider = SourcedProvider(subscriptionID: "x", sources: [source], resetFallback: nil, clock: { clock.now })
        let first = await provider.fetch()
        try #require(first.hasReading && first.manualResets != nil)
        clock.advance(901)
        await client.set(try AppServerWire.snapshot(from: SharedPlanTests.reply(plan: "team", now: clock.now), observedAt: clock.now))
        let next = await provider.fetch()
        #expect(next.usedFraction == nil && next.manualResets == nil)
    }

    @Test func aLaterFailureCannotForgetAnOwnershipRefusal() async {
        let throttle = ThrottledReading(minInterval: 900)
        #expect(await throttle.read(now: now) { throw CLIRunner.Failure.sharedPlan } == .unavailable(SharedPlan.refusal))
        #expect(await throttle.read(now: now.addingTimeInterval(901)) { throw AppServerError.timedOut } == .unavailable(SharedPlan.refusal))
    }

    @Test func coordinatorCannotRestoreAWithdrawnCreditBalance() async throws {
        let home = try TempHome(), clock = TestClock(Banked.start), sub = T.sub("x", provider: .codex)
        let coordinator = RefreshCoordinator(config: T.config([sub]), env: RingBarEnvironment(home: home.url, clock: { clock.now })) { _ in }
        await coordinator.injectAccount(Banked.live(used: 0.99, resetIn: 48, available: 1, now: clock.now), afterReset: true, expecting: sub)
        try #require(await coordinator.states(now: clock.now).first?.manualResets(at: clock.now)?.count == 1)
        var refused = UsageSnapshot.unknown(source: "Codex app-server", fetchedAt: clock.now, reason: SharedPlan.refusal)
        refused.revokedSources = ["Codex app-server"]
        await coordinator.accept(refused, for: sub.id)
        let state = try #require(await coordinator.states(now: clock.now).first)
        #expect(state.used == nil)
        #expect(state.snapshot?.manualResets == nil)
    }

    @Test func grokChecksTheFigureAndItsAncestors() throws {
        let bill = try? GrokBilling.reading(from: Data(#"{"config":{"scope":"team","creditUsagePercent":42}}"#.utf8), now: now, label: "g")
        #expect(bill == nil)
        let bot = GrokCache.parse(Data(#"{"value":{"kind":"present","reading":{"readAtMs":\#(ms - 3600000),"usage":{"ownerType":"team","percentUsed":42,"nextResetMs":\#(ms)}}}}"#.utf8))
        #expect(bot == nil)
        for plan in ["Grok Education", "Grok School", "Grok Edu", "Grok K12"] {
            let modern = try? GrokUsage.reading(from: Data(#"{"planName":"\#(plan)","usedPercent":42,"resetsAtMs":\#(ms)}"#.utf8), now: now, label: "g")
            #expect(modern == nil)
        }
    }

    @Test func grokOffersDoNotHideAPersonalPlan() throws {
        for offers in ["availablePlans", "eligiblePlans", "upgradePlans"] {
            let data = Data(#"{"planName":"SuperGrok Heavy","planDescription":"For teams","\#(offers)":[{"planName":"Grok Business"}],"usedPercent":42,"resetsAtMs":\#(ms)}"#.utf8)
            #expect(try GrokUsage.reading(from: data, now: now, label: "g").usedFraction == 0.42)
        }
    }

    @Test func schoolPlansAreSharedInEveryGrokFormat() throws {
        let home = try TempHome()
        for plan in ["Grok Education", "Grok School", "Grok Edu", "Grok K12"] {
            let billing = Data(#"{"subscription_tier":"\#(plan)","config":{"creditUsagePercent":42}}"#.utf8)
            #expect(throws: GrokUsage.Failure.noPersonalLimit(GrokOwner.teamRefusal)) {
                try GrokBilling.reading(from: billing, now: now, label: "g")
            }
            let cache = Data(#"{"value":{"kind":"present","reading":{"readAtMs":\#(ms - 3600000),"usage":{"unifiedPlanName":"\#(plan)","percentUsed":42,"nextResetMs":\#(ms)}}}}"#.utf8)
            #expect(GrokCache.parse(cache) == nil)
            for field in [#""planName":"\#(plan)","#, ""] {
                let turnField = field.isEmpty ? #""planName":"\#(plan)","# : ""
                let file = try home.write("usage.json", #"{\#(field)"sessionId":"s","turns":[{\#(turnField)"turnNumber":1,"endedAt":"2026-11-23T10:00:00Z","modelUsage":{"grok-a":{"inputTokens":100}}}]}"#)
                #expect(try LocalMeters.grokFile(file, account: .init(id: "g", scope: .personal)).isEmpty)
            }
        }
    }

    @Test func grokTeamTurnsAreNotPersonalTokens() async throws {
        let fixture = try HistoryFixture(), store = try fixture.store()
        fixture.config.rings[1].subscriptions.append(T.sub("g", provider: .grok))
        try fixture.write("usage.json", in: ".grok/sessions/project/s", lines: [#"{"sessionId":"s","turns":[{"scope":"team","turnNumber":1,"endedAt":"2026-11-23T10:00:00Z","modelUsage":{"grok-a":{"inputTokens":100}}}]}"#])
        _ = try await fixture.scan(store)
        #expect(try await fixture.allTokens(store).map(\.total).reduce(0, +) == 0)
    }

    @Test func anEmptyFinishedGrokTurnEmitsItsGroup() throws {
        let home = try TempHome()
        let file = try home.write("usage.json", #"{"sessionId":"s","turns":[{"turnNumber":1,"endedAt":"2026-11-23T10:00:00Z","modelUsage":{"grok-a":{"inputTokens":0}}}]}"#)
        let events = try LocalMeters.grokFile(file, account: .init(id: "g", scope: .personal))
        #expect(events.count == 1)
        #expect(events.first?.group == "grok:s:1")
        #expect(events.first?.bucket.total == 0)
    }

    @Test func grokChecksTheOwnerOfEachModelsCounts() throws {
        let home = try TempHome()
        let file = try home.write("usage.json", #"{"sessionId":"s","turns":[{"turnNumber":1,"endedAt":"2026-11-23T10:00:00Z","modelUsage":{"grok-a":{"owner":{"type":"team"},"inputTokens":100},"grok-b":{"inputTokens":20}}}]}"#)
        let events = try LocalMeters.grokFile(file, account: .init(id: "g", scope: .personal))
        #expect(events.map(\.bucket.model) == ["grok-b"])
        #expect(events.map(\.bucket.total).reduce(0, +) == 20)
    }

    @Test func aLaterPauseCannotBeShortenedOnDisk() throws {
        let home = try TempHome()
        for seconds in [30.0, 0.0] {
            let since = now.addingTimeInterval(seconds)
            let error = PauseLedger(home: home.url).begin(.init(since: since, until: since.addingTimeInterval(86400), reason: "work"), for: "agy")
            #expect(error == nil)
        }
        #expect(PauseLedger(home: home.url).pause(of: "agy", at: now.addingTimeInterval(86401)) != nil)
    }

    @Test func aPauseSavedByAWrongClockCannotOutrankANewOne() throws {
        let home = try TempHome(), wrong = now.addingTimeInterval(5 * 365 * 86400)
        PauseLedger(home: home.url).begin(.init(since: wrong, until: wrong.addingTimeInterval(86400), reason: "wrong clock"), for: "agy")
        #expect(PauseLedger(home: home.url).pause(of: "agy", at: now) == nil)
        #expect(PauseLedger(home: home.url).begin(.init(since: now, until: now.addingTimeInterval(86400), reason: "work"), for: "agy") == nil)
        #expect(PauseLedger(home: home.url).pause(of: "agy", at: now.addingTimeInterval(60))?.reason == "work")
    }

    @Test func aPauseHoldsInThisProcessWhenItsLockCannotBeMade() throws {
        let home = try TempHome()
        // A file sits where the folder belongs.
        try home.write("Library/Application Support/RingBar/paused", "")
        let ledger = PauseLedger(home: home.url)
        #expect(ledger.begin(.init(since: now, until: now.addingTimeInterval(86400), reason: "work"), for: "agy") != nil)
        #expect(ledger.pause(of: "agy", at: now.addingTimeInterval(60))?.reason == "work")
    }

    @Test func anEarlierPollArrivingLateDoesNotCallAgain() async throws {
        let home = try TempHome(), ledger = PauseLedger(), time = ClaudeUsageTests().now, calls = PauseTests.Counter()
        func source() -> ClaudeUsageSource {
            ClaudeUsageSource(binary: home.url, home: home.url, pauses: ledger) { _, _, _, _, _ in
                calls.add()
                return ClaudeUsageTests.reply()
            }
        }
        let slow = source(), fast = source()
        _ = await fast.read(now: time.addingTimeInterval(0.1))
        _ = await slow.read(now: time)
        #expect(calls.value == 1)
    }

    @Test func independentLedgersCannotRunTheSameCommandTogether() async throws {
        let home = try TempHome(), calls = PauseTests.Counter(), time = ClaudeUsageTests().now
        let gate = CoordinatorRegressionTests.Gate()
        func source() -> ClaudeUsageSource {
            ClaudeUsageSource(binary: home.url, home: home.url, pauses: PauseLedger(home: home.url)) { _, _, _, _, _ in
                calls.add()
                await gate.wait()
                return ClaudeUsageTests.reply(turns: 1)
            }
        }
        let a = source(), b = source()
        async let one = a.read(now: time)
        async let two = b.read(now: time)
        for _ in 0..<100 where calls.value < 2 { try? await Task.sleep(for: .milliseconds(5)) }
        await gate.open()
        _ = await (one, two)
        #expect(calls.value == 1)
    }

    @Test func failedFirstCallStillReportsWorkOnStderr() async throws {
        let home = try TempHome(), time = ClaudeUsageTests().now
        let tool = try home.write("mock", """
        #!/bin/sh
        echo '{"usage":{"total_tokens":20}}' >&2
        exit 1
        """)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let outcome = await ClaudeUsageSource(binary: tool, home: home.url).read(now: time)
        guard case .revoked = outcome else { Issue.record("work on stderr was ignored: \(outcome)"); return }
    }

    @Test func stderrDiagnosticsDoNotBreakTheStdoutJSON() async throws {
        let home = try TempHome()
        let tool = try home.write("mock", """
        #!/bin/sh
        echo 'an ordinary diagnostic' >&2
        echo '{"usage":{"total_tokens":0}}'
        """)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let data = try await CLIRunner.outputKeepingFailures(binary: tool, arguments: [], home: home.url, directory: home.url.path, timeout: 3)
        #expect(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == #"{"usage":{"total_tokens":0}}"#)
    }

    @Test(arguments: [0, 1]) func agyWorkOnTheFirstCallsStderrPausesWithoutADiagnosticCall(_ status: Int) async throws {
        let home = try TempHome(), time = ClaudeUsageTests().now
        let log = home.path("calls")
        let tool = try home.write("mock", """
        #!/bin/sh
        if [ "$1" = --version ]; then echo 1.6.2; exit 0; fi
        echo call >> '\(log.path)'
        echo '{"num_turns":1,"usage":{"total_tokens":20}}' >&2
        exit \(status)
        """)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let source = AgySource(binary: tool, home: home.url)
        guard case .revoked = await source.read(now: time) else { Issue.record("stderr work was ignored"); return }
        _ = await source.read(now: time.addingTimeInterval(1801))
        #expect(try String(contentsOf: log, encoding: .utf8).split(separator: "\n").count == 1)
    }

    @Test func manualRefreshHonorsSixtySecondSpacing() async throws {
        let home = try TempHome(), calls = PauseTests.Counter(), time = ClaudeUsageTests().now
        let source = ClaudeUsageSource(binary: home.url, home: home.url) { _, _, _, _, _ in calls.add(); return ClaudeUsageTests.reply() }
        _ = await source.read(now: time)
        await source.retry(manual: true)
        _ = await source.read(now: time.addingTimeInterval(61), freshest: time)
        #expect(calls.value == 2)
    }

    @Test func theSendingCodexProcessMustStillBePersonal() async throws {
        let home = try TempHome(), clock = TestClock(Banked.start), calls = PauseTests.Counter()
        let end = clock.now.addingTimeInterval(48 * 3600).timeIntervalSince1970
        func responder(_ plan: String) throws -> URL {
            let path = try home.write("mock-" + plan, """
            #!/bin/sh
            while IFS= read -r req
            do
              case "$req" in
                *'"method":"initialize"'*) echo '{"id":0,"result":{}}' ;;
                *rateLimits*read*) echo '{"id":1,"result":{"rateLimits":{"limitId":"codex","planType":"\(plan)","primary":{"usedPercent":99,"windowDurationMins":10080,"resetsAt":\(end)}},"rateLimitResetCredits":{"availableCount":1}}}' ;;
                *rateLimitResetCredit*consume*) echo '{"id":1,"result":{"outcome":"reset"}}' ;;
              esac
            done
            """)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
            return path
        }
        let pro = try responder("pro"), team = try responder("team")
        let client = CodexAppServerClient(locate: { calls.add(); return calls.value <= 2 ? pro : team },
                                          codexHome: home.path(".codex"), personalHome: home.url, timeout: 3, clock: { clock.now })
        let controller = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        let events = await Banked.confirmLow(controller, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(events.contains { if case .checked(let live, true) = $0 { live.plan == "team" } else { false } })
        #expect(Banked.usedResets(events) == 0)
    }

    @Test func retryCannotSpendAfterSwitchingToTeam() async throws {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 1, now: clock.now), clock: clock)
        await client.queue([.failure(.timedOut)])
        let controller = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(controller, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        try #require(await client.consumes.count == 1)
        var shared = Banked.live(used: 0.99, resetIn: 48, available: 1, now: clock.now)
        shared.plan = "team"
        await client.set(shared)
        clock.advance(180)
        _ = await controller.useNow()
        #expect(await client.consumes.count == 1)
    }

    @Test func sendingSessionChecksTheWindowAndTheChosenCredit() async throws {
        let home = try TempHome(), time = Banked.start
        let end = time.addingTimeInterval(48 * 3600)
        let reply = String(decoding: SharedPlanTests.reply(plan: "pro", now: time), as: UTF8.self)
        for (index, input) in [
            reply.replacingOccurrences(of: "\"pro\"", with: "\"unknown\""),
            reply.replacingOccurrences(of: "\"planType\":\"pro\",", with: ""),
            reply.replacingOccurrences(of: "\"availableCount\":1", with: "\"availableCount\":0"),
            reply.replacingOccurrences(of: "\"synthetic\"", with: "\"another-credit\""),
            reply.replacingOccurrences(of: String(end.timeIntervalSince1970), with: String(end.addingTimeInterval(121).timeIntervalSince1970)),
        ].enumerated() {
            let tool = try home.write("mock-\(index)", """
            #!/bin/sh
            while IFS= read -r req
            do
              case "$req" in
                *'"method":"initialize"'*) echo '{"id":0,"result":{}}' ;;
                *rateLimits*read*) echo '{"id":1,"result":\(input)}' ;;
                *rateLimitResetCredit*consume*) echo '{"id":1,"result":{"outcome":"reset"}}' ;;
              esac
            done
            """)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
            let permit = SendPermit()
            permit.expect(windowEnd: end)
            let client = CodexAppServerClient(binary: tool, codexHome: home.path(".codex"), personalHome: home.url, timeout: 3, clock: { time })
            do {
                _ = try await client.consume(idempotencyKey: "test", creditID: "synthetic", permit: permit)
                Issue.record("unsafe sending-session answer was accepted: \(index)")
            } catch AppServerError.spendRefused(_, let reason) {
                #expect(!reason.isEmpty)
            }
        }
    }

    @Test func sparseCreditCountsKeepKnownUnexpiredDates() async throws {
        let clock = TestClock(Banked.start)
        var live = Banked.live(used: 0.6, resetIn: 48, available: 2, now: clock.now)
        live.credits = [1.0, 2.0].map { ResetCredit(id: String($0), status: "available", expiresAt: clock.now.addingTimeInterval($0 * 3600)) }
        let client = FakeResetClient(live: live, clock: clock), source = CodexAppServerSource(client: client)
        _ = await source.read(now: clock.now)
        try #require(await source.manualResets?.active(at: clock.now)?.expiries.count == 2)
        live.credits = []
        clock.advance(1800)
        await client.set(live)
        _ = await source.read(now: clock.now)
        let after = await source.manualResets
        #expect(after?.active(at: clock.now)?.urgent(at: clock.now) == true)
        clock.advance(6000)
        #expect(after?.active(at: clock.now) == nil)
    }

    @Test func manualRefreshJoiningASlowPeerStillFetchesSkippedSources() async throws {
        let home = try TempHome(), time = ClaudeUsageTests().now, calls = PauseTests.Counter(), gate = CoordinatorRegressionTests.Gate()
        let clock = TestClock(time)
        let source = ClaudeUsageSource(binary: home.url, home: home.url) { _, _, _, _, _ in calls.add(); return ClaudeUsageTests.reply() }
        _ = await source.read(now: time)
        clock.advance(120)
        let config = T.config([T.sub("x", provider: .claude), T.sub("slow")]), shown = PauseTests.Counter()
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: home.url, clock: { clock.now }), makeProvider: { sub, _, env in
            if sub.id == "slow" { return CoordinatorRegressionTests.GatedProvider(subscriptionID: sub.id, gate: gate, snapshot: T.snapshot(used: 0.2, elapsed: 0.5, at: time)) }
            return SourcedProvider(subscriptionID: "x", sources: [source], resetFallback: nil, clock: env.clock)
        }) { output in if output.states.contains(where: { $0.id == "x" && $0.used != nil }) { shown.add() } }
        let automatic = Task { await coordinator.refreshNow() }
        for _ in 0..<200 where shown.value == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        let manual = Task { await coordinator.refreshNow(manual: true) }
        for _ in 0..<100 where await coordinator.joinedPolls == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        await gate.open()
        await automatic.value
        await manual.value
        try #require(await coordinator.joinedPolls > 0 && shown.value > 0)
        #expect(calls.value == 2)
    }

    @Test func reloadKeepsTheControllersNewerUsageAndCreditCount() async throws {
        let home = try TempHome(), time = Banked.start, clock = TestClock(Banked.start)
        var sub = T.sub("x", provider: .codex)
        sub.sources = ["app-server"]
        sub.bankedResets = Banked.settings(.auto)
        let live = Banked.live(used: 0.98, resetIn: 48, available: 1, now: time)
        let client = FakeResetClient(live: live, clock: clock)
        var config = T.config([sub])
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: home.url, clock: { clock.now }), makeProvider: { sub, _, env in
            let cli = CodexAppServerSource(client: client, account: env.home, pauses: env.pauses)
            return SourcedProvider(subscriptionID: sub.id, sources: [cli], resetFallback: nil, clock: env.clock)
        }) { _ in }
        await coordinator.refreshNow()
        clock.advance(120)
        let cleared = Banked.live(used: 0, resetIn: 168, available: 0, now: clock.now)
        await client.set(cleared)
        await coordinator.injectAccount(cleared, afterReset: true, expecting: sub)
        try #require(await coordinator.states(now: clock.now).first?.used == 0)
        config.maxAgeMinutes += 1
        await coordinator.apply(config: config)
        await coordinator.refreshNow()
        let state = try #require(await coordinator.states(now: clock.now).first)
        #expect(state.used == 0)
        #expect(state.manualResets(at: clock.now)?.count == nil)
    }
}
