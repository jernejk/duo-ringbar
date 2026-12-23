import Foundation
import Synchronization
import Testing
@testable import RingBarCore

struct AgySourceTests {
    let now = ISOTime.parse("2026-11-23T14:33:28Z")!
    let label = "Antigravity /usage"

    // Structured fields from agy 1.5.15's /usage reply, with unrelated text fields omitted.
    let captured = """
        {"status":"SUCCESS","num_turns":0,"usage":{"total_tokens":0},
         "command":{"name":"usage","data":{"groups":[
          {"name":"Gemini Models","buckets":[
           {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.837693989276886,"reset_time":"2026-11-28T14:27:01Z"},
           {"id":"gemini-5h","window":"5h","remaining_fraction":0.9309260845184326,"reset_time":"2026-11-23T19:22:21Z"}]},
          {"name":"Claude and GPT models","buckets":[
           {"id":"3p-weekly","window":"weekly","remaining_fraction":1,"reset_time":"2026-11-30T14:33:28Z"},
           {"id":"3p-5h","window":"5h","remaining_fraction":1,"reset_time":"2026-11-23T19:33:28Z"}]},
          {"name":"Gemini 4 Argon","buckets":[
           {"id":"gemini-argon-wtu-weekly","window":"weekly","remaining_fraction":1,"reset_time":"2026-11-30T14:33:28Z"}]}
         ]}}}
        """

    func reading(_ reply: String, at time: Date? = nil) throws -> SourceReading {
        try AgyUsage.reading(from: Data(reply.utf8), now: time ?? now, label: label)
    }

