import Darwin
import Foundation
import Testing
@testable import RingBarCore

struct ConfigHardeningTests {
    @Test func symlinkedConfigIsNotRead() throws {
        let home = try TempHome()
        try home.write(".claude/.credentials.json", #"{"claudeAiOauth":{"accessToken":"x"}}"#)
        try home.symlink("cfg.json", to: home.path(".claude/.credentials.json").path)
        let loaded = ConfigStore(url: home.path("cfg.json"), home: home.url).load(createIfMissing: true, lastGood: nil)
        #expect(loaded.usingFallback && loaded.errors.first?.message.contains("symlink") == true)
    }

    @Test func symlinkedParentIsNotWrittenThrough() throws {
        let home = try TempHome()
        try FileManager.default.createDirectory(at: home.path("other-app"), withIntermediateDirectories: true)
        try home.symlink("Library", to: home.path("other-app").path)
        let store = ConfigStore(url: home.path("Library/RingBar/config.json"), home: home.url)
        let loaded = store.load(createIfMissing: true, lastGood: nil)
        #expect(loaded.usingFallback)
        #expect(!FileManager.default.fileExists(atPath: home.path("other-app/RingBar/config.json").path))
    }

    @Test func oversizedConfigIsRefused() throws {
        let home = try TempHome()
        let file = try home.write("big.json", String(repeating: " ", count: ConfigStore.maxBytes + 1) + RingBarConfig.defaultJSON)
        #expect(ConfigStore(url: file, home: home.url).load(createIfMissing: false, lastGood: nil).usingFallback)
    }

    @Test func aFifoDoesNotBlockLoading() throws {
        let home = try TempHome()
        let fifo = home.path("fifo.json")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        let clock = SuspendingClock()
        let started = clock.now
        let loaded = ConfigStore(url: fifo, home: home.url).load(createIfMissing: false, lastGood: nil)
        #expect(loaded.usingFallback && clock.now - started < .seconds(10))
    }

    @Test func monochromeToggleChangesOnlyTheTopLevelKey() throws {
        let home = try TempHome()
        let text = RingBarConfig.defaultJSON.replacingOccurrences(
            of: "\"version\": 1,", with: "\"version\": 1,\n  \"extensions\": { \"monochrome\": false, \"note\": \"a \\\"monochrome\\\": false\" },")
        let file = try home.write("cfg.json", text)
        let store = ConfigStore(url: file, home: home.url)
        let stamp = store.load(createIfMissing: false, lastGood: nil).stamp
        guard case .success = store.setMonochrome(true, expected: stamp) else {
            Issue.record("expected the toggle to succeed")
            return
        }
        let after = try String(contentsOf: file, encoding: .utf8)
        #expect(after.contains("\"extensions\": { \"monochrome\": false"))
        #expect(after.contains("\"monochrome\": true,\n  \"layout\""))
        #expect(try JSONDecoder().decode(RingBarConfig.self, from: Data(after.utf8)).monochrome)
    }

    @Test func t3LogsAreOptIn() {
        #expect(SubscriptionConfig(id: "c", provider: .claude, label: "c", color: "#000000").effectiveSources == ["usage-guard"])
        #expect(RingBarConfig.builtInDefault.rings[0].orderedSubscriptions[0].effectiveSources == ["usage-guard"])
    }
}

struct TimestampHardeningTests {
    let now = T.date(2026, 11, 4, 12)

    @Test func absurdObservationTimesAreRejected() {
        let w = UsageWindow.fixed(end: now.addingTimeInterval(86_400), length: T.week)
        let ancient = SourceReading(usedFraction: 0.1, window: w, observedAt: Date(timeIntervalSince1970: -1e308), source: "t")
        #expect(ReadingValidator.problem(ancient, now: now) != nil)
        let early = SourceReading(usedFraction: 0.1, window: w, observedAt: w.start.addingTimeInterval(-86_400), source: "t")
        #expect(ReadingValidator.problem(early, now: now) != nil)
    }

    @Test func usageGuardWithAnAbsurdTimestampIsUnknownNotACrash() async throws {
        let home = try TempHome()
        try home.write(".claude/usage-guard/state.json", #"{"claude":{"seven_day":{"pct":8.0,"resets_at":1794095999.9},"observed_at":-1e308}}"#)
        let provider = SourcedProvider(subscriptionID: "c", sources: [UsageGuardSource(lane: .claude, home: home.url)],
                                       resetFallback: nil, clock: { [now] in now })
        let snap = await provider.fetch()
        let state = StateBuilder.build(T.sub(), snapshot: snap, config: T.config([T.sub()]), now: now)
        #expect(state.freshness == .unknown)
        _ = RowPresenter.present(state, now: now, formatter: DisplayFormatter())
    }

    @Test func formattersSurviveExtremes() {
        #expect(DisplayFormatter.age(1e300) == "36500 d ago")
        #expect(DisplayFormatter.age(.nan) == "just now")
        #expect(DisplayFormatter.duration(-1e300) == "<1m")
        #expect(DisplayFormatter.percent(.infinity) == "0%")
    }
}

struct CursorLimitTests {
    @Test func pruneEnforcesItsLimit() throws {
        var reader = IncrementalLogReader(initialTail: 1 << 10, maxTail: 1 << 12)
        for i in 0..<300 {
            reader.cursors["/f\(i)"] = FileCursor(device: 1, inode: UInt64(i), size: 10, mtime: Double(i), offset: 10,
                                                  offsetIsLineStart: true, best: nil)
        }
        reader.prune(keeping: Set((0..<300).map { "/f\($0)" }), limit: 256)
        #expect(reader.cursors.count == 256)
        #expect(reader.cursors["/f299"] != nil && reader.cursors["/f0"] == nil)
    }
}
