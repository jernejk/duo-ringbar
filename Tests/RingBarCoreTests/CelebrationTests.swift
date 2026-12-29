import Foundation
import MacReactions
import SpriteKit
import Testing
@testable import RingBarCelebrations
@testable import RingBarCore

/// Readings of one account, as the detector gets them.
struct Watched {
    var sub: SubscriptionConfig
    let base = T.date(2026, 11, 4, 12)
    var length = T.week
    var detector = CelebrationDetector()

    init(_ provider: ProviderKind = .fixture, length: TimeInterval = T.week) {
        sub = T.sub("x", provider: provider)
        self.length = length
    }

    /// A reading `hours` after the start, of a window that ends at `end` hours, seen a minute later unless `age` says otherwise.
    func quotas(_ hours: Double, used: Double, end: Double, age: TimeInterval = 60, manual: Int? = nil, plan: String? = nil,
                short: (used: Double, end: Double)? = nil) -> (quotas: [QuotaInsight], now: Date) {
        let at = time(hours), now = at.addingTimeInterval(age)
        var snapshot = UsageSnapshot(usedFraction: used, window: .fixed(end: time(end), length: length), source: "test", observedAt: at, fetchedAt: at, plan: plan)
        if let short { snapshot.quotas = [QuotaReading(key: "5h", title: "5h", used: short.used, window: .fixed(end: time(short.end), length: 5 * 3_600), observedAt: at)] }
        if let manual { snapshot.manualResets = ManualResetBalance(CodexAccountSnapshot(weekly: nil, availableResets: manual, credits: [], plan: nil), checkedAt: at) }
        let config = T.config([sub])
        let state = StateBuilder.build(sub, snapshot: snapshot, config: config, now: now)
        return (QuotaInsight.expand([state], config: config, now: now), now)
    }

    func time(_ hours: Double) -> Date { base.addingTimeInterval(hours * 3_600) }

    mutating func see(_ hours: Double, used: Double, end: Double, age: TimeInterval = 60, manual: Int? = nil, plan: String? = nil,
                      short: (used: Double, end: Double)? = nil) -> [CelebrationEvent] {
        let seen = quotas(hours, used: used, end: end, age: age, manual: manual, plan: plan, short: short)
        return detector.events(for: seen.quotas, now: seen.now)
    }
}

extension HistoryStore {
    /// How SQLite finds the rows of a query.
    func plan(of sql: String) throws -> String {
        try database.query("EXPLAIN QUERY PLAN " + sql, [.text("x"), .int(0), .real(0)]) { $0.text(3) }.joined(separator: "\n")
    }
}

struct CelebrationDetectorTests {
    @Test func theFirstReadingOnlySeeds() {
        var w = Watched()
        #expect(w.see(0, used: 1, end: 80).isEmpty)
        #expect(w.see(1, used: 1, end: 80).isEmpty, "it was empty before RingBar looked")
    }

    @Test func overPaceFiresOnceUntilBackUnderPace() {
        var w = Watched()
        // Half of the week has gone at hour 0.
        _ = w.see(0, used: 0.40, end: 84)
        let over = w.see(0.1, used: 0.62, end: 84)
        #expect(over.map(\.kind) == [.overPace] && over.first?.far == false)
        #expect(w.see(0.2, used: 0.63, end: 84).isEmpty)
        #expect(w.see(28, used: 0.71, end: 84).isEmpty, "still close to the line")
        #expect(w.see(50, used: 0.72, end: 84).isEmpty, "back under pace, quietly")
        #expect(w.see(50.2, used: 0.97, end: 84).map(\.kind) == [.overPace])
    }

