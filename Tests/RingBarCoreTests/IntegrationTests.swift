import Foundation
import Synchronization
import Testing
@testable import RingBarCore

/// `claude -p /usage`, captured from Claude Code 2.1.345 on 23 Dec 2026 with unrelated fields left out.
struct ClaudeUsageTests {
    let now = T.date(2026, 12, 23, 2, 30)
    static let text = """
        You are currently using your subscription to power your Claude Code usage

        Current session: 7% used · resets 4:30am (Australia/Brisbane)
        Current week (all models): 40% used · day 3 of 7 · resets Dec 27 at 10am (Australia/Brisbane)
        Current week (Fable): 11% used · resets Dec 27 at 10am (Australia/Brisbane)

        What's contributing to your usage?
          99%  Save max effort for hard tasks
        """

    static func reply(_ text: String = text, turns: Int = 0, tokens: Int = 0, error: Bool = false, command: String = "usage") -> Data {
        let object: [String: Any] = [
            "is_error": error, "num_turns": turns, "local_command": command, "result": text, "total_cost_usd": 0,
            "usage": ["input_tokens": 0, "output_tokens": tokens, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0],
        ]
        return try! JSONSerialization.data(withJSONObject: object)
    }

    @Test func theWeekIsTheHeadlineAndTheOtherLimitsComeAlong() throws {
        let r = try ClaudeUsage.reading(from: Self.reply(), now: now, label: "Claude Code /usage")
        #expect(r.usedFraction == 0.40 && r.observedAt == now && !r.windowPending)
        #expect(r.window == .fixed(end: T.date(2026, 12, 27, 10), length: T.week))
        #expect(r.quotas.map(\.key) == ["five_hour", "seven_day_fable"] && r.quotas.map(\.title) == ["5h", "Fable week"])
        #expect(r.quotas[0].window == .fixed(end: T.date(2026, 12, 23, 4, 30), length: 5 * 3_600))
        #expect(ReadingValidator.problem(r, now: now) == nil)
    }

    @Test(arguments: [
        ("10am", 2026, 12, 23, 10, 0), ("1:15am", 2026, 12, 24, 1, 15), ("12am", 2026, 12, 24, 0, 0), ("12:05pm", 2026, 12, 23, 12, 5),
        ("Dec 27 at 10am", 2026, 12, 27, 10, 0), ("Dec 27, 9:59am", 2026, 12, 27, 9, 59), ("Jan 2 at 5pm", 2027, 1, 2, 17, 0),
        ("Jan 2, 2027 at 5pm", 2027, 1, 2, 17, 0),
    ])
    func resetTimes(_ text: String, _ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) {
        #expect(ClaudeUsage.resetDate(text, zone: T.brisbane, now: now) == T.date(y, mo, d, h, mi))
    }

    @Test(arguments: ["soon", "13am", "Foo 3 at 10am", "10:75am", ""])
    func unreadableResetTimesAreRefused(_ text: String) {
        #expect(ClaudeUsage.resetDate(text, zone: T.brisbane, now: now) == nil)
    }

    @Test func aReplyMustProveThatNoModelRan() {
        for data in [Self.reply(turns: 1), Self.reply(tokens: 5), Self.reply(error: true), Self.reply(command: "chat"), Data("{}".utf8)] {
            #expect(throws: ClaudeUsage.Failure.unsafeReply) { try ClaudeUsage.reading(from: data, now: now, label: "c") }
        }
        #expect(ClaudeUsage.reportsWork(Self.reply(turns: 1)) && ClaudeUsage.reportsWork(Self.reply(tokens: 5)))
        #expect(!ClaudeUsage.reportsWork(Self.reply()))
        #expect(throws: ClaudeUsage.Failure.noLimits) {
            try ClaudeUsage.reading(from: Self.reply("You are using an API key"), now: now, label: "c")
        }
        #expect(throws: ClaudeUsage.Failure.invalidReset) {
            try ClaudeUsage.reading(from: Self.reply("Current week (all models): 40% used"), now: now, label: "c")
        }
    }

    @Test func aWeekWithNothingUsedAndNoResetHasNotStarted() throws {
        let r = try ClaudeUsage.reading(from: Self.reply("Current week (all models): 0% used"), now: now, label: "c")
        #expect(r.windowPending && r.window == nil && r.usedFraction == 0)
    }

    @Test func theCommandCannotRunAModelOrLeaveASessionBehind() {
        let args = ClaudeUsageSource.arguments
        #expect(args.starts(with: ["-p", "/usage"]) && args.contains("--no-session-persistence") && args.contains("--safe-mode"))
        #expect(args.firstIndex(of: "--tools").map { args[$0 + 1] } == "")
    }

    @Test func itStaysQuietWhileAnotherSourceIsCurrent() async throws {
        let home = try TempHome()
        let calls = Mutex(0)
        let source = ClaudeUsageSource(binary: home.path("claude"), home: home.url) { _, _, _, _, _ in
            calls.withLock { $0 += 1 }
            return Self.reply()
        }
        func read(_ minutes: Double, freshest: Double?) async -> Int {
            _ = await source.read(now: now.addingTimeInterval(minutes * 60), freshest: freshest.map { now.addingTimeInterval($0 * 60) })
            return calls.withLock { $0 }
        }
        #expect(await read(0, freshest: 0) == 1)      // the per-model weeks have never been read
        #expect(await read(20, freshest: 15) == 1)    // T3 is five minutes old
        #expect(await read(25, freshest: 15) == 2)    // T3 has gone quiet
        #expect(await read(84, freshest: 80) == 2)
        #expect(await read(86, freshest: 85) == 3)    // the per-model weeks are an hour old
    }

    @Test func signedOutAndModelTurnsAreToldApart() async throws {
        let home = try TempHome()
        func outcome(_ reply: Data) async -> SourceOutcome {
            await ClaudeUsageSource(binary: home.path("claude"), home: home.url) { _, _, _, _, _ in reply }.read(now: now)
        }
        #expect(await outcome(Self.reply("Not logged in · Please run /login", error: true)) == .signedOut("Claude Code is signed out"))
        guard case .revoked = await outcome(Self.reply(turns: 1)) else { Issue.record("a model turn must pause the source"); return }
    }
}

