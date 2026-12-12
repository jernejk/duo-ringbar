import Foundation
import Testing
@testable import RingBarCore

/// The burn side of pace ("Room to burn") and the attention ranking that picks the icon's segments
/// (docs/PLAN-attention-dashboard.md §2).
struct BurnTests {
    let observed = T.date(2026, 11, 24, 1)

    func evaluate(_ used: Double, _ elapsed: Double, length: TimeInterval = T.week,
                  _ settings: PaceSettings = PaceSettings()) -> PaceResult {
        let snap = T.snapshot(used: used, elapsed: elapsed, at: observed, length: length)
        return Pace.evaluate(used: used, window: snap.window!, observedAt: observed, settings: settings)
    }

    @Test func tonightsScreenshotReadsAsJKExpects() {
        let codex = evaluate(0.24, 0.85)
        #expect(codex.status == .burn && codex.burnPosition == 1 && codex.burnOpacity == 1)
        #expect(abs(codex.catchUp - 0.76 / 0.15) < 1e-9)
        #expect(abs((codex.unusedAtReset ?? 0) - (1 - 0.24 / 0.85)) < 1e-9)
        let grok = evaluate(0.35, 0.78)
        #expect(grok.status == .burn && grok.burnPosition > 0.95 && grok.burnPosition < 1)
        let claude = evaluate(0.12, 0.23)
        #expect(claude.status == .under && claude.burnPosition == 0 && claude.burnOpacity == 0 && claude.unusedAtReset == nil)
        let antigravity = evaluate(0.16, 0.29)
        #expect(antigravity.status == .under && antigravity.burnPosition == 0)
        let copilot = evaluate(0.92, 0.75, length: 30 * 86_400)
        #expect(copilot.status == .over && copilot.burnPosition == 0 && copilot.burnOpacity == 0)
    }

    @Test func burnStartsAtBurnFromAndIsFullAtBurnStrongAtOnALogScale() {
        // catchUp = (1 − u) / (1 − e); at e = 0.5: u = 0.25 → 1.5, u = 0 → 2.
        let start = evaluate(0.25, 0.5)
        #expect(start.status == .burn && start.burnPosition == 0)
        let mid = evaluate(1 - 0.4 * (4.5).squareRoot(), 0.6)  // catchUp = sqrt(1.5 · 3) ≈ 2.12, the log midpoint
        #expect(abs(mid.catchUp - (4.5).squareRoot()) < 1e-9 && abs(mid.burnPosition - 0.5) < 1e-9)
        let strong = evaluate(0.4, 0.8)  // catchUp = 3
        #expect(abs(strong.burnPosition - 1) < 1e-9)
        let below = evaluate(0.26, 0.5)  // catchUp 1.48
        #expect(below.status == .under && below.burnOpacity == 0)
    }

    @Test func burnFadesInOverTheGraceLikeTheOverSide() {
        // Late in the window catchUp is large even close to the line; the opacity follows the points behind instead.
        let atGrace = evaluate(0.92, 0.95)  // 3 points behind: still inside the grace
        #expect(atGrace.status != .burn && atGrace.burnOpacity == 0)
        let halfway = evaluate(0.905, 0.95)  // 4.5 points behind: halfway through the fade
        #expect(halfway.status == .burn && abs(halfway.burnOpacity - 0.5) < 1e-9)
        let full = evaluate(0.80, 0.95)
        #expect(full.burnOpacity == 1)
    }

    @Test func burnNeverAppliesToOverPaceUsedUpEarlyOrFinishedWindows() {
        #expect(evaluate(0.70, 0.50).status == .farOver)
        #expect(evaluate(1.00, 0.50).burnPosition == 0)
        #expect(evaluate(1.00, 0.50).catchUp == 0)
        #expect(evaluate(0.00, 0.02).status == .under)  // inside the grace at the start
        #expect(evaluate(0.50, 1.00).status != .burn)    // no time left to act on
        #expect(evaluate(0.00, 0.999).status == .burn)   // ten minutes left in the week, all of it unused
    }