    @Test func farOverPaceIsSaidOnceMore() {
        var w = Watched()
        _ = w.see(0, used: 0.40, end: 84)
        #expect(w.see(0.1, used: 0.62, end: 84).map(\.far) == [false])
        #expect(w.see(0.2, used: 0.90, end: 84).map(\.far) == [true])
        #expect(w.see(0.3, used: 0.91, end: 84).isEmpty)
        #expect(w.see(20, used: 0.91, end: 84).isEmpty, "over, no longer far over")
        #expect(w.see(20.1, used: 0.99, end: 84).isEmpty, "it goes back and forth in silence")
        // Straight past both lines is one storm.
        var fast = Watched()
        _ = fast.see(0, used: 0.40, end: 84)
        #expect(fast.see(0.1, used: 0.90, end: 84).map(\.far) == [true])
        #expect(fast.see(0.2, used: 0.91, end: 84).isEmpty)
    }

    @Test func aStormIsToldRatherThanTheRainOfAnotherLimit() {
        let w = Watched(.claude)
        func event(_ id: String, far: Bool, days: Double) -> CelebrationEvent {
            var event = CelebrationEvent(kind: .overPace, quotaID: id, subscriptionID: "x", provider: .claude, at: w.base,
                                         window: .fixed(end: w.time(24 * days), length: days * 86_400), usedBefore: 0.8, usedAfter: 0.8)
            event.far = far
            return event
        }
        let rain = event("month", far: false, days: 30), storm = event("x:opus", far: true, days: 7)
        #expect(CelebrationDetector.best([rain, storm]) == [storm])
        var queue = CelebrationQueue()
        queue.add([rain, storm], now: w.base)
        #expect(queue.next(now: w.base) == storm)
    }

    @Test func aRestartKeepsWhatWasToldAboutThePace() async throws {
        let config = T.config([T.sub("x", provider: .claude)])
        /// Records what RingBar saw, restarts it, and shows it one more reading.
        func after(_ seen: [(hours: Double, used: Double)], then next: (hours: Double, used: Double)) async throws -> [Bool] {
            let fixture = try HistoryFixture(), store = try fixture.store()
            var w = Watched(.claude)
            try await store.record(seen.map { hours, used in
                let at = w.time(hours), window = UsageWindow.fixed(end: w.time(84), length: T.week)
                let status = Pace.evaluate(used: used, window: window, observedAt: at, settings: config.pace).status
                return HistorySample(point: .init(subscriptionID: "x", at: HistorySample.slot(at), observedAt: at, used: used, windowStart: window.start,
                                                  windowEnd: window.end, status: status.rawValue),
                                     recordedAt: at, provider: .claude, scope: .personal, source: "test", plan: nil, catchUp: nil)
            })
            let now = w.time(next.hours)
            w.detector.seed(try await store.latestMarks(since: w.time(-100)), pace: try await store.paceArming(for: try await store.latestMarks(since: w.time(-100)), now: now))
            return w.see(next.hours, used: next.used, end: 84).map(\.far)
        }
        #expect(try await after([(0, 0.40), (1, 0.62)], then: (3, 0.63)) == [], "the rain was told")
        #expect(try await after([(0, 0.40), (1, 0.62)], then: (3, 0.90)) == [true], "it became a storm in between")
        #expect(try await after([(0, 0.40), (1, 0.90), (20, 0.91)], then: (20.5, 0.99)) == [], "the storm was told")
        #expect(try await after([(0, 0.40), (1, 0.90), (60, 0.91)], then: (60.5, 0.99)) == [], "still over the line")
        #expect(try await after([(0, 0.40), (1, 0.62), (50, 0.72)], then: (50.5, 0.97)) == [false], "back under pace, so it starts afresh")
        #expect(try await after([(0, 0.90)], then: (1, 0.91)) == [], "it was far over before RingBar looked")
        #expect(try await after([(-1, 0.40), (0, 0.90), (1, 0.62)], then: (1.5, 0.80)) == [true], "a reset inside the window starts afresh, as it does live")
    }

