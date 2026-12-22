import Foundation
import Testing
@testable import RingBarCore

final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ start: Date) { value = start }

    var now: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Missing, partial, stale and expiring usage data, from the source files through to what the ring shows.
struct UsageDataTests {
    static let observed = T.date(2026, 11, 4, 12)
    static let resets = T.date(2026, 11, 8, 10)

    static func claudeLane(percent: Double, observed: Date = observed, resets: Date = resets) -> String {
        #"{"claude":{"seven_day":{"pct":\#(percent),"resets_at":\#(resets.timeIntervalSince1970)},"observed_at":\#(observed.timeIntervalSince1970)}}"#
    }

    @Test(arguments: [
        #"{"codex":{"seven_day":{"pct":42.0,"resets_at":1793892648.0},"observed_at":1793531608.3}}"#,
        #"{"claude":{"seven_day":{"pct":8.0,"resets_at":1794095999.9}}}"#,
        #"{"claude":{"observed_at":1793536988.7}}"#,
        #"{"claude":{"seven_day":{"resets_at":1794095999.9},"observed_at":1793536988.7}}"#,
        #"{"claude":{"seven_day":{"pct":"8","resets_at":1794095999.9},"observed_at":1793536988.7}}"#,
        #"{"claude":null}"#,
    ])
    func aCompleteCacheWithoutAUsableClaudeLaneWithdrawsTheReading(json: String) async throws {
        let home = try TempHome()
        try home.write(".claude/usage-guard/state.json", json)
        let outcome = await UsageGuardSource(lane: .claude, home: home.url).read(now: Self.observed)
        #expect(outcome == .revoked("no weekly claude reading"))
    }

    @Test(arguments: ["[]", "", "{\"claude\": {\"seven_d"])
    func aCacheThatIsNotAJSONObjectIsUnreadable(json: String) async throws {
        let home = try TempHome()
        try home.write(".claude/usage-guard/state.json", json)
        let expected: SourceOutcome = json == "[]" ? .revoked("cache has no usable reading") : .unavailable("incomplete or unreadable")
        #expect(await UsageGuardSource(lane: .claude, home: home.url).read(now: Self.observed) == expected)
    }

    @Test func aMalformedLaneDoesNotBlankTheOthers() async throws {
        let home = try TempHome()
        let json = #"{"claude":{"seven_day":{"pct":8.0,"resets_at":1794095999.9},"observed_at":1793536988.7},"#
            + #""codex":{"seven_day":"soon"},"copilot":{"pct":"lots","plan":{"name":"max"}},"copilot_fetched_at":"today","#
            + #""antigravity":{"plan":{"tier":"pro"}}}"#
        try home.write(".claude/usage-guard/state.json", json)
        guard case .reading(let claude) = await UsageGuardSource(lane: .claude, home: home.url).read(now: Self.observed) else {
            Issue.record("the Claude lane must survive malformed Codex, Copilot and Antigravity lanes")
            return
        }
        #expect(abs(claude.usedFraction - 0.08) < 1e-9)
        #expect(await UsageGuardSource(lane: .codex, home: home.url).read(now: Self.observed) == .revoked("no weekly codex reading"))
        #expect(await UsageGuardSource(lane: .copilot, home: home.url).read(now: Self.observed) == .revoked("no Copilot reading"))
    }

