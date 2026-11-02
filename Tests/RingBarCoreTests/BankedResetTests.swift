import Foundation
import Testing
@testable import RingBarCore

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) { current = start }

    var now: Date { lock.withLock { current } }

    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

actor FakeResetClient: BankedResetClient {
    var live: CodexAccountSnapshot
    var consumeResults: [Result<ResetOutcome, AppServerError>] = []
    var onConsume: (@Sendable (String) -> Void)?
    private(set) var reads = 0
    private(set) var consumes: [(key: String, creditID: String?)] = []

    init(live: CodexAccountSnapshot) { self.live = live }

    func set(_ live: CodexAccountSnapshot) { self.live = live }
    func queue(_ results: [Result<ResetOutcome, AppServerError>]) { consumeResults = results }
    func setOnConsume(_ hook: @escaping @Sendable (String) -> Void) { onConsume = hook }

    func read() async throws -> CodexAccountSnapshot {
        reads += 1
        return live
    }

    func consume(idempotencyKey: String, creditID: String?) async throws -> ResetOutcome {
        consumes.append((idempotencyKey, creditID))
        onConsume?(idempotencyKey)
        let result = consumeResults.isEmpty ? .success(.reset) : consumeResults.removeFirst()
        return try result.get()
    }
}

enum Banked {
    static let start = T.date(2026, 11, 4, 12)

    static func live(used: Double, resetIn hours: Double, available: Int, now: Date) -> CodexAccountSnapshot {
        let end = now.addingTimeInterval(hours * 3_600)
        let credits = (0..<available).map {
            ResetCredit(id: "credit-\($0)", status: "available", expiresAt: now.addingTimeInterval(Double(10 - $0) * 86_400))
        }
        return CodexAccountSnapshot(
            weekly: SourceReading(usedFraction: used, window: .fixed(end: end, length: T.week), observedAt: now, source: "Codex app-server"),
            availableResets: available, credits: credits, plan: "prolite")
    }

    static func cached(used: Double, now: Date, resetIn hours: Double = 48) -> UsageSnapshot {
        UsageSnapshot(usedFraction: used, window: .fixed(end: now.addingTimeInterval(hours * 3_600), length: T.week),
                      source: "Codex rollouts", observedAt: now.addingTimeInterval(-3_600), fetchedAt: now)
    }

    static func settings(_ mode: BankedResetMode, cooldownHours: Double = 24, minHoursToReset: Double = 12) -> BankedResetSettings {
        var s = BankedResetSettings(mode: mode)
        s.cooldownHours = cooldownHours
        s.minHoursToReset = minHoursToReset
        return s
    }

    static func controller(_ settings: BankedResetSettings, client: FakeResetClient, clock: TestClock,
                           store: BankedResetStore = BankedResetStore(url: nil)) -> BankedResetController {
        BankedResetController(subscriptionID: "codex", settings: settings, client: client, store: store, clock: { clock.now })
    }

    static func confirmLow(_ controller: BankedResetController, clock: TestClock, cached: UsageSnapshot) async
        -> [BankedResetController.Event] {
        _ = await controller.evaluate(cached: cached)
        clock.advance(BankedResetPolicy.confirmationGap + 5)
        return await controller.evaluate(cached: cached).events
    }

    static func usedResets(_ events: [BankedResetController.Event]) -> Int {
        events.filter { if case .used = $0 { true } else { false } }.count
    }
}