    /// Slots are five minutes long, so the first one of a window can begin before it.
    @Test func theFirstReadingOfAWindowCountsAfterARestart() async throws {
        let fixture = try HistoryFixture(), store = try fixture.store(), minute = 1.0 / 60
        var w = Watched(.claude)
        let read = w.time(3 * minute), window = UsageWindow.fixed(end: w.time(168 + 2 * minute), length: T.week)
        #expect(HistorySample.slot(read) < window.start)
        try await store.record([HistorySample(point: .init(subscriptionID: "x", at: HistorySample.slot(read), observedAt: read, used: 0.01, windowStart: window.start,
                                                           windowEnd: window.end, status: PaceStatus.onPace.rawValue),
                                              recordedAt: read, provider: .claude, scope: .personal, source: "test", plan: nil, catchUp: nil)])
        let marks = try await store.latestMarks(since: w.time(-100))
        w.detector.seed(marks, pace: try await store.paceArming(for: marks, now: w.time(1)))
        var early = w
        #expect(early.see(1, used: 0.4, end: 168 + 2 * minute).isEmpty, "no storm during the grace period")
        #expect(w.see(6, used: 0.4, end: 168 + 2 * minute).map(\.far) == [true])
        #expect(early.see(6, used: 0.4, end: 168 + 2 * minute).map(\.far) == [true])
    }

    @Test func thePaceOfAWindowIsFoundThroughThePrimaryKey() async throws {
        let fixture = try HistoryFixture(), store = try fixture.store()
        let plan = try await store.plan(of: HistoryStore.paceQuery)
        #expect(plan.contains("USING PRIMARY KEY (subscription_id=? AND slot>?)"), "\(plan)")
    }

    @Test func aResetOnTimeSaysHowLongItsWindowIs() throws {
        var week = Watched(.claude)
        _ = week.see(0, used: 0.8, end: 1)
        let reset = try #require(week.see(1.2, used: 0.01, end: 169).first)
        #expect(reset.kind == .weeklyReset && reset.at == week.time(1) && reset.usedBefore == 0.8 && reset.ahead == 0 && !reset.short)

        var month = Watched(.copilot, length: 31 * 86_400)
        _ = month.see(0, used: 1, end: 1)
        #expect(month.see(1.2, used: 0, end: 1 + 31 * 24).map(\.kind) == [.monthlyReset])
    }

    @Test func aFiveHourResetIsNewsOnlyWhileFreshAndWhenItWasUsed() {
        func after(_ used: Double, seen: Double) -> [CelebrationEvent] {
            var w = Watched(.claude)
            _ = w.see(0, used: 0.3, end: 100, short: (used, 1))
            return w.see(seen, used: 0.31, end: 100, short: (0.01, 6))
        }
        let fresh = after(0.9, seen: 1.1)
        #expect(fresh.map(\.kind) == [.shortReset] && fresh[0].short && fresh[0].part == "5h" && fresh[0].quotaID == "x:5h" && fresh[0].subscriptionID == "x")
        #expect(after(0.1, seen: 1.1).isEmpty, "hardly used, so nothing came back")
        #expect(after(0.9, seen: 2).isEmpty, "an hour later it is only history")
    }

    @Test func anEarlyResetIsASurprise() throws {
        // GitHub Copilot has no manual resets, so nobody can have spent one.
        var w = Watched(.copilot)
        _ = w.see(0, used: 0.7, end: 60)
        let e = try #require(w.see(1, used: 0, end: 1 + 168).first)
        #expect(e.kind == .surpriseReset && e.returned == 0.7 && e.ahead == 59 * 3_600)
    }