    @Test func rolloutsWithoutSessionsOrRecentEventsAreUnavailable() async throws {
        let home = try TempHome()
        let now = Date(timeIntervalSince1970: 1793538000)
        let source = RolloutSource(codexHome: home.path(".codex"), maxAge: 12 * 3_600)
        #expect(await source.read(now: now) == .unavailable("no recent weekly rate-limit events"))

        let file = try home.write(".codex/sessions/2026/10/20/rollout-old.jsonl",
                                  #"{"timestamp":"2026-10-20T12:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":44,"window_minutes":10080,"resets_at":1793892648}}}}"# + "\n")
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-2 * 86_400)], ofItemAtPath: file.path)
        #expect(await source.read(now: now) == .unavailable("no recent weekly rate-limit events"))

        try home.write(".codex/sessions/2026/11/01/rollout-chat.jsonl", #"{"timestamp":"2026-11-01T12:00:00.000Z","type":"response_item","payload":{"type":"message"}}"# + "\n")
        #expect(await source.read(now: now) == .unavailable("no recent weekly rate-limit events"))

        try FileManager.default.removeItem(at: home.path(".codex/sessions"))
        #expect(await RolloutSource(codexHome: home.path(".codex"), maxAge: 12 * 3_600).read(now: now)
                == .unavailable("no ~/.codex/sessions folder"))
    }

    @Test func aBrokenCacheKeepsTheLastReadingWhichThenAgesOut() async throws {
        let home = try TempHome()
        try home.write(".claude/usage-guard/state.json", Self.claudeLane(percent: 30))
        let clock = MutableClock(Self.observed.addingTimeInterval(60))
        let sub = SubscriptionConfig(id: "c", provider: .claude, label: "Claude", color: "#D97757", sources: ["usage-guard"])
        let config = T.config([sub])
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: home.url, clock: { clock.now })) { _ in }

        await coordinator.refreshNow()
        let fresh = await coordinator.states(now: clock.now)[0]
        #expect(fresh.freshness == .fresh && fresh.used == 0.30 && fresh.lastError == nil)

        try home.write(".claude/usage-guard/state.json", "{\"claude\": {\"seven_d")
        clock.now = Self.observed.addingTimeInterval(45 * 60)
        await coordinator.refreshNow()
        let stale = await coordinator.states(now: clock.now)[0]
        #expect(stale.freshness == .stale && stale.used == 0.30)
        #expect(stale.lastError == "usage-guard cache: unreadable")
        let row = RowPresenter.present(stale, now: clock.now, formatter: DisplayFormatter(timeZone: T.brisbane))
        #expect(row.stale && row.lines.contains { $0.text == "Last refresh: usage-guard cache: unreadable" })
        #expect(SegmentModel(state: stale).style == .stale)

        try FileManager.default.removeItem(at: home.path(".claude/usage-guard/state.json"))
        clock.now = Self.observed.addingTimeInterval(12 * 3_600 + 1)
        await coordinator.refreshNow()
        let gone = await coordinator.states(now: clock.now)[0]
        // Past the age limit it is only a floor: the week is still open, so at least this much is used.
        #expect(gone.freshness == .stale && gone.atLeast && gone.used == 0.30)
        #expect(gone.lastError?.contains("not found at ~/.claude/usage-guard/state.json") == true)
        #expect(SegmentModel(state: gone).style == .stale)
        clock.now = Self.resets
        #expect(await coordinator.states(now: clock.now)[0].freshness == .unknown)
    }

    @Test func aResetWithoutAFreshReadingGoesGreyAtTheExactInstant() async throws {
        let now = Self.resets.addingTimeInterval(-600)
        let clock = MutableClock(now)
        var config = T.config([T.sub("a")])
        config.refreshSeconds = 3_600
        let coordinator = RefreshCoordinator(config: config,
                                             env: RingBarEnvironment(home: FileManager.default.temporaryDirectory, clock: { clock.now })) { _ in }
        let snapshot = UsageSnapshot(usedFraction: 0.7, window: .fixed(end: Self.resets, length: T.week), source: "t",
                                     observedAt: now.addingTimeInterval(-60), fetchedAt: now)
        await coordinator.accept(snapshot, for: "a")
        let wake = await coordinator.nextWake(now: now)
        #expect(abs(wake.delay - 601) < 1e-6 && wake.tolerance == 5)
        #expect(await coordinator.states(now: Self.resets.addingTimeInterval(-0.001))[0].freshness == .fresh)
        let after = await coordinator.states(now: Self.resets)[0]
        #expect(after.freshness == .unknown)
        #expect(after.unknownReason?.hasPrefix("reset at ") == true && after.unknownReason?.hasSuffix("waiting for a fresh reading") == true)
    }

    @Test func freshnessBandsMeetExactlyAtTheirLimits() {
        let config = T.config([T.sub()])
        let snapshot = T.snapshot(used: 0.4, elapsed: 0.5, at: Self.observed)
        func freshness(after seconds: TimeInterval) -> Freshness {
            StateBuilder.build(T.sub(), snapshot: snapshot, config: config, now: Self.observed.addingTimeInterval(seconds)).freshness
        }
        #expect(freshness(after: 30 * 60) == .fresh)
        #expect(freshness(after: 30 * 60 + 1) == .stale)
        #expect(freshness(after: 720 * 60) == .stale)
        #expect(freshness(after: 720 * 60 + 1) == .stale)
        var unused = snapshot
        unused.usedFraction = 0
        #expect(StateBuilder.build(T.sub(), snapshot: unused, config: config,
                                   now: Self.observed.addingTimeInterval(720 * 60 + 1)).freshness == .unknown)
    }

    @Test func aReadingSlightlyInTheFutureIsFreshAndJustNow() {
        let config = T.config([T.sub()])
        let snapshot = T.snapshot(used: 0.4, elapsed: 0.5, at: Self.observed.addingTimeInterval(90))
        let state = StateBuilder.build(T.sub(), snapshot: snapshot, config: config, now: Self.observed)
        #expect(state.freshness == .fresh)
        let row = RowPresenter.present(state, now: Self.observed, formatter: DisplayFormatter(timeZone: T.brisbane))
        #expect(row.lines.last?.text == "test · just now")
    }

    @Test func aFirstFailureShowsItsReasonNotAPlaceholder() async throws {
        let home = try TempHome()
        let sub = SubscriptionConfig(id: "c", provider: .claude, label: "Claude", color: "#D97757", sources: ["usage-guard"])
        let coordinator = RefreshCoordinator(config: T.config([sub]),
                                             env: RingBarEnvironment(home: home.url, clock: { Self.observed })) { _ in }
        #expect(await coordinator.states(now: Self.observed)[0].unknownReason == "waiting for the first reading")
        await coordinator.refreshNow()
        let state = await coordinator.states(now: Self.observed)[0]
        #expect(state.freshness == .unknown)
        #expect(state.unknownReason == "usage-guard cache: not found at ~/.claude/usage-guard/state.json")
    }
}
