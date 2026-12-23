import Foundation
import Testing
@testable import RingBarCore

struct BoundaryTests {
    let claudeLane = #"{"claude":{"seven_day":{"pct":8.0,"resets_at":1794095999.9},"observed_at":1793536988.7}}"#

    @Test func parentDirectorySymlinkIntoAClientAccountIsRefused() async throws {
        let home = try TempHome()
        try home.write(".claude-client/usage-guard/state.json", claudeLane)
        try FileManager.default.removeItem(at: home.path(".claude/usage-guard"))
        try home.symlink(".claude/usage-guard", to: home.path(".claude-client/usage-guard").path)
        if case .reading = await UsageGuardSource(lane: .claude, home: home.url).read(now: Date()) {
            Issue.record("a usage-guard folder that resolves into ~/.claude-client must not be read")
        }
    }

    @Test func lowLevelReadsRefuseRedirectedAncestorsAtOpenTime() throws {
        let home = try TempHome()
        let other = try TempHome()
        try other.write(".claude/ringbar-statusline.json", "{}")
        try home.symlink("redirect", to: other.path(".claude").path)
        let file = home.path("redirect/ringbar-statusline.json").path
        #expect(FileRead.whole(file, maxBytes: 64, under: home.url) == nil)
        #expect(FileRead.bytes(file, under: home.url, offset: 0, length: 2) == nil)
        #expect(FileRead.directoryNames(home.path("redirect").path, under: home.url).isEmpty)
    }

    @Test func redirectedRootsRefuseRealisticRolloutsAndT3Logs() async throws {
        let home = try TempHome()
        let other = try TempHome()
        let logs = T3LogSourceTests()
        try other.writeT3Settings(logs.personalSettings)
        try other.write(".t3/userdata/logs/provider/events.1.log",
                        logs.event(at: "2026-11-01T12:00:00.000Z", instance: "claudeAgent", utilization: 0.73))
        let rollouts = ReaderRegressionTests()
        try other.write(".codex/sessions/2026/11/01/rollout-a.jsonl",
                        rollouts.line("2026-11-01T12:00:00.000Z", used: 73))
        let codex = RolloutSource(codexHome: home.path(".codex"), maxAge: T.week)
        let t3 = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: T.week)
        for root in [".t3", ".codex"] {
            try FileManager.default.removeItem(at: home.path(root))
            try home.symlink(root, to: other.path(root).path)
        }
        guard case .unavailable = await codex.read(now: rollouts.now),
              case .revoked = await t3.read(now: rollouts.now) else {
            Issue.record("redirected roots must not supply usage")
            return
        }
    }

    @Test func credentialAliasInsideTheRootIsRefused() async throws {
        let home = try TempHome()
        try home.write(".claude/.credentials.json", #"{"claude":{"seven_day":{"pct":1},"observed_at":1}}"#)
        try home.symlink(".claude/usage-guard/state.json", to: home.path(".claude/.credentials.json").path)
        if case .reading = await UsageGuardSource(lane: .claude, home: home.url).read(now: Date()) {
            Issue.record("state.json must be the real file, not an alias")
        }
    }

    @Test func symlinkedT3LogFolderIsRefused() async throws {
        let home = try TempHome()
        try home.writeT3Settings(#"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","config":{"homePath":""}}}}"#)
        try home.write("elsewhere/events.a.log", "")
        try FileManager.default.removeItem(at: home.path(".t3/userdata/logs/provider"))
        try home.symlink(".t3/userdata/logs/provider", to: home.path("elsewhere").path)
        if case .reading = await T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 86_400).read(now: Date()) {
            Issue.record("a symlinked log folder must not be read")
        }
    }

    @Test func symlinkedSessionsFolderIsRefused() async throws {
        let home = try TempHome()
        try home.write(".codex-client/sessions/2026/11/01/rollout-a.jsonl", "")
        try FileManager.default.removeItem(at: home.path(".codex/sessions"))
        try home.symlink(".codex/sessions", to: home.path(".codex-client/sessions").path)
        let outcome = await RolloutSource(codexHome: home.path(".codex"), maxAge: 86_400).read(now: Date())
        guard case .unavailable(let why) = outcome else {
            Issue.record("expected unavailable")
            return
        }
        #expect(why.contains("refusing"))
    }

    @Test(arguments: [
        #"{"providerInstances":[]}"#,
        #"{"providerInstances":null}"#,
        #"{"providerInstances":{"claudeAgent":null}}"#,
        #"{"providerInstances":{"other":{}}}"#,
        #"{"providerInstances":{"other":{"driver":""}}}"#,
        #"{"providerInstances":{"other":42}}"#,
        #"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","config":{"homePath":42}}}}"#,
        #"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","config":{"homePath":"","env":{"CLAUDE_CONFIG_DIR":7}}}}}"#,
        #"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","config":"oops"}}}"#,
    ])
    func malformedBindingsAreRevoked(settings: String) async throws {
        let home = try TempHome()
        try home.writeT3Settings(settings)
        let outcome = await T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 86_400).read(now: Date())
        guard case .revoked = outcome else {
            Issue.record("malformed binding must revoke the source, got \(outcome)")
            return
        }
    }

    @Test func theUnlistedBuiltInClaudeInstanceIsBoundToDefaults() {
        let home = URL(fileURLWithPath: "/Users/someone")
        let unlisted = #"{"providerInstances":{"grok":{"driver":"grok","enabled":true}}}"#
        #expect(T3Binding.check(settingsData: Data(unlisted.utf8), instance: "claudeAgent", home: home) == nil)
        #expect(T3Binding.check(settingsData: Data("{}".utf8), instance: "claudeAgent", home: home) == nil)
        // Any other instance name still has to be listed, and a listed claudeAgent is still checked.
        #expect(T3Binding.check(settingsData: Data(unlisted.utf8), instance: "claudeWork", home: home) != nil)
        let customClaude = #"{"providerInstances":{"other":{"driver":"claudeAgent"}}}"#
        #expect(T3Binding.check(settingsData: Data(customClaude.utf8), instance: "claudeAgent", home: home) != nil)
        let moved = #"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","config":{"homePath":"/Users/someone/.claude-client"}}}}"#
        #expect(T3Binding.check(settingsData: Data(moved.utf8), instance: "claudeAgent", home: home) != nil)
    }

    @Test func malformedSettingsRevokeAPreviouslyGoodBuiltInReading() async throws {
        let home = try TempHome()
        let now = Date()
        let settings = ".t3/userdata/settings.json"
        try home.writeT3Settings("{}")
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-60)],
                                              ofItemAtPath: home.path(settings).path)
        let stamp = ISO8601DateFormatter().string(from: now)
        let reset = now.addingTimeInterval(86_400).timeIntervalSince1970
        let event = #"[\#(stamp)] NTIVE: {"provider":"claudeAgent","kind":"protocol","providerSessionId":"provider-session:provider-instance:claudeAgent:thread:test","event":{"payload":{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day":{"utilization":0.4,"resetsAt":\#(reset)}}}}}}"#
        try home.write(".t3/userdata/logs/provider/events.test.log", event + "\n")
        let source = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 86_400)
        guard case .reading(let reading) = await source.read(now: now) else {
            Issue.record("expected a good reading from the built-in instance")
            return
        }
        #expect(reading.usedFraction == 0.4)

        try home.writeT3Settings(#"{"providerInstances":[]}"#)
        #expect(await source.read(now: now) == .revoked("T3 settings are unreadable"))
    }

    @Test func unrelatedNonStringEnvironmentValuesDoNotBreakTheBinding() {
        let settings = #"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","config":{"homePath":"","env":{"CLAUDE_CONFIG_DIR":"~/.claude","DEBUG":1,"LIST":[1,2]}}}}}"#
        #expect(T3Binding.check(settingsData: Data(settings.utf8), instance: "claudeAgent",
                                home: URL(fileURLWithPath: "/Users/someone")) == nil)
    }
}