struct BankedResetControllerTests {
    @Test func offModeNeverTalksToCodex() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now))
        let c = Banked.controller(Banked.settings(.off), client: client, clock: clock)
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.reads == 0)
    }

    @Test func autoSpendsOnlyAfterTwoConfirmedLowReadings() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.98, resetIn: 48, available: 2, now: clock.now))
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock)
        let first = await c.evaluate(cached: Banked.cached(used: 0.98, now: clock.now))
        #expect(Banked.usedResets(first.events) == 0 && first.followUp != nil)
        #expect(await client.consumes.isEmpty)
        clock.advance(BankedResetPolicy.confirmationGap + 5)
        let second = await c.evaluate(cached: Banked.cached(used: 0.98, now: clock.now))
        #expect(second.events.contains(.used(.reset, manual: false)))
        let consumes = await client.consumes
        #expect(consumes.count == 1 && consumes[0].creditID == "credit-1")
        #expect(second.events.contains { if case .checked(_, true) = $0 { true } else { false } })
    }

    @Test func aGlitchThatRecoversBeforeConfirmationSpendsNothing() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now))
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock)
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        await client.set(Banked.live(used: 0.40, resetIn: 48, available: 2, now: clock.now))
        clock.advance(BankedResetPolicy.confirmationGap + 5)
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.isEmpty)
    }

    @Test func cooldownStopsASecondSpendWithinADayEvenIfReportingStaysLow() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 3, now: clock.now))
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock)
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.count == 1)

        for hours in [2.0, 8, 20, 23.5] {
            clock.advance(hours * 3_600 - clock.now.timeIntervalSince(Banked.start))
            await client.set(Banked.live(used: 0.99, resetIn: 150, available: 2, now: clock.now))
            _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        }
        #expect(await client.consumes.count == 1)

        clock.advance(25 * 3_600 - clock.now.timeIntervalSince(Banked.start))
        await client.set(Banked.live(used: 0.99, resetIn: 150, available: 2, now: clock.now))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        #expect(await client.consumes.count == 2)
    }

    @Test func onlyOneAutomaticAttemptPerWindow() async {
        let clock = TestClock(Banked.start)
        let end = Banked.start.addingTimeInterval(100 * 3_600)
        func live(_ now: Date) -> CodexAccountSnapshot {
            var l = Banked.live(used: 0.99, resetIn: 0, available: 2, now: now)
            l.weekly?.window = .fixed(end: end, length: T.week)
            return l
        }
        let client = FakeResetClient(live: live(clock.now))
        await client.queue([.success(.nothingToReset)])
        let c = Banked.controller(Banked.settings(.auto, cooldownHours: 1), client: client, clock: clock)
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        clock.advance(3 * 3_600)
        await client.set(live(clock.now))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.count == 1)
    }

    @Test func noSpendWhenTheWeekResetsSoonOrNothingIsBanked() async {
        let clock = TestClock(Banked.start)
        let soon = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 6, available: 2, now: clock.now))
        _ = await Banked.confirmLow(Banked.controller(Banked.settings(.auto), client: soon, clock: clock), clock: clock,
                                    cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await soon.consumes.isEmpty)
        let none = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 0, now: clock.now))
        _ = await Banked.confirmLow(Banked.controller(Banked.settings(.auto), client: none, clock: clock), clock: clock,
                                    cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await none.consumes.isEmpty)
    }

    @Test func aTransportFailureIsRetriedWithTheSameKey() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now))
        await client.queue([.failure(.timedOut), .success(.alreadyRedeemed)])
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock)
        let events = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(events.contains { if case .failed = $0 { true } else { false } })
        clock.advance(300)
        let retry = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        let consumes = await client.consumes
        #expect(consumes.count == 2 && consumes[0].key == consumes[1].key)
        #expect(retry.events.contains(.used(.alreadyRedeemed, manual: false)))
    }

    @Test func notifyModeTellsOncePerWindowAndNeverSpends() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 1, now: clock.now))
        let c = Banked.controller(Banked.settings(.notify), client: client, clock: clock)
        let events = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(events.contains { if case .shouldUse = $0 { true } else { false } })
        clock.advance(BankedResetPolicy.hintRecheck + 5)
        let again = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(!again.contains { if case .shouldUse = $0 { true } else { false } })
        #expect(await client.consumes.isEmpty)
    }

    @Test func theAttemptIsOnDiskBeforeCodexIsAsked() async throws {
        let home = try TempHome()
        let file = home.path("ringbar-state.json")
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 1, now: clock.now))
        let seenOnDisk = LockedFlag()
        await client.setOnConsume { key in
            if let text = try? String(contentsOf: file, encoding: .utf8), text.contains(key) { seenOnDisk.set() }
        }
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: BankedResetStore(url: file))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(seenOnDisk.value)
    }

    @Test func cooldownSurvivesARestart() async throws {
        let home = try TempHome()
        let file = home.path("ringbar-state.json")
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now))
        _ = await Banked.confirmLow(Banked.controller(Banked.settings(.auto), client: client, clock: clock,
                                                      store: BankedResetStore(url: file)),
                                    clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        clock.advance(2 * 3_600)
        await client.set(Banked.live(used: 0.99, resetIn: 150, available: 1, now: clock.now))
        let restarted = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: BankedResetStore(url: file))
        _ = await Banked.confirmLow(restarted, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        #expect(await client.consumes.count == 1)
        #expect(await restarted.summary().cooldownUntil != nil)
    }

    @Test func anUnreadableStateFileNeverSpendsAutomatically() async throws {
        let home = try TempHome()
        let file = try home.write("ringbar-state.json", "{ not json")
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now))
        let store = BankedResetStore(url: file)
        #expect(!store.trusted)
        _ = await Banked.confirmLow(Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: store),
                                    clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.isEmpty)
    }

    @Test func manualUseSpendsOnceAndStartsTheCooldown() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.50, resetIn: 48, available: 2, now: clock.now))
        let c = Banked.controller(Banked.settings(.notify), client: client, clock: clock)
        let events = await c.useNow()
        #expect(events.contains(.used(.reset, manual: true)))
        #expect(await client.consumes.count == 1)
        #expect(await c.summary().cooldownUntil != nil)
    }

    @Test func staleHintsStillTriggerALiveCheckButEndedWindowsDoNot() {
        let now = Banked.start
        let s = Banked.settings(.auto)
        var stale = Banked.cached(used: 0.99, now: now)
        stale.observedAt = now.addingTimeInterval(-20 * 3_600)
        #expect(BankedResetPolicy.hint(stale, settings: s, now: now))
        let ended = Banked.cached(used: 0.99, now: now, resetIn: -1)
        #expect(!BankedResetPolicy.hint(ended, settings: s, now: now))
        #expect(!BankedResetPolicy.hint(Banked.cached(used: 0.90, now: now), settings: s, now: now))
    }
}

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.withLock { flag = true } }
    var value: Bool { lock.withLock { flag } }
}

