import Darwin
import Foundation
import Testing
@testable import RingBarCore

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var wall: Date
    private var monotonic: TimeInterval = 1_000
    private var boot = "boot-1"

    init(_ start: Date) { wall = start }

    var now: Date { lock.withLock { wall } }

    var reading: SpendClock.Reading { lock.withLock { SpendClock.Reading(wall: wall, monotonic: monotonic, boot: boot) } }

    var spendClock: SpendClock { SpendClock { self.reading } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock {
            wall = wall.addingTimeInterval(seconds)
            monotonic += seconds
        }
    }

    func jumpWall(_ seconds: TimeInterval) { lock.withLock { wall = wall.addingTimeInterval(seconds) } }

    func reboot(after seconds: TimeInterval) {
        lock.withLock {
            wall = wall.addingTimeInterval(seconds)
            monotonic = 5
            boot = UUID().uuidString
        }
    }
}

actor FakeResetClient: BankedResetClient {
    var live: CodexAccountSnapshot
    let clock: TestClock
    var consumeResults: [Result<ResetOutcome, AppServerError>] = []
    var onConsume: (@Sendable (String) -> Void)?
    private(set) var reads = 0
    private(set) var consumes: [(key: String, creditID: String?)] = []

    init(live: CodexAccountSnapshot, clock: TestClock) {
        self.live = live
        self.clock = clock
    }

    func set(_ live: CodexAccountSnapshot) { self.live = live }
    func queue(_ results: [Result<ResetOutcome, AppServerError>]) { consumeResults = results }
    func setOnConsume(_ hook: @escaping @Sendable (String) -> Void) { onConsume = hook }

    func read() async throws -> CodexAccountSnapshot {
        reads += 1
        var stamped = live
        stamped.weekly?.observedAt = clock.now
        return stamped
    }

    func consume(idempotencyKey: String, creditID: String?, permit: SendPermit) async throws -> ResetOutcome {
        onConsume?(idempotencyKey)
        try permit.whileAllowed {}
        consumes.append((idempotencyKey, creditID))
        let result = consumeResults.isEmpty ? .success(.reset) : consumeResults.removeFirst()
        return try result.get()
    }
}

enum Banked {
    static let start = T.date(2026, 11, 4, 12)
    static let account = "/test-home/.codex"

    static func live(used: Double, end: Date, available: Int, now: Date) -> CodexAccountSnapshot {
        let credits = (0..<available).map {
            ResetCredit(id: "credit-\($0)", status: "available", expiresAt: now.addingTimeInterval(Double(10 - $0) * 86_400))
        }
        return CodexAccountSnapshot(
            weekly: SourceReading(usedFraction: used, window: .fixed(end: end, length: T.week), observedAt: now, source: "Codex app-server"),
            availableResets: available, credits: credits, plan: "prolite")
    }

    static func live(used: Double, resetIn hours: Double, available: Int, now: Date) -> CodexAccountSnapshot {
        live(used: used, end: now.addingTimeInterval(hours * 3_600), available: available, now: now)
    }

    static func cached(used: Double, now: Date, resetIn hours: Double = 48) -> UsageSnapshot {
        cached(used: used, now: now, end: now.addingTimeInterval(hours * 3_600))
    }

    static func cached(used: Double, now: Date, end: Date) -> UsageSnapshot {
        UsageSnapshot(usedFraction: used, window: .fixed(end: end, length: T.week),
                      source: "Codex rollouts", observedAt: now.addingTimeInterval(-3_600), fetchedAt: now)
    }

    static func settings(_ mode: BankedResetMode, cooldownHours: Double = 24, minHoursToReset: Double = 12) -> BankedResetSettings {
        var s = BankedResetSettings(mode: mode)
        s.cooldownHours = cooldownHours
        s.minHoursToReset = minHoursToReset
        return s
    }

    static func ready(_ store: BankedResetStore = BankedResetStore(url: nil), clock: TestClock) async -> BankedResetStore {
        _ = await store.load(account: account)
        try? await store.save(BankedResetState(hold: SpendHold(reason: .noHistory, counted: 30 * 86_400, anchor: clock.reading)),
                              account: account)
        return store
    }