    @Test func customThresholdsAreHonoured() {
        let s = PaceSettings(burnFrom: 2, burnStrongAt: 4)
        #expect(evaluate(0.25, 0.5, s).status == .under)       // catchUp 1.5 < 2
        #expect(evaluate(0.00, 0.5, s).burnPosition == 0)       // catchUp 2: the start
        #expect(abs(evaluate(0.2, 0.8, s).burnPosition - 1) < 1e-9)  // catchUp 4
    }

    @Test func rowsSayRoomToBurnInTheOpportunityTone() {
        let snap = T.snapshot(used: 0.24, elapsed: 0.85, at: observed)
        let state = StateBuilder.build(T.sub("codex"), snapshot: snap, config: T.config([T.sub("codex")]), now: observed)
        let row = RowPresenter.present(state, now: observed, formatter: DisplayFormatter(timeZone: T.brisbane))
        #expect(row.lines[1].text == "Room to burn · 5× pace to use it all")
        #expect(row.lines[1].tone == .opportunity)
        #expect(row.lines[2].text == "At this rate ~72% goes unused" && row.lines[2].tone == .opportunity)
        #expect(row.burnPosition == 1 && row.burnOpacity == 1 && row.shadeOpacity == 0)
        #expect(RowPresenter.multiple(1.48) == "1.4×" && RowPresenter.multiple(2.95) == "2.9×" && RowPresenter.multiple(5.07) == "5×")
    }

    @Test func aPendingWindowExplainsWhenItStartsAboveQuotaDetails() {
        let sub = T.sub("agy", provider: .antigravity)
        let snap = UsageSnapshot(reading: SourceReading(usedFraction: 0, window: nil, observedAt: observed,
                                                        source: "Antigravity /usage", note: "week starts on first use",
                                                        details: [ReadingDetail("Gemini Models: 100% left this week")],
                                                        windowPending: true),
                                 fetchedAt: observed)
        let state = StateBuilder.build(sub, snapshot: snap, config: T.config([sub]), now: observed)
        let row = RowPresenter.present(state, now: observed, formatter: DisplayFormatter(timeZone: T.brisbane))
        #expect(row.lines.map(\.text) == ["100% left", "week starts on first use",
                                         "Gemini Models: 100% left this week", "Antigravity /usage · just now"])
    }

    @Test func segmentsCarryTheBurnIndicatorOnlyForBurn() {
        let config = T.config([T.sub("x")])
        let burn = StateBuilder.build(T.sub("x"), snapshot: T.snapshot(used: 0.24, elapsed: 0.85, at: observed), config: config, now: observed)
        let calm = StateBuilder.build(T.sub("x"), snapshot: T.snapshot(used: 0.5, elapsed: 0.5, at: observed), config: config, now: observed)
        let seg = SegmentModel(state: burn)
        #expect(seg.burnLevel == 1 + SegmentModel.shadeSteps && seg.burnOpacity == SegmentModel.opacitySteps && seg.shade == 0)
        #expect(SegmentModel(state: calm).burnLevel == 0 && SegmentModel(state: calm).burnOpacity == 0)
        // Quantized like the shade, so a tiny change in the reading doesn't redraw the icon.
        let nearly = StateBuilder.build(T.sub("x"), snapshot: T.snapshot(used: 0.2401, elapsed: 0.85, at: observed), config: config, now: observed)
        #expect(SegmentModel(state: nearly) == seg)
    }

    @Test func detailsAreListedUnderTheResetLine() throws {
        var snap = T.snapshot(used: 0.16, elapsed: 0.29, at: observed)
        snap.details = [ReadingDetail("5-hour: 93% left · resets 05:22"), ReadingDetail("5-hour: used up", warning: true)]
        let state = StateBuilder.build(T.sub("agy"), snapshot: snap, config: T.config([T.sub("agy")]), now: observed)
        let row = RowPresenter.present(state, now: observed, formatter: DisplayFormatter(timeZone: T.brisbane), inIcon: false)
        let texts = row.lines.map(\.text)
        let reset = try #require(texts.firstIndex { $0.hasPrefix("Resets ") })
        #expect(texts[reset + 1] == "5-hour: 93% left · resets 05:22" && row.lines[reset + 1].tone == .secondary)
        #expect(row.lines[reset + 2].tone == .warning)
        #expect(!row.inIcon && row.accessibilityLabel.hasSuffix("not in the menu bar icon"))
    }
}

