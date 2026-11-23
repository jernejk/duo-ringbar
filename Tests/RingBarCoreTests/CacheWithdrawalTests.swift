import Foundation
import Testing
@testable import RingBarCore

struct CacheWithdrawalTests {
    @Test(arguments: ClaudeCacheFixture.allCases, [false, true])
    func withdrawalSupersedesAcceptedReading(primary: ClaudeCacheFixture, withFallback: Bool) async throws {
        let home = try TempHome()
        let now = T.date(2026, 11, 4, 12)
        let reset = now.addingTimeInterval(2 * 86_400)
        var sub = T.sub("claude", provider: .claude)
        sub.sources = [primary.rawValue, primary.other.rawValue]
        let env = RingBarEnvironment(home: home.url, clock: { now })
        let coordinator = RefreshCoordinator(config: T.config([sub]), env: env) { _ in }
        if withFallback {
            try home.write(primary.other.path, primary.other.reading(21, observedAt: now.addingTimeInterval(-120), reset: reset))
        }
        func check(_ percent: Int?, source: ClaudeCacheFixture? = nil) async {
            await coordinator.refreshNow()
            let state = await coordinator.states(now: now)[0]
            let segment = SegmentModel(state: state)
            let row = RowPresenter.present(state, now: now, formatter: DisplayFormatter())
            if let percent, let source {
                #expect(state.snapshot?.source == source.label)
                #expect(row.trailing == "\(percent)% used")
                #expect(segment.style == .known)
            } else {
                #expect(state.used == nil && state.remaining == nil && state.hold == nil)
                #expect(row.trailing == "—")
                #expect(segment.style == .unknown && segment.opacity == 0)
            }
        }

        let valid = primary.reading(73, observedAt: now.addingTimeInterval(-30), reset: reset)
        let torn = String(valid.dropLast())
        // An empty object, scalar, corrupt closed object, and invalid fields all withdraw the value.
        for withdrawal in ["{}", "null", "{unusable}", #"{"claude":false,"used_percent":"invalid"}"#] {
            try home.write(primary.path, valid)
            await check(73, source: primary)
            try home.write(primary.path, torn)
            await check(73, source: primary)
            try home.write(primary.path, withdrawal)
            await check(withFallback ? 21 : nil, source: primary.other)
            try home.write(primary.path, torn)
            await check(withFallback ? 21 : nil, source: primary.other)
        }
        try home.write(primary.other.path, "{}")
        await check(nil)
        try home.write(primary.path, primary.reading(4, observedAt: now, reset: reset))
        await check(4, source: primary)
    }

    @Test func aBadClaudeLaneWithdrawsOnlyClaude() async throws {
        let home = try TempHome()
        let now = T.date(2026, 11, 4)
        let path = ClaudeCacheFixture.usageGuard.path
        let config = T.config([T.sub("claude", provider: .claude), T.sub("codex", provider: .codex)])
        let env = RingBarEnvironment(home: home.url, clock: { now })
        let coordinator = RefreshCoordinator(config: config, env: env) { _ in }
        func lane(_ percent: Int) -> String {
            #"{"observed_at":\#(now.timeIntervalSince1970),"seven_day":{"pct":\#(percent)}}"#
        }

        try home.write(path, #"{"claude":\#(lane(73)),"codex":\#(lane(21))}"#)
        await coordinator.refreshNow()
        #expect(await coordinator.states(now: now).map(\.used) == [0.73, 0.21])

        try home.write(path, #"{"claude":false,"codex":\#(lane(21))}"#)
        await coordinator.refreshNow()
        #expect(await coordinator.states(now: now).map(\.used) == [nil, 0.21])
        try home.write(path, #"{"claude":{"seven_day":{}"#)
        await coordinator.refreshNow()
        #expect(await coordinator.states(now: now).map(\.used) == [nil, 0.21])
    }
}