    @Test func capturedReplyUsesTheBindingWeeklyBucketRegardlessOfGroupOrder() throws {
        let r = try reading(captured)
        #expect(r.plan == "Gemini Models" && r.observedAt == now && r.source == label)
        #expect(abs(r.usedFraction - 0.162306010723114) < 1e-9)
        #expect(r.window?.duration == T.week && r.window?.end == ISOTime.parse("2026-11-28T14:27:01Z"))
        #expect(ReadingValidator.problem(r, now: now) == nil)
        #expect(r.details == [
            ReadingDetail("Gemini Models: 84% left this week · 5h 93% left"),
            ReadingDetail("Claude and GPT models: 100% left this week"),
            ReadingDetail("Gemini 4 Argon: 100% left this week"),
        ])

        var reply = try #require(try JSONSerialization.jsonObject(with: Data(captured.utf8)) as? [String: Any])
        var command = try #require(reply["command"] as? [String: Any])
        var data = try #require(command["data"] as? [String: Any])
        let groups = try #require(data["groups"] as? [[String: Any]])
        data["groups"] = Array(groups.reversed())
        command["data"] = data
        reply["command"] = command
        let shuffled = try AgyUsage.reading(from: JSONSerialization.data(withJSONObject: reply), now: now, label: label)
        #expect(shuffled.plan == r.plan && shuffled.window == r.window && shuffled.usedFraction == r.usedFraction)
    }

    @Test func bankedResetsAreCountedWhenListed() throws {
        func with(_ banked: String) throws -> SourceReading { try reading(captured.replacingOccurrences(of: #""data":{"#, with: #""data":{"banked_resets":\#(banked),"#)) }
        #expect(try reading(captured).manualResets == nil)
        let two = try with(#"[{"reset_id":"a","display_label":"Weekly reset","expire_time":"2026-12-05T00:00:00Z","claimable":true,"remaining_count":2,"bucket_ids":["gemini-weekly"]},{"reset_id":"b","ineligible_reason":"USAGE_BELOW_THRESHOLD"},{"reset_id":"c","expire_time":"2026-11-20T00:00:00Z"}]"#)
        let soon = try #require(ISOTime.parse("2026-12-05T00:00:00Z"))
        let held = try #require(two.manualResets?.active(at: now))
        #expect(held.count == 3 && held.expiries == [soon, soon] && held.checkedAt == now)
        // A shape nobody has seen yet must not cost the usage reading.
        for odd in [#"{"count":2}"#, #"[{"remaining_count":"two"}]"#, #"[{"remaining_count":-1}]"#, "[{}]", #"[{"kind":"weekly"}]"#,
                    #"[{"remaining_count":null}]"#, #"[{"reset_id":"a","remaining_count":null}]"#, #"[{"expire_time":"2026-12-05T00:00:00Z"}]"#, #"[{"reset_id":""}]"#] {
            let r = try with(odd)
            #expect(r.manualResets == nil && !r.omitsManualResets && r.plan == "Gemini Models", "\(odd)")
        }
        #expect(try with("null").omitsManualResets && reading(captured).omitsManualResets)
        #expect(try with("[]").manualResets == ManualResetBalance(count: 0, checkedAt: now))
    }

    @Test func aSpentBankedResetLeavesNone() async throws {
        let home = try TempHome()
        let listed = Mutex(true), captured = captured
        let source = AgySource(binary: home.path("agy"), home: home.url) { _, args, _, _, _ in
            if args == ["--version"] { return Data("1.6.3".utf8) }
            let list = listed.withLock { $0 } ? #""data":{"banked_resets":[{"reset_id":"a"}],"# : #""data":{"#
            return Data(captured.replacingOccurrences(of: #""data":{"#, with: list).utf8)
        }
        let clock = TestClock(now)
        let provider = SourcedProvider(subscriptionID: "x", sources: [source], resetFallback: nil, clock: { clock.now })
        #expect(await provider.fetch().manualResets?.active(at: now)?.count == 1)
        listed.withLock { $0 = false }
        clock.advance(1_000)
        let after = await provider.fetch()
        #expect(after.manualResets == ManualResetBalance(count: 0, checkedAt: clock.now) && after.hasReading)
    }

    @Test func aReloadBetweenTheCountAndTheSpendStillLeavesNone() async throws {
        let home = try TempHome()
        let listed = Mutex(true), captured = captured
        let pauses = PauseLedger()
        func provider(_ clock: TestClock) -> SourcedProvider {
            let source = AgySource(binary: home.path("agy"), home: home.url, pauses: pauses) { _, args, _, _, _ in
                if args == ["--version"] { return Data("1.6.3".utf8) }
                let list = listed.withLock { $0 } ? #""data":{"banked_resets":[{"reset_id":"a"}],"# : #""data":{"#
                return Data(captured.replacingOccurrences(of: #""data":{"#, with: list).utf8)
            }
            return SourcedProvider(subscriptionID: "x", sources: [source], resetFallback: nil, clock: { clock.now })
        }
        let clock = TestClock(now)
        #expect(await provider(clock).fetch().manualResets?.active(at: now)?.count == 1)
        listed.withLock { $0 = false }
        clock.advance(1_000)
        #expect(await provider(clock).fetch().manualResets == ManualResetBalance(count: 0, checkedAt: clock.now))
    }

    @Test func nothingIsReadBeforeTheHistorySaysWhoHadResets() async throws {
        let home = try TempHome(), asked = Mutex(false), captured = captured, clock = TestClock(now)
        let sub = T.sub("agy", provider: .antigravity)
        let (gate, open) = AsyncStream<Void>.makeStream()
        let history = Task { () -> Set<String> in
            for await _ in gate { break }
            return ["agy"]
        }
        let binary = home.path("agy"), root = home.url
        let coordinator = RefreshCoordinator(config: T.config([sub]), env: RingBarEnvironment(home: root, clock: { clock.now }), makeProvider: { sub, _, _ in
            SourcedProvider(subscriptionID: sub.id, sources: [AgySource(binary: binary, home: root) { _, args, _, _, _ in
                asked.withLock { $0 = true }
                return Data((args == ["--version"] ? "1.6.3" : captured).utf8)
            }], resetFallback: nil, clock: { clock.now })
        }, resetsCounted: history) { _ in }
        // The menu is opened right after the launch.
        let opened = Task { await coordinator.menuWillOpen() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!asked.withLock { $0 })
        open.yield()
        await opened.value
        #expect(asked.withLock { $0 })
        #expect(await coordinator.states(now: now).first?.snapshot?.manualResets == ManualResetBalance(count: 0, checkedAt: now))
    }

    /// Antigravity shows one line per group of models and none for the account, which is where the count is.
    @Test func aSpentResetIsToldOnceForAnAccountWithModelGroups() throws {
        let sub = T.sub("agy", provider: .antigravity), config = T.config([sub]), end = now.addingTimeInterval(4 * 86_400)
        var settings = InsightsSettings(), marks: [String: Double] = [:]
        settings.manualResetExpiry = true
        func quotas(_ minutes: Double, used: Double, count: Int) -> (quotas: [QuotaInsight], now: Date) {
            let at = now.addingTimeInterval(minutes * 60), window = UsageWindow.fixed(end: end, length: T.week)
            var snapshot = UsageSnapshot(usedFraction: used, window: window, source: "Antigravity /usage", observedAt: at, fetchedAt: at)
            snapshot.quotas = ["gemini", "claude"].map { QuotaReading(key: $0 + "-week", title: $0 + " · weekly", used: used, window: window) }
            snapshot.manualResets = ManualResetBalance(count: count, expiries: [now.addingTimeInterval(20 * 3_600)], checkedAt: at)
            return (QuotaInsight.expand([StateBuilder.build(sub, snapshot: snapshot, config: config, now: at)], config: config, now: at), at)
        }
        var detector = CelebrationDetector()
        let before = quotas(0, used: 0.9, count: 1), after = quotas(15, used: 0, count: 0)
        #expect(before.quotas.count == 2 && before.quotas.allSatisfy { $0.id != $0.account })
        let alerts = QuotaAlerts.evaluate(before.quotas, settings: settings, marks: &marks)
        #expect(alerts.count { $0.hasPrefix("\(sub.label) · Manual reset expires in 20h") } == 1, "\(alerts)")
        #expect(QuotaAlerts.evaluate(before.quotas, settings: settings, marks: &marks).isEmpty)
        #expect(detector.events(for: before.quotas, now: before.now).isEmpty)
        let told = detector.events(for: after.quotas, now: after.now)
        #expect(told.map(\.kind) == [.bankedReset] && told.first?.creditsLeft == 0 && !detector.isWaiting, "\(told)")
        #expect(detector.events(for: quotas(30, used: 0.01, count: 0).quotas, now: now.addingTimeInterval(1_800)).isEmpty)
    }

    @Test func aWarningShowsTheExhaustedWindowInAnyGroup() throws {
        let input = captured
            .replacingOccurrences(of: #""remaining_fraction":1,"reset_time":"2026-11-23T19:33:28Z""#,
                                  with: #""remaining_fraction":0,"reset_time":"2026-11-23T19:33:28Z""#)
            .replacingOccurrences(of: "0.837693989276886", with: "0")
        let r = try reading(input)
        let formatter = DisplayFormatter()
        let week = try #require(ISOTime.parse("2026-11-28T14:27:01Z"))
        let fiveHour = try #require(ISOTime.parse("2026-11-23T19:33:28Z"))
        #expect(r.details[0].warning && r.details[0].text.contains("week used up · resets \(formatter.dayTime(week))"))
        #expect(r.details[1].warning && r.details[1].text.contains("5h used up · resets \(formatter.dayTime(fiveHour))"))
        #expect(!r.details[2].warning)
    }

    @Test func unknownWindowsAreIgnoredAndAWeeklyWindowIsRequired() throws {
        let extra = captured.replacingOccurrences(of: #"{"id":"gemini-weekly""#,
                                                  with: #"{"window":"daily","remaining_fraction":"future"},{"id":"gemini-weekly""#)
        let original = try reading(captured)
        #expect(try reading(extra) == original)
        #expect(throws: AgyUsage.Failure.missingWeekly) {
            try reading(captured.replacingOccurrences(of: #""window":"weekly""#, with: #""window":"daily""#))
        }
    }

    @Test(arguments: ["-0.01", "1.01"])
    func outOfRangeFractionsAreRejected(_ fraction: String) {
        #expect(throws: AgyUsage.Failure.invalidFraction) {
            try reading(captured.replacingOccurrences(of: "0.9309260845184326", with: fraction))
        }
    }

    @Test func aWeekWhoseResetHasPassedIsNotTheHeadline() throws {
        // The Gemini week has ended; the other groups are unused, so the week starts on first use (it used to be taken
        // as the headline and then rejected, which turned Antigravity grey).
        let r = try reading(captured.replacingOccurrences(of: "2026-11-28T14:27:01Z", with: "2026-11-23T14:00:00Z"))
        #expect(r.window == nil && r.usedFraction == 0 && r.note == "week starts on first use")
        #expect(ReadingValidator.problem(r, now: now) == nil)
    }

    @Test func allPendingOmitsTheWindowAndSurvivesAConfiguredFallback() async throws {
        // Every group unused: the 5-hour bucket too (use there would mean the week had started).
        let input = captured.replacingOccurrences(of: "0.837693989276886", with: "1")
            .replacingOccurrences(of: "0.9309260845184326", with: "1")
            .replacingOccurrences(of: "2026-11-28T14:27:01Z", with: "2026-11-30T14:03:28Z")
        let home = try TempHome()
        let source = AgySource(binary: home.path("agy"), home: home.url) { _, args, _, _, _ in
            Data((args == ["--version"] ? "1.5.15" : input).utf8)
        }
        let provider = SourcedProvider(subscriptionID: "agy", sources: [source],
                                      resetFallback: RecurringReset.parse("SUN 10:00 UTC"), clock: { now })
        let pending = await provider.fetch()
        #expect(pending.usedFraction == 0 && pending.window == nil && pending.windowPending)
        #expect(pending.note == "week starts on first use" && pending.plan == nil && pending.details.count == 3)

        let active = UsageSnapshot(reading: try reading(captured, at: now.addingTimeInterval(60)), fetchedAt: now)
        var stabilizer = Stabilizer()
        #expect(stabilizer.evaluate(active, trusted: pending) == .accept)

        let beyond = try reading(input.replacingOccurrences(of: "2026-11-30T14:03:28Z", with: "2026-11-30T14:03:27Z"))
        #expect(beyond.window != nil && beyond.plan == "Gemini Models")
    }

    @Test func stabilizerAcceptsAGroupSwitchWithADropInTheSameWindow() throws {
        let first = try reading(captured.replacingOccurrences(of: "0.837693989276886", with: "0.5"))
        let reply = captured.replacingOccurrences(of: #""remaining_fraction":1,"reset_time":"2026-11-30T14:33:28Z""#,
                                                   with: #""remaining_fraction":0.7,"reset_time":"2026-11-28T14:27:01Z""#)
        let time = now.addingTimeInterval(60)
        let next = try reading(reply, at: time)
        #expect(first.plan == "Gemini Models" && next.plan == "Claude and GPT models")
        #expect(first.window == next.window && first.usedFraction - next.usedFraction > 0.1)
        var stabilizer = Stabilizer()
        #expect(stabilizer.evaluate(UsageSnapshot(reading: next, fetchedAt: time),
                                    trusted: UsageSnapshot(reading: first, fetchedAt: now)) == .accept)
    }

    @Test func aGroupSwitchDoesNotCelebrateButAResetOfTheSameGroupDoes() throws {
        let sub = T.sub("agy", provider: .antigravity)
        let config = T.config([sub])
        func state(_ reply: String, at time: Date) throws -> SubscriptionState {
            let snapshot = UsageSnapshot(reading: try reading(reply, at: time), fetchedAt: time)
            return StateBuilder.build(sub, snapshot: snapshot, config: config, now: time)
        }
        // The headline on its own, which is what an account without separate groups shows.
        func see(_ state: SubscriptionState, at time: Date) -> [CelebrationKind] {
            detector.events(for: [QuotaInsight(state, config: config, now: time)], now: time).map(\.kind)
        }

        var detector = CelebrationDetector()
        let old = try state(captured, at: now)
        let time = try #require(ISOTime.parse("2026-11-28T13:00:00Z"))
        let switchedReply = captured
            .replacingOccurrences(of: "0.837693989276886", with: "0.99")
            .replacingOccurrences(of: #""remaining_fraction":1,"reset_time":"2026-11-30T14:33:28Z""#,
                                  with: #""remaining_fraction":0.95,"reset_time":"2026-12-05T12:59:00Z""#)
        let switched = try state(switchedReply, at: time)
        #expect(old.snapshot?.plan == "Gemini Models" && switched.snapshot?.plan == "Claude and GPT models")
        let oldEnd = try #require(old.snapshot?.window?.end)
        let switchedEnd = try #require(switched.snapshot?.window?.end)
        #expect(switchedEnd.timeIntervalSince(oldEnd) > T.week / 2)
        #expect(see(old, at: now).isEmpty)
        #expect(see(switched, at: time).isEmpty)

        // The new headline group was already over pace when it took over (5 % used in its window's first minute), so
        // staying over is not a crossing. It celebrates after it has been calm and goes over again.
        #expect(switched.pace?.status == .farOver)
        let overTime = time.addingTimeInterval(60)
        let overReply = switchedReply.replacingOccurrences(of: "0.95", with: "0.9")
        let over = try state(overReply, at: overTime)
        #expect(see(over, at: overTime).isEmpty)
        let calmTime = time.addingTimeInterval(3 * 86_400)
        let calm = try state(switchedReply.replacingOccurrences(of: "0.95", with: "0.75"), at: calmTime)
        #expect(calm.pace?.status == .under || calm.pace?.status == .onPace || calm.pace?.status == .burn)
        #expect(see(calm, at: calmTime).isEmpty)
        let overAgainTime = calmTime.addingTimeInterval(3_600)
        let overAgain = try state(switchedReply.replacingOccurrences(of: "0.95", with: "0.2"), at: overAgainTime)
        #expect(see(overAgain, at: overAgainTime) == [.overPace])

        let reset = try state(switchedReply.replacingOccurrences(of: "2026-12-05T12:59:00Z", with: "2026-12-12T12:59:00Z")
            .replacingOccurrences(of: "Claude and GPT models", with: "CLAUDE AND GPT MODELS"), at: switchedEnd)
        #expect(see(reset, at: switchedEnd) == [.weeklyReset])
    }

    @Test(arguments: [
        (#""SUCCESS""#, #""ERROR""#),
        (#""name":"usage""#, #""name":"chat""#),
        (#""num_turns":0"#, #""num_turns":1"#),
        (#""total_tokens":0"#, #""total_tokens":42"#),
        (#""total_tokens":0"#, #""tokens":0"#),
    ])
    func theReplyMustProveZeroTokenUsage(_ old: String, _ new: String) {
        #expect(throws: AgyUsage.Failure.unsafeReply) {
            try reading(captured.replacingOccurrences(of: old, with: new))
        }
    }

    @Test(arguments: ["1.4.99", "2.5.0", "unknown"])
    func anUnsupportedVersionNeverRunsUsageAndIsCheckedAgain(_ version: String) async throws {
        let home = try TempHome()
        try home.write(".gemini/fixture", "")
        let current = Mutex(version)
        let calls = Mutex<[[String]]>([])
        let source = AgySource(binary: home.path("agy"), home: home.url) { _, args, _, _, _ in
            calls.withLock { $0.append(args) }
            return Data((args == ["--version"] ? current.withLock { $0 } : captured).utf8)
        }
        let first = await source.read(now: now)
        #expect(first == .unavailable("unsupported agy version (needs major 1, minor 5 or later)"))
        #expect(await source.read(now: now.addingTimeInterval(1_000)) == first)
        #expect(calls.withLock { $0 } == [["--version"]])
        // agy updates itself, so a later check can find a version that works.
        current.withLock { $0 = "1.6.2" }
        guard case .reading = await source.read(now: now.addingTimeInterval(1_800)) else { Issue.record("expected recovery"); return }
        #expect(calls.withLock { $0.last } == ["usage", "--output-format", "json"])
    }

    @Test func theUsageCommandIsOnlyUsedWhereItIsKnownToExist() {
        func arguments(_ version: String) -> String? { AgySource.usageArguments(version: Data(version.utf8))?.first }
        #expect(arguments("1.5.15") == "-p" && arguments("1.6.1") == "-p")
        #expect(arguments("1.6.2\n") == "usage" && arguments("agy version 1.7.0") == "usage")
        #expect(arguments("2.0.0") == nil && arguments("1.4.9") == nil)
    }

    @Test func anOrdinaryFailureKeepsTheLastReadingAndBacksOff() async throws {
        let home = try TempHome()
        try home.write(".gemini/fixture", "")
        let calls = Mutex<[[String]]>([])
        let source = AgySource(binary: home.path("agy"), home: home.url) { _, args, _, _, _ in
            let count = calls.withLock { $0.append(args); return $0.count }
            if args == ["--version"] { return Data("1.5.15\n".utf8) }
            if count == 2 { return Data(captured.utf8) }
            throw CLIRunner.Failure.exit(2)  // offline, signed out, or an API-key login: no turn ran
        }
        guard case .reading = await source.read(now: now) else { Issue.record("first read failed"); return }
        let failed = await source.read(now: now.addingTimeInterval(900))
        guard case .reading(let kept) = failed else { Issue.record("expected the last good reading"); return }
        #expect(kept.note?.hasPrefix("last call failed") == true)
        #expect(calls.withLock { $0.count } == 4)
        // One failure doubles the wait: 900 s after it is too soon, 1800 s is not.
        _ = await source.read(now: now.addingTimeInterval(1_800))
        #expect(calls.withLock { $0.count } == 4)
        _ = await source.read(now: now.addingTimeInterval(2_700))
        #expect(calls.withLock { $0.count } == 6)
    }

    @Test func aSelfUpdateToAnUnsupportedVersionKeepsTheLastReadingWithoutAskingForUsage() async throws {
        let home = try TempHome()
        try home.write(".gemini/fixture", "")
        let versions = Mutex(["1.5.15", "2.0.0"])
        let calls = Mutex<[[String]]>([])
        let source = AgySource(binary: home.path("agy"), home: home.url) { _, args, _, _, _ in
            calls.withLock { $0.append(args) }
            if args == ["--version"] { return Data(versions.withLock { $0.removeFirst() }.utf8) }
            return Data(captured.utf8)
        }
        guard case .reading = await source.read(now: now) else { Issue.record("first read failed"); return }
        guard case .reading(let kept) = await source.read(now: now.addingTimeInterval(900)) else { Issue.record("expected the last reading"); return }
        #expect(kept.observedAt == now && kept.note?.contains("unsupported agy version") == true)
        #expect(calls.withLock { $0.filter { $0 != ["--version"] }.count } == 1)  // /usage never ran on 2.0.0
    }

    /// Antigravity went quiet on 18 Dec after one bad reply and stayed quiet until the app was restarted.
    @Test(arguments: ["work", "timeout", "odd reply"])
    func aBadReplyNeverStopsTheSourceForGood(_ failure: String) async throws {
        let home = try TempHome()
        try home.write(".gemini/fixture", "")
        let calls = Mutex<[[String]]>([])
        let homeURL = home.url
        let geminiPath = home.path(".gemini").path
        let source = AgySource(binary: home.path("agy"), home: homeURL) { _, args, childHome, directory, timeout in
            #expect(childHome == homeURL && directory == geminiPath && timeout == 30)
            calls.withLock { $0.append(args) }
            if args == ["--version"] { return Data("1.5.15\n".utf8) }
            let usageCalls = calls.withLock { $0.filter { $0 != ["--version"] }.count }
            if usageCalls != 2 { return Data(captured.utf8) }
            switch failure {
            case "timeout": throw AppServerError.timedOut
            case "work": return Data(captured.replacingOccurrences(of: #""num_turns":0"#, with: #""num_turns":1"#).utf8)
            default: return Data(captured.replacingOccurrences(of: #""SUCCESS""#, with: #""ERROR""#).utf8)
            }
        }
        let sub = T.sub("agy", provider: .antigravity)
        let config = T.config([sub])
        let sharedClock = Mutex(now)
        let env = RingBarEnvironment(home: home.url, clock: { sharedClock.withLock { $0 } })
        let coordinator = RefreshCoordinator(config: config, env: env, makeProvider: { sub, _, env in
            SourcedProvider(subscriptionID: sub.id, sources: [source], resetFallback: nil, clock: env.clock)
        }) { _ in }
        func state(after seconds: TimeInterval, manual: Bool = false) async -> SubscriptionState? {
            let time = now.addingTimeInterval(seconds)
            sharedClock.withLock { $0 = time }
            await coordinator.refreshNow(manual: manual)
            return await coordinator.states(now: time).first
        }
        func usageCalls() -> Int { calls.withLock { $0.filter { $0 != ["--version"] }.count } }

        let first = await state(after: 0)
        #expect(first?.freshness == .fresh && first?.snapshot?.details.count == 3)
        #expect(first?.snapshot?.sourceHealth == [SourceHealth(id: "agy", label: label, readAt: now, inUse: true)])

        let failed = await state(after: 900)
        #expect(usageCalls() == 2)
        if failure == "work" {
            // Asking spent quota, so the reading is withdrawn and nothing asks again for a day, even on a manual refresh.
            #expect(failed?.freshness == .unknown && failed?.unknownReason?.contains("paused until") == true)
            _ = await state(after: 900 + 86_000, manual: true)
            #expect(usageCalls() == 2)
            // The window's own reset is days away, so the next read after the pause is live again.
            #expect(await state(after: 900 + 86_400)?.freshness == .fresh)
        } else {
            #expect(failed?.freshness == .fresh && failed?.lastError?.hasPrefix("last call failed:") == true)
            #expect(failed?.snapshot?.sourceHealth.first?.problem?.kind == .unavailable)
            // One failure doubles the wait, unless the user asks.
            _ = await state(after: 1_800)
            #expect(usageCalls() == 2)
            let retried = await state(after: 1_900, manual: true)
            #expect(usageCalls() == 3 && retried?.freshness == .fresh && retried?.lastError == nil)
        }
    }

    @Test func signedOutIsNamedAsSuch() async throws {
        let home = try TempHome()
        try home.write(".gemini/fixture", "")
        let source = AgySource(binary: home.path("agy"), home: home.url, runner: { _, args, _, _, _ in
            if args == ["--version"] { return Data("1.6.2\n".utf8) }
            #expect(args.first == "usage")
            throw CLIRunner.Exit(status: 1, output: Data("Print mode: not logged in and no controlling terminal; cannot complete interactive login".utf8))
        })
        #expect(await source.read(now: now) == .signedOut("Antigravity CLI is signed out"))
    }

    /// Found after three days live (27 Nov): agy 1.5.18 reports an unused group's reset as 1970-01-01, which was taken as
    /// the headline week and then rejected as already reset, so Antigravity showed grey.
    @Test func agy1518UnusedGroupsWithAnEpochResetAreNotStarted() throws {
        let at = try #require(ISOTime.parse("2026-11-27T08:04:56Z"))
        let reply = #"""
            {"status":"SUCCESS","num_turns":0,"usage":{"input_tokens":0,"output_tokens":0,"total_tokens":0},
             "command":{"name":"usage","data":{"groups":[
              {"name":"Gemini Models","buckets":[
                {"id":"gemini-weekly","window":"weekly","remaining_fraction":1,"reset_time":"2026-12-04T08:04:55Z"},
                {"id":"gemini-5h","window":"5h","remaining_fraction":1,"reset_time":"2026-11-27T13:04:55Z"}]},
              {"name":"Claude and GPT models","buckets":[
                {"id":"3p-weekly","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},
                {"id":"3p-5h","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}
            """#
        let r = try reading(reply, at: at)
        #expect(r.usedFraction == 0 && r.window == nil && r.note == "week starts on first use")
        #expect(ReadingValidator.problem(r, now: at) == nil)
        #expect(!r.details.contains { $0.text.contains("1970") || $0.text.contains("Jan") })
        // A used group with a live week is still the headline next to an epoch-reset group.
        let used = reply.replacingOccurrences(of: #""remaining_fraction":1,"reset_time":"2026-12-04T08:04:55Z""#,
                                              with: #""remaining_fraction":0.8,"reset_time":"2026-12-02T08:00:00Z""#)
        let headline = try reading(used, at: at)
        #expect(headline.plan == "Gemini Models" && abs(headline.usedFraction - 0.2) < 1e-9 && headline.window != nil)
        // A started bucket whose reset has passed (stale data) is never the headline.
        let stale = reply.replacingOccurrences(
            of: #"{"id":"3p-weekly","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}"#,
            with: #"{"id":"3p-weekly","window":"weekly","remaining_fraction":0.4,"reset_time":"2026-11-26T00:00:00Z"}"#)
        #expect(stale != reply)
        #expect(try reading(stale, at: at).window == nil)
    }

    @Test func aConfiguredAgyBinaryMustBeAbsoluteAndOutsideClientFolders() throws {
        let home = try TempHome()
        var sub = T.sub("agy", provider: .antigravity)
        sub.sources = ["agy"]
        for invalid in ["agy", "~/.codex-client/bin/agy"] {
            sub.antigravity = AntigravitySettings(binary: invalid)
            #expect(ConfigValidator.validate(T.config([sub]), home: home.url).contains { $0.isError })
            #expect(AgySource.defaultBinary(home: home.url, configured: invalid) == nil)
        }
        let binary = try home.write("bin/agy", "")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        sub.antigravity = AntigravitySettings(binary: "~/bin/agy")
        #expect(ConfigValidator.validate(T.config([sub]), home: home.url).isEmpty)
        let resolved = binary.resolvingSymlinksInPath().path
        #expect(AgySource.defaultBinary(home: home.url, configured: sub.antigravity?.binary)?.path == resolved)
    }
}
