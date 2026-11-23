import Foundation

/// Ranks subscriptions by how much attention they need: running out early (over pace) or leaving a lot unused with
/// little time left (room to burn). On-pace subscriptions rank lowest among known readings. See
/// docs/PLAN-attention-dashboard.md §2.3–2.4.
public enum Attention {
    /// A subscription the icon showed last time keeps its place unless another one beats it by more than this.
    public static let hysteresis = 0.15

    /// `tier + fraction`, fraction in [0, 1):
    /// 3 used up · 2 a visible over or burn indicator · 1 known and calm · 0 unlimited or no window · −1 no reliable reading.
    public static func score(_ s: SubscriptionState) -> Double {
        guard s.freshness != .unknown, let used = s.used else { return -1 }
        guard !s.isUnlimited, let pace = s.pace else { return 0 }
        if used >= 1 { return 3 + 0.999 * min(max(1 - pace.elapsedAtReading, 0), 1) }
        let calm = min(abs(log(max(pace.catchUp, 1e-6))), 3) / 3
        let strength = intensity(pace)
        if strength > 0 { return 2 + 0.98 * min(strength, 1) + 0.019 * calm }
        return 1 + 0.999 * calm
    }

    /// How strongly the active indicator shows, 0–1: `(0.25 + 0.75 · position) · opacity` on the over or burn side.
    public static func intensity(_ pace: PaceResult) -> Double {
        switch pace.status {
        case .over, .farOver: (0.25 + 0.75 * pace.shadePosition) * pace.shadeOpacity
        case .burn: (0.25 + 0.75 * pace.burnPosition) * pace.burnOpacity
        case .under, .onPace: 0
        }
    }

    /// The subscriptions one ring's icon shows, in the order given (config position order).
    /// - Parameters:
    ///   - states: the ring's subscriptions in position order.
    ///   - pinned: ids that are always shown (up to `maxSegments`, in position order).
    ///   - previouslyShown: ids the icon showed last time; they get the `hysteresis` bonus.
    public static func iconSelection(_ states: [SubscriptionState], pinned: Set<String> = [], maxSegments: Int,
                                     mode: IconSelectionMode = .attention,
                                     previouslyShown: Set<String> = []) -> [SubscriptionState] {
        let limit = max(1, maxSegments)
        guard states.count > limit else { return states }
        if mode == .position { return Array(states.prefix(limit)) }
        var chosen = Set(states.filter { pinned.contains($0.id) }.prefix(limit).map(\.id))
        let ranked = states.enumerated()
            .filter { !chosen.contains($0.element.id) }
            .map { (offset: $0.offset, id: $0.element.id,
                    key: score($0.element) + (previouslyShown.contains($0.element.id) ? hysteresis : 0)) }
            .sorted { $0.key != $1.key ? $0.key > $1.key : $0.offset < $1.offset }
        for candidate in ranked where chosen.count < limit { chosen.insert(candidate.id) }
        return states.filter { chosen.contains($0.id) }
    }

    /// Dropdown order within a ring: tier first, then the score's fraction in tenths, then config position. Computed when
    /// the menu opens; rows are never reordered while it is open.
    public static func menuOrder(_ states: [SubscriptionState]) -> [SubscriptionState] {
        states.enumerated()
            .map { (offset: $0.offset, state: $0.element, key: menuKey($0.element)) }
            .sorted { $0.key != $1.key ? $0.key > $1.key : $0.offset < $1.offset }
            .map(\.state)
    }

    static func menuKey(_ s: SubscriptionState) -> Double {
        let value = score(s)
        let tier = value.rounded(.down)
        return tier + ((value - tier) * 10).rounded(.down) / 10
    }
}
