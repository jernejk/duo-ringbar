import Foundation

/// Ranks subscriptions by how much attention they need: running out early (over pace) or leaving a lot unused with
/// little time left (room to burn). On-pace subscriptions rank lowest among known readings. See
/// docs/PLAN-attention-dashboard.md §2.3–2.4.
public enum Attention {
    /// Within a tier, a subscription the icon showed last time keeps its place unless another beats it by more than this.
    /// It never lifts a subscription into a higher tier.
    public static let hysteresis = 0.15

    /// `tier + fraction`, fraction in [0, 1):
    /// 3 used up · 2 an over or burn indicator · 1 known and calm · 0 unlimited or no window · −1 no reliable reading.
    public static func score(_ s: SubscriptionState) -> Double {
        guard s.freshness != .unknown, let used = s.used else { return -1 }
        if s.isUnlimited { return 0 }
        // Used up ranks first even without a known reset; used up earlier in the window ranks higher.
        if used >= 1 { return 3 + 0.999 * min(max(1 - (s.pace?.elapsedAtReading ?? 1), 0), 1) }
        guard let pace = s.pace else { return 0 }
        let calm = min(abs(log(max(pace.catchUp, 1e-6))), 3) / 3
        let strength = intensity(pace)
        if strength > 0 { return 2 + 0.98 * min(strength, 1) + 0.019 * calm }
        return 1 + 0.999 * calm
    }

    /// How strongly the active indicator shows, 0–1: `(0.25 + 0.75 · position) · opacity` on the over or burn side.
    /// Positive exactly when the status is over, far over or burn, so every such status must draw a visible indicator.
    public static func intensity(_ pace: PaceResult) -> Double {
        switch pace.status {
        case .over, .farOver: (0.25 + 0.75 * pace.shadePosition) * pace.shadeOpacity
        case .burn: (0.25 + 0.75 * pace.burnPosition) * pace.burnOpacity
        case .under, .onPace: 0
        }
    }

    struct Rank {
        var tier: Double
        var value: Double
        var offset: Int

        func beats(_ other: Rank) -> Bool {
            if tier != other.tier { return tier > other.tier }
            if value != other.value { return value > other.value }
            return offset < other.offset
        }
    }

    static func rank(_ s: SubscriptionState, offset: Int, incumbent: Bool) -> Rank {
        let value = score(s)
        let tier = value.rounded(.down)
        return Rank(tier: tier, value: value - tier + (incumbent ? hysteresis : 0), offset: offset)
    }

    /// The subscriptions one ring's icon shows, in the order given (config position order).
    /// - Parameters:
    ///   - states: the ring's subscriptions in position order.
    ///   - pinned: ids that are always shown (up to `maxSegments`, in position order), in either mode.
    ///   - previouslyShown: ids the icon showed last time; they get the `hysteresis` bonus within their tier.
    public static func iconSelection(_ states: [SubscriptionState], pinned: Set<String> = [], maxSegments: Int,
                                     mode: IconSelectionMode = .attention,
                                     previouslyShown: Set<String> = []) -> [SubscriptionState] {
        let limit = max(1, maxSegments)
        guard states.count > limit else { return states }
        var chosen = Set(states.filter { pinned.contains($0.id) }.prefix(limit).map(\.id))
        let rest = states.enumerated().filter { !chosen.contains($0.element.id) }
        let ordered: [String] = switch mode {
        case .position:
            rest.map(\.element.id)
        case .attention:
            rest.map { (id: $0.element.id, rank: rank($0.element, offset: $0.offset, incumbent: previouslyShown.contains($0.element.id))) }
                .sorted { $0.rank.beats($1.rank) }
                .map(\.id)
        }
        for id in ordered where chosen.count < limit { chosen.insert(id) }
        return states.filter { chosen.contains($0.id) }
    }

    /// A ring's subscriptions in position order, taking each one's state from `states` (or "waiting for the first
    /// reading" when it has none yet).
    public static func ringStates(_ ring: RingConfig, states: [SubscriptionState], config: RingBarConfig,
                                  now: Date) -> [SubscriptionState] {
        ring.orderedSubscriptions.map { sub in
            states.first { $0.id == sub.id } ?? StateBuilder.build(sub, snapshot: nil, config: config, now: now)
        }
    }

