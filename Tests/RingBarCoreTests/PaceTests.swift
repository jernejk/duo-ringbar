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
        #expect(early.shadePosition == 0)
        #expect(evaluate(used: 0.03, elapsed: 0.0).shadePosition == 0)
    }

    @Test(arguments: [
        (0.30, 0.50, PaceStatus.under),
        (0.46, 0.50, .onPace),
        (0.10, 0.10, .onPace),
        (0.09, 0.08, .over),
        (0.60, 0.50, .over),
        (0.68, 0.50, .farOver),
        (1.00, 0.70, .farOver),
    ])
    func labels(used: Double, elapsed: Double, expected: PaceStatus) {
        #expect(evaluate(used: used, elapsed: elapsed).status == expected)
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
        #expect(slightlyOver.status == .over && slightlyOver.shadePosition < 0.1)
        if case .runsOut = slightlyOver.projection {} else { Issue.record("Over must carry a projection") }
        #expect(evaluate(used: 0.05, elapsed: 0.01).projection == .tooEarly)
        #expect(evaluate(used: 1.0, elapsed: 0.80).projection == .usedUp)
        if case .runsOut = evaluate(used: 0.60, elapsed: 0.50).projection {} else { Issue.record("expected runsOut") }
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
        #expect(abs(Shade.alpha(position: 0.5) - Shade.orangeAlpha) < 1e-9)
        #expect(abs(Shade.alpha(position: 1) - Shade.redAlpha) < 1e-9)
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