struct AttentionTests {
    let now = T.date(2026, 11, 24, 1)

    func state(_ id: String, used: Double?, elapsed: Double = 0.5, length: TimeInterval = T.week,
               ageMinutes: Double = 2, unlimited: Bool = false) -> SubscriptionState {
        let sub = T.sub(id)
        let observedAt = now.addingTimeInterval(-ageMinutes * 60)
        var snapshot: UsageSnapshot?
        if let used {
            snapshot = T.snapshot(used: used, elapsed: elapsed, at: observedAt, length: length)
            snapshot?.unlimited = unlimited
        }
        return StateBuilder.build(sub, snapshot: snapshot, config: T.config([sub]), now: now)
    }

    /// JK's five subscriptions on 24 Nov, in config position order.
    var tonight: [SubscriptionState] {
        [state("claude", used: 0.12, elapsed: 0.23),
         state("codex", used: 0.24, elapsed: 0.85),
         state("copilot", used: 0.92, elapsed: 0.75, length: 30 * 86_400),
         state("grok", used: 0.35, elapsed: 0.78),
         state("antigravity", used: 0.16, elapsed: 0.29)]
    }

    @Test func tiersOrderUsedUpThenIndicatorsThenCalmThenUnpacedThenUnknown() {
        let usedUp = Attention.score(state("a", used: 1.0, elapsed: 0.6))
        let over = Attention.score(state("b", used: 0.92, elapsed: 0.75, length: 30 * 86_400))
        let burn = Attention.score(state("c", used: 0.24, elapsed: 0.85))
        let calm = Attention.score(state("d", used: 0.5, elapsed: 0.5))
        let unlimited = Attention.score(state("e", used: 0, unlimited: true))
        let unknown = Attention.score(state("f", used: nil))
        #expect(usedUp >= 3 && usedUp < 4)
        #expect(over >= 2 && over < 3 && burn >= 2 && burn < 3)
        #expect(calm >= 1 && calm < 2)
        #expect(unlimited == 0 && unknown == -1)
        // Used up earlier in the window ranks higher.
        #expect(Attention.score(state("g", used: 1.0, elapsed: 0.2)) > usedUp)
    }

    @Test func calmSubscriptionsRankByHowFarTheyAreFromEvenPace() {
        let onPace = Attention.score(state("a", used: 0.50, elapsed: 0.50))      // catchUp 1
        let slightlyUnder = Attention.score(state("b", used: 0.40, elapsed: 0.50)) // catchUp 1.2
        #expect(onPace == 1 && slightlyUnder > onPace)
    }

    @Test func theIconShowsTheFourNeedingTheMostAttentionInPositionOrder() {
        let chosen = Attention.iconSelection(tonight, maxSegments: 4).map(\.id)
        // Claude (catchUp 1.14) is calmer than Antigravity (1.18), so Claude makes way.
        #expect(chosen == ["codex", "copilot", "grok", "antigravity"])
        let order = Attention.menuOrder(tonight).map(\.id)
        #expect(order.first == "codex" && Set(order.prefix(3)) == ["codex", "copilot", "grok"])
        // Calm scores round to the nearest tenth: Antigravity (1.056 → 0.1) ranks ahead of Claude (1.0445 → 0.0).
        #expect(order.suffix(2) == ["antigravity", "claude"])
    }