    /// Claude's manual reset refills the week without moving it. Without a count nobody can tell it from a gift.
    @Test(arguments: [ProviderKind.claude, .antigravity, .grok])
    func anEarlyResetIsOnlyCalledEarlyWhereItMayHaveBeenAManualOne(_ lab: ProviderKind) throws {
        var w = Watched(lab)
        _ = w.see(0, used: 0.9, end: 60)
        let e = try #require(w.see(1, used: 0, end: 60).first)
        #expect(e.kind == .weeklyReset && e.early && CelebrationCaption(e, now: w.time(1)).title == "\(lab.lab) · early reset")

        var counted = Watched(lab)
        _ = counted.see(0, used: 0.9, end: 60, manual: 1)
        let spent = try #require(counted.see(1, used: 0, end: 60, manual: 0).first)
        #expect(spent.kind == .bankedReset && spent.creditsLeft == 0)
        var gift = Watched(lab)
        _ = gift.see(0, used: 0.9, end: 60, manual: 1)
        #expect(gift.see(1, used: 0, end: 60, manual: 1).map(\.kind) == [.surpriseReset])
    }

    @Test func anEarlyCodexResetWaitsForACountOfTheManualOnes() throws {
        func early(manual: Int) -> Watched {
            var w = Watched(.codex)
            _ = w.see(0, used: 0.9, end: 60, manual: manual)
            #expect(w.see(1, used: 0, end: 169).isEmpty && w.detector.isWaiting, "a spent one and a gift look the same at first")
            return w
        }
        var spent = early(manual: 3)
        let manual = try #require(spent.see(1.01, used: 0, end: 169, manual: 2).first)
        #expect(manual.kind == .bankedReset && manual.creditsLeft == 2 && !spent.detector.isWaiting)
        var gift = early(manual: 3)
        #expect(gift.see(1.01, used: 0, end: 169, manual: 3).map(\.kind) == [.surpriseReset])
        // No count comes: after a while it is only called early, because that is all that is known.
        var silent = early(manual: 3)
        #expect(silent.detector.settle(now: silent.time(1.02)).isEmpty)
        let plain = try #require(silent.detector.settle(now: silent.time(1.02).addingTimeInterval(CelebrationDetector.patience)).first)
        #expect(plain.kind == .weeklyReset && plain.early && plain.ahead == 59 * 3_600 && !silent.detector.isWaiting)
        // Without a count to compare with there is nothing to wait for.
        var unknown = Watched(.codex)
        _ = unknown.see(0, used: 0.9, end: 60)
        let early = unknown.see(1, used: 0, end: 169)
        #expect(early.map(\.kind) == [.weeklyReset] && early[0].early)
    }

    @Test func aPlainEarlyResetBecomesAGiftWhenItWasAnnounced() throws {
        var w = Watched(.codex)
        _ = w.see(0, used: 0.9, end: 60)
        var event = try #require(w.see(1, used: 0, end: 169, manual: 1).first)
        let formatter = DisplayFormatter(timeZone: T.brisbane)
        #expect(event.kind == .weeklyReset && event.early, "one credit now says nothing about how many there were")
        #expect(CelebrationCaption(event, now: w.time(1), formatter: formatter) == .init(title: "Codex · early reset", detail: "2d 11h early · 90% back"))
        let url = try #require(URL(string: "https://example.com/post"))
        event.explain(with: [ResetPost(id: "late", provider: .codex, url: url, postedAt: w.time(30), kind: .automatic)])
        #expect(event.kind == .weeklyReset && event.post == nil)
        event.explain(with: [ResetPost(id: "now", provider: .codex, url: url, postedAt: w.time(0.8), kind: .automatic)])
        #expect(event.kind == .surpriseReset && CelebrationCaption(event, now: w.time(1), formatter: formatter).title == "Tibo pressed the button")
    }

    /// The week and the 5 hours start over together, and a spent credit is gone.
    @Test func oneManualResetExplainsOneReset() {
        var w = Watched(.codex)
        _ = w.see(0, used: 0.9, end: 60, manual: 2, short: (0.8, 4))
        #expect(w.see(1, used: 0, end: 169, manual: 1, short: (0, 6)).map(\.kind) == [.bankedReset])
        _ = w.see(1.02, used: 0.3, end: 169, manual: 1)
        #expect(w.see(1.05, used: 0, end: 169.05, manual: 1).map(\.kind) == [.surpriseReset], "the credit was spent on the one before")
    }

