import Foundation
import Testing
import XCTest
@testable import RingBarCore

struct PaceDefaultTests {
    @Test func shippedDefaultsAreTheV02Decision() {
        let s = PaceSettings()
        #expect(s.graceFraction == 0.03)
        #expect(s.onPaceFrom == 0.9)
        #expect(s.yellowAt == 1)
        #expect(s.orangeAt == 1.15)
        #expect(abs(s.redAt - 4.0 / 3.0) < 1e-12)
        let icon = IconSettings()
        #expect(icon.gapDegrees == 60 && icon.fillAnchor == .outer)
        #expect(ProviderKind.claude.defaultSourceIDs == ["usage-guard"])
        #expect(ProviderKind.claude.sourceIDs == ["usage-guard", "statusline", "t3-logs", "claude-cli"])
        #expect(!ProviderKind.claude.defaultSourceIDs.contains("t3-logs"))
        #expect(ProviderKind.deferredSourceIDs == ["oauth"])
        for (provider, source) in [(ProviderKind.codex, "app-server"), (.copilot, "copilot-api"),
                                   (.antigravity, "agy"), (.grok, "grok-billing"), (.claude, "claude-cli")] {
            #expect(provider.sourceIDs.contains(source))
            #expect(!provider.defaultSourceIDs.contains(source))
        }
    }

    @Test func orangeMeansAboutThirteenPercentLeftAndRedMeansAQuarter() {
        let s = PaceSettings()
        #expect(abs((1 - 1 / s.orangeAt) - 0.1304) < 0.001)
        #expect(abs((1 - 1 / s.redAt) - 0.25) < 1e-9)
    }
}

struct ClockAndWakeTests {
    let observed = T.date(2026, 11, 4, 12)

    @Test func aClockStepBehindTheReadingHidesIt() {
        let config = T.config([T.sub()])
        let snap = T.snapshot(used: 0.4, elapsed: 0.5, at: observed)
        let behind = StateBuilder.build(T.sub(), snapshot: snap, config: config, now: observed.addingTimeInterval(-600))
        #expect(behind.freshness == .unknown && behind.remaining == nil)
        #expect(behind.unknownReason?.contains("clock") == true)
        let skew = StateBuilder.build(T.sub(), snapshot: snap, config: config, now: observed.addingTimeInterval(-30))
        #expect(skew.freshness == .fresh && skew.age == Optional(0.0))
    }

    @Test func aResetAlreadyPassedDoesNotScheduleANegativeDelay() async {
        let now = T.date(2026, 11, 4, 12)
        let env = RingBarEnvironment(home: FileManager.default.temporaryDirectory, clock: { now })
        let coordinator = RefreshCoordinator(config: T.config([T.sub("a")]), env: env) { _ in }
        let end = now.addingTimeInterval(60)
        let snap = UsageSnapshot(usedFraction: 0.4, window: .fixed(end: end, length: T.week), source: "t",
                                 observedAt: now, fetchedAt: now)
        await coordinator.accept(snap, for: "a")
        let later = end.addingTimeInterval(10)
        let wake = await coordinator.nextWake(now: later)
        #expect(wake.delay >= 1 && wake.delay <= 301)
        #expect(await coordinator.states(now: later)[0].freshness == .unknown)
    }

    enum ResumeOrder: CaseIterable {
        case notificationFirst, timerFirst, menuFirst, timerOnly
    }

