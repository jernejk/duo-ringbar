import Foundation
import Testing
@testable import RingBarCore
@testable import RingBarDashboard

struct ResetLogTests {
    static let start = HistoryFixture.time
    static let day = 86_400.0
    static func week(from offset: Double) -> UsageWindow { .init(start: start.addingTimeInterval(offset * day), end: start.addingTimeInterval((offset + 7) * day)) }
    static func mark(_ at: Double, _ used: Double, week offset: Double, plan: String? = nil) -> ResetLog.Mark {
        .init(at: start.addingTimeInterval(at * day), used: used, window: week(from: offset), plan: plan)
    }
    func event(_ a: ResetLog.Mark, _ b: ResetLog.Mark) -> ResetEvent? { ResetLog.event("codex", provider: .codex, from: a, to: b) }

    @Test func aWindowThatRanOutOfTimeIsAScheduledReset() throws {
        let e = try #require(event(Self.mark(6.9, 0.94, week: 0), Self.mark(7.1, 0.02, week: 7)))
        #expect(e.cause == .scheduled && e.at == Self.week(from: 0).end && e.ahead == 0 && e.title == "Weekly reset")
        // Still scheduled when the Mac was off for days, and dated to the announced time.
        #expect(event(Self.mark(3, 0.5, week: 0), Self.mark(9, 0.3, week: 7))?.at == Self.week(from: 0).end)
    }

    @Test func aWindowThatRestartsBeforeItsTimeIsEarly() throws {
        let e = try #require(event(Self.mark(2.9, 0.93, week: 0), Self.mark(3.1, 0, week: 3)))
        #expect(e.cause == .early && e.at == Self.week(from: 3).start && e.ahead == 4 * Self.day && e.usedBefore == 0.93)
        // The limit can also be emptied without moving its end, as Claude's was on 11 December.
        let same = try #require(event(Self.mark(4.6, 0.9, week: 0), Self.mark(4.7, 0.02, week: 0)))
        #expect(same.cause == .early && same.at == Self.start.addingTimeInterval(4.7 * Self.day))
    }

    @Test func noiseIsNotAReset() {
        #expect(event(Self.mark(2, 0.5, week: 0), Self.mark(2.1, 0.45, week: 0)) == nil, "sources differ by a few points")
        #expect(event(Self.mark(2, 0.5, week: 0), Self.mark(2.1, 0.5, week: 0.01)) == nil, "and by a few minutes")
        #expect(event(Self.mark(2, 0, week: 2), Self.mark(3, 0, week: 3)) == nil, "an idle window slides until its first use")
        #expect(event(Self.mark(2, 0.6, week: 0, plan: "gemini"), Self.mark(2.1, 0.1, week: 2, plan: "claude")) == nil, "another allowance took over")
        #expect(event(Self.mark(2, 0.3, week: 0), Self.mark(2.1, 0.4, week: 2)) == nil, "usage that kept growing was not reset")
        let short = ResetLog.Mark(at: Self.start.addingTimeInterval(2.1 * Self.day), used: 0, window: .fixed(end: Self.start.addingTimeInterval(2.2 * Self.day), length: 18_000))
        #expect(event(Self.mark(2, 0.6, week: 0), short) == nil, "a 5-hour window doesn't follow a week")
    }

    @Test func storedReadingsGiveOneEventPerReset() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        func sample(_ at: Double, observed: Double? = nil, _ used: Double, week offset: Double, stale: Bool = false) -> HistorySample {
            let window = Self.week(from: offset), time = Self.start.addingTimeInterval(at * Self.day)
            return HistorySample(point: .init(subscriptionID: "codex-personal", at: HistorySample.slot(time), observedAt: Self.start.addingTimeInterval((observed ?? at) * Self.day),
                                              used: used, windowStart: window.start, windowEnd: window.end, stale: stale),
                                 recordedAt: time, provider: .codex, scope: .personal, source: "app-server", plan: nil, catchUp: nil)
        }
        try await store.record([
            sample(1, 0.3, week: 0), sample(2, 0.8, week: 0),
            sample(3, 0, week: 2.5),
            sample(3.1, observed: 2, 0.8, week: 0, stale: true),  // A slower source repeats the reading from before the reset.
            sample(3.2, 0.05, week: 2.5),
            sample(5, 0.6, week: 2.5), sample(5.01, 0, week: 2.5), sample(5.02, 0.61, week: 2.5),  // One misread.
            sample(9.4, 0.9, week: 2.5), sample(9.6, 0.01, week: 9.5),
        ])
        let events = try await store.resets(.unified, from: Self.start, to: Self.start.addingTimeInterval(20 * Self.day))
        #expect(events.map(\.cause) == [.scheduled, .early])
        #expect(events.map(\.usedBefore) == [0.9, 0.8])
        #expect(events.last?.creditsKnown == false && events.last?.title == "Early reset")
        #expect(try await store.resets(.unified, from: Self.start.addingTimeInterval(3 * Self.day), to: Self.start.addingTimeInterval(20 * Self.day)).count == 1)
        #expect(try await store.resets(.work, from: Self.start, to: Self.start.addingTimeInterval(20 * Self.day)).isEmpty)
        // A database that has never recorded a credit is still readable.
        #expect(try await fixture.store(readOnly: true).resets(.personal, from: Self.start, to: Self.start.addingTimeInterval(20 * Self.day)).count == 2)

