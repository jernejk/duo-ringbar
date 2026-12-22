import CoreGraphics
import Foundation
import Testing
@testable import RingBarCore
@testable import RingBarDashboard

struct PaceOutlookTests {
    let now = HistoryFixture.time
    let formatter = DisplayFormatter(timeZone: TimeZone(identifier: "Australia/Brisbane")!)

    func outlook(_ id: String = "one", used: Double, elapsed: Double, age: Double = 0, length: Double = T.week) -> PaceOutlook {
        let sub = T.sub(id, provider: .codex), config = T.config([sub])
        let snapshot = T.snapshot(used: used, elapsed: elapsed, at: now.addingTimeInterval(-age), length: length)
        return PaceOutlook(QuotaInsight(StateBuilder.build(sub, snapshot: snapshot, config: config, now: now), config: config, now: now))
    }

    @Test func distanceFromAnEvenPaceIsGivenInTime() throws {
        let over = outlook(used: 0.7, elapsed: 0.5)
        #expect(abs(try #require(over.lead) - 0.2 * T.week) < 1)
        #expect(over.verdict == .over && over.needsCare && over.headline == "1.4 days over pace")
        #expect(try #require(over.forecast(formatter)).hasPrefix("out "))
        let under = outlook(used: 0.4, elapsed: 0.5)
        #expect(!under.needsCare && under.headline == "17 h under pace")
        #expect(under.forecast(formatter) == "about 80% by the reset")
        #expect(under.forecast(formatter, brief: true) == "~80% by reset")
        #expect(outlook(used: 0.5, elapsed: 0.5).headline == "On pace")
        let burn = outlook(used: 0.1, elapsed: 0.8)
        #expect(burn.verdict == .burn && burn.forecast(formatter, brief: true) == "~88% unused")
        let gone = outlook(used: 1, elapsed: 0.5)
        #expect(gone.verdict == .usedUp && gone.headline == "Used up")
        #expect(try #require(gone.forecast(formatter)).hasPrefix("back "))
        #expect(gone.budget == nil)
    }

    @Test func budgetsTurnHourlyOnTheLastDay() throws {
        let midweek = outlook(used: 0.5, elapsed: 0.5)
        #expect(!midweek.hourly)
        #expect(abs(try #require(midweek.budget) - 0.5 / 3.5) < 0.0001)
        #expect(abs(try #require(midweek.rate) - 0.5 / 3.5) < 0.0001)
        let last = outlook(used: 0.5, elapsed: 1 - 10.0 / 168)
        #expect(last.hourly)
        #expect(abs(try #require(last.budget) - 0.05) < 0.0001)
    }

    @Test func anOldReadingIsAFloorAndMakesNoForecast() {
        let old = outlook(used: 0.5, elapsed: 0.8, age: 15 * 3600)
        #expect(old.atLeast && old.known)
        #expect(old.forecast(formatter) == nil)
        #expect(!outlook(used: 0.5, elapsed: 0.8, age: 600).atLeast)
    }

    @Test func theSummaryNamesTheFirstRunOutAndTheMostRoom() {
        let items = [outlook("late", used: 0.6, elapsed: 0.5), outlook("soon", used: 0.95, elapsed: 0.5), outlook("room", used: 0.05, elapsed: 0.5)]
        let ranked = PaceOutlook.ranked(items)
        #expect(ranked.map(\.id) == ["soon", "late", "room"])
        let summary = PaceSummary(items, formatter: formatter)
        #expect(summary.title == "2 of 3 over pace" && summary.alarming)
        #expect(summary.detail.hasPrefix("soon runs out first, ") && summary.detail.contains("Most room: room, "))
        #expect(PaceSummary([items[2]], formatter: formatter).title == "On track")
        #expect(PaceSummary([], formatter: formatter).title == "Nothing to follow yet")
        #expect(PaceSummary([outlook(used: 1, elapsed: 0.5)], formatter: formatter).detail.contains("used up until"))
    }

    @Test func nearbyDatesReadAsPeopleSayThem() {
        // HistoryFixture.time falls somewhere in a day; count from that day's noon.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = formatter.timeZone
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now)!
        #expect(formatter.near(noon.addingTimeInterval(3600), now: noon) == "today 13:00")
        #expect(formatter.near(noon.addingTimeInterval(86_400), now: noon) == "tomorrow 12:00")
        #expect(formatter.near(noon.addingTimeInterval(3 * 86_400), now: noon) == formatter.dayTime(noon.addingTimeInterval(3 * 86_400)))
        #expect(!formatter.near(noon.addingTimeInterval(9 * 86_400), now: noon).contains(":"))
        #expect(PaceOutlook.span(86_400) == "1 day" && PaceOutlook.span(9.14 * 86_400) == "9.1 days")
        #expect(PaceOutlook.span(5 * 3600) == "5 h" && PaceOutlook.span(40 * 60) == "40 min")
    }
}

struct StarredLimitTests {
    let now = HistoryFixture.time

    func state(_ config: RingBarConfig, _ sub: SubscriptionConfig) -> SubscriptionState {
        var snapshot = T.snapshot(used: 0.3, elapsed: 0.5, at: now)
        snapshot.quotas = [
            QuotaReading(key: "5h", title: "5h", used: 0.2, window: .fixed(end: now.addingTimeInterval(7200), length: 18_000), observedAt: now),
            QuotaReading(key: "opus", title: "Opus", used: 0.9, window: .fixed(end: now.addingTimeInterval(86_400), length: T.week), observedAt: now),
        ]
        return StateBuilder.build(sub, snapshot: snapshot, config: config, now: now)
    }

