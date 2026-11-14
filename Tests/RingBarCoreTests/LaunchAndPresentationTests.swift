import Foundation
import Testing
@testable import RingBarCore

/// From the third bug hunt (15 Nov): the command line, used-up readings late in a window, unlimited plans.
struct LaunchArgumentsTests {
    func parse(_ args: [String], env: [String: String] = [:]) -> Result<LaunchArguments, LaunchArgumentError> {
        LaunchArguments.parse(["RingBar"] + args, environment: env)
    }

    @Test func flagsAndValuesParse() throws {
        let parsed = try parse(["--dump", "--config", "~/x.json", "--exercise-celebration", "rain"]).get()
        #expect(parsed.dump && !parsed.demo && !parsed.bankedCheck)
        #expect(parsed.configPath == "~/x.json" && parsed.exerciseCelebration == "rain")
        #expect(try parse([]).get() == LaunchArguments())
    }

    @Test(arguments: [["--config"], ["--config", "--dump"], ["--dump", "--config", ""], ["--exercise-celebration"],
                      ["--config", "-NSFlag"]])
    func anOptionWithoutItsValueIsRefused(_ args: [String]) {
        guard case .failure(.missingValue) = parse(args) else {
            Issue.record("\(args) must not silently pick a config or treat a flag as a value")
            return
        }
    }

    @Test func unknownDoubleDashOptionsAreRefusedButAppKitArgumentsPass() throws {
        #expect(parse(["--dupm"]) == .failure(.unknown("--dupm")))
        let appKit = try parse(["-NSDocumentRevisionsDebugMode", "YES", "-AppleLanguages", "(en)"]).get()
        #expect(appKit == LaunchArguments())
    }

    @Test func conflictingModesAreRefused() {
        #expect(parse(["--dump", "--banked-check"]) == .failure(.conflict("--dump and --banked-check")))
        guard case .failure(.conflict) = parse(["--demo", "--banked-check"]) else {
            Issue.record("the demo reads nothing, so it can't be combined with a live banked-reset check")
            return
        }
    }

    @Test func theFlagWinsOverTheEnvironment() throws {
        #expect(try parse(["--config", "a.json"], env: ["RINGBAR_CONFIG": "b.json"]).get().configPath == "a.json")
        #expect(try parse([], env: ["RINGBAR_CONFIG": "b.json"]).get().configPath == "b.json")
        #expect(try parse([], env: ["RINGBAR_CONFIG": ""]).get().configPath == nil)
    }
}

struct PresentationEdgeTests {
    let observed = T.date(2026, 11, 4, 12)

    @Test func usedUpLateInTheWindowIsStillRed() {
        let snap = T.snapshot(used: 1.0, elapsed: 0.98, at: observed)
        let pace = Pace.evaluate(used: 1.0, window: snap.window!, observedAt: observed, settings: PaceSettings())
        #expect(pace.status == .farOver && pace.projection == .usedUp)
        #expect(pace.shadePosition == 1 && pace.shadeOpacity == 1)
        let state = StateBuilder.build(T.sub(), snapshot: snap, config: T.config([T.sub()]), now: observed)
        let segment = SegmentModel(state: state)
        #expect(segment.remaining == 0 && segment.shade == SegmentModel.shadeSteps && segment.opacity == SegmentModel.opacitySteps)
    }

    @Test func unlimitedPlansShowNoAllowancePercentages() {
        var snap = T.snapshot(used: 0, elapsed: 0.4, at: observed)
        snap.unlimited = true
        let state = StateBuilder.build(T.sub("copilot"), snapshot: snap, config: T.config([T.sub("copilot")]), now: observed)
        let row = RowPresenter.present(state, now: observed, formatter: DisplayFormatter(timeZone: T.brisbane))
        #expect(row.trailing == "Unlimited")
        #expect(!row.accessibilityLabel.contains("%"))
        #expect(RowPresenter.accessibilitySummary([state]) == "copilot: unlimited")
    }

    @Test func theAccessibilitySummaryCoversEveryState() {
        let config = T.config([T.sub()])
        let fresh = StateBuilder.build(T.sub("a"), snapshot: T.snapshot(used: 0.3, elapsed: 0.5, at: observed), config: config, now: observed)
        let stale = StateBuilder.build(T.sub("b"), snapshot: T.snapshot(used: 0.6, elapsed: 0.5, at: observed), config: config,
                                       now: observed.addingTimeInterval(3_600))
        let unknown = StateBuilder.build(T.sub("c"), snapshot: nil, config: config, now: observed)
        #expect(RowPresenter.accessibilitySummary([fresh, stale, unknown])
                == "a: 70% left, under pace; b: 40% left, over pace, stale; c: unknown")
    }
}