    @Test(arguments: ResumeOrder.allCases)
    func overduePollAcrossReset(order: ResumeOrder) async throws {
        let home = try TempHome()
        let end = T.date(2026, 11, 8, 10)
        let before = end.addingTimeInterval(-60)
        let after = end.addingTimeInterval(3_600)
        let clock = TestClock(before)
        let env = RingBarEnvironment(home: home.url, clock: { clock.now })
        let config = T.config([T.sub("personal", provider: .claude)])
        let cache = ClaudeCacheFixture.usageGuard
        try home.write(cache.path, cache.reading(73, observedAt: before, reset: end))
        let box = OutputBox()
        let refreshed = XCTestExpectation(description: "automatic file refresh after the grey state")
        let coordinator = RefreshCoordinator(config: config, env: env) { output in
            box.add(output)
            if output.states.first?.used == 0.02 { refreshed.fulfill() }
        }
        await coordinator.refreshNow()
        #expect(box.outputs.last?.states.first?.used == 0.73)
        clock.jumpWall(after.timeIntervalSince(before))
        try home.write(cache.path, cache.reading(2, observedAt: after, reset: end.addingTimeInterval(T.week)))

        // The continuous-clock poll timer and the main-queue workspace notification
        // can become runnable together. Exercise either order with a new file already ready.
        if order == .notificationFirst { await coordinator.systemDidWake() }
        if order == .menuFirst { await coordinator.menuWillOpen() }
        _ = await coordinator.tick()
        if order != .timerOnly { await coordinator.menuWillOpen() }
        let first = try #require(box.outputs.last)
        let state = try #require(first.states.first)
        #expect(first.polledAt == before)
        #expect(SegmentModel(state: state).style == .unknown)
        #expect(state.unknownReason?.contains("reset") == true)
        if order == .timerFirst || order == .menuFirst { await coordinator.systemDidWake() }

        let result = await XCTWaiter.fulfillment(of: [refreshed], timeout: 15)
        await coordinator.stop()
        #expect(result == .completed)
        let polls = box.outputs.filter { $0.polledAt == after }
        #expect(polls.count == 1)
        #expect(polls.last?.states.first?.used == 0.02)
    }

    @Test(arguments: [false, true])
    func wakeAcrossWeeklyReset(refreshHasNewWindow: Bool) async throws {
        let home = try TempHome()
        let before = T.date(2026, 11, 8, 9, 59, 55)
        let end = before.addingTimeInterval(5)
        let after = end.addingTimeInterval(5)
        let clock = TestClock(before)
        let env = RingBarEnvironment(home: home.url, clock: { clock.now })
        let sub = T.sub("personal", provider: .claude)
        let cache = ClaudeCacheFixture.usageGuard
        try home.write(cache.path, cache.reading(73, observedAt: before, reset: end))

        let box = OutputBox()
        let didPollAfterWake = XCTestExpectation(description: "wake settled and read the file")
        let coordinator = RefreshCoordinator(config: T.config([sub]), env: env) { output in
            box.add(output)
            if output.polledAt == after { didPollAfterWake.fulfill() }
        }
        await coordinator.refreshNow()
        #expect(box.outputs.last?.states.first?.used == 0.73)
        clock.jumpWall(after.timeIntervalSince(before))
        let fresh = cache.reading(2, observedAt: after, reset: end.addingTimeInterval(T.week))
        if refreshHasNewWindow { try home.write(cache.path, fresh) }

        await coordinator.systemDidWake()
        let immediate = try #require(box.outputs.last)
        #expect(immediate.polledAt == before)
        let expired = try #require(immediate.states.first)
        #expect(expired.unknownReason?.contains("reset") == true)
        #expect(SegmentModel(state: expired).style == .unknown)
        #expect(RowPresenter.present(expired, now: after, formatter: DisplayFormatter()).trailing == "—")

        let result = await XCTWaiter.fulfillment(of: [didPollAfterWake], timeout: 15)
        #expect(result == .completed)
        await coordinator.stop()
        let settled = try #require(box.outputs.last)
        #expect(settled.polledAt == after)
        if !refreshHasNewWindow {
            let stillExpired = try #require(settled.states.first)
            #expect(SegmentModel(state: stillExpired).style == .unknown)
            #expect(stillExpired.remaining == nil)
            try home.write(cache.path, fresh)
            await coordinator.refreshNow()
        }
        let recovered = try #require(box.outputs.last?.states.first)
        #expect(recovered.used == 0.02 && recovered.freshness == .fresh)
        #expect(recovered.snapshot?.window?.end == end.addingTimeInterval(T.week))
        #expect(recovered.hold == nil && SegmentModel(state: recovered).style == .known)
    }
}

private final class OutputBox: @unchecked Sendable {
    private var storage: [CoordinatorOutput] = []
    private let lock = NSLock()
    var outputs: [CoordinatorOutput] { lock.withLock { storage } }
    func add(_ output: CoordinatorOutput) { lock.withLock { storage.append(output) } }
}

