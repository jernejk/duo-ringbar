import Foundation
import Testing
@testable import RingBarCore

/// A gate that also says how many callers have reached it, so tests wait on events rather than on sleeps.
actor AckGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var opened = false
    private(set) var arrivals = 0

    func wait() async {
        arrivals += 1
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

/// Polls `condition` until it holds or `timeout` passes (measured with a clock that stops while the Mac sleeps).
func eventually(timeout: Duration = .seconds(12), _ condition: () async -> Bool) async throws -> Bool {
    let deadline = SuspendingClock().now + timeout
    while SuspendingClock().now < deadline {
        if await condition() { return true }
        try await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}

/// From the second bug hunt (15 Nov): the running scheduler, Codex sessions that outlive the newest folders, time zones.
struct RefreshFlowTests {
    func expired(_ box: CoordinatorTests.Box) -> Bool {
        let state = box.lock.withLock { box.outputs.last?.states.first }
        return state?.freshness == .unknown && state?.unknownReason?.hasPrefix("reset at") == true
    }

    @Test func anInjectedReadingWakesTheRunningLoopForItsOwnExpiry() async throws {
        let box = CoordinatorTests.Box()
        var config = T.config([T.sub("a", fixture: FixtureSettings(unknownReason: "nothing yet"))])
        config.refreshSeconds = 3_600
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: FileManager.default.temporaryDirectory)) {
            box.add($0)
        }
        await coordinator.start()
        defer { Task { await coordinator.stop() } }
        try #require(try await eventually { box.lock.withLock { !box.outputs.isEmpty } }, "the loop never published")

        let now = Date()
        let reading = UsageSnapshot(usedFraction: 0.4, window: .fixed(end: now.addingTimeInterval(0.5), length: T.week),
                                    source: "Codex app-server", observedAt: now, fetchedAt: now)
        await coordinator.inject(reading, for: "a", trusted: true)
        #expect(box.lock.withLock { box.outputs.last?.states.first?.freshness } == .fresh)
        // The loop was asleep for an hour; it must wake for the reading's own reset instead (within its 5 s tolerance).
        #expect(try await eventually { expired(box) }, "the published state must turn grey when the injected window ends")
    }

    struct LatePoll: UsageProvider {
        let subscriptionID: String
        let gate: AckGate

        func fetch() async -> UsageSnapshot {
            await gate.wait()
            let now = Date()
            return UsageSnapshot(usedFraction: 0.45, window: .fixed(end: now.addingTimeInterval(2), length: T.week),
                                 source: "rollouts", observedAt: now, fetchedAt: now)
        }
    }

    @Test func aPollThatLandsAfterAnInjectionStillGetsItsOwnWake() async throws {
        let box = CoordinatorTests.Box()
        let gate = AckGate()
        var config = T.config([T.sub("a")])
        config.refreshSeconds = 3_600
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: FileManager.default.temporaryDirectory),
                                             makeProvider: { sub, _, _ in LatePoll(subscriptionID: sub.id, gate: gate) }) {
            box.add($0)
        }
        await coordinator.start()
        defer { Task { await coordinator.stop() } }
        try #require(try await eventually { await gate.arrivals == 1 }, "the loop's first poll never started")

        // Injected mid-poll: inject publishes, then the restarted loop publishes and sleeps toward this reading's later reset...
        let before = box.lock.withLock { box.outputs.count }
        let now = Date()
        await coordinator.inject(UsageSnapshot(usedFraction: 0.4, window: .fixed(end: now.addingTimeInterval(30), length: T.week),
                                               source: "Codex app-server", observedAt: now, fetchedAt: now),
                                 for: "a", trusted: true)
        try #require(try await eventually { box.lock.withLock { box.outputs.count } >= before + 2 },
                     "the replacement loop never ticked while the poll was gated")
        // ...then the old poll lands a newer reading that resets in 2 s; something must still wake for it.
        await gate.open()
        #expect(try await eventually { expired(box) }, "a reading accepted by a replaced loop's poll must still get its wake")
    }

    @Test func restartsRacingASlowPollSettle() async throws {
        let gate = AckGate()
        let box = CoordinatorTests.Box()
        var config = T.config([T.sub("a")])
        config.refreshSeconds = 3_600
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: FileManager.default.temporaryDirectory),
                                             makeProvider: { sub, _, _ in LatePoll(subscriptionID: sub.id, gate: gate) }) {
            box.add($0)
        }
        await coordinator.start()
        defer { Task { await coordinator.stop() } }
        try #require(try await eventually { await gate.arrivals >= 1 })
        for i in 0..<20 {
            let now = Date()
            await coordinator.inject(UsageSnapshot(usedFraction: 0.4 + Double(i) / 1_000,
                                                   window: .fixed(end: now.addingTimeInterval(60), length: T.week),
                                                   source: "Codex app-server", observedAt: now, fetchedAt: now),
                                     for: "a", trusted: true)
            if i % 7 == 0 { await coordinator.apply(config: config) }
        }
        await gate.open()
        // Once the poll's reading (45 % used) has been published, restarts must stop: no loop keeps cancelling another.
        try #require(try await eventually { box.lock.withLock { box.outputs.last?.states.first?.used } == 0.45 },
                     "the slow poll's reading was never published")
        try await Task.sleep(for: .milliseconds(200))
        let settled = await coordinator.loopStarts
        try await Task.sleep(for: .seconds(1))
        #expect(await coordinator.loopStarts == settled, "the scheduler kept restarting itself")
        #expect(settled < 60)
    }

    static func rollout(at date: Date, used: Double) -> String {
        let stamp = date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let resets = Int(date.addingTimeInterval(3 * 86_400).timeIntervalSince1970)
        return #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":\#(used),"window_minutes":10080,"resets_at":\#(resets)},"plan_type":"prolite"}}}"#
    }

    static func dayFolder(_ daysAgo: Int, from now: Date) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let c = utc.dateComponents([.year, .month, .day], from: now.addingTimeInterval(-Double(daysAgo) * 86_400))
        return String(format: "%04d/%02d/%02d", c.year!, c.month!, c.day!)
    }

    @Test func aSessionStillActiveInAnOlderFolderIsFound() async throws {
        let home = try TempHome()
        let now = Date()
        for daysAgo in 0..<12 {
            let idle = try home.write(".codex/sessions/\(Self.dayFolder(daysAgo, from: now))/rollout-idle-\(daysAgo).jsonl", "{}\n")
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-3 * 86_400)], ofItemAtPath: idle.path)
        }
        try home.write(".codex/sessions/\(Self.dayFolder(11, from: now))/rollout-resumed.jsonl",
                       Self.rollout(at: now.addingTimeInterval(-60), used: 37) + "\n")
        let source = RolloutSource(codexHome: home.path(".codex"), maxAge: 12 * 3_600)
        for poll in 1...2 {
            guard case .reading(let r) = await source.read(now: now) else {
                Issue.record("poll \(poll): a fresh event in the 12th-newest day folder must be read")
                return
            }
            #expect(r.usedFraction == 0.37)
        }
    }

    @Test func discoveryCoversExactlyTheNewest62DayFolders() async throws {
        let now = Date()
        for (daysAgo, found) in [(RolloutSource.dayFolderLimit - 1, true), (RolloutSource.dayFolderLimit, false)] {
            let home = try TempHome()
            for back in 0...RolloutSource.dayFolderLimit {
                try FileManager.default.createDirectory(at: home.path(".codex/sessions/\(Self.dayFolder(back, from: now))"),
                                                        withIntermediateDirectories: true)
            }
            try home.write(".codex/sessions/\(Self.dayFolder(daysAgo, from: now))/rollout-resumed.jsonl",
                           Self.rollout(at: now.addingTimeInterval(-60), used: 37) + "\n")
            let outcome = await RolloutSource(codexHome: home.path(".codex"), maxAge: 12 * 3_600).read(now: now)
            if case .reading = outcome {} else if found {
                Issue.record("the \(daysAgo + 1)th-newest folder is within the bound and must be read")
            }
            if found == false { #expect(outcome == .unavailable("no recent weekly rate-limit events")) }
        }
    }

    @Test func twoMonthsOfFoldersStaySearchable() async throws {
        let home = try TempHome()
        let now = Date()
        for daysAgo in 0..<RolloutSource.dayFolderLimit {
            for n in 0..<10 {
                let file = try home.write(".codex/sessions/\(Self.dayFolder(daysAgo, from: now))/rollout-\(n).jsonl", "{}\n")
                try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-2 * 86_400)], ofItemAtPath: file.path)
            }
        }
        let source = RolloutSource(codexHome: home.path(".codex"), maxAge: 12 * 3_600)
        let took = await SuspendingClock().measure { _ = await source.read(now: now) }
        // A generous bound: it only catches a pathological regression, not ordinary contention.
        #expect(took < .seconds(10), "620 files in 62 folders took \(took)")
    }

    @Test func theDefaultFormatterFollowsTheSystemTimeZone() {
        #expect(DisplayFormatter().timeZone == TimeZone.autoupdatingCurrent)
        #expect(DisplayFormatter(timeZone: T.brisbane).timeZone == T.brisbane)
    }
}

