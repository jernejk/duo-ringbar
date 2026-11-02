import Foundation
import Testing
@testable import RingBarCore

struct CelebrationDetectorTests {
    let config = T.config([T.sub("x")])
    let base = T.date(2026, 11, 4, 12)

    func state(used: Double, elapsed: Double, at minutes: Double, windowShift: TimeInterval = 0, age: TimeInterval = 60) -> SubscriptionState {
        let observed = base.addingTimeInterval(minutes * 60)
        var snap = T.snapshot(used: used, elapsed: elapsed, at: observed)
        snap.window = snap.window.map { UsageWindow(start: $0.start.addingTimeInterval(windowShift), end: $0.end.addingTimeInterval(windowShift)) }
        return StateBuilder.build(T.sub("x"), snapshot: snap, config: config, now: observed.addingTimeInterval(age))
    }

    @Test func theFirstReadingOnlySeeds() {
        var d = CelebrationDetector()
        #expect(d.events(for: [state(used: 0.9, elapsed: 0.5, at: 0)], now: base).isEmpty)
    }

    @Test func overPaceFiresOnceUntilBackUnderPace() {
        var d = CelebrationDetector()
        _ = d.events(for: [state(used: 0.40, elapsed: 0.50, at: 0)], now: base)
        #expect(d.events(for: [state(used: 0.62, elapsed: 0.50, at: 5)], now: base).map(\.kind) == [.overPace])
        #expect(d.events(for: [state(used: 0.70, elapsed: 0.50, at: 10)], now: base).isEmpty)
        #expect(d.events(for: [state(used: 0.515, elapsed: 0.52, at: 15)], now: base).isEmpty)
        #expect(d.events(for: [state(used: 0.64, elapsed: 0.52, at: 20)], now: base).isEmpty)
        _ = d.events(for: [state(used: 0.40, elapsed: 0.55, at: 25)], now: base)
        #expect(d.events(for: [state(used: 0.75, elapsed: 0.56, at: 30)], now: base).map(\.kind) == [.overPace])
    }

    @Test func aNewWindowCelebratesUnlessRingBarJustUsedABankedReset() {
        var d = CelebrationDetector()
        _ = d.events(for: [state(used: 0.80, elapsed: 0.99, at: 0)], now: base)
        let afterReset = state(used: 0.01, elapsed: 0.001, at: 30, windowShift: 6 * 86_400)
        #expect(d.events(for: [afterReset], now: base).map(\.kind) == [.weeklyReset])

        var suppressed = CelebrationDetector()
        _ = suppressed.events(for: [state(used: 0.80, elapsed: 0.99, at: 0)], now: base)
        suppressed.suppressReset(for: "x", until: base.addingTimeInterval(900))
        #expect(suppressed.events(for: [afterReset], now: base).isEmpty)
    }

    @Test func staleReadingsNeverCelebrate() {
        var d = CelebrationDetector()
        _ = d.events(for: [state(used: 0.40, elapsed: 0.50, at: 0)], now: base)
        #expect(d.events(for: [state(used: 0.70, elapsed: 0.50, at: 5, age: 3_600)], now: base).isEmpty)
    }

    @Test func aReloadReseedsButKeepsBankedResetSuppression() {
        var d = CelebrationDetector()
        _ = d.events(for: [state(used: 0.40, elapsed: 0.50, at: 0)], now: base)
        d.suppressReset(for: "x", until: base.addingTimeInterval(900))
        d.forgetBaselines()
        #expect(d.events(for: [state(used: 0.70, elapsed: 0.50, at: 5)], now: base).isEmpty)
        #expect(d.events(for: [state(used: 0.01, elapsed: 0.001, at: 10, windowShift: 6 * 86_400)], now: base).isEmpty)
    }

    @Test func onlyOneCelebrationPlaysAtATime() {
        var gate = CelebrationGate()
        let first = gate.begin(at: 0)
        let overlapping = gate.begin(at: 1)
        let afterAStuckPlay = gate.begin(at: 1 + CelebrationGate.maxPlay)
        gate.end(1)
        let lateCompletionIgnored = gate.begin(at: 2 + CelebrationGate.maxPlay)
        gate.end(2)
        let next = gate.begin(at: 3 + CelebrationGate.maxPlay)
        #expect(first == .play(1) && overlapping == .skip && afterAStuckPlay == .replace(2))
        #expect(lateCompletionIgnored == .skip && next == .play(3))
    }
}

struct NewSettingsValidationTests {
    @Test func defaultsAreValidAndBankedResetsStartOff() throws {
        let home = try TempHome()
        let config = RingBarConfig.builtInDefault
        #expect(ConfigValidator.validate(config, home: home.url).filter(\.isError).isEmpty)
        #expect(config.celebrations.enabled && config.celebrations.overPace == "rain")
        let codex = config.rings[0].orderedSubscriptions[1]
        #expect(codex.bankedResets?.mode == .off && codex.bankedResets?.whenRemainingBelow == 0.03 && codex.bankedResets?.cooldownHours == 24)
    }

    @Test func badCelebrationAndBankedSettingsAreRejected() throws {
        let home = try TempHome()
        var config = T.config([T.sub("c", provider: .claude)])
        config.celebrations.overPace = "glitter"
        config.celebrations.intensity = 9
        config.rings[0].subscriptions[0].bankedResets = BankedResetSettings(mode: .auto)
        var codex = T.sub("x", provider: .codex)
        var b = BankedResetSettings(mode: .auto)
        b.cooldownHours = 0
        b.whenRemainingBelow = 0.9
        codex.bankedResets = b
        config.rings[0].subscriptions.append(codex)
        let messages = ConfigValidator.validate(config, home: home.url).filter(\.isError).map(\.message)
        #expect(messages.contains { $0.contains("glitter") })
        #expect(messages.contains { $0.contains("intensity") })
        #expect(messages.contains { $0.contains("only supported for the codex provider") })
        #expect(messages.contains { $0.contains("cooldownHours") } && messages.contains { $0.contains("whenRemainingBelow") })
    }
}
