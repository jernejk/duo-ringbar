import Foundation
import Testing
@testable import RingBarCore

struct WindowTests {
    @Test func fixedWindowElapsed() {
        let end = T.date(2026, 11, 8, 10)
        let w = UsageWindow.fixed(end: end, length: T.week)
        #expect(w.elapsedFraction(at: T.date(2026, 11, 1, 10)) == 0)
        #expect(abs(w.elapsedFraction(at: T.date(2026, 11, 4, 22)) - 0.5) < 1e-9)
        #expect(w.elapsedFraction(at: T.date(2026, 11, 9)) == 1)
        #expect(w.kind == .week)
    }

    @Test func februaryIsTwentyEightDays() {
        let utc = TimeZone(identifier: "UTC")!
        let w = UsageWindow.calendarMonthUTC(endingAt: T.date(2027, 3, 1, zone: utc))!
        #expect(w.start == T.date(2027, 2, 1, zone: utc))
        #expect(w.duration == 28 * 86_400)
        #expect(abs(w.elapsedFraction(at: T.date(2027, 2, 15, zone: utc)) - 0.5) < 1e-9)
        #expect(w.kind == .month)
    }

    @Test func brisbaneSundayResetBoundaries() throws {
        let reset = try #require(RecurringReset.parse("SUN 10:00 Australia/Brisbane"))
        let before = try #require(reset.window(containing: T.date(2026, 11, 8, 9, 59)))
        #expect(before.end == T.date(2026, 11, 8, 10))
        #expect(before.start == T.date(2026, 11, 1, 10))
        #expect(before.elapsedFraction(at: T.date(2026, 11, 8, 9, 59)) > 0.9999)

        let after = try #require(reset.window(containing: T.date(2026, 11, 8, 10, 0, 1)))
        #expect(after.start == T.date(2026, 11, 8, 10))
        #expect(after.end == T.date(2026, 11, 15, 10))
        #expect(after.elapsedFraction(at: T.date(2026, 11, 8, 10, 0, 1)) < 0.0001)
        #expect(after.duration == T.week)

        let exactly = try #require(reset.window(containing: T.date(2026, 11, 8, 10)))
        #expect(exactly.start == T.date(2026, 11, 8, 10))
    }

    @Test func sydneyDSTWeekIs167Hours() throws {
        let reset = try #require(RecurringReset.parse("SUN 10:00 Australia/Sydney"))
        let w = try #require(reset.window(containing: T.date(2026, 10, 1, 12, zone: T.sydney)))
        #expect(w.start == T.date(2026, 9, 27, 10, zone: T.sydney))
        #expect(w.end == T.date(2026, 10, 4, 10, zone: T.sydney))
        #expect(w.duration == 167 * 3_600)
    }

    @Test func nonexistentLocalTimeResolvesForward() throws {
        let reset = try #require(RecurringReset.parse("SUN 02:30 Australia/Sydney"))
        let w = try #require(reset.window(containing: T.date(2026, 10, 3, 12, zone: T.sydney)))
        #expect(w.end == T.date(2026, 10, 4, 3, 30, zone: T.sydney))
    }

    @Test func monthlyFallback() throws {
        let reset = try #require(RecurringReset.parse("MONTH 1 00:00 UTC"))
        let utc = TimeZone(identifier: "UTC")!
        let w = try #require(reset.window(containing: T.date(2026, 11, 20, zone: utc)))
        #expect(w.start == T.date(2026, 11, 1, zone: utc))
        #expect(w.end == T.date(2026, 12, 1, zone: utc))
    }

    @Test(arguments: ["", "SUN", "SUN 10:00", "XYZ 10:00 UTC", "SUN 25:00 UTC", "SUN 10:00 Mars/Base",
                      "MONTH 31 00:00 UTC", "MONTH x 00:00 UTC"])
    func rejectsBadFallbacks(_ text: String) {
        #expect(RecurringReset.parse(text) == nil)
    }

    @Test func expiryUsesTheExactInstantNotTheRoundedOne() {
        let config = T.config([T.sub()])
        let end = T.date(2026, 11, 8, 9, 59, 59.936)
        let observed = T.date(2026, 11, 8, 9)
        let snap = UsageSnapshot(usedFraction: 0.5, window: .fixed(end: end, length: T.week), source: "t",
                                 observedAt: observed, fetchedAt: observed)
        let live = StateBuilder.build(T.sub(), snapshot: snap, config: config, now: end.addingTimeInterval(-0.01))
        #expect(live.freshness != .unknown)
        let gone = StateBuilder.build(T.sub(), snapshot: snap, config: config, now: end)
        #expect(gone.freshness == .unknown)
        #expect(gone.unknownReason?.contains("reset at") == true)
        #expect(DisplayFormatter(timeZone: T.brisbane).dayDateTime(end) == "Sun 8 Nov 10:00")
    }

    @Test func sameWindowToleranceAbsorbsJitter() {
        let a = UsageWindow.fixed(end: T.date(2026, 11, 8, 9, 59, 59.936), length: T.week)
        let b = UsageWindow.fixed(end: T.date(2026, 11, 8, 10), length: T.week)
        #expect(a.isSameWindow(as: b))
        #expect(!a.isSameWindow(as: .fixed(end: T.date(2026, 11, 8, 11), length: T.week)))
    }
}

struct FormattingTests {
    @Test func durations() {
        #expect(DisplayFormatter.duration(30) == "<1m")
        #expect(DisplayFormatter.duration(12 * 60) == "12m")
        #expect(DisplayFormatter.duration(3 * 3_600 + 5 * 60) == "3h 5m")
        #expect(DisplayFormatter.duration(6 * 86_400 + 11 * 3_600 + 59 * 60) == "6d 11h")
    }

    @Test func percents() {
        #expect(DisplayFormatter.percent(0.08) == "8%")
        #expect(DisplayFormatter.percent(0.004) == "<1%")
        #expect(DisplayFormatter.percent(0) == "0%")
    }

    @Test func ages() {
        #expect(DisplayFormatter.age(10) == "just now")
        #expect(DisplayFormatter.age(150) == "2 min ago")
        #expect(DisplayFormatter.age(3 * 3_600 + 10) == "3 h ago")
    }
}
