import Foundation
import Testing
@testable import RingBarCore

/// From the second bug hunt (15 Nov): the running scheduler, Codex sessions that outlive the newest folders, time zones.
struct RefreshFlowTests {
    @Test func anInjectedReadingWakesTheRunningLoopForItsOwnExpiry() async throws {
        let box = CoordinatorTests.Box()
        var config = T.config([T.sub("a", fixture: FixtureSettings(unknownReason: "nothing yet"))])
        config.refreshSeconds = 3_600
        let coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: FileManager.default.temporaryDirectory)) {
            box.add($0)
        }
        await coordinator.start()
        defer { Task { await coordinator.stop() } }
        for _ in 0..<50 where box.lock.withLock({ box.outputs.isEmpty }) { try await Task.sleep(for: .milliseconds(20)) }

        let now = Date()
        let reading = UsageSnapshot(usedFraction: 0.4, window: .fixed(end: now.addingTimeInterval(0.5), length: T.week),
                                    source: "Codex app-server", observedAt: now, fetchedAt: now)
        await coordinator.inject(reading, for: "a", trusted: true)
        #expect(box.lock.withLock { box.outputs.last?.states.first?.freshness } == .fresh)

        // The loop was asleep for an hour; it must wake for the reading's own reset instead (within its 5 s tolerance).
        var expired = false
        let deadline = SuspendingClock().now + .seconds(12)
        while SuspendingClock().now < deadline {
            let state = box.lock.withLock { box.outputs.last?.states.first }
            if state?.freshness == .unknown, state?.unknownReason?.hasPrefix("reset at") == true {
                expired = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(expired, "the published state must turn grey when the injected window ends")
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
            try home.write(".codex/sessions/\(Self.dayFolder(daysAgo, from: now))/rollout-idle-\(daysAgo).jsonl", "{}\n")
            let idle = home.path(".codex/sessions/\(Self.dayFolder(daysAgo, from: now))/rollout-idle-\(daysAgo).jsonl")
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

    @Test func discoveryStopsAtAboutTwoMonthsOfFolders() async throws {
        let home = try TempHome()
        let now = Date()
        try home.write(".codex/sessions/\(Self.dayFolder(0, from: now))/rollout-today.jsonl", "{}\n")
        for daysAgo in 1...RolloutSource.dayFolderLimit {
            try FileManager.default.createDirectory(at: home.path(".codex/sessions/\(Self.dayFolder(daysAgo, from: now))"),
                                                    withIntermediateDirectories: true)
        }
        try home.write(".codex/sessions/\(Self.dayFolder(RolloutSource.dayFolderLimit + 5, from: now))/rollout-ancient.jsonl",
                       Self.rollout(at: now.addingTimeInterval(-60), used: 37) + "\n")
        #expect(await RolloutSource(codexHome: home.path(".codex"), maxAge: 12 * 3_600).read(now: now)
                == .unavailable("no recent weekly rate-limit events"))
    }

    @Test func twoMonthsOfFoldersStayCheapToSearch() async throws {
        let home = try TempHome()
        let now = Date()
        for daysAgo in 0..<RolloutSource.dayFolderLimit {
            for n in 0..<10 {
                let file = try home.write(".codex/sessions/\(Self.dayFolder(daysAgo, from: now))/rollout-\(n).jsonl", "{}\n")
                try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-2 * 86_400)], ofItemAtPath: file.path)
            }
        }
        let source = RolloutSource(codexHome: home.path(".codex"), maxAge: 12 * 3_600)
        let clock = SuspendingClock()
        let took = await clock.measure { _ = await source.read(now: now) }
        #expect(took < .milliseconds(250), "620 files in 62 folders took \(took)")
    }

    @Test func theDefaultFormatterFollowsTheSystemTimeZone() {
        #expect(DisplayFormatter().timeZone == TimeZone.autoupdatingCurrent)
        #expect(DisplayFormatter(timeZone: T.brisbane).timeZone == T.brisbane)
    }
}
