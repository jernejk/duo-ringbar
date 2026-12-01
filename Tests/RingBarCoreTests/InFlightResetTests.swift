import Foundation
import Synchronization
import Testing
import XCTest
@testable import RingBarCore

struct InFlightResetTests {
    // Hold the second file read until the test opens the gate.
    // This also models a provider that cannot cancel a file operation already in progress.
    private actor Reader: UsageProvider {
        nonisolated let subscriptionID = "personal"
        let base: any UsageProvider
        let gate: CoordinatorRegressionTests.Gate
        let pending: XCTestExpectation
        private(set) var count = 0

        init(base: any UsageProvider, gate: CoordinatorRegressionTests.Gate, pending: XCTestExpectation) {
            self.base = base
            self.gate = gate
            self.pending = pending
        }

        func fetch() async -> UsageSnapshot {
            count += 1
            if count == 2 {
                pending.fulfill()
                await gate.wait()
            }
            return await base.fetch()
        }
    }

    private struct Frame {
        let time = ContinuousClock.now
        let state: SubscriptionState
    }

    enum WakeOrder: CaseIterable {
        case noNotification, notificationBeforeReturn, providerStillBlockedAfterDelay
    }

    @Test(arguments: WakeOrder.allCases)
    func pollSuspendedAcrossReset(order: WakeOrder) async throws {
        let home = try TempHome()
        let end = T.date(2026, 11, 8, 10)
        let before = end.addingTimeInterval(-1)
        let after = end.addingTimeInterval(1)
        let clock = TestClock(before)
        let env = RingBarEnvironment(home: home.url, clock: { clock.now })
        let sub = T.sub("personal", provider: .claude)
        let config = T.config([sub])
        let cache = ClaudeCacheFixture.usageGuard
        try home.write(cache.path, cache.reading(73, observedAt: before, reset: end))

        let pending = XCTestExpectation(description: "second poll entered the provider")
        let gate = CoordinatorRegressionTests.Gate()
        let reader = Reader(base: ProviderFactory.make(sub, config: config, env: env), gate: gate, pending: pending)
        let fresh = XCTestExpectation(description: "first fresh weekly reading")
        let frames = Synchronization.Mutex<[Frame]>([])
        let coordinator = RefreshCoordinator(config: config, env: env, makeProvider: { _, _, _ in reader }) { output in
            let frame = Frame(state: output.states[0])
            frames.withLock { $0.append(frame) }
            if frame.state.used == 0.02 { fresh.fulfill() }
        }
        await coordinator.refreshNow()
        let poll = Task { await coordinator.refreshNow() }
        let started = await XCTWaiter.fulfillment(of: [pending], timeout: 5)
        #expect(started == .completed)
        clock.jumpWall(after.timeIntervalSince(before))
        try home.write(cache.path, cache.reading(2, observedAt: after, reset: end.addingTimeInterval(T.week)))
        if order != .noNotification { await coordinator.systemDidWake() }
        if order != .providerStillBlockedAfterDelay { await gate.open() }

        // A manual refresh can race the completing poll too. With the gate still
        // closed the post-delay refresh must read independently of the old task.
        let manual = Task { await coordinator.refreshNow() }
        let result = await XCTWaiter.fulfillment(of: [fresh], timeout: 12)
        if order == .providerStillBlockedAfterDelay && result == .completed {
            // Give the retired poll a distinguishable, otherwise acceptable result.
            clock.jumpWall(1)
            try home.write(cache.path, cache.reading(81, observedAt: clock.now, reset: end.addingTimeInterval(T.week)))
        }
        await gate.open()
        await poll.value
        await manual.value
        await coordinator.stop()
        #expect(result == .completed)
        #expect(await reader.count >= 3)

        let history = frames.withLock { $0 }
        #expect(history.first?.state.used == 0.73)
        let greyIndex = try #require(history.firstIndex { $0.state.unknownReason?.contains("reset") == true })
        let freshIndex = try #require(history.firstIndex { $0.state.used == 0.02 })
        try #require(greyIndex < freshIndex)
        for frame in history[greyIndex..<freshIndex] {
            #expect(SegmentModel(state: frame.state).style == .unknown)
            #expect(frame.state.snapshot?.usedFraction == 0.73)
        }
        let interval = history[freshIndex].time - history[greyIndex].time
        #expect(interval >= .seconds(5))
        #expect(history[freshIndex...].allSatisfy { $0.state.used == 0.02 })
        #expect(history[freshIndex].state.snapshot?.window?.end == end.addingTimeInterval(T.week))
    }
}
