import Foundation
import Testing
@testable import RingBarCore

struct UsageGuardSourceTests {
    let stateJSON = """
    {"claude":{"seven_day":{"pct":8.0,"resets_at":1794095999.936},"observed_at":1793536988.7},
     "codex":{"observed_at":1793531608.3,"seven_day":{"pct":42.0,"resets_at":1793892648.0}},
     "claude_client":{"seven_day":{"pct":99.0,"resets_at":1794095999.0},"observed_at":1793537000.0},
     "codex_client":{"seven_day":{"pct":97.0,"resets_at":1793892648.0},"observed_at":1793537000.0},
     "copilot":{"pct":2.9,"remaining":19431,"entitlement":20000,"resets_at":1796083200.0,"plan":"individual_max","unlimited":false},
     "copilot_fetched_at":1793536877.3,
     "antigravity":{"plan":null,"models":[{"model":"gemini-3-pro-high","pct":0,"resets_at":null}]},
     "samples":[],"sessions":{"x":{}}}
    """

    @Test func personalLanesOnly() async throws {
        let home = try TempHome()
        try home.write(".claude/usage-guard/state.json", stateJSON)
        guard case .reading(let claude) = await UsageGuardSource(lane: .claude, home: home.url).read(now: Date()) else {
            Issue.record("expected a Claude reading")
            return
        }
        #expect(abs(claude.usedFraction - 0.08) < 1e-9)
        #expect(claude.window?.end == Date(timeIntervalSince1970: 1794095999.936))
        #expect(claude.window?.duration == T.week)
        #expect(claude.observedAt == Date(timeIntervalSince1970: 1793536988.7))

        guard case .reading(let codex) = await UsageGuardSource(lane: .codex, home: home.url).read(now: Date()) else {
            Issue.record("expected a Codex reading")
            return
        }
        #expect(abs(codex.usedFraction - 0.42) < 1e-9)
    }

    @Test func copilotUsesTheCalendarMonth() async throws {
        let home = try TempHome()
        try home.write(".claude/usage-guard/state.json", stateJSON)
        guard case .reading(let r) = await UsageGuardSource(lane: .copilot, home: home.url).read(now: Date()) else {
            Issue.record("expected a Copilot reading")
            return
        }
        #expect(abs(r.usedFraction - 0.029) < 1e-9 && r.plan == "individual_max")
        #expect(r.window?.kind == .month)
        #expect(r.window?.start == T.date(2026, 11, 1, zone: TimeZone(identifier: "UTC")!))
    }

    @Test func antigravityWithoutATimestampIsUnavailable() async throws {
        let home = try TempHome()
        try home.write(".claude/usage-guard/state.json", stateJSON)
        let outcome = await UsageGuardSource(lane: .antigravity, home: home.url).read(now: Date())
        guard case .unavailable(let why) = outcome else {
            Issue.record("expected unavailable")
            return
        }
        #expect(why.contains("no reading time"))
    }

    @Test func missingAndBrokenFiles() async throws {
        let home = try TempHome()
        let source = UsageGuardSource(lane: .claude, home: home.url)
        if case .reading = await source.read(now: Date()) { Issue.record("missing file must not produce a reading") }
        try home.write(".claude/usage-guard/state.json", "{broken")
        if case .reading = await source.read(now: Date()) { Issue.record("broken file must not produce a reading") }
    }
}

struct T3LogSourceTests {
    let personalSettings = #"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","displayName":"JK","config":{"binaryPath":"claude","homePath":""}},"claudeAgent_client":{"driver":"claudeAgent","config":{"homePath":"~/.claude-client"}}}}"#

    func event(at stamp: String, instance: String = "claudeAgent", utilization: Double, resetsAt: Double = 1794096000,
               provider: String = "claudeAgent", type: String = "rate_limit_event") -> String {
        #"[\#(stamp)] NTIVE: {"provider":"\#(provider)","protocol":"claude-agent-sdk.query","kind":"protocol","providerSessionId":"provider-session:provider-instance:\#(instance):thread:abc","event":{"direction":"in","stage":"x","payload":{"type":"\#(type)","rate_limit_info":{"status":"allowed","resetsAt":\#(resetsAt),"unifiedWindows":{"seven_day":{"utilization":\#(utilization),"resetsAt":\#(resetsAt),"status":"allowed"}}},"session_id":"s","uuid":"u"}}}"#
    }

    func spoof(at stamp: String) -> String {
        #"[\#(stamp)] NTIVE: {"provider":"claudeAgent","kind":"protocol","providerSessionId":"provider-session:provider-instance:claudeAgent:thread:abc","event":{"payload":{"type":"assistant","text":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day":{"utilization":0.99,"resetsAt":1794096000}}}}}}"#
    }