struct SummaryAndContrastTests {
    @Test func tooltipAndVoiceOverNameWhatIsLeft() {
        let now = T.date(2026, 11, 4, 12)
        var staleSub = T.sub("codex")
        staleSub.label = "Codex $100"
        var freshSub = T.sub("claude")
        freshSub.label = "Claude Max 20x"
        let stale = StateBuilder.build(staleSub, snapshot: T.snapshot(used: 0.8, elapsed: 0.4, at: now),
                                        config: T.config([staleSub]), now: now.addingTimeInterval(3_600))
        let shown = StateBuilder.build(freshSub, snapshot: T.snapshot(used: 0.3, elapsed: 0.5, at: now),
                                        config: T.config([freshSub]), now: now.addingTimeInterval(60))
        let unknown = StateBuilder.build(T.sub("grok"), snapshot: nil, config: T.config([T.sub("grok")]), now: now)
        let text = StatusSummary.tooltip([shown, stale, unknown])
        #expect(text.contains("Claude Max 20x: more than half left, under pace"))
        #expect(text.contains("Codex $100: less than a quarter left, far over, stale"))
        #expect(text.contains("grok: no reading"))
        #expect(!text.contains("%"))
        let spoken = StatusSummary.voiceOver([shown])
        #expect(spoken.hasPrefix("RingBar. "))
        #expect(spoken.contains("more than half left"))
        #expect(!spoken.contains("%"))
    }

    @Test func highContrastStopsAreStrongerAndTheRenderKeyChanges() {
        for appearance in [Appearance.light, Appearance.dark] {
            let plain = Palette.forAppearance(appearance, monochrome: false)
            let strong = Palette.forAppearance(appearance, monochrome: false, increaseContrast: true)
            #expect(strong.track.a > plain.track.a)
            #expect(strong.unknown.a > plain.unknown.a)
            #expect(strong.orangeAlpha > plain.orangeAlpha)
            // The redesigned full warning is already opaque. Increase contrast on lighter warnings.
            #expect(strong.redAlpha == 1 && plain.redAlpha == 1)
            let regular = Shade.indicator(burn: false, position: 0.25, opacity: 1, appearance: appearance)
            let bolder = Shade.indicator(burn: false, position: 0.25, opacity: 1, appearance: appearance, increaseContrast: true)
            #expect(bolder.a > regular.a)
        }
        let mono = Palette.forAppearance(.light, monochrome: true, increaseContrast: true)
        #expect(mono.track.a > 0.5 && mono.redAlpha == 1)
        let seg = SegmentModel(color: RGBA(hex: "#D97757")!, remaining: 0.4, shadePosition: 1, shadeOpacity: 1, style: .known)
        let plainModel = RingRenderModel(rings: [[seg]], appearance: .dark, monochrome: false, icon: IconSettings())
        let strongModel = RingRenderModel(rings: [[seg]], appearance: .dark, monochrome: false, icon: IconSettings(),
                                          accessibility: AccessibilityStyle(increaseContrast: true, differentiateWithoutColor: true))
        #expect(plainModel != strongModel)
    }
}

struct JSONIntegrityTests {
    @Test func aNestedCloseDoesNotFinishTheRoot() {
        #expect(JSONIntegrity.looksComplete(Data(#"{"claude":{"seven_day":{"pct":1}}}"#.utf8)))
        #expect(!JSONIntegrity.looksComplete(Data(#"{"claude":{"seven_day":{"pct":1}}"#.utf8)))
        #expect(JSONIntegrity.looksComplete(Data(" { \"note\": \"}\" }\n".utf8)))
        #expect(!JSONIntegrity.looksComplete(Data(#"{"note":"unclosed"#.utf8)))
        #expect(!JSONIntegrity.looksComplete(Data(#"{"a":1}{"b":2}"#.utf8)))
        #expect(!JSONIntegrity.looksComplete(Data()))
    }
}