struct ReaderRegressionTests {
    let now = Date(timeIntervalSince1970: 1793538000)

    func line(_ stamp: String, used: Double) -> String {
        #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":\#(used),"window_minutes":10080,"resets_at":1793892648},"plan_type":"prolite"}}}"#
    }

    @Test func invalidEventsDoNotPoisonValidOnes() async throws {
        let home = try TempHome()
        let rel = ".codex/sessions/2026/11/01/rollout-p.jsonl"
        try home.write(rel, line("2026-11-01T10:00:00.000Z", used: 30) + "\n" + line("2030-01-01T00:00:00.000Z", used: 99) + "\n")
        let source = RolloutSource(codexHome: home.path(".codex"), maxAge: 86_400 * 30)
        guard case .reading(let first) = await source.read(now: now) else {
            Issue.record("expected the valid reading")
            return
        }
        #expect(first.usedFraction == 0.30)
        try home.append(rel, line("2026-11-01T11:00:00.000Z", used: 31) + "\n")
        guard case .reading(let second) = await source.read(now: now) else {
            Issue.record("expected the appended valid reading")
            return
        }
        #expect(second.usedFraction == 0.31)
    }

    @Test func aFirstRecordThatIsStillBeingWrittenIsNotLost() async throws {
        let home = try TempHome()
        let rel = ".codex/sessions/2026/11/01/rollout-q.jsonl"
        let full = line("2026-11-01T10:00:00.000Z", used: 33)
        try home.write(rel, String(full.prefix(90)))
        let source = RolloutSource(codexHome: home.path(".codex"), maxAge: 86_400 * 30)
        if case .reading = await source.read(now: now) { Issue.record("a partial record must not be read") }
        try home.append(rel, String(full.dropFirst(90)) + "\n")
        guard case .reading(let r) = await source.read(now: now) else {
            Issue.record("the completed first record must be read")
            return
        }
        #expect(r.usedFraction == 0.33)
    }