    let now = Date(timeIntervalSince1970: 1793538000)

    @Test func readsTheNewestPersonalEventAndIgnoresOthers() async throws {
        let home = try TempHome()
        try home.writeT3Settings(personalSettings)
        let log = [
            event(at: "2026-11-01T12:00:00.000Z", utilization: 0.08),
            event(at: "2026-11-01T13:00:26.767Z", utilization: 0.09),
            event(at: "2026-11-01T13:05:00.000Z", instance: "claudeAgent_client", utilization: 0.77),
            spoof(at: "2026-11-01T13:06:00.000Z"),
            event(at: "2026-11-01T13:07:00.000Z", utilization: 0.55, type: "assistant"),
        ].joined(separator: "\n") + "\n" + event(at: "2026-11-01T13:08:00.000Z", utilization: 0.66)
        try home.write(".t3/userdata/logs/provider/events.thread-1.log", log)

        let source = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 86_400 * 30)
        guard case .reading(let r) = await source.read(now: now) else {
            Issue.record("expected a reading")
            return
        }
        #expect(r.usedFraction == 0.09)
        #expect(r.observedAt == ISOTime.parse("2026-11-01T13:00:26.767Z"))
        #expect(r.window?.end == Date(timeIntervalSince1970: 1794096000))
    }

    @Test func appendedEventsArePickedUpIncrementally() async throws {
        let home = try TempHome()
        try home.writeT3Settings(personalSettings)
        try home.write(".t3/userdata/logs/provider/events.a.log", event(at: "2026-11-01T12:00:00.000Z", utilization: 0.08) + "\n")
        let source = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 86_400 * 30)
        _ = await source.read(now: now)
        try home.append(".t3/userdata/logs/provider/events.a.log", event(at: "2026-11-01T12:30:00.000Z", utilization: 0.12) + "\n")
        guard case .reading(let r) = await source.read(now: now) else {
            Issue.record("expected a reading")
            return
        }
        #expect(r.usedFraction == 0.12)
    }

    @Test(arguments: [
        #"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","config":{"homePath":"~/.claude-client"}}}}"#,
        #"{"providerInstances":{"claudeAgent":{"driver":"codex","config":{"homePath":""}}}}"#,
        #"{"providerInstances":{"other":{"driver":"claudeAgent"}}}"#,
        #"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","config":{"homePath":"","env":{"CLAUDE_CONFIG_DIR":"~/.claude-client-2"}}}}}"#,
    ])
    func unboundInstancesAreDisabled(settings: String) async throws {
        let home = try TempHome()
        try home.writeT3Settings(settings)
        try home.write(".t3/userdata/logs/provider/events.a.log", event(at: "2026-11-01T12:00:00.000Z", utilization: 0.08) + "\n")
        let outcome = await T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 86_400 * 30).read(now: now)
        if case .reading = outcome { Issue.record("an instance not bound to ~/.claude must not be read") }
    }

    @Test func retargetedBindingAliasRevokesACachedT3Reading() async throws {
        let home = try TempHome()
        let other = try TempHome()
        try home.symlink("profile", to: home.path(".claude").path)
        try home.writeT3Settings(#"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","config":{"homePath":"~/profile"}}}}"#)
        try home.write(".t3/userdata/logs/provider/events.a.log",
                       event(at: "2026-11-01T12:00:00.000Z", utilization: 0.08))
        let source = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: T.week)
        guard case .reading = await source.read(now: now) else {
            Issue.record("expected the original personal binding")
            return
        }
        try FileManager.default.removeItem(at: home.path("profile"))
        try home.symlink("profile", to: other.path(".claude").path)
        guard case .revoked = await source.read(now: now) else {
            Issue.record("changing an alias must invalidate the binding even with unchanged settings")
            return
        }
    }

    @Test func eventsFromBeforeTheLastBindingChangeAreNotTrusted() async throws {
        let home = try TempHome()
        try home.writeT3Settings(personalSettings, modified: ISOTime.parse("2026-11-01T12:30:00.000Z")!)
        try home.write(".t3/userdata/logs/provider/events.a.log",
                       event(at: "2026-11-01T12:00:00.000Z", utilization: 0.08) + "\n")
        let source = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 86_400 * 30)
        if case .reading = await source.read(now: now) { Issue.record("an event older than the binding must be ignored") }
        try home.append(".t3/userdata/logs/provider/events.a.log", event(at: "2026-11-01T12:45:00.000Z", utilization: 0.09) + "\n")
        guard case .reading(let r) = await source.read(now: now) else {
            Issue.record("an event after the binding must be read")
            return
        }
        #expect(r.usedFraction == 0.09)
    }

    @Test func otherInstancesAreProbedCheaplyAndStillWatched() async throws {
        let home = try TempHome()
        try home.writeT3Settings(personalSettings)
        let clientNoise = String(repeating: event(at: "2026-11-01T12:00:00.000Z", instance: "claudeAgent_client", utilization: 0.5) + "\n", count: 20_000)
        for i in 0..<6 { try home.write(".t3/userdata/logs/provider/events.client\(i).log", clientNoise) }
        try home.write(".t3/userdata/logs/provider/events.mine.log", event(at: "2026-11-01T11:00:00.000Z", utilization: 0.06) + "\n")
        let source = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 86_400 * 30)
        guard case .reading(let r) = await source.read(now: now) else {
            Issue.record("the personal file must be found behind 80 MB of other-instance logs")
            return
        }
        #expect(r.usedFraction == 0.06 && r.note == nil)
        try home.append(".t3/userdata/logs/provider/events.client0.log", event(at: "2026-11-01T12:40:00.000Z", utilization: 0.13) + "\n")
        guard case .reading(let moved) = await source.read(now: now) else {
            Issue.record("expected a reading")
            return
        }
        #expect(moved.usedFraction == 0.13)
    }

    @Test func largeFilesAreSearchedBackwardsAcrossChunks() async throws {
        let home = try TempHome()
        try home.writeT3Settings(personalSettings)
        let noise = #"[2026-11-01T12:00:00.000Z] NTIVE: {"provider":"claudeAgent","kind":"protocol","providerSessionId":"provider-session:provider-instance:claudeAgent:thread:abc","event":{"payload":{"type":"assistant","text":"\#(String(repeating: "x", count: 800))"}}}"#
        let filler = String(repeating: noise + "\n", count: 3_000)
        try home.write(".t3/userdata/logs/provider/events.big.log",
                       event(at: "2026-11-01T11:00:00.000Z", utilization: 0.07) + "\n" + filler)
        guard case .reading(let r) = await T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 86_400 * 30).read(now: now) else {
            Issue.record("expected the event before 2.7 MB of noise")
            return
        }
        #expect(r.usedFraction == 0.07)
    }
}