/// Reloads racing suspended fetches: old generations never publish their data, and one fetch serves concurrent refreshes.
struct ReloadConcurrencyTests {
    final class Counter: @unchecked Sendable {
        let lock = NSLock()
        var fetches: [String: Int] = [:]
        func hit(_ id: String) { lock.withLock { fetches[id, default: 0] += 1 } }
        func count(_ id: String) -> Int { lock.withLock { fetches[id] ?? 0 } }
    }

    struct CountingProvider: UsageProvider {
        let subscriptionID: String
        let gate: AckGate?
        let counter: Counter
        let snapshot: UsageSnapshot

        func fetch() async -> UsageSnapshot {
            counter.hit(subscriptionID)
            await gate?.wait()
            return snapshot
        }
    }

    let now = T.date(2026, 11, 4, 12)

    @Test func consecutiveReloadsReleasedOutOfOrderNeverPublishOldData() async throws {
        let now = now
        let gates = ["a": AckGate(), "b": AckGate()]
        let counter = Counter()
        let box = CoordinatorTests.Box()
        // Generation 3 reuses id "a"; generation 1's stuck "a" returns later, with a newer and higher reading.
        var reused = T.sub("a")
        reused.label = "a3"
        let coordinator = RefreshCoordinator(config: T.config([T.sub("a")]),
                                             env: RingBarEnvironment(home: FileManager.default.temporaryDirectory, clock: { now }),
                                             makeProvider: { sub, _, _ in
            let stuck = sub.label == "a"
            return CountingProvider(subscriptionID: sub.id, gate: stuck ? gates["a"] : (sub.id == "b" ? gates["b"] : nil),
                                    counter: counter,
                                    snapshot: T.snapshot(used: stuck || sub.id == "b" ? 0.9 : 0.2, elapsed: 0.5,
                                                         at: stuck ? now.addingTimeInterval(60) : now))
        }) { box.add($0) }

        let first = Task { await coordinator.refreshNow() }
        try #require(try await eventually { await gates["a"]!.arrivals == 1 })
        await coordinator.apply(config: T.config([T.sub("b")]))
        let second = Task { await coordinator.refreshNow() }
        try #require(try await eventually { await gates["b"]!.arrivals == 1 })
        let last = await coordinator.apply(config: T.config([reused]))
        let published = box.lock.withLock { box.outputs.count }
        await coordinator.refreshNow()

        await gates["b"]!.open()
        await second.value
        await gates["a"]!.open()
        await first.value

        let final = await coordinator.states(now: now.addingTimeInterval(120))
        #expect(final.map(\.label) == ["a3"] && final.first?.used == 0.2)
        let after = box.lock.withLock { Array(box.outputs.dropFirst(published)) }
        #expect(!after.isEmpty && after.allSatisfy { $0.generation == last })
        #expect(after.allSatisfy { output in output.states.map(\.label) == ["a3"] && output.states.first?.used == 0.2 })
        #expect(counter.count("a") == 2 && counter.count("b") == 1)
    }

    @Test func concurrentRefreshesShareOneFetchPerGeneration() async throws {
        let now = now
        let gate = AckGate()
        let counter = Counter()
        let coordinator = RefreshCoordinator(config: T.config([T.sub("a")]),
                                             env: RingBarEnvironment(home: FileManager.default.temporaryDirectory, clock: { now }),
                                             makeProvider: { sub, _, _ in
            CountingProvider(subscriptionID: sub.id, gate: gate, counter: counter, snapshot: T.snapshot(used: 0.3, elapsed: 0.5, at: now))
        }) { _ in }
        let refreshes = (0..<5).map { _ in Task { await coordinator.refreshNow() } }
        // Open the gate only once one fetch is waiting on it and the other four refreshes have joined that poll.
        try #require(try await eventually {
            let arrived = await gate.arrivals
            let joined = await coordinator.joinedPolls
            return arrived == 1 && joined == 4
        })
        await gate.open()
        for refresh in refreshes { await refresh.value }
        #expect(counter.count("a") == 1)
        #expect(await coordinator.states(now: now).first?.used == 0.3)
    }
}