    @Test func truncationAboveTheSavedOffsetIsDetected() async throws {
        let home = try TempHome()
        let rel = ".codex/sessions/2026/11/01/rollout-r.jsonl"
        try home.write(rel, line("2026-11-01T10:00:00.000Z", used: 30) + "\n" + String(repeating: "x", count: 100))
        let source = RolloutSource(codexHome: home.path(".codex"), maxAge: 86_400 * 30)
        _ = await source.read(now: now)
        try home.write(rel, line("2026-11-01T10:30:00.000Z", used: 31) + "\n" + String(repeating: "x", count: 50))
        guard case .reading(let r) = await source.read(now: now) else {
            Issue.record("expected a reading")
            return
        }
        #expect(r.usedFraction == 0.31)
    }

    @Test func sameSizeRewriteIsDetected() async throws {
        let home = try TempHome()
        let rel = ".codex/sessions/2026/11/01/rollout-s.jsonl"
        let file = try home.write(rel, line("2026-11-01T10:00:00.000Z", used: 30) + "\n")
        let source = RolloutSource(codexHome: home.path(".codex"), maxAge: 86_400 * 30)
        _ = await source.read(now: now)
        try home.write(rel, line("2026-11-01T10:30:00.000Z", used: 35) + "\n")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        guard case .reading(let r) = await source.read(now: now) else {
            Issue.record("expected a reading")
            return
        }
        #expect(r.usedFraction == 0.35)
    }

    @Test func missingResetFlowsThroughTheFallbackOrShowsUsageWithoutPace() async throws {
        let home = try TempHome()
        try home.write(".claude/usage-guard/state.json", #"{"claude":{"seven_day":{"pct":20.0,"resets_at":null},"observed_at":1793536988.7}}"#)
        let observed = Date(timeIntervalSince1970: 1793536988.7)
        let clock: @Sendable () -> Date = { observed.addingTimeInterval(60) }
        let with = SourcedProvider(subscriptionID: "c", sources: [UsageGuardSource(lane: .claude, home: home.url)],
                                   resetFallback: RecurringReset.parse("SUN 10:00 Australia/Brisbane"), clock: clock)
        let snapWith = await with.fetch()
        #expect(snapWith.window?.end == T.date(2026, 11, 8, 10))

        let without = SourcedProvider(subscriptionID: "c", sources: [UsageGuardSource(lane: .claude, home: home.url)],
                                      resetFallback: nil, clock: clock)
        let snapWithout = await without.fetch()
        let state = StateBuilder.build(T.sub(), snapshot: snapWithout, config: T.config([T.sub()]), now: clock())
        #expect(state.remaining == 0.8 && state.pace == nil && state.freshness == .fresh)
    }
}

struct CoordinatorRegressionTests {
    actor Gate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var opened = false

        func wait() async {
            if opened { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            opened = true
            waiters.forEach { $0.resume() }
            waiters = []
        }
    }

    struct GatedProvider: UsageProvider {
        let subscriptionID: String
        let gate: Gate
        let snapshot: UsageSnapshot

        func fetch() async -> UsageSnapshot {
            await gate.wait()
            return snapshot
        }
    }

    let now = T.date(2026, 11, 4, 12)

    @Test func reloadDuringASuspendedFetchFetchesTheNewGenerationImmediately() async throws {
        let gate = Gate()
        let now = now
        let stuckSnapshot = T.snapshot(used: 0.9, elapsed: 0.5, at: now)
        let env = RingBarEnvironment(home: FileManager.default.temporaryDirectory, clock: { now })
        let coordinator = RefreshCoordinator(config: T.config([T.sub("a")]), env: env, makeProvider: { sub, config, env in
            sub.id == "a" ? GatedProvider(subscriptionID: "a", gate: gate, snapshot: stuckSnapshot)
                          : ProviderFactory.make(sub, config: config, env: env)
        }) { _ in }
        let stuck = Task { await coordinator.refreshNow() }
        try await Task.sleep(for: .milliseconds(50))
        await coordinator.apply(config: T.config([T.sub("b", fixture: FixtureSettings(used: 0.4, elapsed: 0.5))]))
        await coordinator.refreshNow()
        let states = await coordinator.states(now: now)
        #expect(states.map(\.id) == ["b"] && states[0].freshness == .fresh)
        await gate.open()
        await stuck.value
        #expect(await coordinator.states(now: now).map(\.id) == ["b"])
    }