        let outcomes = try await store.windowOutcomes(.unified, limit: 5, now: Self.start.addingTimeInterval(9.7 * Self.day))
        #expect(outcomes.map(\.ending) == [.running, .final, .early])
        #expect(outcomes.last?.finalUsed == 0.8)
        #expect(try await store.latestMarks(since: Self.start)["codex-personal"]?.used == 0.01)
    }

    @Test func aMissingCreditMakesAnEarlyResetAManualOne() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let early = try #require(event(Self.mark(2.9, 0.93, week: 0), Self.mark(3.1, 0, week: 3)))
        func credit(_ at: Double, _ count: Int, expires: Double? = nil) -> CreditMark {
            .init(at: Self.start.addingTimeInterval(at * Self.day), count: count, expiries: expires.map { [Self.start.addingTimeInterval($0 * Self.day)] } ?? [])
        }
        let spent = early.checked(against: [credit(1, 2), credit(3.1, 1)])
        #expect(spent.cause == .credit && spent.creditsLeft == 1 && spent.title == "Manual reset used")
        let kept = early.checked(against: [credit(1, 2), credit(3.2, 2)])
        #expect(kept.cause == .early && kept.creditsKnown && kept.title == "Surprise reset")
        let lapsed = early.checked(against: [credit(1, 1, expires: 3.05), credit(3.1, 0)])
        #expect(lapsed.cause == .early, "a credit that expired around the reset wasn't spent on it")
        #expect(early.checked(against: []).creditsKnown == false)

        try await store.recordCredits(["codex-personal": credit(1, 2)])
        try await store.recordCredits(["codex-personal": credit(2, 2)])
        try await store.recordCredits(["codex-personal": credit(3, 1)])
        let marks = try #require(try await store.creditMarks()["codex-personal"])
        #expect(marks.map(\.count) == [2, 1], "only changes are stored")
        #expect(marks.map(\.seen) == [credit(2, 2).at, credit(3, 1).at], "and how long each count stood")
    }

    @Test func anAnnouncementExplainsTheResetNextToIt() throws {
        let early = try #require(event(Self.mark(2.9, 0.93, week: 0), Self.mark(3.1, 0, week: 3)))
        func post(_ id: String, _ at: Double, _ kind: ResetPost.Kind? = .automatic, _ provider: ProviderKind = .codex) -> ResetPost {
            .init(id: id, provider: provider, url: URL(string: "https://x.com/i/status/\(id)")!, postedAt: Self.start.addingTimeInterval(at * Self.day), kind: kind)
        }
        let events = ResetLog.explain([early], with: [post("1", 2.85), post("2", 2.99), post("3", 3, .banked), post("4", 3, .automatic, .antigravity)])
        #expect(events.first?.post?.id == "2" && events.first?.title == "Reset for everyone")
        #expect(ResetLog.explain([early], with: [post("5", 1), post("6", 4)]).first?.post == nil)
        let scheduled = try #require(event(Self.mark(6.9, 0.94, week: 0), Self.mark(7.1, 0.02, week: 7)))
        #expect(ResetLog.explain([scheduled], with: [post("7", 7)]).first?.post == nil)
    }

    @Test func theDemoShowsEveryKindOfReset() async throws {
        let demo = FixtureHistory()
        let events = ResetLog.explain(try await demo.resets(.personal, from: .distantPast, to: demo.end), with: demo.posts)
        let codex = events.filter { $0.quotaID == "codex" }
        #expect(codex.filter { $0.cause == .credit }.map(\.usedBefore) == [0.97, 1])
        #expect(codex.filter { $0.cause == .early }.allSatisfy { $0.post != nil && $0.ahead > 3_600 })
        #expect(events.contains { $0.cause == .scheduled && $0.window.kind == .month })
        let outcomes = try await demo.windowOutcomes(.personal, limit: 9, now: demo.end)
        #expect(outcomes.count { $0.subscriptionID == "codex" && $0.ending == .early } == codex.count(where: \.early))
        let tally = ResetTally(events)
        #expect(tally.credits == 2 && tally.early == 2 && tally.back.map { abs($0.windows - 3.62) < 0.02 } == true)
    }
}