    @Test func oneSurpriseThatRestartsTwoLimitsIsOneEvent() {
        var w = Watched(.copilot)
        _ = w.see(0, used: 0.7, end: 60, short: (0.8, 4))
        let events = w.see(1, used: 0, end: 169, short: (0, 6))
        #expect(events.map(\.kind) == [.surpriseReset] && events.first?.quotaID == "x")
    }

    @Test func emptyIsSaidOncePerEmptying() {
        var w = Watched(.copilot)
        _ = w.see(0, used: 0.9, end: 40)
        #expect(w.see(1, used: 0.97, end: 40).isEmpty, "it was over pace before RingBar looked")
        #expect(w.see(2, used: 1, end: 40).map(\.kind) == [.out])
        #expect(w.see(3, used: 1.02, end: 40).isEmpty)
        #expect(w.see(40.5, used: 0.01, end: 208).map(\.kind) == [.weeklyReset])
        #expect(w.see(60, used: 1, end: 208).map(\.kind) == [.out])
    }

    @Test func aResetWhileRingBarWasClosedIsNoticedAtTheNextReading() {
        func seeded(_ hours: Double) -> [CelebrationEvent] {
            var w = Watched(.claude)
            w.detector.seed(["x": .init(at: w.time(0), used: 0.6, window: .fixed(end: w.time(1), length: T.week))])
            return w.see(hours, used: 0.02, end: 169)
        }
        #expect(seeded(9).map(\.kind) == [.weeklyReset])
        #expect(seeded(20).isEmpty, "a day later it is only history")
        // What was known before starting doesn't become news by starting.
        var empty = Watched(.claude)
        empty.detector.seed(["x": .init(at: empty.time(0), used: 1, window: .fixed(end: empty.time(100), length: T.week))])
        #expect(empty.see(1, used: 1, end: 100).isEmpty)
    }

    @Test func ringBarsOwnManualResetIsNotAnnouncedTwice() {
        var w = Watched(.codex)
        _ = w.see(0, used: 0.98, end: 60, manual: 2)
        w.detector.suppressReset(for: "x", until: w.time(1.25))
        #expect(w.see(1, used: 0, end: 169, manual: 1).isEmpty && !w.detector.isWaiting)
    }

    @Test func staleReadingsNeverCelebrate() {
        var w = Watched()
        _ = w.see(0, used: 0.40, end: 84)
        #expect(w.see(0.1, used: 0.70, end: 84, age: 3_600).isEmpty)
    }

    @Test func aReloadReseedsButKeepsTheSuppression() {
        var w = Watched()
        _ = w.see(0, used: 0.40, end: 84)
        w.detector.suppressReset(for: "x", until: w.time(1))
        w.detector.forgetBaselines()
        #expect(w.see(0.1, used: 0.70, end: 84).isEmpty)
        #expect(w.see(0.2, used: 0.01, end: 168.2).isEmpty)
    }
}

struct CelebrationQueueTests {
    let now = T.date(2026, 12, 23, 9)

    func event(_ kind: CelebrationKind, _ provider: ProviderKind, _ id: String? = nil) -> CelebrationEvent {
        CelebrationEvent(kind: kind, quotaID: id ?? provider.rawValue, subscriptionID: provider.rawValue, provider: provider, at: now,
                         window: .fixed(end: now, length: kind == .shortReset ? 18_000 : T.week))
    }

    @Test func theRarestComesFirstAndNoMoreThanThree() {
        var queue = CelebrationQueue()
        queue.add([event(.overPace, .claude), event(.weeklyReset, .grok), event(.out, .copilot)], now: now)
        queue.add([event(.surpriseReset, .codex)], now: now)
        var played: [CelebrationKind] = []
        while let next = queue.next(now: now) { played.append(next.kind) }
        #expect(played == [.surpriseReset, .weeklyReset, .out] && queue.isEmpty)
    }

