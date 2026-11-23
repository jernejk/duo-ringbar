import Foundation
import Testing
@testable import RingBarCore

struct PaceTests {
    let s = PaceSettings()

    func evaluate(used: Double, elapsed: Double) -> PaceResult {
        let snap = T.snapshot(used: used, elapsed: elapsed, at: T.date(2026, 11, 4, 12))
        return Pace.evaluate(used: used, window: snap.window!, observedAt: snap.observedAt!, settings: s)
    }

    @Test func ratioIsRawOnceGraceHasElapsed() {
        #expect(abs(evaluate(used: 0.10, elapsed: 0.10).ratio - 1.0) < 1e-9)
        #expect(abs(evaluate(used: 0.68, elapsed: 0.50).ratio - 1.36) < 1e-9)
    }

    @Test func denominatorFloorKeepsEarlyUsageQuiet() {
        let early = evaluate(used: 0.02, elapsed: 0.01)
        #expect(abs(early.ratio - 0.02 / 0.03) < 1e-9)
        #expect(early.status == .onPace && early.shadePosition == 0 && early.shadeOpacity == 0)
        #expect(evaluate(used: 0.005, elapsed: 0.01).status == .under)
        #expect(evaluate(used: 0.03, elapsed: 0.0).shadePosition == 0)
    }

    @Test(arguments: [
        (0.30, 0.50, PaceStatus.under),
        (0.46, 0.50, .onPace),
        (0.10, 0.10, .onPace),
        (0.09, 0.08, .onPace),
        (0.12, 0.08, .farOver),
        (0.24, 0.20, .over),
        (0.60, 0.50, .over),
        (0.68, 0.50, .farOver),
        (1.00, 0.70, .farOver),
    ])
    func labels(used: Double, elapsed: Double, expected: PaceStatus) {
        #expect(evaluate(used: used, elapsed: elapsed).status == expected)
    }

    @Test func earlyGraceIncludesThePaceLineAndTheThreePointBoundary() {
        for elapsed in [0.0, 0.01, 0.02] {
            for used in [elapsed, elapsed + 0.01, elapsed + s.graceFraction] {
                let result = evaluate(used: used, elapsed: elapsed)
                #expect(result.status == .onPace && result.shadeOpacity == 0 && result.projection == .none)
            }
        }
        let now = T.date(2026, 11, 4, 12)
        let early = evaluate(used: 0.02, elapsed: 0.01)
        #expect(RowPresenter.statusLine(early, stale: false, now: now, formatter: DisplayFormatter()) ==
                "On pace, 1 point ahead")
    }

    @Test func redThresholdMeansRunOutWithAQuarterLeft() throws {
        let r = evaluate(used: 0.40, elapsed: 0.30)
        #expect(r.status == .farOver)
        guard case .runsOut(let at, let beforeReset) = r.projection else {
            Issue.record("expected a run-out projection")
            return
        }
        let snap = T.snapshot(used: 0.40, elapsed: 0.30, at: T.date(2026, 11, 4, 12))
        #expect(abs(beforeReset / T.week - 0.25) < 1e-6)
        #expect(abs(at.timeIntervalSince(snap.window!.start) / T.week - 0.75) < 1e-6)
        #expect(r.shadePosition == 1)
    }

    @Test func projectionPolicy() {
        #expect(evaluate(used: 0.30, elapsed: 0.50).projection == .none)
        #expect(evaluate(used: 0.50, elapsed: 0.50).projection == .none)
        #expect(evaluate(used: 0.50, elapsed: 0.50).status == .onPace)
        let slightlyOver = evaluate(used: 0.51, elapsed: 0.50)
        #expect(slightlyOver.status == .onPace && slightlyOver.projection == .none)
        #expect(slightlyOver.shadePosition < 0.1 && slightlyOver.shadeOpacity < 0.3)
        #expect(evaluate(used: 0.05, elapsed: 0.01).projection == .tooEarly)
        #expect(evaluate(used: 1.0, elapsed: 0.80).projection == .usedUp)
        if case .runsOut = evaluate(used: 0.60, elapsed: 0.50).projection {} else { Issue.record("expected runsOut") }
    }

    @Test func tintFadesInOnlyAfterTheGrace() {
        #expect(evaluate(used: 0.40, elapsed: 0.50).shadeOpacity == 0)
        #expect(evaluate(used: 0.53, elapsed: 0.50).shadeOpacity == 0)
        #expect(evaluate(used: 0.10, elapsed: 0.08).shadeOpacity == 0)
        let fading = evaluate(used: 0.545, elapsed: 0.50).shadeOpacity
        #expect(fading > 0.2 && fading < 0.8)
        #expect(evaluate(used: 0.56, elapsed: 0.50).shadeOpacity > 0.99)
        var previous = 0.0
        for i in 0...80 {
            let o = evaluate(used: 0.50 + Double(i) / 1_000, elapsed: 0.50).shadeOpacity
            #expect(o >= previous)
            previous = o
        }
    }

    @Test func labelAndTintSwitchTogether() {
        for i in 0...200 {
            let r = evaluate(used: 0.50 + Double(i) / 2_000, elapsed: 0.50)
            let tinted = r.shadeOpacity > 0 && r.shadePosition > 0
            #expect(tinted == (r.status == .over || r.status == .farOver))
        }
    }

    @Test func gateIsFullyOpenOnceThresholdsMeanRunOutTimes() {
        for elapsed in stride(from: 0.40, through: 0.9, by: 0.05) {
            #expect(evaluate(used: elapsed * 1.151, elapsed: elapsed).shadeOpacity > 0.99)
        }
        for elapsed in stride(from: 0.20, through: 0.7, by: 0.05) {
            #expect(evaluate(used: elapsed * 1.334, elapsed: elapsed).shadeOpacity > 0.99)
        }
    }

    @Test func deltaPoints() {
        #expect(abs(evaluate(used: 0.56, elapsed: 0.50).deltaPoints - 6) < 1e-9)
    }
}