struct RolloutSourceTests {
    func line(_ stamp: String, used: Double, minutes: Int = 10_080, limitID: String? = "codex", secondary: Bool = false,
              type: String = "token_count") -> String {
        let window = #"{"used_percent":\#(used),"window_minutes":\#(minutes),"resets_at":1793892648}"#
        let id = limitID.map { "\"\($0)\"" } ?? "null"
        let (primary, second) = secondary ? (#"{"used_percent":3.0,"window_minutes":300,"resets_at":1793600000}"#, window) : (window, "null")
        return #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"\#(type)","info":{"total_token_usage":{"input_tokens":1}},"rate_limits":{"limit_id":\#(id),"limit_name":null,"primary":\#(primary),"secondary":\#(second),"credits":null,"plan_type":"prolite"}}}"#
    }

    let now = Date(timeIntervalSince1970: 1793538000)

    @Test func crossesMonthBoundariesAndSkipsSpark() async throws {
        let home = try TempHome()
        try home.write(".codex/sessions/2026/10/31/rollout-2026-10-31T23-50-00-a.jsonl",
                       line("2026-10-31T13:55:00.000Z", used: 41) + "\n")
        try home.write(".codex/sessions/2026/11/01/rollout-2026-11-01T00-05-00-b.jsonl",
                       #"{"timestamp":"2026-11-01T14:06:00.000Z","type":"response_item","payload":{"type":"token_count","content":"rate_limits","rate_limits":{"limit_id":"codex","primary":{"used_percent":77,"window_minutes":10080,"resets_at":1793892648}}}}"# + "\n" +
                       line("2026-11-01T14:07:00.000Z", used: 90, limitID: "codex_bengalfox") + "\n")
        let source = RolloutSource(codexHome: home.path(".codex"), maxAge: 86_400 * 30)
        guard case .reading(let r) = await source.read(now: now) else {
            Issue.record("expected the 31 Oct reading")
            return
        }
        #expect(r.usedFraction == 0.41 && r.plan == "prolite")
        #expect(r.window?.duration == T.week)
    }

    @Test func weeklyWindowMayBeSecondary() async throws {
        let home = try TempHome()
        try home.write(".codex/sessions/2026/11/01/rollout-x.jsonl", line("2026-11-01T11:13:28.304Z", used: 42, secondary: true) + "\n")
        guard case .reading(let r) = await RolloutSource(codexHome: home.path(".codex"), maxAge: 86_400 * 30).read(now: now) else {
            Issue.record("expected a reading")
            return
        }
        #expect(r.usedFraction == 0.42)
    }

    @Test func truncatedOrReplacedFilesAreReRead() async throws {
        let home = try TempHome()
        let rel = ".codex/sessions/2026/11/01/rollout-y.jsonl"
        try home.write(rel, line("2026-11-01T10:00:00.000Z", used: 30) + "\n" + line("2026-11-01T10:30:00.000Z", used: 31) + "\n")
        let source = RolloutSource(codexHome: home.path(".codex"), maxAge: 86_400 * 30)
        _ = await source.read(now: now)
        try home.write(rel, line("2026-11-01T11:00:00.000Z", used: 35) + "\n")
        guard case .reading(let r) = await source.read(now: now) else {
            Issue.record("expected a reading")
            return
        }
        #expect(r.usedFraction == 0.35)
    }

    @Test func partialLastLineIsIgnoredUntilComplete() async throws {
        let home = try TempHome()
        let rel = ".codex/sessions/2026/11/01/rollout-z.jsonl"
        let full = line("2026-11-01T12:00:00.000Z", used: 50)
        try home.write(rel, line("2026-11-01T11:00:00.000Z", used: 40) + "\n" + String(full.prefix(120)))
        let source = RolloutSource(codexHome: home.path(".codex"), maxAge: 86_400 * 30)
        guard case .reading(let first) = await source.read(now: now) else {
            Issue.record("expected the complete line")
            return
        }
        #expect(first.usedFraction == 0.40)
        try home.append(rel, String(full.dropFirst(120)) + "\n")
        guard case .reading(let second) = await source.read(now: now) else {
            Issue.record("expected the completed line")
            return
        }
        #expect(second.usedFraction == 0.50)
    }

    @Test func symlinkedEntriesAreSkipped() async throws {
        let home = try TempHome()
        try home.write(".codex-client/sessions/2026/11/01/rollout-c.jsonl", line("2026-11-01T12:00:00.000Z", used: 99) + "\n")
        try FileManager.default.createDirectory(at: home.path(".codex/sessions/2026/11"), withIntermediateDirectories: true)
        try home.symlink(".codex/sessions/2026/11/01", to: home.path(".codex-client/sessions/2026/11/01").path)
        let outcome = await RolloutSource(codexHome: home.path(".codex"), maxAge: 86_400 * 30).read(now: now)
        if case .reading = outcome { Issue.record("a symlinked day folder must not be followed") }
    }
}

struct ProviderTests {
    @Test func freshestValidReadingWinsAndFallbackFillsTheWindow() async throws {
        let now = T.date(2026, 11, 4, 12)
        struct Fixed: UsageSource {
            let id: String
            let label: String
            let outcome: SourceOutcome
            func read(now: Date) async -> SourceOutcome { outcome }
        }
        let older = SourceReading(usedFraction: 0.30, window: nil, observedAt: now.addingTimeInterval(-600), source: "a")
        let newer = SourceReading(usedFraction: 0.31, window: nil, observedAt: now.addingTimeInterval(-60), source: "b")
        let future = SourceReading(usedFraction: 0.99, window: nil, observedAt: now.addingTimeInterval(3_600), source: "c")
        let provider = SourcedProvider(
            subscriptionID: "x",
            sources: [Fixed(id: "a", label: "a", outcome: .reading(older)), Fixed(id: "b", label: "b", outcome: .reading(newer)),
                      Fixed(id: "c", label: "c", outcome: .reading(future)), Fixed(id: "d", label: "d", outcome: .unavailable("nope"))],
            resetFallback: RecurringReset.parse("SUN 10:00 Australia/Brisbane"), clock: { now })
        let snap = await provider.fetch()
        #expect(snap.usedFraction == 0.31 && snap.source == "b")
        #expect(snap.window?.end == T.date(2026, 11, 8, 10))
    }

    @Test func stubsAndForbiddenDirsProduceUnknowns() async throws {
        let home = try TempHome()
        let env = RingBarEnvironment(home: home.url, clock: { Date() })
        var claude = T.sub("c", provider: .claude)
        claude.configDir = "~/.claude-client"
        for sub in [claude, T.sub("g", provider: .grok), T.sub("m", provider: .muse)] {
            let snap = await ProviderFactory.make(sub, config: T.config([sub]), env: env).fetch()
            #expect(snap.usedFraction == nil && snap.error != nil)
        }
    }
}