    @Test func aLaterWordReplacesTheEarlierOne() {
        var queue = CelebrationQueue()
        queue.add([event(.out, .codex)], now: now)
        queue.add([event(.surpriseReset, .codex)], now: now.addingTimeInterval(600))
        #expect(queue.next(now: now.addingTimeInterval(700))?.kind == .surpriseReset && queue.isEmpty)
    }

    @Test func nothingWaitsForever() {
        var queue = CelebrationQueue()
        queue.add([event(.shortReset, .claude, "claude:5h"), event(.weeklyReset, .claude)], now: now)
        #expect(queue.next(now: now.addingTimeInterval(3_600))?.kind == .weeklyReset, "a 5-hour reset isn't news an hour later")
        #expect(queue.next(now: now.addingTimeInterval(3_600)) == nil)
        queue.add([event(.weeklyReset, .claude)], now: now)
        #expect(queue.next(now: now.addingTimeInterval(13 * 3_600)) == nil)
    }

    @Test func onlyOneCelebrationPlaysAtATime() {
        var gate = CelebrationGate()
        let first = gate.begin(at: 0)
        let overlapping = gate.begin(at: 1)
        #expect(gate.isBusy(at: 1) && !gate.isBusy(at: CelebrationGate.maxPlay))
        let afterAStuckPlay = gate.begin(at: 1 + CelebrationGate.maxPlay)
        gate.end(1)
        let lateCompletionIgnored = gate.begin(at: 2 + CelebrationGate.maxPlay)
        gate.end(2)
        let next = gate.begin(at: 3 + CelebrationGate.maxPlay)
        #expect(first == .play(1) && overlapping == .skip && afterAStuckPlay == .replace(2))
        #expect(lateCompletionIgnored == .skip && next == .play(3))
    }
}

struct CelebrationCaptionTests {
    let now = T.date(2026, 12, 23, 14)
    let formatter = DisplayFormatter(timeZone: T.brisbane)

    func words(_ event: CelebrationEvent) -> CelebrationCaption { CelebrationCaption(event, now: now, formatter: formatter) }
    func event(_ kind: CelebrationKind, _ provider: ProviderKind, used: Double = 0.7, ahead: TimeInterval = 0, left: Int? = nil) -> CelebrationEvent {
        CelebrationEvent(kind: kind, quotaID: provider.rawValue, subscriptionID: provider.rawValue, provider: provider, at: now,
                         window: .fixed(end: now.addingTimeInterval(T.week), length: T.week), usedBefore: used, usedAfter: kind.isReset ? 0 : used,
                         ahead: ahead, creditsLeft: left)
    }

    @Test func tiboIsNamedOnlyWhenTheResetWasAnnounced() throws {
        var surprise = event(.surpriseReset, .codex, ahead: 52 * 3_600)
        #expect(words(surprise) == .init(title: "Codex · surprise reset", detail: "2d 4h early · 70% back"))
        let url = try #require(URL(string: "https://example.com/post"))
        let other = ResetPost(id: "a", provider: .claude, url: url, postedAt: now, kind: .automatic)
        let old = ResetPost(id: "b", provider: .codex, url: url, postedAt: now.addingTimeInterval(-86_400), kind: .automatic)
        surprise.explain(with: [other, old])
        #expect(surprise.post == nil, "another lab's news and yesterday's explain nothing")
        surprise.explain(with: [old, ResetPost(id: "c", provider: .codex, url: url, postedAt: now.addingTimeInterval(-1_200), kind: .automatic)])
        #expect(surprise.post?.id == "c")
        #expect(words(surprise) == .init(title: "Tibo pressed the button", detail: "Codex is full again · 2d 4h early · 70% back"))
    }

