import Foundation
import Testing
@testable import RingBarCore

struct FreshnessTests {
    let config = T.config([T.sub()])
    let observed = T.date(2026, 11, 4, 12)

    @Test func bands() {
        let snap = T.snapshot(used: 0.4, elapsed: 0.5, at: observed)
        #expect(StateBuilder.build(T.sub(), snapshot: snap, config: config, now: observed.addingTimeInterval(60)).freshness == .fresh)
        #expect(StateBuilder.build(T.sub(), snapshot: snap, config: config, now: observed.addingTimeInterval(3_600)).freshness == .stale)
        let old = StateBuilder.build(T.sub(), snapshot: snap, config: config, now: observed.addingTimeInterval(13 * 3_600))
        #expect(old.freshness == .stale && old.atLeast && old.used == 0.4)
    }

    /// SuperGrok read 50% used on 22 Dec and showed nothing the next morning, though its week was still running.
    @Test func anOldReadingIsAFloorOnlyWhileItsOwnWindowIsOpen() {
        let later = observed.addingTimeInterval(13 * 3_600)
        func old(_ change: (inout UsageSnapshot) -> Void) -> SubscriptionState {
            var snap = T.snapshot(used: 0.4, elapsed: 0.5, at: observed)
            change(&snap)
            return StateBuilder.build(T.sub(), snapshot: snap, config: config, now: later)
        }
        #expect(old { _ in }.atLeast)
        for state in [old { $0.usedFraction = 0 }, old { $0.window = nil }, old { $0.inferredReset = true },
                      old { $0.windowPending = true }, old { $0.window = .fixed(end: later, length: T.week) },
                      old { $0.window = .fixed(end: later.addingTimeInterval(60), length: 86_400) }] {
            #expect(state.freshness == .unknown && state.used == nil && !state.atLeast)
        }
        #expect(!StateBuilder.build(T.sub(), snapshot: T.snapshot(used: 0.4, elapsed: 0.5, at: observed), config: config,
                                    now: observed.addingTimeInterval(3_600)).atLeast)
    }

    @Test func missingSnapshotAndErrorsAreUnknown() {
        #expect(StateBuilder.build(T.sub(), snapshot: nil, config: config, now: observed).freshness == .unknown)
        let err = UsageSnapshot.unknown(source: "x", fetchedAt: observed, reason: "nope")
        let state = StateBuilder.build(T.sub(), snapshot: err, config: config, now: observed)
        #expect(state.freshness == .unknown && state.unknownReason == "nope")
    }

    @Test func unlimitedIsFullWithNoPace() {
        var snap = T.snapshot(used: 0, elapsed: 0.5, at: observed)
        snap.unlimited = true
        let state = StateBuilder.build(T.sub(), snapshot: snap, config: config, now: observed)
        #expect(state.remaining == 1 && state.pace == nil)
    }

    @Test func missingResetShowsUsageWithoutPace() {
        let snap = UsageSnapshot(usedFraction: 0.3, window: nil, source: "t", observedAt: observed, fetchedAt: observed)
        let state = StateBuilder.build(T.sub(), snapshot: snap, config: config, now: observed)
        #expect(state.remaining == 0.7 && state.pace == nil && state.freshness == .fresh)
    }

    @Test func nextTransitionIsTheEarliestBoundary() {
        let snap = T.snapshot(used: 0.4, elapsed: 0.999, at: observed)
        let next = StateBuilder.nextTransition(after: observed, snapshot: snap, config: config)
        #expect(next == snap.window!.end)
        let later = T.snapshot(used: 0.4, elapsed: 0.5, at: observed)
        #expect(StateBuilder.nextTransition(after: observed, snapshot: later, config: config) == observed.addingTimeInterval(30 * 60))
    }

    @Test func validatorRejectsImplausibleReadings() {
        let now = observed
        let w = UsageWindow.fixed(end: now.addingTimeInterval(86_400), length: T.week)
        #expect(ReadingValidator.problem(SourceReading(usedFraction: 0.1, window: w, observedAt: now.addingTimeInterval(600), source: "t"), now: now) != nil)
        #expect(ReadingValidator.problem(SourceReading(usedFraction: .nan, window: w, observedAt: now, source: "t"), now: now) != nil)
        #expect(ReadingValidator.problem(SourceReading(usedFraction: 3, window: w, observedAt: now, source: "t"), now: now) != nil)
        let ended = UsageWindow.fixed(end: now.addingTimeInterval(-3_600), length: T.week)
        #expect(ReadingValidator.problem(SourceReading(usedFraction: 0.1, window: ended, observedAt: now, source: "t"), now: now) != nil)
        #expect(ReadingValidator.problem(SourceReading(usedFraction: 0.1, window: w, observedAt: now, source: "t"), now: now) == nil)
    }
}

struct StabilizerTests {
    let base = T.date(2026, 11, 4, 12)

    func reading(_ used: Double, minutes: Double, end: Date? = nil, plan: String? = nil) -> UsageSnapshot {
        let at = base.addingTimeInterval(minutes * 60)
        let windowEnd = end ?? T.date(2026, 11, 8, 10)
        return UsageSnapshot(usedFraction: used, window: .fixed(end: windowEnd, length: T.week), source: "t",
                             observedAt: at, fetchedAt: at, plan: plan)
    }

    @Test func smallChangesAreAccepted() {
        var s = Stabilizer()
        #expect(s.evaluate(reading(0.80, minutes: 1), trusted: reading(0.84, minutes: 0)) == .accept)
        #expect(s.evaluate(reading(0.90, minutes: 1), trusted: reading(0.84, minutes: 0)) == .accept)
    }