    /// The one selection path for the status item, `--dump` and the snapshots: the segments `ring`'s icon draws.
    public static func iconSelection(for ring: RingConfig, states: [SubscriptionState], config: RingBarConfig, now: Date, rates: ExchangeRates? = nil,
                                     previouslyShown: Set<String> = []) -> [SubscriptionState] {
        let all = ringStates(ring, states: states, config: config, now: now).map { state in
            // With only a model's or a short window's limit starred, the segment shows that limit.
            let lead = config.lead(state, now: now)
            guard lead.id != state.id else { return state }
            var shown = lead.state
            shown.id = state.id
            shown.label = state.label
            return shown
        }
        let filter = config.insights.tray ?? .starred
        switch config.icon.style {
        case .highestPrice:
            let priced = ring.orderedSubscriptions.filter { ($0.monthlyPrice ?? 0) > 0 }
            let sameCurrency = Set(priced.map { $0.currency ?? "USD" }).count <= 1
            if (rates != nil || sameCurrency), let top = priced
                .max(by: { ($0.monthlyUSD(rates) ?? $0.monthlyPrice ?? 0) < ($1.monthlyUSD(rates) ?? $1.monthlyPrice ?? 0) }) {
                return all.filter { $0.id == top.id }
            }
        case .mostUsed:
            // The limits under their own names. In `all` a starred child already stands in for its subscription.
            let current = QuotaInsight.expand(ringStates(ring, states: states, config: config, now: now), config: config, now: now)
                .filter { $0.confirmed && (filter != .starred || config.insights.starred == nil || config.follows($0)) }
            if let top = current.max(by: { $0.delta < $1.delta }) { return [top.state] }
            // No actionable reading. The icon mustn't imply that an old limit still applies.
            return ring.orderedSubscriptions.prefix(1).map { StateBuilder.build($0, snapshot: nil, config: config, now: now) }
        case .focus:
            // Before Starred existed, an unset profile meant All.
            let focus = config.insights.focus
            if let id = focus?[filter.rawValue] ?? (config.insights.tray == nil ? focus?[ScopeFilter.unified.rawValue] : nil),
               let target = all.first(where: { $0.id == id }) { return [target] }
        default: break
        }
        let multiple = [.segments, .nested, .individual].contains(config.icon.style)
        let pinned = Set(ring.subscriptions.filter { $0.pinned == true }.map(\.id))
        return iconSelection(all, pinned: pinned,
                             maxSegments: multiple ? config.icon.maxSegments : 1, mode: config.icon.selection,
                             previouslyShown: previouslyShown)
    }

    /// Remembers one ring's last icon selection for hysteresis. Incumbency only carries over while the set of
    /// subscriptions with a reliable reading is unchanged: a subscription that won its place while a rival had no reading
    /// yet (at launch, say) didn't win it on merit, so a newly known rival triggers a fresh selection.
    public struct SelectionMemory: Sendable, Equatable {
        public private(set) var shown: Set<String> = []
        private var known: Set<String> = []

        public init() {}

        public mutating func select(for ring: RingConfig, states: [SubscriptionState], config: RingBarConfig,
                                    now: Date, rates: ExchangeRates? = nil) -> [SubscriptionState] {
            let ringStates = Attention.ringStates(ring, states: states, config: config, now: now)
            let knownNow = Set(ringStates.filter { Attention.score($0) >= 0 }.map(\.id))
            let chosen = Attention.iconSelection(for: ring, states: states, config: config, now: now, rates: rates,
                                                 previouslyShown: knownNow == known ? shown : [])
            let ids = Set(chosen.map(\.id))
            shown = Set(ringStates.filter { state in
                ids.contains(state.id) || state.snapshot?.quotas.contains { ids.contains(state.id + ":" + $0.key) } == true
            }.map(\.id))
            known = knownNow
            return chosen
        }
    }

    /// Put time-limited credits first on the last day, without changing which rings the user picked.
    /// Within each group use the pace tier, score in tenths and config order. Only reorder on open.
    public static func menuOrder(_ states: [SubscriptionState], now: Date = Date()) -> [SubscriptionState] {
        func deadline(_ state: SubscriptionState) -> Date {
            guard let resets = state.manualResets(at: now), resets.urgent(at: now) else { return .distantFuture }
            return resets.next ?? .distantFuture
        }
        return states.enumerated()
            .map { (offset: $0.offset, state: $0.element, key: menuKey($0.element), deadline: deadline($0.element)) }
            .sorted { a, b in
                if a.deadline != b.deadline { return a.deadline < b.deadline }
                if a.key.tier != b.key.tier { return a.key.tier > b.key.tier }
                if a.key.tenths != b.key.tenths { return a.key.tenths > b.key.tenths }
                return a.offset < b.offset
            }
            .map(\.state)
    }

    /// The tier, and the score's fraction rounded to the nearest tenth (compared separately, so 0.96 doesn't round
    /// into the next tier).
    static func menuKey(_ s: SubscriptionState) -> (tier: Double, tenths: Double) {
        let value = score(s)
        let tier = value.rounded(.down)
        return (tier, ((value - tier) * 10).rounded())
    }
}
