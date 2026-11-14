import Foundation
import Testing
@testable import RingBarCore

/// The exact edges of the banked-reset spending checks: which live readings may ever lead to a spend.
struct BankedResetBoundaryTests {
    static let now = Banked.start

    static func live(used: Double, end: Date = now.addingTimeInterval(48 * 3_600), length: TimeInterval = T.week,
                     observed: Date = now, available: Int = 2) -> CodexAccountSnapshot {
        let reading = SourceReading(usedFraction: used, window: UsageWindow(start: end.addingTimeInterval(-length), end: end),
                                    observedAt: observed, source: "Codex app-server")
        let credits = (0..<available).map { ResetCredit(id: "c\($0)", status: "available", expiresAt: now.addingTimeInterval(86_400)) }
        return CodexAccountSnapshot(weekly: reading, availableResets: available, credits: credits, plan: "prolite")
    }

    static func accepted(_ live: CodexAccountSnapshot) -> Bool { BankedResetPolicy.spendProblem(live, now: now) == nil }

    @Test(arguments: [(0.0, true), (0.97, true), (1.0, true), (1.01, true), (1.0101, false), (1.5, false), (-0.001, false)])
    func usageMustBeBetweenNothingAndJustOverTheAllowance(used: Double, ok: Bool) {
        #expect(Self.accepted(Self.live(used: used)) == ok)
    }

    @Test(arguments: [(0.0, true), (60.0, true), (-60.0, true), (61.0, false), (-61.0, false), (-86_400.0, false)])
    func theWindowMustBeAWeekLong(delta: TimeInterval, ok: Bool) {
        #expect(Self.accepted(Self.live(used: 0.98, length: T.week + delta)) == ok)
    }

    @Test(arguments: [(1.0, true), (0.0, false), (-1.0, false), (-3_600.0, false)])
    func theWindowMustStillBeOpen(endsIn seconds: TimeInterval, ok: Bool) {
        #expect(Self.accepted(Self.live(used: 0.98, end: Self.now.addingTimeInterval(seconds))) == ok)
    }

    @Test(arguments: [(0.0, true), (-300.0, true), (-301.0, false), (120.0, true), (121.0, false)])
    func theReadingMustBeCurrent(offset: TimeInterval, ok: Bool) {
        #expect(Self.accepted(Self.live(used: 0.98, observed: Self.now.addingTimeInterval(offset))) == ok)
    }

    @Test func aReadingWithoutAWeeklyWindowNeverQualifies() {
        var live = Self.live(used: 0.99)
        live.weekly?.window = nil
        #expect(!Self.accepted(live))
        live.weekly = nil
        live.weeklyProblem = "weekly reading rejected: usage value out of range"
        #expect(BankedResetPolicy.spendProblem(live, now: Self.now) == "weekly reading rejected: usage value out of range")
    }

    @Test(arguments: [(0.97, true), (0.9699, false), (1.2, true), (0.5, false)])
    func theCheapHintIsInclusiveAtTheThreshold(used: Double, hint: Bool) {
        let cached = Banked.cached(used: used, now: Self.now)
        #expect(BankedResetPolicy.hint(cached, settings: Banked.settings(.auto), now: Self.now) == hint)
    }

    @Test func endedWindowsAndMissingReadingsGiveNoHint() {
        let ended = Banked.cached(used: 0.99, now: Self.now, end: Self.now)
        #expect(!BankedResetPolicy.hint(ended, settings: Banked.settings(.auto), now: Self.now))
        #expect(!BankedResetPolicy.hint(nil, settings: Banked.settings(.auto), now: Self.now))
        var noTime = Banked.cached(used: 0.99, now: Self.now)
        noTime.observedAt = nil
        #expect(!BankedResetPolicy.hint(noTime, settings: Banked.settings(.auto), now: Self.now))
    }

    func decide(_ live: CodexAccountSnapshot, _ settings: BankedResetSettings = Banked.settings(.auto),
                gap: TimeInterval = BankedResetPolicy.confirmationGap) -> BankedResetPolicy.Decision {
        var state = BankedResetState(hold: SpendHold(reason: .noHistory, counted: 30 * 86_400,
                                                     anchor: SpendClock.Reading(wall: Self.now, monotonic: 1_000, boot: "b")))
        _ = BankedResetPolicy.decide(live: live, state: &state, settings: settings,
                                     now: SpendClock.Reading(wall: Self.now, monotonic: 1_000, boot: "b"))
        let later = SpendClock.Reading(wall: Self.now.addingTimeInterval(gap), monotonic: 1_000 + gap, boot: "b")
        var confirmed = live
        confirmed.weekly?.observedAt = later.wall
        return BankedResetPolicy.decide(live: confirmed, state: &state, settings: settings, now: later)
    }

    @Test func exactlyAtTheThresholdAndExactlyTheGapItSpends() {
        #expect(decide(Self.live(used: 0.97)) == .consume(creditID: "c0"))
        #expect(decide(Self.live(used: 0.97), gap: BankedResetPolicy.confirmationGap - 1) == .wait("confirming the low reading"))
        if case .wait = decide(Self.live(used: 0.9699)) {} else { Issue.record("31 ‰ left is above a 3 % trigger") }
    }

    @Test(arguments: [(43_201.0, true), (43_200.0, true), (43_199.0, false), (3_600.0, false)])
    func aWeekResettingWithinMinHoursIsLeftAlone(endsIn seconds: TimeInterval, spends: Bool) {
        let decision = decide(Self.live(used: 0.99, end: Self.now.addingTimeInterval(seconds + BankedResetPolicy.confirmationGap)))
        #expect((decision == .consume(creditID: "c0")) == spends, "\(seconds) s before the reset at the second read")
    }

    @Test func noCreditMeansNoSpendEvenWhenOut() {
        if case .wait(let why) = decide(Self.live(used: 1.0, available: 0)) {
            #expect(why == "no banked resets available")
        } else {
            Issue.record("no credit must never consume")
        }
    }
}