    @Test func withoutStarsEveryWeeklyHeadlineIsFollowed() {
        let sub = T.sub("one", provider: .claude), config = T.config([sub])
        let quotas = QuotaInsight.expand([state(config, sub)], config: config, now: now)
        #expect(quotas.count == 3)
        #expect(quotas.filter(config.follows).map(\.id) == ["one"])
        #expect(config.followsAccount("one") && config.trayRings.flatMap(\.subscriptions).map(\.id) == ["one"])
    }

    @Test func theFirstStarKeepsTheDefaultsAndLaterOnesAreExact() {
        let sub = T.sub("one", provider: .claude), config = T.config([sub])
        let quotas = QuotaInsight.expand([state(config, sub)], config: config, now: now)
        let more = config.starring("one:opus", true, among: quotas)
        #expect(more.insights.starred == ["one", "one:opus"])
        let only = more.starring("one", false, among: quotas)
        #expect(only.insights.starred == ["one:opus"])
        #expect(quotas.filter(only.follows).map(\.id) == ["one:opus"])
        // The menu row and the icon segment show the starred limit, under the subscription's own id.
        #expect(only.lead(state(only, sub), now: now).id == "one:opus")
        let segment = Attention.iconSelection(for: only.trayRings[0], states: [state(only, sub)], config: only, now: now)
        #expect(segment.map(\.id) == ["one"] && segment.map(\.used) == [0.9])
        let none = only.starring("one:opus", false, among: quotas)
        #expect(none.insights.starred == [] && !none.followsAccount("one") && none.trayRings.isEmpty)
    }

    @Test func starsSurviveSavingAndUnknownKeysAreStillReported() throws {
        let home = try TempHome()
        let url = try home.write("config.json", RingBarConfig.defaultJSON)
        let store = ConfigStore(url: url, home: home.url)
        let first = store.load(createIfMissing: false, lastGood: nil)
        var edited = first.config
        edited.insights.starred = ["claude-personal"]
        edited.insights.detailedMenu = true
        edited.insights.tray = .starred
        try store.saveSettings(edited, expected: first.stamp).get()
        let second = store.load(createIfMissing: false, lastGood: nil)
        #expect(second.config == edited && second.issues.isEmpty)
        // Going back to the default removes the key instead of leaving a stale list behind.
        var cleared = second.config
        cleared.insights.starred = nil
        cleared.insights.detailedMenu = nil
        try store.saveSettings(cleared, expected: second.stamp).get()
        #expect(store.load(createIfMissing: false, lastGood: nil).config == cleared)
    }

    @Test func aGlanceRowIsShortAndSaysWhatMatters() {
        let sub = T.sub("one", provider: .claude), config = T.config([sub])
        let row = RowPresenter.glance(state(config, sub), config: config, now: now, formatter: DisplayFormatter())
        #expect(row.trailing == "70% left" && row.mark == .claude)
        // The headline, plus the model limit that is about to run out. The calm 5-hour window stays out of the way.
        #expect(row.lines.count == 2)
        #expect(row.lines[0].text.contains("under pace") && row.lines[0].trailing != nil)
        #expect(row.lines[1].text.hasPrefix("Opus · 10% left"))
        let missing = RowPresenter.glance(StateBuilder.build(sub, snapshot: nil, config: config, now: now), config: config, now: now,
                                          formatter: DisplayFormatter())
        #expect(missing.trailing == "—" && missing.lines.count == 1)
    }

    @Test @MainActor func theDashboardFollowsStars() async {
        let fixture = FixtureHistory()
        let model = DashboardModel(history: fixture, states: fixture.states, config: FixtureHistory.config, now: fixture.end,
                                   scope: .starred, price: FixtureHistory.price)
        await model.load()
        let all = model.quotas.map(\.id)
        #expect(!all.isEmpty && model.quotas.allSatisfy { !$0.short })
        let first = model.quotas[0]
        model.toggleStar(first)
        #expect(!model.quotas.contains { $0.id == first.id } && model.quotas.count == all.count - 1)
        model.resetStars()
        #expect(model.quotas.map(\.id) == all)
        model.reveal(first.id)
        #expect(model.page == .burn && model.selected == first.id)
    }
}

struct BrandMarkTests {
    @Test func everyMarkIsDrawnInsideItsBox() {
        for mark in BrandMark.allCases {
            let box = mark.path.boundingBoxOfPath
            #expect(!mark.path.isEmpty, "\(mark)")
            #expect(box.minX >= -0.2 && box.minY >= -0.2 && box.maxX <= 24.2 && box.maxY <= 24.2, "\(mark) \(box)")
            #expect(max(box.width, box.height) > 18, "\(mark) \(box)")
            #expect(abs(mark.path(size: 12).boundingBoxOfPath.width - box.width / 2) < 0.01)
        }
    }

    @Test func compactNumbersAndArcFlagsParse() {
        // A circle drawn as two arcs with every separator left out that can be.
        let circle = SVGPath.parse("M2 12a10 10 0 0120 0 10 10 0 01-20 0z").boundingBoxOfPath
        #expect(abs(circle.minX - 2) < 0.01 && abs(circle.maxX - 22) < 0.01 && abs(circle.minY - 2) < 0.01 && abs(circle.maxY - 22) < 0.01)
        let box = SVGPath.parse("M1.5.5h2v2.25l-2-.25z").boundingBoxOfPath
        #expect(box == CGRect(x: 1.5, y: 0.5, width: 2, height: 2.25))
    }
}