struct AppServerClientTests {
    static let readReply = #"{"rateLimits":{"limitId":"codex","limitName":null,"planType":"prolite","primary":{"usedPercent":97,"windowDurationMins":10080,"resetsAt":1793892648},"secondary":null},"rateLimitsByLimitId":{"codex":{"limitId":"codex","planType":"prolite","primary":{"usedPercent":97,"windowDurationMins":10080,"resetsAt":1793892648},"secondary":null}},"rateLimitResetCredits":{"availableCount":2,"credits":[{"id":"late","resetType":"codexRateLimits","status":"available","grantedAt":1790000000,"expiresAt":1799000000,"title":null,"description":null},{"id":"soon","resetType":"codexRateLimits","status":"available","grantedAt":1790000000,"expiresAt":1795000000},{"id":"gone","resetType":"codexRateLimits","status":"redeemed","grantedAt":1790000000,"expiresAt":1794000000}]}}"#

    @Test func parsesTheReadReply() throws {
        let snap = try AppServerWire.snapshot(from: Data(Self.readReply.utf8), observedAt: Date(timeIntervalSince1970: 1_793_538_000))
        #expect(snap.weekly?.usedFraction == 0.97 && snap.weekly?.window?.end == Date(timeIntervalSince1970: 1_793_892_648))
        #expect(snap.availableResets == 2 && snap.plan == "prolite")
        #expect(snap.soonestAvailableCredit?.id == "soon")
    }