struct LogHardeningTests {
    func line(_ stamp: String, used: Double) -> String {
        #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1}},"rate_limits":{"limit_id":"codex","primary":{"used_percent":\#(used),"window_minutes":10080,"resets_at":1793892648},"secondary":null,"plan_type":"prolite"}}}"#
    }

    let now = Date(timeIntervalSince1970: 1793538000)
    let rel = ".codex/sessions/2026/11/01/rollout-y.jsonl"

    func source(_ home: TempHome, maxTail: Int = 4 << 20) -> RolloutSource {
        RolloutSource(codexHome: home.path(".codex"), maxAge: 86_400 * 30,
                      reader: IncrementalLogReader(initialTail: min(512, maxTail), maxTail: maxTail))
    }

    @Test func aCompleteRecordWithoutATrailingNewlineCounts() async throws {
        let home = try TempHome()
        try home.write(rel, line("2026-11-01T12:00:00.000Z", used: 33))
        guard case .reading(let r) = await source(home).read(now: now) else {
            Issue.record("a finished JSON object at EOF is a reading")
            return
        }
        #expect(r.usedFraction == 0.33)
    }

    @Test func aTornRecordThatAlreadyContainsTheMarkersIsIgnored() async throws {
        let home = try TempHome()
        let full = line("2026-11-01T12:30:00.000Z", used: 55)
        let torn = String(full.prefix(220))
        #expect(torn.contains("rate_limits") && torn.contains("token_count"))
        try home.write(rel, line("2026-11-01T12:00:00.000Z", used: 40) + "\n" + torn)
        guard case .reading(let r) = await source(home).read(now: now) else {
            Issue.record("expected the earlier complete line")
            return
        }
        #expect(r.usedFraction == 0.40)
        try home.append(rel, String(full.dropFirst(220)) + "\n")
        guard case .reading(let done) = await source(home).read(now: now) else {
            Issue.record("expected the completed line")
            return
        }
        #expect(done.usedFraction == 0.55)
    }