    @Test func aDropIsHeldUntilThreeAgreeingObservations() {
        var s = Stabilizer()
        let trusted = reading(0.84, minutes: 0)
        if case .hold = s.evaluate(reading(0.05, minutes: 1), trusted: trusted) {} else { Issue.record("1/3 should hold") }
        if case .hold = s.evaluate(reading(0.06, minutes: 2), trusted: trusted) {} else { Issue.record("2/3 should hold") }
        #expect(s.evaluate(reading(0.05, minutes: 3), trusted: trusted) == .accept)
    }

    @Test func incoherentDropsNeverConfirm() {
        var s = Stabilizer()
        let trusted = reading(0.80, minutes: 0)
        for (i, used) in [0.20, 0.65, 0.10, 0.50, 0.20].enumerated() {
            #expect(s.evaluate(reading(used, minutes: Double(i + 1)), trusted: trusted) != .accept)
        }
    }

    @Test func repeatedObservationsDoNotCount() {
        var s = Stabilizer()
        let trusted = reading(0.84, minutes: 0)
        for _ in 0..<5 { _ = s.evaluate(reading(0.05, minutes: 1), trusted: trusted) }
        if case .hold(let note) = s.evaluate(reading(0.05, minutes: 1), trusted: trusted) {
            #expect(note.contains("(1/3)"))
        } else {
            Issue.record("repeats must keep holding")
        }
    }

    @Test func newWindowAndPlanChangeAreAcceptedImmediately() {
        var s = Stabilizer()
        let trusted = reading(0.84, minutes: 0)
        #expect(s.evaluate(reading(0.02, minutes: 1, end: T.date(2026, 11, 15, 10)), trusted: trusted) == .accept)
        #expect(s.evaluate(reading(0.10, minutes: 2, plan: "pro"), trusted: reading(0.84, minutes: 0, plan: "plus")) == .accept)
    }

    @Test func aSmallResetShiftDoesNotBypassTheHold() {
        var s = Stabilizer()
        let trusted = reading(0.84, minutes: 0)
        let decision = s.evaluate(reading(0.05, minutes: 1, end: T.date(2026, 11, 8, 10, 1)), trusted: trusted)
        if case .hold = decision {} else { Issue.record("a one-minute shift must not count as a reset") }
    }

    @Test func olderObservationsNeverReplaceNewerOnes() {
        var s = Stabilizer()
        #expect(s.evaluate(reading(0.50, minutes: -5), trusted: reading(0.40, minutes: 0)) == .keepTrusted)
    }
}

struct CoordinatorTests {
    final class Box: @unchecked Sendable {
        var outputs: [CoordinatorOutput] = []
        let lock = NSLock()
        func add(_ o: CoordinatorOutput) { lock.withLock { outputs.append(o) } }
    }

    @Test func pollPublishesFixtureStates() async throws {
        let now = T.date(2026, 11, 4, 12)
        let subs = [T.sub("a", fixture: FixtureSettings(used: 0.3, elapsed: 0.5)),
                    T.sub("b", fixture: FixtureSettings(unknownReason: "stub"))]
        let box = Box()
        let env = RingBarEnvironment(home: FileManager.default.temporaryDirectory, clock: { now })
        let coordinator = RefreshCoordinator(config: T.config(subs), env: env) { box.add($0) }
        await coordinator.refreshNow()
        let states = try #require(box.outputs.last).states
        #expect(states.map(\.id) == ["a", "b"])
        #expect(states[0].freshness == .fresh && abs((states[0].remaining ?? 0) - 0.7) < 1e-9)
        #expect(states[0].pace?.status == .under)
        #expect(states[1].freshness == .unknown && states[1].unknownReason?.contains("stub") == true)
    }

    @Test func errorsKeepTheLastGoodReading() async {
        let now = T.date(2026, 11, 4, 12)
        let env = RingBarEnvironment(home: FileManager.default.temporaryDirectory, clock: { now })
        let coordinator = RefreshCoordinator(config: T.config([T.sub("a")]), env: env) { _ in }
        await coordinator.accept(T.snapshot(used: 0.3, elapsed: 0.5, at: now), for: "a")
        await coordinator.accept(.unknown(source: "x", fetchedAt: now, reason: "file vanished"), for: "a")
        let state = await coordinator.states(now: now)[0]
        #expect(state.freshness == .fresh && state.lastError == "file vanished")
    }

    @Test func injectionOnlyLandsInTheSubscriptionItWasMeantFor() async {
        let now = T.date(2026, 11, 4, 12)
        let env = RingBarEnvironment(home: FileManager.default.temporaryDirectory, clock: { now })
        let sub = T.sub("a")
        let coordinator = RefreshCoordinator(config: T.config([sub]), env: env) { _ in }
        var replaced = sub
        replaced.label = "Replaced"
        await coordinator.inject(T.snapshot(used: 0.3, elapsed: 0.5, at: now), for: "a", trusted: true, expecting: replaced)
        #expect(await coordinator.states(now: now)[0].snapshot == nil)
        await coordinator.inject(T.snapshot(used: 0.3, elapsed: 0.5, at: now), for: "a", trusted: true, expecting: sub)
        #expect(await coordinator.states(now: now)[0].snapshot?.usedFraction == 0.3)
    }

    @Test func wakesForATransitionBeforeTheNextPoll() async {
        let now = T.date(2026, 11, 4, 12)
        let env = RingBarEnvironment(home: FileManager.default.temporaryDirectory, clock: { now })
        let coordinator = RefreshCoordinator(config: T.config([T.sub("a")]), env: env) { _ in }
        await coordinator.accept(T.snapshot(used: 0.3, elapsed: 0.5, at: now.addingTimeInterval(-29 * 60 - 30)), for: "a")
        let wake = await coordinator.nextWake(now: now)
        #expect(wake.delay <= 32 && wake.tolerance == 5)
    }
}