    func fakeCodex(_ home: TempHome, behaviour: String) throws -> (binary: URL, log: URL) {
        let log = home.path("fake-codex.log")
        let script = """
        #!/usr/bin/python3 -I
        import json, os, sys, time
        log = open(\(String(reflecting: log.path)), "a")
        log.write("CODEX_HOME=" + os.environ.get("CODEX_HOME", "") + "\\n")
        log.flush()
        behaviour = \(String(reflecting: behaviour))
        if behaviour == "exit":
            sys.exit(0)
        for line in sys.stdin:
            msg = json.loads(line)
            log.write(line)
            log.flush()
            method = msg.get("method")
            if behaviour == "hang":
                time.sleep(30)
            if method == "initialize":
                print(json.dumps({"id": msg["id"], "result": {"userAgent": "fake"}}), flush=True)
            elif method == "account/rateLimits/read":
                print(json.dumps({"method": "account/rateLimits/updated", "params": {}}), flush=True)
                print(json.dumps({"id": msg["id"], "result": json.loads(\(String(reflecting: Self.readReply)))}), flush=True)
            elif method == "account/rateLimitResetCredit/consume":
                print(json.dumps({"id": msg["id"], "result": {"outcome": "reset"}}), flush=True)
        """
        let binary = try home.write("bin/codex", script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        return (binary, log)
    }

    @Test func readsAndConsumesThroughARealProcess() async throws {
        let home = try TempHome()
        let (binary, log) = try fakeCodex(home, behaviour: "normal")
        let client = CodexAppServerClient(binary: binary, codexHome: home.path(".codex"), timeout: 10)
        let snap = try await client.read()
        #expect(snap.availableResets == 2)
        #expect(try await client.consume(idempotencyKey: "key-1", creditID: "soon") == .reset)
        let text = try String(contentsOf: log, encoding: .utf8)
        #expect(text.contains("CODEX_HOME=\(home.path(".codex").path)"))
        #expect(text.contains(#""idempotencyKey":"key-1""#) && text.contains(#""creditId":"soon""#))
        #expect(text.contains(#""method":"initialize""#) && text.contains(#""method":"initialized""#))
    }

    @Test func aHungServerTimesOut() async throws {
        let home = try TempHome()
        let (binary, _) = try fakeCodex(home, behaviour: "hang")
        let client = CodexAppServerClient(binary: binary, codexHome: home.path(".codex"), timeout: 1.5)
        await #expect(throws: AppServerError.timedOut) { _ = try await client.read() }
    }

    @Test func anEarlyExitIsReported() async throws {
        let home = try TempHome()
        let (binary, _) = try fakeCodex(home, behaviour: "exit")
        let client = CodexAppServerClient(binary: binary, codexHome: home.path(".codex"), timeout: 5)
        await #expect(throws: AppServerError.closed) { _ = try await client.read() }
    }
}

actor GatedResetClient: BankedResetClient {
    let live: CodexAccountSnapshot
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var open = false
    private(set) var reads = 0
    private(set) var consumes = 0

    init(live: CodexAccountSnapshot) { self.live = live }

    func release() {
        open = true
        waiters.forEach { $0.resume() }
        waiters = []
    }

    func read() async throws -> CodexAccountSnapshot {
        reads += 1
        if !open { await withCheckedContinuation { waiters.append($0) } }
        return live
    }

    func consume(idempotencyKey: String, creditID: String?) async throws -> ResetOutcome {
        consumes += 1
        return .reset
    }
}

struct BankedResetReviewTests {
    @Test func controllersSharingAStoreNeverOverlap() async {
        let clock = TestClock(Banked.start)
        let client = GatedResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now))
        let store = BankedResetStore(url: nil)
        let old = BankedResetController(subscriptionID: "codex", settings: Banked.settings(.auto), client: client,
                                        store: store, clock: { clock.now })
        let replacement = BankedResetController(subscriptionID: "codex", settings: Banked.settings(.auto), client: client,
                                                store: store, clock: { clock.now })
        let running = Task { await old.evaluate(cached: Banked.cached(used: 0.99, now: clock.now)) }
        for _ in 0..<50 where await client.reads == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        let skipped = await replacement.evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(skipped.events.isEmpty && skipped.followUp == nil)
        #expect(await replacement.useNow() == [.failed("a banked reset check is already running")])
        await client.release()
        _ = await running.value
        #expect(await client.reads == 1)
    }

    @Test func notifyModeNeverRetriesAnUnfinishedAutomaticSpend() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now))
        await client.queue([.failure(.timedOut)])
        let store = BankedResetStore(url: nil)
        _ = await Banked.confirmLow(Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: store),
                                    clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.count == 1)
        clock.advance(300)
        _ = await Banked.controller(Banked.settings(.notify), client: client, clock: clock, store: store)
            .evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.count == 1)
    }

    @Test func anUnreadableStateFileIsLeftAlone() async throws {
        let home = try TempHome()
        let file = try home.write("ringbar-state.json", "{ not json")
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now))
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: BankedResetStore(url: file))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await c.useNow().contains { if case .failed = $0 { true } else { false } })
        #expect(try String(contentsOf: file, encoding: .utf8) == "{ not json")
        #expect(await client.consumes.isEmpty)
        #expect(await c.summary().lastError?.contains("ringbar-state.json") == true)
    }

    @Test func noExtraLiveReadsWhileCoolingDown() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 3, now: clock.now))
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock)
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        let readsAfterSpend = await client.reads
        for _ in 0..<12 {
            clock.advance(BankedResetPolicy.hintRecheck + 5)
            _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        }
        #expect(await client.reads == readsAfterSpend)
    }
}
