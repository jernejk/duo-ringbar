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