struct GrokUsageTests {
    let now = T.date(2026, 12, 23, 2, 30)

    @Test(arguments: [#"{"planUsage":{"period":"weekly","usedPercent":50.4,"resetsAtMs":1797995040000,"partialFailure":false}}"#,
                      #"{"type":"planUsage","period":"weekly","usedPercent":50.4,"resetsAtMs":1797995040000}"#,
                      #"{"data":{"usage":{"used_percent":50.4,"resets_at":"2026-12-23T03:04:00Z"}}}"#])
    func theLimitIsFoundWhateverWrapsIt(_ json: String) throws {
        let r = try GrokUsage.reading(from: Data(json.utf8), now: now, label: "Grok billing")
        #expect(abs(r.usedFraction - 0.504) < 1e-9 && r.window == .fixed(end: T.date(2026, 12, 23, 13, 4), length: T.week))
        #expect(ReadingValidator.problem(r, now: now) == nil)
    }

    @Test func aMonthlyPlanUsesTheCalendarMonth() throws {
        let end = T.date(2027, 1, 1, 10)
        let json = #"{"planUsage":{"period":"monthly","usedPercent":10,"resetsAtMs":\#(end.timeIntervalSince1970 * 1000)}}"#
        #expect(try GrokUsage.reading(from: Data(json.utf8), now: now, label: "g").window?.kind == .month)
    }

    @Test func accountsWithoutAPersonalLimitSayWhy() {
        for (json, words) in [(#"{"planUsage":"managedByTeam"}"#, "team"), (#"{"planUsage":{"apiKey":{}}}"#, "API key")] {
            #expect(throws: GrokUsage.Failure.self) { try GrokUsage.reading(from: Data(json.utf8), now: now, label: "g") }
            do { _ = try GrokUsage.reading(from: Data(json.utf8), now: now, label: "g") } catch { #expect("\(error)".contains(words)) }
        }
        #expect(throws: GrokUsage.Failure.malformed) { try GrokUsage.reading(from: Data(#"{"planUsage":{"usedPercent":true}}"#.utf8), now: now, label: "g") }
        #expect(throws: GrokUsage.Failure.malformed) { try GrokUsage.reading(from: Data(#"{"usedPercent":4}"#.utf8), now: now, label: "g") }
    }

    func grok(_ home: TempHome, _ script: String) throws -> GrokBillingSource {
        let file = try home.write("bin/grok", "#!/bin/sh\n" + script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return GrokBillingSource(grok: file, home: home.url, timeout: 10)
    }

    @Test func aSignedOutCLISaysSoAndPointsAtTheSignInCommand() async throws {
        let home = try TempHome()
        let source = try grok(home, """
            case "$1" in
              usage) echo "Error: Not signed in." >&2; exit 1 ;;
              whoami) echo "Not logged in" ;;
              *) exit 3 ;;
            esac
            """)
        #expect(await source.read(now: now) == .signedOut("Grok CLI is signed out"))

        var sub = T.sub("grok", provider: .grok)
        sub.sources = ["grok-billing", "grok-cache"]
        let time = now
        let provider = SourcedProvider(subscriptionID: "grok", sources: [source, GrokCache(home: home.url)], resetFallback: nil, clock: { time })
        let state = StateBuilder.build(sub, snapshot: await provider.fetch(), config: T.config([sub]), now: now)
        #expect(state.needsSignIn?.command == "grok login")
        #expect(state.diagnosis?.cause == "Grok CLI is signed out")
        #expect(state.diagnosis?.steps.first?.contains("`grok login`") == true)
    }

    @Test func theUsageCommandIsPreferredToTheAgentProtocol() async throws {
        let home = try TempHome()
        let end = Int(now.addingTimeInterval(86_400).timeIntervalSince1970 * 1000)
        let source = try grok(home, """
            [ "$1 $2" = "usage --json" ] || exit 3
            echo '{"planUsage":{"period":"weekly","usedPercent":12,"resetsAtMs":\(end)}}'
            """)
        guard case .reading(let r) = await source.read(now: now) else { Issue.record("expected a reading"); return }
        #expect(r.usedFraction == 0.12 && r.source == "Grok billing")
    }
}

struct SourceMergeTests {
    let now = T.date(2026, 12, 23, 2, 30)

    struct Canned: UsageSource {
        let id: String
        var label: String { id }
        let outcome: SourceOutcome
        func read(now: Date) async -> SourceOutcome { outcome }
    }

    func reading(_ used: Double, minutesAgo: Double, quotas: [QuotaReading] = []) -> SourceReading {
        SourceReading(usedFraction: used, window: .fixed(end: T.date(2026, 12, 27, 10), length: T.week),
                      observedAt: now.addingTimeInterval(-minutesAgo * 60), source: "s", quotas: quotas)
    }

    @Test func theFreshestReadingWinsAndKeepsLimitsOnlyAnOlderOneNames() async {
        let session = QuotaReading(key: "five_hour", title: "5h", used: 0.2, window: .fixed(end: now.addingTimeInterval(3_600), length: 18_000))
        let old = QuotaReading(key: "five_hour", title: "5h", used: 0.1, window: .fixed(end: now.addingTimeInterval(3_600), length: 18_000))
        let ended = QuotaReading(key: "one_day", title: "Daily", used: 0.9, window: .fixed(end: now, length: 86_400))
        let fable = QuotaReading(key: "seven_day_fable", title: "Fable week", used: 0.11, window: .fixed(end: T.date(2026, 12, 27, 10), length: T.week))
        let sources: [any UsageSource] = [
            Canned(id: "cli", outcome: .reading(reading(0.38, minutesAgo: 40, quotas: [old, fable, ended]))),
            Canned(id: "log", outcome: .reading(reading(0.40, minutesAgo: 2, quotas: [session]))),
            Canned(id: "gone", outcome: .signedOut("signed out")),
        ]
        let time = now
        let snapshot = await SourcedProvider(subscriptionID: "c", sources: sources, resetFallback: nil, clock: { time }).fetch()
        #expect(snapshot.usedFraction == 0.40)
        #expect(snapshot.quotas.map(\.key) == ["five_hour", "seven_day_fable"] && snapshot.quotas[0].used == 0.2)
        #expect(snapshot.quotas[1].observedAt == now.addingTimeInterval(-40 * 60))
        #expect(snapshot.sourceHealth.map(\.inUse) == [false, true, false])
        #expect(snapshot.sourceHealth.map(\.signedOut) == [false, false, true])
        #expect(snapshot.sourceIssues.map(\.kind) == [.signedOut])
    }
}

struct ThrottleRecoveryTests {
    let now = ISOTime.parse("2026-11-14T06:05:00.000Z")!

    func reading(at date: Date) -> SourceReading {
        SourceReading(usedFraction: 0.2, window: .fixed(end: date.addingTimeInterval(86_400), length: 7 * 86_400), observedAt: date, source: "cli")
    }

    @Test func aFailingSourceIsAskedAboutOnceAnHourAndAtOnceAfterAWake() async {
        let throttle = ThrottledReading(minInterval: 900)
        let calls = Mutex(0)
        func attempt(_ minutes: Double) async -> Int {
            _ = await throttle.read(now: now.addingTimeInterval(minutes * 60)) { calls.withLock { $0 += 1 }; throw AppServerError.closed }
            return calls.withLock { $0 }
        }
        #expect(await attempt(0) == 1)
        #expect(await attempt(30) == 2)
        #expect(await attempt(90) == 3)
        #expect(await attempt(149) == 3)
        #expect(await attempt(150) == 4)  // never more than an hour apart
        await throttle.retry(manual: false)
        #expect(await attempt(152) == 5)
    }

    @Test func aHealthySourceIgnoresAWakeButHonoursAManualRefresh() async {
        let throttle = ThrottledReading(minInterval: 900)
        let calls = Mutex(0)
        func read(_ seconds: Double) async -> Int {
            let time = now.addingTimeInterval(seconds)
            _ = await throttle.read(now: time) { calls.withLock { $0 += 1 }; return reading(at: time) }
            return calls.withLock { $0 }
        }
        #expect(await read(0) == 1)
        await throttle.retry(manual: false)
        #expect(await read(120) == 1)
        await throttle.retry(manual: true)
        #expect(await read(130) == 2)
        await throttle.retry(manual: true)
        #expect(await read(150) == 2)  // still at least a minute apart
        #expect(await read(191) == 3)
    }

    @Test func aCancelledCallIsNotHeldAgainstTheSource() async {
        let throttle = ThrottledReading(minInterval: 900)
        _ = await throttle.read(now: now) { throw AppServerError.cancelled }
        #expect(await throttle.consecutiveFailures == 0)
        let next = now.addingTimeInterval(5)
        guard case .reading = await throttle.read(now: next, fetch: { reading(at: next) }) else { Issue.record("expected a reading"); return }
    }
}