    @Test func aRecordBuriedBehindALargeAppendIsNotSkipped() async throws {
        let home = try TempHome()
        let rollout = source(home, maxTail: 1_500)
        try home.write(rel, line("2026-11-01T10:00:00.000Z", used: 10) + "\n")
        guard case .reading(let first) = await rollout.read(now: now) else {
            Issue.record("expected the first reading")
            return
        }
        #expect(first.usedFraction == 0.10)
        let noise = String(repeating: #"{"type":"response_item","payload":{"type":"message","content":"xxxxxxxx"}}"# + "\n", count: 40)
        try home.append(rel, line("2026-11-01T11:00:00.000Z", used: 21) + "\n" + noise)
        guard case .reading(let buried) = await rollout.read(now: now) else {
            Issue.record("the rate-limit line before the noise must still be found")
            return
        }
        #expect(buried.usedFraction == 0.21)
        guard case .reading(let again) = await rollout.read(now: now) else {
            Issue.record("an unchanged file keeps the reading")
            return
        }
        #expect(again.usedFraction == 0.21)
    }

    @Test func theNewestRecordInALargeAppendWinsFromTheTail() async throws {
        let home = try TempHome()
        let rollout = source(home, maxTail: 1_500)
        try home.write(rel, line("2026-11-01T10:00:00.000Z", used: 10) + "\n")
        _ = await rollout.read(now: now)
        let noise = String(repeating: #"{"type":"response_item","payload":{"type":"message","content":"yyyyyyyy"}}"# + "\n", count: 40)
        try home.append(rel, noise + line("2026-11-01T12:00:00.000Z", used: 28) + "\n")
        guard case .reading(let r) = await rollout.read(now: now) else {
            Issue.record("expected the tail reading")
            return
        }
        #expect(r.usedFraction == 0.28)
    }

    @Test func renamedAndDeletedFilesDoNotInventOrStick() async throws {
        let home = try TempHome()
        let url = try home.write(rel, line("2026-11-01T10:00:00.000Z", used: 12) + "\n")
        let rollout = source(home)
        _ = await rollout.read(now: now)
        try FileManager.default.removeItem(at: url)
        guard case .reading(let kept) = await rollout.read(now: now) else {
            Issue.record("deleting the log keeps the last reading until a replacement arrives")
            return
        }
        #expect(kept.usedFraction == 0.12)
        try home.write(rel, line("2026-11-01T12:00:00.000Z", used: 19) + "\n")
        guard case .reading(let replaced) = await rollout.read(now: now) else {
            Issue.record("a new file at the same path must be read")
            return
        }
        #expect(replaced.usedFraction == 0.19)

        let aside = url.deletingLastPathComponent().appendingPathComponent("rollout-y.jsonl.1")
        try FileManager.default.moveItem(at: url, to: aside)
        try home.write(rel, line("2026-11-01T13:00:00.000Z", used: 23) + "\n")
        guard case .reading(let rotated) = await rollout.read(now: now) else {
            Issue.record("a rotated file must be read from the new inode")
            return
        }
        #expect(rotated.usedFraction == 0.23)
    }

    @Test func aMissingSessionsFolderIsUnavailable() async throws {
        let home = try TempHome()
        try FileManager.default.removeItem(at: home.path(".codex/sessions"))
        let outcome = await source(home).read(now: now)
        guard case .unavailable = outcome else {
            Issue.record("a missing sessions folder must not produce a reading")
            return
        }
    }
}

struct CacheHardeningTests {
    let claudeJSON = """
    {"claude":{"seven_day":{"pct":8.0,"resets_at":1794095999.936},"observed_at":1793536988.7},"samples":[]}
    """
    let now = Date(timeIntervalSince1970: 1793538000)

    @Test func aTornUsageGuardFileKeepsTheLastGoodCopy() async throws {
        let home = try TempHome()
        let source = UsageGuardSource(lane: .claude, home: home.url)
        try home.write(".claude/usage-guard/state.json", claudeJSON)
        guard case .reading(let first) = await source.read(now: now) else {
            Issue.record("expected the cache reading")
            return
        }
        #expect(abs(first.usedFraction - 0.08) < 1e-9)
        try home.write(".claude/usage-guard/state.json", "{\"claude\":{\"seven_day\":{\"pct\":99}}")
        guard case .reading(let torn) = await source.read(now: now) else {
            Issue.record("a torn replace must keep the last good copy")
            return
        }
        #expect(abs(torn.usedFraction - 0.08) < 1e-9)
        #expect(torn.note?.contains("incomplete") == true)
        try home.write(".claude/usage-guard/state.json", """
        {"claude":{"seven_day":{"pct":15.0,"resets_at":1794095999.936},"observed_at":1793537600.0}}
        """)
        guard case .reading(let next) = await source.read(now: now) else {
            Issue.record("a finished replace must be read")
            return
        }
        #expect(abs(next.usedFraction - 0.15) < 1e-9 && next.note == nil)
    }

    @Test func aFinishedEmptyCacheIsNotPaperedOver() async throws {
        let home = try TempHome()
        let source = UsageGuardSource(lane: .claude, home: home.url)
        try home.write(".claude/usage-guard/state.json", claudeJSON)
        _ = await source.read(now: now)
        try home.write(".claude/usage-guard/state.json", "{}\n")
        guard case .revoked = await source.read(now: now) else {
            Issue.record("a finished file with no lane is not the previous reading")
            return
        }
    }

    @Test func aDeletedCacheIsUnavailable() async throws {
        let home = try TempHome()
        let source = UsageGuardSource(lane: .claude, home: home.url)
        try home.write(".claude/usage-guard/state.json", claudeJSON)
        _ = await source.read(now: now)
        try FileManager.default.removeItem(at: home.path(".claude/usage-guard/state.json"))
        guard case .unavailable = await source.read(now: now) else {
            Issue.record("a deleted cache must not keep serving numbers")
            return
        }
    }
}

struct StatuslineSourceTests {
    let now = Date(timeIntervalSince1970: 1793538000)

    func json(observed: String, used: Double, resets: String) -> String {
        #"{"observed_at":\#(observed),"used_percent":\#(used),"resets_at":\#(resets)}"#
    }

    @Test func readsEpochAndISOTimesAndStaysOffTheDefaultPath() async throws {
        let home = try TempHome()
        try home.write(".claude/ringbar-statusline.json", json(observed: "1793537000", used: 12.5, resets: "1794096000"))
        guard case .reading(let epoch) = await StatuslineSource(home: home.url).read(now: now) else {
            Issue.record("expected an epoch reading")
            return
        }
        #expect(abs(epoch.usedFraction - 0.125) < 1e-9)
        #expect(epoch.window?.end == Date(timeIntervalSince1970: 1794096000))
        #expect(epoch.observedAt == Date(timeIntervalSince1970: 1793537000))

        try home.write(".claude/ringbar-statusline.json",
                       json(observed: "\"2026-11-01T12:00:00Z\"", used: 18, resets: "\"2026-11-08T00:00:00Z\""))
        guard case .reading(let iso) = await StatuslineSource(home: home.url).read(now: now) else {
            Issue.record("expected an ISO reading")
            return
        }
        #expect(iso.usedFraction == 0.18)
        #expect(iso.observedAt == ISOTime.parse("2026-11-01T12:00:00Z"))
        #expect(ProviderKind.claude.defaultSourceIDs.contains("statusline") == false)
    }

    @Test func aTornStatuslineKeepsTheLastGoodCopyAndASymlinkIsRefused() async throws {
        let home = try TempHome()
        let source = StatuslineSource(home: home.url)
        try home.write(".claude/ringbar-statusline.json", json(observed: "1793537000", used: 9, resets: "1794096000"))
        _ = await source.read(now: now)
        try home.write(".claude/ringbar-statusline.json", "{\"observed_at\":")
        guard case .reading(let kept) = await source.read(now: now) else {
            Issue.record("a torn statusline file must keep the last good copy")
            return
        }
        #expect(kept.usedFraction == 0.09)
        #expect(kept.note?.contains("incomplete") == true)

        try FileManager.default.removeItem(at: home.path(".claude/ringbar-statusline.json"))
        try home.write(".claude-client/ringbar-statusline.json", json(observed: "1793537900", used: 99, resets: "1794096000"))
        try home.symlink(".claude/ringbar-statusline.json", to: home.path(".claude-client/ringbar-statusline.json").path)
        guard case .unavailable = await source.read(now: now) else {
            Issue.record("a symlinked statusline file must not be followed")
            return
        }
    }

    @Test func missingAndUnusableFilesStayUnknown() async throws {
        let home = try TempHome()
        let source = StatuslineSource(home: home.url)
        guard case .unavailable(let missing) = await source.read(now: now) else {
            Issue.record("a missing file must be unavailable")
            return
        }
        #expect(missing.contains("opt in"))
        for percent in [150, 900, -1] {
            try home.write(".claude/ringbar-statusline.json",
                           #"{"observed_at":1793537000,"used_percent":\#(percent),"resets_at":1794096000}"#)
            guard case .revoked = await source.read(now: now) else {
                Issue.record("used_percent \(percent) is outside 0–100 and must not become a reading")
                return
            }
        }
        try home.write(".claude/ringbar-statusline.json", #"{"observed_at":1793537000,"used_percent":100,"resets_at":1794096000}"#)
        guard case .reading(let full) = await source.read(now: now) else {
            Issue.record("100 percent is a usable reading")
            return
        }
        #expect(full.usedFraction == 1)
    }

    @Test func theProviderUsesItOnlyWhenConfigured() async throws {
        let home = try TempHome()
        try home.write(".claude/ringbar-statusline.json", json(observed: "1793537000", used: 7, resets: "1794096000"))
        let env = RingBarEnvironment(home: home.url, clock: { now })
        var opted = T.sub("c", provider: .claude)
        opted.sources = ["statusline"]
        opted.configDir = "~/.claude"
        let snap = await ProviderFactory.make(opted, config: T.config([opted]), env: env).fetch()
        #expect(abs((snap.usedFraction ?? -1) - 0.07) < 1e-9)
        #expect(snap.source == "Claude statusline")

        var defaults = T.sub("d", provider: .claude)
        defaults.configDir = "~/.claude"
        let ignored = await ProviderFactory.make(defaults, config: T.config([defaults]), env: env).fetch()
        #expect(ignored.usedFraction == nil)
    }
}