    static func controller(_ settings: BankedResetSettings, client: any BankedResetClient, clock: TestClock,
                           store: BankedResetStore = BankedResetStore(url: nil), id: String = "codex") -> BankedResetController {
        BankedResetController(subscriptionID: id, account: account, settings: settings, client: client, store: store,
                              clock: clock.spendClock)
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

    static func failed(_ events: [BankedResetController.Event]) -> Bool {
        events.contains { if case .failed = $0 { true } else { false } }
    }
}

struct BankedResetControllerTests {
    @Test func offModeNeverTalksToCodex() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.off), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.reads == 0)
    }

    @Test func autoSpendsOnlyAfterTwoConfirmedLowReadings() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.98, resetIn: 48, available: 2, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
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
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        await client.set(Banked.live(used: 0.40, resetIn: 48, available: 2, now: clock.now))
        clock.advance(BankedResetPolicy.confirmationGap + 5)
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.isEmpty)
    }

    @Test func cooldownStopsASecondSpendWithinADayEvenIfReportingStaysLow() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 3, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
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
        let client = FakeResetClient(live: Banked.live(used: 0.99, end: end, available: 2, now: clock.now), clock: clock)
        await client.queue([.success(.nothingToReset)])
        let c = Banked.controller(Banked.settings(.auto, cooldownHours: 1), client: client, clock: clock,
                                  store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        clock.advance(3 * 3_600)
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.count == 1)
    }

    @Test func noSpendWhenTheWeekResetsSoonOrNothingIsBanked() async {
        let clock = TestClock(Banked.start)
        let soon = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 6, available: 2, now: clock.now), clock: clock)
        _ = await Banked.confirmLow(Banked.controller(Banked.settings(.auto), client: soon, clock: clock,
                                                      store: await Banked.ready(clock: clock)),
                                    clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await soon.consumes.isEmpty)
        let none = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 0, now: clock.now), clock: clock)
        _ = await Banked.confirmLow(Banked.controller(Banked.settings(.auto), client: none, clock: clock,
                                                      store: await Banked.ready(clock: clock)),
                                    clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await none.consumes.isEmpty)
    }

    @Test func aTransportFailureIsRetriedWithTheSameKey() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now), clock: clock)
        await client.queue([.failure(.timedOut), .success(.alreadyRedeemed)])
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        let events = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(Banked.failed(events))
        clock.advance(300)
        let retry = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        let consumes = await client.consumes
        #expect(consumes.count == 2 && consumes[0].key == consumes[1].key && consumes[0].creditID == consumes[1].creditID)
        #expect(retry.events.contains(.used(.alreadyRedeemed, manual: false)))
    }

    @Test func notifyModeTellsOncePerWindowAndNeverSpends() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 1, now: clock.now), clock: clock)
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
        let file = home.path("banked-resets.json")
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 1, now: clock.now), clock: clock)
        let seenOnDisk = LockedFlag()
        await client.setOnConsume { key in
            if let text = try? String(contentsOf: file, encoding: .utf8), text.contains(key) { seenOnDisk.set() }
        }
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock,
                                  store: await Banked.ready(BankedResetStore(url: file), clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(seenOnDisk.value)
    }

    @Test func cooldownSurvivesARestart() async throws {
        let home = try TempHome()
        let file = home.path("banked-resets.json")
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now), clock: clock)
        _ = await Banked.confirmLow(Banked.controller(Banked.settings(.auto), client: client, clock: clock,
                                                      store: await Banked.ready(BankedResetStore(url: file), clock: clock)),
                                    clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.count == 1)
        clock.advance(2 * 3_600)
        await client.set(Banked.live(used: 0.99, resetIn: 150, available: 1, now: clock.now))
        let restarted = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: BankedResetStore(url: file))
        _ = await Banked.confirmLow(restarted, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        #expect(await client.consumes.count == 1)
        let summary = await restarted.summary()
        #expect(summary.holdReason == .spent && summary.holdUntil != nil)
    }

    @Test func anUnreadableStateFileNeverSpendsAutomatically() async throws {
        let home = try TempHome()
        let file = try home.write("banked-resets.json", "{ not json")
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now), clock: clock)
        let store = BankedResetStore(url: file)
        guard case .unreadable = await store.load(account: Banked.account) else {
            Issue.record("expected an unreadable store")
            return
        }
        _ = await Banked.confirmLow(Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: store),
                                    clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.isEmpty)
        #expect(await client.reads == 0)
    }

    @Test func manualUseSpendsOnceAndStartsTheCooldown() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.50, resetIn: 48, available: 2, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        let events = await c.useNow()
        #expect(events.contains(.used(.reset, manual: true)))
        #expect(await client.consumes.count == 1)
        let summary = await c.summary()
        #expect(summary.holdReason == .spent)
        #expect(summary.holdUntil.map { abs($0.timeIntervalSince(clock.now) - 24 * 3_600) < 60 } == true)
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
    static let observed = Date(timeIntervalSince1970: 1_793_538_000)

    @Test func parsesTheReadReply() throws {
        let snap = try AppServerWire.snapshot(from: Data(Self.readReply.utf8), observedAt: Self.observed)
        #expect(snap.weekly?.usedFraction == 0.97 && snap.weekly?.window?.end == Date(timeIntervalSince1970: 1_793_892_648))
        #expect(snap.availableResets == 2 && snap.plan == "prolite" && snap.weeklyProblem == nil)
        #expect(snap.soonestAvailableCredit?.id == "soon")
    }

    @Test func implausibleReadingsAreRejectedNotTurnedIntoEligibility() throws {
        let huge = Self.readReply.replacingOccurrences(of: #""usedPercent":97"#, with: #""usedPercent":9999"#)
        let farFuture = Self.readReply.replacingOccurrences(of: "1793892648", with: "2109000000")
        for reply in [huge, farFuture] {
            let snap = try AppServerWire.snapshot(from: Data(reply.utf8), observedAt: Self.observed)
            #expect(snap.weekly == nil && snap.weeklyProblem != nil)
            var state = BankedResetState()
            let now = SpendClock.Reading(wall: Self.observed, monotonic: 0, boot: "boot")
            #expect(BankedResetPolicy.decide(live: snap, state: &state, settings: Banked.settings(.auto), now: now)
                    != .consume(creditID: "soon"))
        }
    }

    func fakeCodex(_ home: TempHome, behaviour: String) throws -> (binary: URL, log: URL) {
        let log = home.path("fake-codex.log")
        let script = """
        #!/usr/bin/python3 -I
        import json, os, signal, subprocess, sys, time
        log = open(\(String(reflecting: log.path)), "a")
        log.write("CODEX_HOME=" + os.environ.get("CODEX_HOME", "") + "\\n")
        log.write("PID=%d\\n" % os.getpid())
        log.write("CWD=" + os.getcwd() + "\\n")
        log.flush()
        behaviour = \(String(reflecting: behaviour))
        if behaviour == "exit":
            sys.exit(0)
        if behaviour == "orphan":
            child = subprocess.Popen(["/bin/sleep", "30"])
            log.write("CHILD=%d\\n" % child.pid)
            log.flush()
            os._exit(0)
        if behaviour == "stubborn":
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
        for line in sys.stdin:
            msg = json.loads(line)
            log.write(line)
            log.flush()
            method = msg.get("method")
            if behaviour in ("hang", "stubborn"):
                time.sleep(30)
            if behaviour == "slowinit" and method == "initialize":
                time.sleep(1.0)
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

    func loggedPID(_ log: URL, _ key: String) throws -> pid_t? {
        try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
            .first { $0.hasPrefix(key + "=") }.flatMap { pid_t($0.dropFirst(key.count + 1)) }
    }

    func isGone(_ pid: pid_t) async -> Bool {
        for _ in 0..<40 {
            if kill(pid, 0) != 0 && errno == ESRCH { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    @Test func refusesAnUnrelatedRealDirectoryNamedCodex() async throws {
        let personal = try TempHome()
        let other = try TempHome()
        let (binary, log) = try fakeCodex(personal, behaviour: "normal")
        let client = CodexAppServerClient(binary: binary, codexHome: other.path(".codex"), personalHome: personal.url)
        await #expect(throws: AppServerError.self) { try await client.read() }
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }

    @Test func refusesToSpawnAfterTheCodexHomeIsRedirected() async throws {
        let home = try TempHome()
        let target = try TempHome()
        let (binary, log) = try fakeCodex(home, behaviour: "normal")
        let codexHome = home.path(".codex")
        let client = CodexAppServerClient(binary: binary, codexHome: codexHome, personalHome: home.url)
        try FileManager.default.removeItem(at: codexHome)
        try home.symlink(".codex", to: target.path(".codex").path)

        await #expect(throws: AppServerError.launchFailed("the Codex home or executable is outside the personal account boundary")) {
            try await client.read()
        }
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }

    @Test func readsAndConsumesThroughARealProcess() async throws {
        let home = try TempHome()
        let (binary, log) = try fakeCodex(home, behaviour: "normal")
        let client = CodexAppServerClient(binary: binary, codexHome: home.path(".codex"), personalHome: home.url, timeout: 10,
                                          clock: { Banked.start })
        let environment = CLIRunner.environment(binary: binary, home: home.url)
        #expect(environment["HOME"] == home.url.path)
        #expect(environment["CFFIXED_USER_HOME"] == nil)
        let snap = try await client.read()
        #expect(snap.availableResets == 2)
        #expect(try await client.consume(idempotencyKey: "key-1", creditID: "soon", permit: SendPermit()) == .reset)
        let text = try String(contentsOf: log, encoding: .utf8)
        #expect(text.contains("CODEX_HOME=\(home.path(".codex").path)"))
        let cwd = text.split(separator: "\n").first { $0.hasPrefix("CWD=") }
        #expect(cwd?.hasSuffix("/\(home.url.lastPathComponent)/.codex") == true)
        #expect(text.contains(#""idempotencyKey":"key-1""#) && text.contains(#""creditId":"soon""#))
        #expect(text.contains(#""method":"initialize""#) && text.contains(#""method":"initialized""#))
    }

    @Test func aHungServerTimesOut() async throws {
        let home = try TempHome()
        let (binary, _) = try fakeCodex(home, behaviour: "hang")
        let client = CodexAppServerClient(binary: binary, codexHome: home.path(".codex"), personalHome: home.url, timeout: 1.5)
        await #expect(throws: AppServerError.timedOut) { _ = try await client.read() }
    }

    @Test func aServerThatIgnoresTerminateIsKilledAtTheDeadline() async throws {
        let home = try TempHome()
        let (binary, log) = try fakeCodex(home, behaviour: "stubborn")
        // Long enough for the server to start and write its log on a busy Mac.
        let client = CodexAppServerClient(binary: binary, codexHome: home.path(".codex"), personalHome: home.url, timeout: 4)
        let started = SuspendingClock().now
        await #expect(throws: AppServerError.timedOut) { _ = try await client.read() }
        // The server would sleep for 30 s. A busy Mac may need a while to deliver the kill.
        #expect(SuspendingClock().now - started < .seconds(15))
        let pid = try #require(try loggedPID(log, "PID"))
        #expect(await isGone(pid))
    }

    @Test func aDescendantHoldingTheOutputCannotStallTheExchange() async throws {
        let home = try TempHome()
        let (binary, log) = try fakeCodex(home, behaviour: "orphan")
        let client = CodexAppServerClient(binary: binary, codexHome: home.path(".codex"), personalHome: home.url, timeout: 20)
        let started = SuspendingClock().now
        await #expect(throws: AppServerError.closed) { _ = try await client.read() }
        #expect(SuspendingClock().now - started < .seconds(15))
        let child = try #require(try loggedPID(log, "CHILD"))
        #expect(await isGone(child))
    }

    @Test func cancellingTheTaskStopsTheExchange() async throws {
        let home = try TempHome()
        let (binary, _) = try fakeCodex(home, behaviour: "hang")
        let client = CodexAppServerClient(binary: binary, codexHome: home.path(".codex"), personalHome: home.url, timeout: 30)
        let started = SuspendingClock().now
        let task = Task { try await client.read() }
        try await Task.sleep(for: .milliseconds(500))
        task.cancel()
        await #expect(throws: AppServerError.cancelled) { _ = try await task.value }
        #expect(SuspendingClock().now - started < .seconds(15))
    }

    @Test func theConsumeRequestIsNeverWrittenOnceRevoked() async throws {
        let home = try TempHome()
        let (binary, log) = try fakeCodex(home, behaviour: "slowinit")
        let client = CodexAppServerClient(binary: binary, codexHome: home.path(".codex"), personalHome: home.url, timeout: 10)
        let permit = SendPermit()
        let task = Task { try await client.consume(idempotencyKey: "key-1", creditID: "soon", permit: permit) }
        try await Task.sleep(for: .milliseconds(300))
        permit.revoke()
        await #expect(throws: AppServerError.revoked) { _ = try await task.value }
        let text = try String(contentsOf: log, encoding: .utf8)
        #expect(text.contains(#""method":"initialize""#))
        #expect(!text.contains("account/rateLimitResetCredit/consume"))
    }

    @Test func anEarlyExitIsReported() async throws {
        let home = try TempHome()
        let (binary, _) = try fakeCodex(home, behaviour: "exit")
        let client = CodexAppServerClient(binary: binary, codexHome: home.path(".codex"), personalHome: home.url, timeout: 5)
        await #expect(throws: AppServerError.closed) { _ = try await client.read() }
    }
}

actor GatedResetClient: BankedResetClient {
    let live: CodexAccountSnapshot
    let clock: TestClock
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var open: Bool
    private(set) var reads = 0
    private(set) var consumes = 0

    init(live: CodexAccountSnapshot, clock: TestClock, open: Bool = false) {
        self.live = live
        self.clock = clock
        self.open = open
    }

    func close() { open = false }

    func release() {
        open = true
        waiters.forEach { $0.resume() }
        waiters = []
    }

    func read() async throws -> CodexAccountSnapshot {
        reads += 1
        if !open { await withCheckedContinuation { waiters.append($0) } }
        var stamped = live
        stamped.weekly?.observedAt = clock.now
        return stamped
    }

    func consume(idempotencyKey: String, creditID: String?, permit: SendPermit) async throws -> ResetOutcome {
        try permit.whileAllowed {}
        consumes += 1
        return .reset
    }
}

struct BankedResetReviewTests {
    @Test func controllersSharingAnAccountNeverOverlap() async {
        let clock = TestClock(Banked.start)
        let client = GatedResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now), clock: clock)
        let store = await Banked.ready(clock: clock)
        let old = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: store)
        let other = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: store, id: "codex-renamed")
        let running = Task { await old.evaluate(cached: Banked.cached(used: 0.99, now: clock.now)) }
        for _ in 0..<50 where await client.reads == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        let skipped = await other.evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(skipped.events.isEmpty && skipped.followUp == nil)
        #expect(await other.useNow() == [.failed("a banked reset check is already running")])
        await client.release()
        _ = await running.value
        #expect(await client.reads == 1)
    }

    @Test func notifyModeNeverRetriesAnUnfinishedAutomaticSpend() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now), clock: clock)
        await client.queue([.failure(.timedOut)])
        let store = await Banked.ready(clock: clock)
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
        let file = try home.write("banked-resets.json", "{ not json")
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: BankedResetStore(url: file))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(Banked.failed(await c.useNow()))
        #expect(try String(contentsOf: file, encoding: .utf8) == "{ not json")
        #expect(await client.consumes.isEmpty)
        #expect(await c.summary().lastError?.contains("banked-resets.json") == true)
    }

    @Test func noExtraLiveReadsWhileCoolingDown() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 3, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        let readsAfterSpend = await client.reads
        for _ in 0..<12 {
            clock.advance(BankedResetPolicy.hintRecheck + 5)
            _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        }
        #expect(await client.reads == readsAfterSpend)
    }
}

struct BankedResetSafetyTests {
    @Test func historyBelongsToTheAccountNotTheSubscription() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 3, now: clock.now), clock: clock)
        let store = await Banked.ready(clock: clock)
        _ = await Banked.confirmLow(Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: store),
                                    clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.count == 1)
        clock.advance(2 * 3_600)
        await client.set(Banked.live(used: 0.99, resetIn: 150, available: 2, now: clock.now))
        let renamed = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: store, id: "codex-renamed")
        _ = await Banked.confirmLow(renamed, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        #expect(await client.consumes.count == 1)
    }

    @Test func anotherProcessHoldingTheHistoryLockBlocksEverything() async throws {
        let home = try TempHome()
        let file = home.path("banked-resets.json")
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock,
                                  store: await Banked.ready(BankedResetStore(url: file), clock: clock))
        let otherProcess = BankedResetStore(url: file)
        #expect(await otherProcess.acquire())
        #expect(await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now)).events.isEmpty)
        #expect(await c.useNow() == [.failed("a banked reset check is already running")])
        #expect(await client.reads == 0)
        await otherProcess.release()
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.reads == 1)
    }

    @Test func firstUseArmsAFullHoldBeforeAnyAutomaticSpend() async {
        let clock = TestClock(Banked.start)
        let end = Banked.start.addingTimeInterval(100 * 3_600)
        let client = FakeResetClient(live: Banked.live(used: 0.99, end: end, available: 2, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock)
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(await client.consumes.isEmpty)
        #expect(await c.summary().holdReason == .noHistory)
        clock.advance(23 * 3_600)
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(await client.consumes.isEmpty)
        clock.advance(3_600)
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(await client.consumes.count == 1)
    }

    @Test func losingTheHistoryFileRestartsTheHold() async throws {
        let home = try TempHome()
        let file = home.path("banked-resets.json")
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 3, now: clock.now), clock: clock)
        _ = await Banked.confirmLow(Banked.controller(Banked.settings(.auto), client: client, clock: clock,
                                                      store: await Banked.ready(BankedResetStore(url: file), clock: clock)),
                                    clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.count == 1)
        try FileManager.default.removeItem(at: file)
        clock.advance(2 * 3_600)
        let end = clock.now.addingTimeInterval(150 * 3_600)
        await client.set(Banked.live(used: 0.99, end: end, available: 2, now: clock.now))
        let restarted = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: BankedResetStore(url: file))
        _ = await Banked.confirmLow(restarted, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(await client.consumes.count == 1)
        #expect(await restarted.summary().holdReason == .noHistory)
        clock.advance(24 * 3_600)
        _ = await Banked.confirmLow(restarted, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(await client.consumes.count == 2)
    }

    @Test func aHistoryFileWithoutThisAccountAlsoHolds() async throws {
        let home = try TempHome()
        let file = home.path("banked-resets.json")
        let clock = TestClock(Banked.start)
        let seeded = BankedResetStore(url: file)
        _ = await seeded.load(account: "/other/.codex")
        try await seeded.save(BankedResetState(hold: SpendHold(reason: .spent, counted: 40 * 86_400, anchor: clock.reading)),
                              account: "/other/.codex")
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: BankedResetStore(url: file))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.isEmpty)
        #expect(await c.summary().holdReason == .noHistory)
    }

    @Test func aRevokedControllerNeverSpends() async {
        let clock = TestClock(Banked.start)
        let client = GatedResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now), clock: clock, open: true)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        let low = Banked.cached(used: 0.99, now: clock.now)
        _ = await c.evaluate(cached: low)
        clock.advance(BankedResetPolicy.confirmationGap + 5)
        await client.close()
        let running = Task { await c.evaluate(cached: low) }
        for _ in 0..<50 where await client.reads < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        c.revoke()
        await client.release()
        _ = await running.value
        #expect(await client.consumes == 0)
        #expect(await c.evaluate(cached: low).events.isEmpty)
        #expect(Banked.failed(await c.useNow()))
        #expect(await client.consumes == 0)
    }

    @Test func aRetryIsDroppedWhenUsageHasRecovered() async {
        let clock = TestClock(Banked.start)
        let end = Banked.start.addingTimeInterval(48 * 3_600)
        let client = FakeResetClient(live: Banked.live(used: 0.99, end: end, available: 2, now: clock.now), clock: clock)
        await client.queue([.failure(.timedOut)])
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(await client.consumes.count == 1)
        await client.set(Banked.live(used: 0.40, end: end, available: 2, now: clock.now))
        clock.advance(300)
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(await client.consumes.count == 1)
        #expect(await c.summary().lastAttempt?.outcome == "not sent again: usage is no longer low")
    }

    @Test func aRetryThatFindsTheCreditRedeemedIsNotSentAgain() async {
        let clock = TestClock(Banked.start)
        let end = Banked.start.addingTimeInterval(48 * 3_600)
        let client = FakeResetClient(live: Banked.live(used: 0.99, end: end, available: 2, now: clock.now), clock: clock)
        await client.queue([.failure(.timedOut)])
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        var redeemed = Banked.live(used: 0.02, end: Banked.start.addingTimeInterval(7 * 86_400), available: 1, now: clock.now)
        redeemed.credits.append(ResetCredit(id: "credit-1", status: "redeemed", expiresAt: nil))
        await client.set(redeemed)
        clock.advance(300)
        let retry = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(retry.events.contains(.used(.alreadyRedeemed, manual: false)))
        #expect(await client.consumes.count == 1)
    }

    @Test func implausibleLiveUsageNeverSpends() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 1.5, resetIn: 48, available: 2, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.isEmpty)
        var state = BankedResetState()
        let live = Banked.live(used: 1.5, resetIn: 48, available: 2, now: clock.now)
        #expect(BankedResetPolicy.decide(live: live, state: &state, settings: Banked.settings(.auto), now: clock.reading)
                == .wait("usage value out of range"))
        let ended = Banked.live(used: 0.99, resetIn: -2, available: 2, now: clock.now)
        #expect(BankedResetPolicy.spendProblem(ended, now: clock.now) != nil)
    }

    @Test func theCooldownRunsFromTheLatestSend() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 3, now: clock.now), clock: clock)
        await client.queue([.failure(.timedOut), .success(.reset)])
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        clock.advance(55 * 60)
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.count == 2)

        clock.advance(24 * 3_600 + 10 * 60 - clock.now.timeIntervalSince(Banked.start))
        await client.set(Banked.live(used: 0.99, resetIn: 150, available: 2, now: clock.now))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        #expect(await client.consumes.count == 2)

        clock.advance(25 * 3_600 - clock.now.timeIntervalSince(Banked.start))
        await client.set(Banked.live(used: 0.99, resetIn: 150, available: 2, now: clock.now))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        #expect(await client.consumes.count == 3)
    }

    @Test func movingTheClockForwardDoesNotShortenTheHold() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 3, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.count == 1)
        clock.jumpWall(30 * 3_600)
        await client.set(Banked.live(used: 0.99, resetIn: 150, available: 2, now: clock.now))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        #expect(await client.consumes.count == 1)
        #expect(await c.summary().holdUntil != nil)
    }

    @Test func timeWhileTheMacWasOffDoesNotCount() async throws {
        let home = try TempHome()
        let file = home.path("banked-resets.json")
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 3, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock,
                                  store: await Banked.ready(BankedResetStore(url: file), clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        clock.advance(10 * 3_600)
        _ = await c.evaluate(cached: nil)
        clock.reboot(after: 20 * 3_600)
        let end = clock.now.addingTimeInterval(150 * 3_600)
        await client.set(Banked.live(used: 0.99, end: end, available: 2, now: clock.now))
        let afterBoot = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: BankedResetStore(url: file))
        _ = await Banked.confirmLow(afterBoot, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(await client.consumes.count == 1)
        clock.advance(14 * 3_600 + 5 * 60)
        _ = await Banked.confirmLow(afterBoot, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(await client.consumes.count == 2)
    }

    @Test func notifyModeStopsCheckingOnceItHasNotified() async {
        let clock = TestClock(Banked.start)
        let end = Banked.start.addingTimeInterval(48 * 3_600)
        let client = FakeResetClient(live: Banked.live(used: 0.99, end: end, available: 1, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.notify), client: client, clock: clock)
        let events = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(events.contains { if case .shouldUse = $0 { true } else { false } })
        let reads = await client.reads
        for _ in 0..<15 {
            clock.advance(BankedResetPolicy.confirmationGap + 10)
            #expect(await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, end: end)).followUp == nil)
        }
        #expect(await client.reads == reads)
    }

    @Test func manualUseClearsAPendingConfirmation() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await c.summary().confirming)
        #expect(await c.useNow().contains(.used(.reset, manual: true)))
        #expect(await !c.summary().confirming)
    }

    @Test func twoSubscriptionsCannotAutomateOneAccount() throws {
        let home = try TempHome()
        var a = T.sub("a", provider: .codex)
        a.bankedResets = BankedResetSettings(mode: .auto)
        var b = T.sub("b", provider: .codex)
        b.bankedResets = BankedResetSettings(mode: .notify)
        let messages = ConfigValidator.validate(T.config([a, b]), home: home.url).filter(\.isError).map(\.message)
        #expect(messages.contains { $0.contains("same Codex account") })
        b.bankedResets = BankedResetSettings(mode: .off)
        #expect(!ConfigValidator.validate(T.config([a, b]), home: home.url).contains { $0.message.contains("same Codex account") })
    }
}

struct BankedResetTimingTests {
    static func expiredHold(_ clock: TestClock) -> BankedResetState {
        BankedResetState(hold: SpendHold(reason: .noHistory, counted: 30 * 86_400, anchor: clock.reading))
    }

    @Test func revokingDuringTheHandshakeSendsNothing() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        await client.setOnConsume { _ in c.revoke() }
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.isEmpty)
        #expect(await c.summary().lastAttempt?.outcome == "not sent: banked reset settings changed")
    }

    @Test func aLongPauseBeforeTheRequestDoesNotEatTheHold() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 3, now: clock.now), clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        await client.setOnConsume { _ in clock.advance(10 * 3_600) }
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(await client.consumes.count == 1)
        await client.setOnConsume { _ in }
        let sent = clock.now
        clock.advance(20 * 3_600)
        await client.set(Banked.live(used: 0.99, resetIn: 150, available: 2, now: clock.now))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        #expect(await client.consumes.count == 1)
        clock.advance(24 * 3_600 + 10 * 60 - clock.now.timeIntervalSince(sent))
        await client.set(Banked.live(used: 0.99, resetIn: 150, available: 2, now: clock.now))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        #expect(await client.consumes.count == 2)
    }

    @Test func aSlowRedemptionHoldsFromWhenItSettles() async {
        let clock = TestClock(Banked.start)
        let end = Banked.start.addingTimeInterval(48 * 3_600)
        let client = FakeResetClient(live: Banked.live(used: 0.99, end: end, available: 2, now: clock.now), clock: clock)
        await client.queue([.failure(.timedOut)])
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        var redeeming = Banked.live(used: 0.99, end: end, available: 2, now: clock.now)
        redeeming.credits[1].status = "redeeming"
        await client.set(redeeming)
        clock.advance(300)
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        clock.advance(6 * 3_600)
        var redeemed = Banked.live(used: 0.02, end: clock.now.addingTimeInterval(7 * 86_400 - 60), available: 1, now: clock.now)
        redeemed.credits.append(ResetCredit(id: "credit-1", status: "redeemed", expiresAt: nil))
        await client.set(redeemed)
        let settled = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(settled.events.contains(.used(.alreadyRedeemed, manual: false)))
        let settledAt = clock.now
        clock.advance(20 * 3_600)
        await client.set(Banked.live(used: 0.99, resetIn: 150, available: 1, now: clock.now))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        #expect(await client.consumes.count == 1)
        clock.advance(24 * 3_600 + 10 * 60 - clock.now.timeIntervalSince(settledAt))
        await client.set(Banked.live(used: 0.99, resetIn: 150, available: 1, now: clock.now))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        #expect(await client.consumes.count == 2)
    }

    @Test func aForwardClockJumpCannotShortenTheConfirmation() {
        let clock = TestClock(Banked.start)
        var state = Self.expiredHold(clock)
        let s = Banked.settings(.auto)
        let end = Banked.start.addingTimeInterval(48 * 3_600)
        #expect(BankedResetPolicy.decide(live: Banked.live(used: 0.99, end: end, available: 2, now: clock.now), state: &state,
                                         settings: s, now: clock.reading) == .wait("confirming the low reading"))
        clock.advance(5)
        clock.jumpWall(3_600)
        #expect(BankedResetPolicy.decide(live: Banked.live(used: 0.99, end: end, available: 2, now: clock.now), state: &state,
                                         settings: s, now: clock.reading) == .wait("confirming the low reading"))
        clock.advance(BankedResetPolicy.confirmationGap)
        #expect(BankedResetPolicy.decide(live: Banked.live(used: 0.99, end: end, available: 2, now: clock.now), state: &state,
                                         settings: s, now: clock.reading) == .consume(creditID: "credit-1"))
    }

    @Test func aBackwardClockJumpDoesNotStallSettlement() async {
        let clock = TestClock(Banked.start)
        let client = FakeResetClient(live: Banked.live(used: 0.99, resetIn: 48, available: 2, now: clock.now), clock: clock)
        await client.queue([.failure(.timedOut), .success(.alreadyRedeemed)])
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now))
        clock.jumpWall(-6 * 3_600)
        clock.advance(300)
        let retry = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now))
        #expect(retry.events.contains(.used(.alreadyRedeemed, manual: false)))
        #expect(await client.consumes.count == 2)
    }

    @Test func aLostReplyToTheLastRetryIsStillReconciled() async {
        let clock = TestClock(Banked.start)
        let end = Banked.start.addingTimeInterval(48 * 3_600)
        let client = FakeResetClient(live: Banked.live(used: 0.99, end: end, available: 2, now: clock.now), clock: clock)
        await client.queue([.failure(.timedOut), .failure(.timedOut), .failure(.timedOut)])
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        for _ in 0..<2 {
            clock.advance(300)
            _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        }
        #expect(await client.consumes.count == 3)
        var redeemed = Banked.live(used: 0.02, end: clock.now.addingTimeInterval(7 * 86_400 - 60), available: 1, now: clock.now)
        redeemed.credits.append(ResetCredit(id: "credit-1", status: "redeemed", expiresAt: nil))
        await client.set(redeemed)
        clock.advance(300)
        let settled = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(settled.events.contains(.used(.alreadyRedeemed, manual: false)))
        #expect(await client.consumes.count == 3)
    }

    @Test func retriesStopAnHourAfterTheFirstSend() async {
        let clock = TestClock(Banked.start)
        let end = Banked.start.addingTimeInterval(48 * 3_600)
        let client = FakeResetClient(live: Banked.live(used: 0.99, end: end, available: 2, now: clock.now), clock: clock)
        await client.queue([.failure(.timedOut), .failure(.timedOut), .success(.reset)])
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        clock.advance(59 * 60)
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        clock.advance(59 * 60)
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(await client.consumes.count == 2)
        #expect(await c.summary().lastAttempt?.outcome == "unconfirmed: Codex never answered")
    }

    @Test func aCreditStillRedeemingIsNeverAbandoned() async {
        let clock = TestClock(Banked.start)
        let end = Banked.start.addingTimeInterval(48 * 3_600)
        let client = FakeResetClient(live: Banked.live(used: 0.99, end: end, available: 2, now: clock.now), clock: clock)
        await client.queue([.failure(.timedOut)])
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        for hours in [30.0, 55] {
            clock.advance(hours * 3_600 - clock.now.timeIntervalSince(Banked.start))
            var stuck = Banked.live(used: 0.99, resetIn: 150, available: 2, now: clock.now)
            stuck.credits[1].status = "redeeming"
            await client.set(stuck)
            _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        }
        clock.reboot(after: 3_600)
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, resetIn: 150))
        #expect(await client.consumes.count == 1)
        #expect(await c.summary().lastAttempt?.finished == false)
    }

    @Test func aRedemptionOnceSeenSurvivesAReplyWithoutTheCredit() async throws {
        let home = try TempHome()
        let file = home.path("banked-resets.json")
        let clock = TestClock(Banked.start)
        let end = Banked.start.addingTimeInterval(48 * 3_600)
        let client = FakeResetClient(live: Banked.live(used: 0.99, end: end, available: 2, now: clock.now), clock: clock)
        await client.queue([.failure(.timedOut)])
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock,
                                  store: await Banked.ready(BankedResetStore(url: file), clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        var redeeming = Banked.live(used: 0.99, end: end, available: 2, now: clock.now)
        redeeming.credits[1].status = "redeeming"
        await client.set(redeeming)
        clock.advance(300)
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, end: end))

        let restarted = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: BankedResetStore(url: file))
        clock.advance(2 * 3_600)
        var missing = Banked.live(used: 0.99, end: end, available: 1, now: clock.now)
        missing.credits.removeAll { $0.id == "credit-1" }
        await client.set(missing)
        _ = await restarted.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(await restarted.summary().lastAttempt?.finished == false)

        clock.advance(BankedResetPolicy.slowRecheck + 60)
        var redeemed = Banked.live(used: 0.02, end: clock.now.addingTimeInterval(7 * 86_400 - 60), available: 1, now: clock.now)
        redeemed.credits.append(ResetCredit(id: "credit-1", status: "redeemed", expiresAt: nil))
        await client.set(redeemed)
        let settled = await restarted.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(settled.events.contains(.used(.alreadyRedeemed, manual: false)))
        #expect(await client.consumes.count == 1)
    }

    @Test func historyFromTheEarlierFormatStillLoadsAndIsNotResent() async throws {
        let home = try TempHome()
        let clock = TestClock(Banked.start)
        let t = Banked.start.timeIntervalSince1970
        let end = t + 48 * 3_600
        let legacy = """
        {"version": 2, "accounts": {"\(Banked.account)": {
          "hold": {"reason": "spent", "counted": 0, "anchor": {"wall": \(t), "monotonic": 1000, "boot": "boot-1"}},
          "lastCheckAt": \(t),
          "pending": {"firstAt": \(t), "windowEnd": \(end)},
          "attempts": [{"key": "legacy-key", "creditID": "credit-1", "windowEnd": \(end), "at": \(t), "lastSentAt": \(t),
                        "manual": false, "tries": 1, "finished": false}]
        }}}
        """
        let file = try home.write("banked-resets.json", legacy)
        let store = BankedResetStore(url: file)
        guard case .ready(let state) = await store.load(account: Banked.account) else {
            Issue.record("the earlier format should load")
            return
        }
        #expect(state.attempts.first?.key == "legacy-key" && state.attempts.first?.finished == false)
        #expect(state.pending != nil && state.lastCheck != nil)
        let client = FakeResetClient(live: Banked.live(used: 0.99, end: Date(timeIntervalSince1970: end), available: 2, now: clock.now),
                                     clock: clock)
        let c = Banked.controller(Banked.settings(.auto), client: client, clock: clock, store: store)
        clock.advance(300)
        _ = await c.evaluate(cached: Banked.cached(used: 0.99, now: clock.now, end: Date(timeIntervalSince1970: end)))
        #expect(await client.consumes.isEmpty)
        #expect(await c.summary().lastAttempt?.outcome == "unconfirmed: Codex never answered")
    }

    @Test func revokingWaitsForASendInProgress() throws {
        let permit = SendPermit()
        let entered = DispatchSemaphore(value: 0)
        let done = LockedFlag()
        DispatchQueue.global().async {
            try? permit.whileAllowed {
                entered.signal()
                usleep(200_000)
                done.set()
            }
        }
        entered.wait()
        permit.revoke()
        #expect(done.value)
        #expect(throws: AppServerError.revoked) { try permit.whileAllowed {} }
    }

    @Test func attemptsInTheCurrentWindowSurvivePruning() async {
        let clock = TestClock(Banked.start)
        let end = Banked.start.addingTimeInterval(150 * 3_600)
        let client = FakeResetClient(live: Banked.live(used: 0.99, end: end, available: 20, now: clock.now), clock: clock)
        await client.queue(Array(repeating: .success(.nothingToReset), count: 11))
        let c = Banked.controller(Banked.settings(.auto, cooldownHours: 1), client: client, clock: clock,
                                  store: await Banked.ready(clock: clock))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(await client.consumes.count == 1)
        let manualWindow = Banked.live(used: 0.99, end: end.addingTimeInterval(1_800), available: 20, now: clock.now)
        await client.set(manualWindow)
        for _ in 0..<10 {
            clock.advance(60)
            _ = await c.useNow()
        }
        #expect(await client.consumes.count == 11)
        clock.advance(2 * 3_600)
        await client.set(Banked.live(used: 0.99, end: end, available: 20, now: clock.now))
        _ = await Banked.confirmLow(c, clock: clock, cached: Banked.cached(used: 0.99, now: clock.now, end: end))
        #expect(await client.consumes.count == 11)
    }
}
