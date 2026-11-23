import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import RingBarCore

/// Fixes for Astra 6.2's final review (review A) that the lead made at the app and source level.
struct FinalReviewFixTests {
    let now = T.date(2026, 11, 24, 3)

    // A1 (critical): only the production bundle may construct banked-reset controllers.
    @Test func onlyTheProductionBuildMayUseBankedResets() {
        #expect(BankedResetBuildGate.allowed(bundleIdentifier: "me.jkdev.RingBar"))
        #expect(!BankedResetBuildGate.allowed(bundleIdentifier: "me.jkdev.RingBar.dev"))
        #expect(!BankedResetBuildGate.allowed(bundleIdentifier: nil))
    }

    // A23: a headline-group switch seeds the over-pace latch from the new group, so its existing state isn't a crossing.
    @Test func aSwitchToAGroupAlreadyOverPaceIsNotCelebratedLater() {
        let sub = T.sub("agy")
        let config = T.config([sub])
        func state(used: Double, elapsed: Double, plan: String) -> SubscriptionState {
            let snapshot = T.snapshot(used: used, elapsed: elapsed, at: now, plan: plan)
            return StateBuilder.build(sub, snapshot: snapshot, config: config, now: now)
        }
        var detector = CelebrationDetector()
        #expect(detector.events(for: [state(used: 0.20, elapsed: 0.40, plan: "Gemini Models")], now: now).isEmpty)
        let switched = state(used: 0.70, elapsed: 0.40, plan: "Claude and GPT models")
        #expect(switched.pace?.status == .farOver)
        #expect(detector.events(for: [switched], now: now).isEmpty)
        #expect(detector.events(for: [switched], now: now).isEmpty)  // the next identical reading isn't a crossing either
    }

    // A24: the menu rounds a score's fraction to the nearest tenth, so 0.06 outranks 0.04 within a tier.
    @Test func menuOrderRoundsToTheNearestTenth() {
        let a = Attention.menuKey(StateBuilder.build(T.sub("a"), snapshot: T.snapshot(used: 0.47, elapsed: 0.5, at: now),
                                                     config: T.config([T.sub("a")]), now: now))
        #expect(a.tier == 1)
        func calm(_ id: String, catchUp: Double) -> SubscriptionState {
            // used = 1 − catchUp·(1 − e) at e = 0.5 gives the wanted catchUp while staying calm.
            let used = 1 - catchUp * 0.5
            return StateBuilder.build(T.sub(id), snapshot: T.snapshot(used: used, elapsed: 0.5, at: now),
                                      config: T.config([T.sub(id)]), now: now)
        }
        let low = calm("low", catchUp: exp(0.04 * 3 / 0.999))   // fraction ≈ 0.04
        let high = calm("high", catchUp: exp(0.06 * 3 / 0.999))  // fraction ≈ 0.06
        #expect(Attention.menuOrder([low, high]).map(\.id) == ["high", "low"])
    }

    // A5: a cached T3 binding doesn't outlive ~/.claude being redirected to another account.
    @Test func aRedirectedClaudeRootRevokesTheCachedBinding() async throws {
        let home = try TempHome()
        try home.writeT3Settings("{}")
        let source = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 720 * 60)
        #expect(await source.bindingProblem() == nil)
        try FileManager.default.removeItem(at: home.path(".claude"))
        try home.symlink(".claude", to: home.path(".claude-asf").path)
        #expect(await source.bindingProblem()?.contains("~/.claude") == true)
    }

    // A4: a failed agy run whose output says a model turn ran revokes; an ordinary failure is retried with back-off.
    @Test(arguments: [true, false])
    func aFailedRunThatReportsWorkRevokes(_ reportsWork: Bool) async throws {
        let home = try TempHome()
        try home.write(".gemini/fixture", "")
        let calls = Mutex(0)
        let output = reportsWork ? #"{"status":"ERROR","num_turns":1,"usage":{"total_tokens":512}}"# : "unexpected error"
        let source = AgySource(binary: home.path("agy"), home: home.url) { _, args, _, _, _ in
            if args == ["--version"] { return Data("1.5.15\n".utf8) }
            calls.withLock { $0 += 1 }
            throw CLIRunner.Exit(status: 1, output: Data(output.utf8))
        }
        let outcome = await source.read(now: now)
        if reportsWork {
            #expect(outcome == .revoked("Antigravity /usage reported a model turn · reload config to retry"))
            _ = await source.read(now: now.addingTimeInterval(86_400))
            #expect(calls.withLock { $0 } == 1)
        } else {
            guard case .unavailable(let reason) = outcome else { Issue.record("expected a retryable failure"); return }
            #expect(reason.contains("exited with status 1"))
        }
    }
}

/// Fixes for Sol 6.2's final review (review B) in core rendering.
struct FinalReviewBFixTests {
    let now = T.date(2026, 11, 24, 3)

    // B5: a reliable used-up reading without a reset time still draws the full over mark.
    @Test func usedUpWithoutAWindowDrawsTheFullOverMark() {
        let sub = T.sub("x")
        let snapshot = UsageSnapshot(usedFraction: 1, window: nil, source: "t", observedAt: now, fetchedAt: now)
        let state = StateBuilder.build(sub, snapshot: snapshot, config: T.config([sub]), now: now)
        #expect(state.pace == nil && Attention.score(state) == 3)
        let segment = SegmentModel(state: state)
        #expect(segment.shade == SegmentModel.shadeSteps && segment.opacity == SegmentModel.opacitySteps)
    }

    // B7: a configured colour's alpha is honoured when drawing what's left.
    @Test func aTransparentBrandColourDrawsNoFill() throws {
        func render(_ hex: String) -> CGImage? {
            let seg = SegmentModel(color: RGBA(hex: hex)!, remaining: 1, shadePosition: 0, style: .known)
            let model = RingRenderModel(rings: [[seg]], appearance: .dark, monochrome: false, icon: IconSettings())
            return RingRenderer.render(model, scale: 2)
        }
        func alphaSum(_ image: CGImage?) -> Int {
            guard let image, let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return -1 }
            var sum = 0
            for i in stride(from: 3, to: CFDataGetLength(data), by: 4) { sum += Int(bytes[i]) }
            return sum
        }
        let opaque = alphaSum(render("#E35C8BFF")), clear = alphaSum(render("#E35C8B00"))
        #expect(clear < opaque / 2)
    }
}
