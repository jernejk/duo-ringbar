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

    @Test func overPaceCarriesTheProjectionOnItsOwnLine() {
        let r = row(used: 0.60, elapsed: 0.50)
        #expect(r.lines[1].text == "Over pace (+10 pts ahead)" && r.lines[1].tone == .warning)
        #expect(r.lines[2].text == "Runs out ~Sat 05:58, 1d 4h before reset")
        #expect(r.lines[2].tone == .warning)
        #expect(r.lines[3].text.hasPrefix("Resets "))
        let far = row(used: 0.75, elapsed: 0.50)
        #expect(far.lines[1].text == "Far over (+25 pts ahead)" && far.lines[1].tone == .critical)
        #expect(far.lines[2].text.hasPrefix("Runs out ~") && far.lines[2].tone == .critical)
    }

    @Test func aProjectionThatHasPassedOrIsTooEarlySaysSo() {
        let passed = row(used: 0.90, elapsed: 0.60, ageMinutes: 11.5 * 60)
        #expect(passed.stale && passed.lines[1].text == "Far over (+30 pts ahead)")
        #expect(passed.lines[2].text.hasPrefix("Projected run-out ~") && passed.lines[2].text.hasSuffix(" has passed"))
        let early = row(used: 0.05, elapsed: 0.01)
        #expect(early.lines[1].text == "Fast start (+4 pts ahead)" && early.lines[1].tone == .secondary)
        #expect(early.shadeOpacity == 0)
        #expect(early.lines[2].text == "Too early in the window to project a run-out")
        let snapshot = T.snapshot(used: 0.05, elapsed: 0.01, at: now)
        let state = StateBuilder.build(T.sub(), snapshot: snapshot, config: T.config([T.sub()]), now: now)
        #expect(RowPresenter.accessibilitySummary([state]).contains("fast start, too early to project"))
    }

    @Test func smallLeadsReadOnPace() {
        let r = row(used: 0.52, elapsed: 0.50)
        #expect(r.lines[1].text == "On pace (+2 pts ahead)" && r.lines[1].tone == .secondary)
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

struct DemoConfigTests {
    @Test func theDemoIsValidReadsNothingAndNamesItsStandInSources() async throws {
        let home = try TempHome()
        let demo = RingBarConfig.demo
        #expect(ConfigValidator.validate(demo, home: home.url).filter { $0.isError }.isEmpty)
        let subs = demo.enabledRings.flatMap(\.orderedSubscriptions)
        #expect(subs.allSatisfy { [.fixture, .grok, .muse].contains($0.provider) })

        let now = T.date(2026, 11, 4, 12)
        let env = RingBarEnvironment(home: home.url, clock: { now })
        var rows: [String: RowPresentation] = [:]
        for sub in subs {
            let state = StateBuilder.build(sub, snapshot: await ProviderFactory.make(sub, config: demo, env: env).fetch(),
                                           config: demo, now: now)
            rows[sub.id] = RowPresenter.present(state, now: now, formatter: DisplayFormatter(timeZone: T.brisbane))
        }
        #expect(rows["claude-demo"]?.lines.last?.text == "usage-guard cache · 2 min ago")
        #expect(rows["codex-demo"]?.lines.last?.text == "Codex rollouts · Pro 100 · 6 min ago")
        #expect(rows["antigravity-demo"]?.lines.first?.text
                == "No reliable reading — usage-guard cache: has Antigravity quotas but no reading time, so they cannot be trusted")
        #expect(rows["grok-demo"]?.lines.first?.text.hasPrefix("No reliable reading — no Grok source configured") == true)
        #expect(!rows.values.flatMap(\.lines).contains { $0.text.contains("fixture") })
    }
}