struct ShadeTests {
    let s = PaceSettings()

    @Test func positionIsContinuousAtThresholds() {
        let eps = 1e-9
        #expect(Pace.shadePosition(ratio: s.yellowAt, settings: s) == 0)
        #expect(Pace.shadePosition(ratio: s.yellowAt + eps, settings: s) < 1e-6)
        #expect(abs(Pace.shadePosition(ratio: s.orangeAt - eps, settings: s) - 0.5) < 1e-6)
        #expect(abs(Pace.shadePosition(ratio: s.orangeAt, settings: s) - 0.5) < 1e-9)
        #expect(abs(Pace.shadePosition(ratio: s.redAt - eps, settings: s) - 1) < 1e-6)
        #expect(Pace.shadePosition(ratio: 9, settings: s) == 1)
    }

    @Test func alphaRampIsMonotonicAndHitsItsStops() {
        #expect(Shade.alpha(position: 0) == 0)
        #expect(Shade.alpha(position: 0.02) < 0.01)
        #expect(abs(Shade.alpha(position: 0.5) - 0.35) < 1e-9)
        #expect(abs(Shade.alpha(position: 1) - 0.85) < 1e-9)
        var previous = -1.0
        for i in 0...200 {
            let a = Shade.alpha(position: Double(i) / 200)
            #expect(a >= previous)
            previous = a
        }
    }

    @Test func colourEndpointsFollowThePalette() {
        let p = Palette.forAppearance(.dark, monochrome: false)
        let start = Shade.color(position: 0.0001, palette: p)
        let mid = Shade.color(position: 0.5, palette: p)
        let end = Shade.color(position: 1, palette: p)
        #expect(abs(start.g - p.yellow.g) < 0.01)
        #expect(abs(mid.g - p.orange.g) < 1e-9)
        #expect(abs(end.r - p.red.r) < 1e-9 && abs(end.g - p.red.g) < 1e-9)
    }

    @Test func monochromePaletteIsBlackForTemplates() {
        let p = Palette.forAppearance(.light, monochrome: true)
        let c = Shade.color(position: 1, palette: p)
        #expect(c.r == 0 && c.g == 0 && c.b == 0 && c.a > 0.8)
    }
}