    @Test func aManualResetSaysHowManyAreLeft() {
        #expect(words(event(.bankedReset, .codex, used: 0.97, left: 2)).detail.hasPrefix("2 left · 97% back · Full until "))
        #expect(words(event(.bankedReset, .codex, left: 0)).detail.hasPrefix("That was the last one"))
        #expect(words(event(.bankedReset, .codex)).title == "Codex · manual reset used")
    }

    @Test func theOthersNameTheLabAndWhatItMeans() {
        #expect(words(event(.weeklyReset, .claude)).title == "Claude · new week")
        #expect(words(event(.weeklyReset, .claude)).detail.hasSuffix("30% went unused"))
        #expect(!words(event(.weeklyReset, .claude, used: 0.99)).detail.contains("unused"))
        #expect(words(event(.out, .copilot, used: 1)).title == "GitHub Copilot is out")
        #expect(words(event(.out, .copilot, used: 1)).detail.hasSuffix("in 7d"))
        var part = event(.weeklyReset, .antigravity)
        part.part = "Gemini week"
        #expect(words(part).title == "Antigravity · Gemini week · new week")
    }

    @Test func overPaceSaysHowFarAndUntilWhen() {
        var over = CelebrationEvent(kind: .overPace, quotaID: "x", subscriptionID: "x", provider: .claude, at: now,
                                    window: .fixed(end: now.addingTimeInterval(T.week / 2), length: T.week), usedBefore: 0.8)
        #expect(words(over) == .init(title: "Claude is over pace", detail: "80% used, 50% of the time gone"))
        over.far = true
        over.runout = now.addingTimeInterval(3_600)
        #expect(words(over).title == "Claude is far over pace" && words(over).detail.hasSuffix(" at this rate"))
    }

    @Test func everySampleHasItsOwnWords() {
        let samples = CelebrationEvent.samples(now: now)
        let all = samples.map(words)
        #expect(Set(all.map(\.title)).count == samples.count && all.allSatisfy { !$0.detail.isEmpty })
        #expect(Set(samples.map(\.kind)) == Set(CelebrationKind.allCases))
        #expect(Set(samples.filter { $0.kind == .overPace }.map { "\($0.provider) \($0.far)" }).count == 10, "rain and a storm for every lab")
        #expect(Set(samples.map(\.provider)) == [.claude, .codex, .copilot, .antigravity, .grok])
    }
}

/// Plays the scenes without a screen.
@MainActor
struct CelebrationSceneTests {
    nonisolated static let now = T.date(2026, 12, 23, 14)

    func play(_ event: CelebrationEvent, still: Bool = false, size: CGSize = CGSize(width: 1_440, height: 900)) -> (length: TimeInterval, nodes: Int) {
        LabEffect.register()
        LabEffect.next = .init(event: event, caption: CelebrationCaption(event, now: Self.now))
        let scene = ReactionScene(size: size)
        var over = false, time = 0.0, most = 0
        scene.begin(token: ReactionToken(), reaction: LabEffect.reaction, configuration: .init(reduceMotion: still ? .alwaysReduce : .ignore, seed: 3)) { over = true }
        while !over, time < 12 {
            scene.advance(by: 1 / 30)
            time += 1 / 30
            most = max(most, Self.count(scene))
        }
        return (time, most)
    }

    static func count(_ node: SKNode) -> Int { node.children.reduce(1) { $0 + count($1) } }

    @Test(arguments: CelebrationEvent.samples(now: now).indices)
    func everySceneEndsByItself(_ index: Int) {
        let event = CelebrationEvent.samples(now: Self.now)[index]
        let scene = play(event), still = play(event, still: true)
        #expect(scene.length > 2.5 && scene.length < 6.5 && scene.nodes > 3, "\(event.kind) \(event.provider): \(scene)")
        #expect(still.length > 2.5 && still.length < 6.5 && still.nodes < 12, "Reduce Motion shows one card: \(still)")
        // A small screen and a very large one.
        #expect(play(event, size: CGSize(width: 800, height: 500)).length == scene.length)
        #expect(play(event, size: CGSize(width: 5_120, height: 2_880)).length == scene.length)
    }