    @Test func aShownSubscriptionKeepsItsPlaceAgainstANearTie() {
        let shownBefore: Set = ["claude", "codex", "copilot", "grok"]
        let chosen = Attention.iconSelection(tonight, maxSegments: 4, previouslyShown: shownBefore).map(\.id)
        #expect(chosen == ["claude", "codex", "copilot", "grok"])
        // A real change (Antigravity going over pace) still wins.
        var states = tonight
        states[4] = state("antigravity", used: 0.70, elapsed: 0.40)
        let after = Attention.iconSelection(states, maxSegments: 4, previouslyShown: shownBefore).map(\.id)
        #expect(after.contains("antigravity") && !after.contains("claude"))
    }

    @Test func pinnedPositionModeAndSmallRings() {
        #expect(Attention.iconSelection(tonight, pinned: ["claude"], maxSegments: 4).map(\.id)
                == ["claude", "codex", "copilot", "grok"])
        #expect(Attention.iconSelection(tonight, maxSegments: 4, mode: .position).map(\.id)
                == ["claude", "codex", "copilot", "grok"])
        #expect(Attention.iconSelection(Array(tonight.prefix(3)), maxSegments: 4).count == 3)
        #expect(Attention.iconSelection(tonight, pinned: ["claude", "codex", "copilot", "grok", "antigravity"], maxSegments: 2)
                .map(\.id) == ["claude", "codex"])
        #expect(Attention.iconSelection(tonight, maxSegments: 0).count == 1)
    }

    @Test func unknownReadingsOnlyFillLeftoverSlots() {
        let states = [state("a", used: nil), state("b", used: 0.5), state("c", used: 0.9, elapsed: 0.5), state("d", used: 0.1),
                      state("e", used: 0.3)]
        #expect(Attention.iconSelection(states, maxSegments: 4).map(\.id) == ["b", "c", "d", "e"])
        #expect(Attention.menuOrder(states).last?.id == "a")
    }

    @Test func hysteresisNeverLiftsAnIncumbentIntoAHigherTier() {
        // Astra's cases: a sticky burn must not hide a newly used-up subscription, nor a sticky calm one a new warning.
        let burnIncumbent = state("burn", used: 0.24, elapsed: 0.97)
        let usedUp = state("out", used: 1.0, elapsed: 0.99)
        #expect(Attention.score(burnIncumbent) > 2.99 && Attention.score(usedUp) < 3.02)
        #expect(Attention.iconSelection([burnIncumbent, usedUp], maxSegments: 1, previouslyShown: ["burn"]).map(\.id) == ["out"])
        let calmIncumbent = state("calm", used: 0.99, elapsed: 0.9999, ageMinutes: 0)
        let warning = state("warn", used: 0.60, elapsed: 0.50)
        #expect(Attention.score(calmIncumbent) >= 1 && Attention.score(calmIncumbent) < 2)
        #expect(Attention.iconSelection([calmIncumbent, warning], maxSegments: 1, previouslyShown: ["calm"]).map(\.id) == ["warn"])
    }

    @Test func exactScoresForTheEdgeCases() {
        #expect(Attention.score(state("a", used: 0, elapsed: 0)) == 1)  // an unused, just-started window is calm
        #expect(Attention.score(state("b", used: 0, elapsed: 0.02)) == 1 + 0.999 * abs(log(1 / 0.98)) / 3)
        let burn = state("c", used: 0, elapsed: 0.85)
        #expect(burn.pace?.status == .burn && burn.pace?.unusedAtReset == 1)
        #expect(abs(Attention.score(burn) - (2.98 + 0.019 * log(1 / 0.15) / 3)) < 1e-9)
        #expect(abs(Attention.score(state("d", used: 1.2, elapsed: 0.1)) - 3.8991) < 1e-9)
        // Used up with no known reset still ranks first, at the bottom of tier 3.
        let sub = T.sub("e")
        let noWindow = UsageSnapshot(usedFraction: 1, window: nil, source: "t", observedAt: now, fetchedAt: now)
        let exhausted = StateBuilder.build(sub, snapshot: noWindow, config: T.config([sub]), now: now)
        #expect(exhausted.pace == nil && Attention.score(exhausted) == 3)
        let unwindowed = UsageSnapshot(usedFraction: 0.5, window: nil, source: "t", observedAt: now, fetchedAt: now)
        #expect(Attention.score(StateBuilder.build(sub, snapshot: unwindowed, config: T.config([sub]), now: now)) == 0)
    }

    @Test func positionModeStillHonoursPins() {
        #expect(Attention.iconSelection(tonight, pinned: ["antigravity"], maxSegments: 4, mode: .position).map(\.id)
                == ["claude", "codex", "copilot", "antigravity"])
    }

    @Test func theConfigDrivenSelectionMatchesTheStatusItemPath() {
        let subs = ["claude", "codex", "copilot", "grok", "antigravity"].map { T.sub($0) }
        var config = RingBarConfig(rings: [RingConfig(id: "personal", subscriptions: subs)])
        var chosen = Attention.iconSelection(for: config.rings[0], states: tonight, config: config, now: now).map(\.id)
        #expect(chosen == ["codex", "copilot", "grok", "antigravity"])
        config.rings[0].subscriptions[0].pinned = true
        chosen = Attention.iconSelection(for: config.rings[0], states: tonight, config: config, now: now).map(\.id)
        #expect(chosen == ["claude", "codex", "copilot", "grok"])
        // A subscription with no state yet is "waiting for the first reading" and only fills a leftover slot.
        let partial = Attention.iconSelection(for: config.rings[0], states: Array(tonight.prefix(2)), config: config, now: now)
        #expect(partial.count == 4 && partial.map(\.id).prefix(2) == ["claude", "codex"])
    }

    @Test func aSelectionMadeBeforeRivalsHadReadingsDoesNotStick() {
        // Found in the live run: at launch every subscription is unknown, so the first four by position were drawn and
        // then kept their places on the hysteresis bonus even though Antigravity ranked higher once readings arrived.
        let subs = ["claude", "codex", "copilot", "grok", "antigravity"].map { T.sub($0) }
        let config = RingBarConfig(rings: [RingConfig(id: "personal", subscriptions: subs)])
        let ring = config.rings[0]
        var memory = Attention.SelectionMemory()
        #expect(memory.select(for: ring, states: [], config: config, now: now).map(\.id) == ["claude", "codex", "copilot", "grok"])
        #expect(memory.select(for: ring, states: tonight, config: config, now: now).map(\.id)
                == ["codex", "copilot", "grok", "antigravity"])
        // Once everyone has a reading, a near tie keeps the incumbent: Claude edging past Antigravity doesn't swap them.
        var states = tonight
        states[0] = state("claude", used: 0.15, elapsed: 0.40)  // catchUp 1.42: calmer-than-burn, above Antigravity's 1.18
        #expect(Attention.score(states[0]) > Attention.score(states[4]))
        #expect(memory.select(for: ring, states: states, config: config, now: now).map(\.id)
                == ["codex", "copilot", "grok", "antigravity"])
        // A rival that loses its reading and gets it back triggers a fresh selection.
        states[4] = state("antigravity", used: nil)
        _ = memory.select(for: ring, states: states, config: config, now: now)
        states[4] = tonight[4]
        #expect(memory.select(for: ring, states: states, config: config, now: now).map(\.id)
                == ["claude", "codex", "copilot", "grok"])
    }

    @Test func staleReadingsKeepTheirScore() {
        let fresh = state("a", used: 0.24, elapsed: 0.85, ageMinutes: 2)
        let stale = state("a", used: 0.24, elapsed: 0.85, ageMinutes: 90)
        #expect(stale.freshness == .stale && Attention.score(stale) == Attention.score(fresh))
    }
}
