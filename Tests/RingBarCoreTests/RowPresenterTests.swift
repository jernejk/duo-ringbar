import Foundation
import Testing
@testable import RingBarCore

struct RowPresenterTests {
    let formatter = DisplayFormatter(timeZone: T.brisbane)
    let now = T.date(2026, 11, 4, 22)

    func row(used: Double, elapsed: Double, ageMinutes: Double = 2) -> RowPresentation {
        let observed = now.addingTimeInterval(-ageMinutes * 60)
        let snap = T.snapshot(used: used, elapsed: elapsed, at: observed)
        let state = StateBuilder.build(T.sub(), snapshot: snap, config: T.config([T.sub()]), now: now)
        return RowPresenter.present(state, now: now, formatter: formatter)
    }

    @Test func showsUsedLeftElapsedStatusResetAndSource() {
        let r = row(used: 0.30, elapsed: 0.50)
        #expect(r.trailing == "30% used")
        #expect(r.lines[0].text == "70% left · 50% of week elapsed")
        #expect(r.lines[1].text == "Under pace" && r.lines[1].tone == .secondary)
        #expect(r.lines[2].text.hasPrefix("Resets ") && r.lines[2].text.contains("· in 3d 11h"))
        #expect(r.lines[3].text == "test · 2 min ago")
        #expect(r.tick.map { abs($0 - 0.5) < 1e-9 } == true)
    }

    @Test func overPaceCarriesTheProjection() {
        let r = row(used: 0.60, elapsed: 0.50)
        #expect(r.lines[1].tone == .warning)
        #expect(r.lines[1].text.hasPrefix("Over pace, 10 points ahead · runs out ~"))
        #expect(r.lines[1].text.hasSuffix("early)"))
        let far = row(used: 0.75, elapsed: 0.50)
        #expect(far.lines[1].tone == .critical && far.lines[1].text.hasPrefix("Far over, 25 points ahead"))
    }

    @Test func smallLeadsReadOnPace() {
        let r = row(used: 0.52, elapsed: 0.50)
        #expect(r.lines[1].text == "On pace, 2 points ahead" && r.lines[1].tone == .secondary)
    }

    @Test func staleRowsSayElapsedAtReading() {
        let r = row(used: 0.30, elapsed: 0.50, ageMinutes: 90)
        #expect(r.stale)
        #expect(r.lines[0].text.hasSuffix("elapsed at reading"))
        #expect(r.lines.last?.text.contains("(stale)") == true)
    }

    @Test func unknownRowsExplainWhy() {
        let snap = UsageSnapshot.unknown(source: "x", fetchedAt: now, reason: "no verified Grok usage source yet")
        let state = StateBuilder.build(T.sub(), snapshot: snap, config: T.config([T.sub()]), now: now)
        let r = RowPresenter.present(state, now: now, formatter: formatter)
        #expect(r.trailing == "—" && r.remaining == nil && r.tick == nil)
        #expect(r.lines.first?.text == "No reliable reading — no verified Grok usage source yet")
    }

    @Test func accessibilityLabelHasEverything() {
        let r = row(used: 0.30, elapsed: 0.50)
        #expect(r.accessibilityLabel.contains("30% used") && r.accessibilityLabel.contains("Under pace"))
    }
}