struct ResetNewsTests {
    static let now = Date(timeIntervalSince1970: 1_797_966_000)

    final class Feed: @unchecked Sendable {
        private let lock = NSLock()
        private var rows: [String] = [], calls = 0, down = false
        func set(_ rows: [String], down: Bool = false) { lock.withLock { self.rows = rows; self.down = down } }
        var count: Int { lock.withLock { calls } }
        func answer() throws -> Data {
            try lock.withLock {
                calls += 1
                if down { throw URLError(.timedOut) }
                return Data(("{\"resets\":[" + rows.joined(separator: ",") + "]}").utf8)
            }
        }
    }

    static func row(_ id: String, _ time: String, _ kind: String? = "automatic", url: String? = nil) -> String {
        "{\"postId\":\"\(id)\",\"url\":\"\(url ?? "https://x.com/i/status/" + id)\",\"postedAt\":\"\(time)\",\"resetType\":\(kind.map { "\"\($0)\"" } ?? "null")}"
    }

    @Test func onlyPlausiblePostsAreKept() throws {
        let rows = [Self.row("2134162240869916889", "2026-12-19T05:41:43.000Z"), Self.row("2120999993079451919", "2026-11-12T21:59:39.000Z", "banked"),
                    Self.row("2120999993079451920", "2026-11-12T21:59:39.000Z", nil), Self.row("2120999993079451921", "2026-11-12T21:59:39.000Z", "something new"),
                    Self.row("../../etc", "2026-11-12T21:59:39.000Z"), Self.row("2120999993079451922", "2026-11-12T21:59:39.000Z", url: "https://example.com/x"),
                    Self.row("2120999993079451923", "2026-11-12T21:59:39.000Z", url: "javascript:alert(1)"), Self.row("2120999993079451924", "2027-11-12T21:59:39.000Z"),
                    Self.row("2120999993079451925", "yesterday")]
        let posts = try ResetNews.parse(Data(("{\"resets\":[" + rows.joined(separator: ",") + "]}").utf8), provider: .codex, now: Self.now)
        #expect(posts.map(\.kind) == [.automatic, .banked, nil, nil])
        #expect(throws: (any Error).self) { try ResetNews.parse(Data("<html>".utf8), provider: .codex, now: Self.now) }
    }

    @Test func onlyNewPostsAreNewsAndTheFeedIsAskedSparingly() async throws {
        let temp = try TempHome(), home = temp.url
        let feed = Feed()
        feed.set([Self.row("11111", "2026-12-12T00:00:00Z")])
        let news = ResetNews(home: home) { _ in try feed.answer() }
        #expect(await news.refresh([.claude], now: Self.now).isEmpty && feed.count == 0, "nobody announces Claude resets")
        #expect(await news.refresh([.codex], now: Self.now).isEmpty, "the first answer is history, not news")
        #expect(await news.posts.count == 1)
        feed.set([Self.row("22222", "2026-12-19T00:00:00Z"), Self.row("11111", "2026-12-12T00:00:00Z", "both")])
        #expect(await news.refresh([.codex], now: Self.now.addingTimeInterval(60)).isEmpty && feed.count == 1)
        #expect(await news.refresh([.codex], now: Self.now.addingTimeInterval(1_000)).map(\.id) == ["22222"])
        #expect(await news.posts.map(\.kind) == [.automatic, .both], "a corrected classification replaces the old one")
        feed.set([], down: true)
        #expect(await news.refresh([.codex], now: Self.now.addingTimeInterval(3_000)).isEmpty)
        #expect(await news.posts.count == 2)
        // A relaunch starts from what was known, so it neither forgets posts nor repeats them as news.
        feed.set([Self.row("22222", "2026-12-19T00:00:00Z")])
        let later = ResetNews(home: home) { _ in try feed.answer() }
        #expect(await later.posts.count == 2)
        #expect(await later.refresh([.codex], now: Self.now.addingTimeInterval(9_000)).isEmpty)
    }
}