    @Test func revokedSourceDropsItsAcceptedReading() async {
        let env = RingBarEnvironment(home: FileManager.default.temporaryDirectory, clock: { [now] in now })
        let coordinator = RefreshCoordinator(config: T.config([T.sub("a")]), env: env) { _ in }
        var fromT3 = T.snapshot(used: 0.3, elapsed: 0.5, at: now)
        fromT3.source = "T3 logs"
        await coordinator.accept(fromT3, for: "a")
        var revoked = UsageSnapshot.unknown(source: "T3 logs", fetchedAt: now, reason: "T3 logs: rebound")
        revoked.revokedSources = ["T3 logs"]
        await coordinator.accept(revoked, for: "a")
        let state = await coordinator.states(now: now)[0]
        #expect(state.freshness == .unknown)
    }

    @Test func releasingTheOwnerReleasesAStartedCoordinator() async throws {
        weak var weakRef: RefreshCoordinator?
        let now = now
        do {
            let env = RingBarEnvironment(home: FileManager.default.temporaryDirectory, clock: { now })
            let c = RefreshCoordinator(config: T.config([T.sub("a")]), env: env) { _ in }
            weakRef = c
            await c.start()
            try await Task.sleep(for: .milliseconds(100))
        }
        for _ in 0..<50 where weakRef != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(weakRef == nil)
    }
}

struct StabilizerRegressionTests {
    let base = T.date(2026, 11, 4, 12)

    func reading(_ used: Double, minutes: Double, end: Date) -> UsageSnapshot {
        let at = base.addingTimeInterval(minutes * 60)
        return UsageSnapshot(usedFraction: used, window: .fixed(end: end, length: T.week), source: "t", observedAt: at, fetchedAt: at)
    }

    @Test func exactlyTenPointsIsAccepted() {
        var s = Stabilizer()
        let end = T.date(2026, 11, 8, 10)
        #expect(s.evaluate(reading(0.70, minutes: 1, end: end), trusted: reading(0.80, minutes: 0, end: end)) == .accept)
    }

    @Test func backwardsAndPartialResetShiftsNeedConfirmation() {
        let end = T.date(2026, 11, 8, 10)
        let trusted = reading(0.50, minutes: 0, end: end)
        var back = Stabilizer()
        if case .hold = back.evaluate(reading(0.52, minutes: 1, end: end.addingTimeInterval(-86_400)), trusted: trusted) {} else {
            Issue.record("a reset that moves backwards must be confirmed")
        }
        var shift = Stabilizer()
        let shifted = end.addingTimeInterval(2 * 86_400)
        if case .hold = shift.evaluate(reading(0.10, minutes: 1, end: shifted), trusted: trusted) {} else {
            Issue.record("a two-day shift is not a new window")
        }
        _ = shift.evaluate(reading(0.10, minutes: 2, end: shifted), trusted: trusted)
        #expect(shift.evaluate(reading(0.11, minutes: 3, end: shifted), trusted: trusted) == .accept)
    }
}

struct BoundaryMathTests {
    @Test func fractionalInstantsAroundTheWeeklyReset() throws {
        let reset = try #require(RecurringReset.parse("SUN 10:00 Australia/Brisbane"))
        let justBefore = try #require(reset.window(containing: T.date(2026, 11, 8, 9, 59, 59.5)))
        #expect(justBefore.start == T.date(2026, 11, 1, 10) && justBefore.end == T.date(2026, 11, 8, 10))
        let exactly = try #require(reset.window(containing: T.date(2026, 11, 8, 10)))
        #expect(exactly.start == T.date(2026, 11, 8, 10) && exactly.end == T.date(2026, 11, 15, 10))
        let justAfter = try #require(reset.window(containing: T.date(2026, 11, 8, 10, 0, 0.5)))
        #expect(justAfter.start == T.date(2026, 11, 8, 10) && justAfter.end == T.date(2026, 11, 15, 10))
    }

    @Test func fractionalInstantsAroundTheMonthlyReset() throws {
        let utc = TimeZone(identifier: "UTC")!
        let reset = try #require(RecurringReset.parse("MONTH 1 00:00 UTC"))
        let w = try #require(reset.window(containing: T.date(2026, 11, 30, 23, 59, 59.5, zone: utc)))
        #expect(w.start == T.date(2026, 11, 1, zone: utc) && w.end == T.date(2026, 12, 1, zone: utc))
    }

    @Test func zeroGraceZeroElapsedIsTooEarly() {
        let settings = PaceSettings(graceFraction: 0)
        let observed = T.date(2026, 11, 1, 10)
        let window = UsageWindow.fixed(end: observed.addingTimeInterval(T.week), length: T.week)
        let r = Pace.evaluate(used: 0.05, window: window, observedAt: observed, settings: settings)
        #expect(r.projection == .tooEarly)
    }
}