    /// A lab without a scene of its own still gets rain, and so does a limit whose window isn't known.
    @Test func weatherNeedsNeitherAMarkNorAWindow() {
        for far in [false, true] {
            let event = CelebrationEvent(kind: .overPace, quotaID: "x", subscriptionID: "x", provider: .fixture, at: Self.now, usedBefore: 0.8, far: far)
            let scene = play(event)
            #expect(scene.length < 6.5 && scene.nodes > 40)
        }
    }

    @Test func theArtIsInTheBundle() {
        #expect(Art.bundle != nil)
        #expect(Sheet.tibo.frames.count == 6 && Sheet.copilot.frames.count == 8 && Sheet.critter.frames.count == 10)
        #expect(Sheet.tibo.cell == CGSize(width: 512, height: 464) && Sheet.copilot.cell == CGSize(width: 364, height: 430))
    }

    @Test func everyLabHasAMark() {
        for provider in ProviderKind.allCases where provider != .fixture && provider != .muse { #expect(!LabLook(provider).marks.isEmpty) }
    }
}

struct NewSettingsValidationTests {
    @Test func defaultsAreValidAndBankedResetsStartOff() throws {
        let home = try TempHome()
        let config = RingBarConfig.builtInDefault
        #expect(ConfigValidator.validate(config, home: home.url).filter(\.isError).isEmpty)
        #expect(config.celebrations.enabled && config.celebrations.waitForFullScreen)
        #expect(CelebrationKind.allCases.allSatisfy { config.celebrations[$0] == CelebrationSettings.lab })
        let codex = config.rings[0].orderedSubscriptions[1]
        #expect(codex.bankedResets?.mode == .off && codex.bankedResets?.whenRemainingBelow == 0.03 && codex.bankedResets?.cooldownHours == 24)
    }

    @Test func effectsChosenBeforeTheLabScenesStay() throws {
        let old = #"{ "enabled": true, "weeklyReset": "fireworks", "overPace": "none", "bankedReset": "confetti" }"#
        var settings = try JSONDecoder().decode(CelebrationSettings.self, from: Data(old.utf8))
        #expect(settings[.weeklyReset] == "fireworks" && settings[.overPace] == "none" && settings[.bankedReset] == "confetti")
        #expect(settings[.surpriseReset] == "lab" && settings[.out] == "lab" && settings[.monthlyReset] == "lab" && settings[.shortReset] == "lab")
        for kind in CelebrationKind.allCases { settings[kind] = "hearts" }
        #expect(try JSONDecoder().decode(CelebrationSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test func badCelebrationAndBankedSettingsAreRejected() throws {
        let home = try TempHome()
        var config = T.config([T.sub("c", provider: .claude)])
        config.celebrations.overPace = "glitter"
        config.celebrations.surpriseReset = "tibo"
        config.celebrations.intensity = 9
        config.rings[0].subscriptions[0].bankedResets = BankedResetSettings(mode: .auto)
        var codex = T.sub("x", provider: .codex)
        var b = BankedResetSettings(mode: .auto)
        b.cooldownHours = 0
        b.whenRemainingBelow = 0.9
        codex.bankedResets = b
        config.rings[0].subscriptions.append(codex)
        let messages = ConfigValidator.validate(config, home: home.url).filter(\.isError).map(\.message)
        #expect(messages.contains { $0.contains("overPace") && $0.contains("glitter") })
        #expect(messages.contains { $0.contains("surpriseReset") && $0.contains("tibo") })
        #expect(messages.contains { $0.contains("intensity") })
        #expect(messages.contains { $0.contains("only supported for the codex provider") })
        #expect(messages.contains { $0.contains("cooldownHours") } && messages.contains { $0.contains("whenRemainingBelow") })
    }
}
