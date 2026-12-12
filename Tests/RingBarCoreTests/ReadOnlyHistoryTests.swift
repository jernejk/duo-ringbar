import Foundation
import Testing
@testable import RingBarCore

/// The dashboard's read-only view of the history file (`ReadOnlyHistory`).
struct ReadOnlyHistoryTests {
    let now = T.date(2026, 11, 24, 2)

    @Test func aMissingFileOrHistoryTurnedOffReadsAsEmptyAndCreatesNothing() async throws {
        let home = try TempHome()
        let path = home.path("data/history.sqlite").path
        for settings in [HistorySettings(path: path), HistorySettings(enabled: false, path: path)] {
            let history = ReadOnlyHistory(settings: settings, home: home.url)
            #expect(try await history.usage(.unified, from: now.addingTimeInterval(-86_400), to: now, resolution: nil).isEmpty)
            #expect(try await history.tokens(.unified, from: now.addingTimeInterval(-86_400), to: now, granularity: .day).isEmpty)
            #expect(try await history.windowOutcomes(.unified, limit: 4, now: now).isEmpty)
            #expect(try await history.coverage(.unified) == HistoryCoverage())
        }
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func itReadsWhatTheWriterRecorded() async throws {
        let home = try TempHome()
        let settings = HistorySettings(path: home.path("history.sqlite").path)
        let writer = try HistoryStore(settings: settings, home: home.url)
        let point = UsagePoint(subscriptionID: "codex-personal", at: HistorySample.slot(now), observedAt: now, used: 0.24,
                               windowStart: now.addingTimeInterval(-6 * 86_400), windowEnd: now.addingTimeInterval(86_400),
                               status: PaceStatus.burn.rawValue, attention: 2.99)
        try await writer.record([HistorySample(point: point, recordedAt: now, provider: .codex, scope: .personal,
                                               source: "Codex rollouts", plan: "prolite", catchUp: 5.07)])
        let history = ReadOnlyHistory(settings: settings, home: home.url)
        let read = try await history.usage(.personal, from: now.addingTimeInterval(-3_600), to: now.addingTimeInterval(1),
                                           resolution: nil)
        #expect(read.map(\.subscriptionID) == ["codex-personal"] && read.first?.used == 0.24)
        #expect(try await history.usage(.work, from: now.addingTimeInterval(-3_600), to: now.addingTimeInterval(1),
                                        resolution: nil).isEmpty)
    }
}

/// Found in the live run: Codex rollouts report the same weekly reset a second apart on different events, which
/// split one window into two in "How each window ended".
struct WindowOutcomeJitterTests {
    let now = T.date(2026, 11, 24, 2)

    func sample(_ id: String, at: Date, used: Double, end: Date) -> HistorySample {
        let point = UsagePoint(subscriptionID: id, at: HistorySample.slot(at), observedAt: at, used: used,
                               windowStart: end.addingTimeInterval(-T.week), windowEnd: end)
        return HistorySample(point: point, recordedAt: at, provider: .codex, scope: .personal, source: "rollouts",
                             plan: nil, catchUp: nil)
    }

    @Test func endsAFewSecondsOrMinutesApartAreOneWindow() async throws {
        let home = try TempHome()
        let store = try HistoryStore(settings: HistorySettings(path: home.path("h.sqlite").path), home: home.url)
        let end = now.addingTimeInterval(86_400)
        try await store.record([
            sample("codex", at: now.addingTimeInterval(-7_200), used: 0.20, end: end.addingTimeInterval(1)),
            sample("codex", at: now.addingTimeInterval(-3_600), used: 0.25, end: end),
            sample("codex", at: now, used: 0.26, end: end.addingTimeInterval(-300)),
            sample("codex", at: now.addingTimeInterval(-8 * 86_400), used: 0.90, end: end.addingTimeInterval(-T.week)),
        ])
        let outcomes = try await store.windowOutcomes(.personal, limit: 4, now: now)
        #expect(outcomes.count == 2)
        #expect(outcomes.first?.finalUsed == 0.26 && outcomes.first?.ending == .running)
        #expect(outcomes.last?.finalUsed == 0.90)
        #expect(try await store.windowOutcomes(.personal, limit: 1, now: now).count == 1)
    }
}
