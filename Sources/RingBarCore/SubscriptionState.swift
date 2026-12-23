import Foundation

public enum Freshness: String, Sendable, Equatable {
    case fresh, stale, unknown
}

public struct SubscriptionState: Sendable, Equatable {
    public var id: String
    public var label: String
    public var color: RGBA
    public var provider: ProviderKind
    public var snapshot: UsageSnapshot?
    public var freshness: Freshness
    public var unknownReason: String?
    public var used: Double?
    public var remaining: Double?
    public var pace: PaceResult?
    public var age: TimeInterval?
    public var hold: String?
    public var lastError: String?
    /// Set whenever there is no reliable reading: the likely cause and the steps to fix it.
    public var diagnosis: ReadingDiagnosis?
    /// The reading is past `maxAgeMinutes`, but its window is still open. Usage only grows within a window, so the true
    /// figure is this or more.
    public var atLeast = false
    /// Read from files while the first whole answer is on its way. It is there to look at: the history, the alerts and the
    /// celebrations wait for the answer, which can differ.
    public var provisional = false

    public var isCopilotOrgPool = false

    public var isUnlimited: Bool { snapshot?.unlimited == true }
    public var expectedRemaining: Double? { pace.map { 1 - $0.elapsedAtReading } }
}

public enum StateBuilder {
    public static func build(_ sub: SubscriptionConfig, snapshot: UsageSnapshot?, hold: String? = nil,
                             lastError: String? = nil, config: RingBarConfig, now: Date) -> SubscriptionState {
        var state = reading(sub, snapshot: snapshot, hold: hold, lastError: lastError, config: config, now: now)
        if state.freshness == .unknown, !state.isCopilotOrgPool {
            state.diagnosis = Diagnoser.diagnose(provider: sub.provider, sources: sub.effectiveSources, snapshot: snapshot,
                                                 unknownReason: state.unknownReason, maxAgeMinutes: config.maxAgeMinutes, now: now)
        }
        return state
    }

    static func reading(_ sub: SubscriptionConfig, snapshot: UsageSnapshot?, hold: String?,
                        lastError: String?, config: RingBarConfig, now: Date) -> SubscriptionState {
        var state = SubscriptionState(id: sub.id, label: sub.label, color: sub.rgba, provider: sub.provider,
                                      snapshot: snapshot, freshness: .unknown, hold: hold, lastError: lastError)
        if sub.isCopilotOrgPool {
            state.isCopilotOrgPool = true
            state.snapshot = nil
            state.lastError = nil
            state.hold = nil
            return state
        }
        guard let snapshot else {
            state.unknownReason = "waiting for the first reading"
            return state
        }
        guard let used = snapshot.usedFraction, let observedAt = snapshot.observedAt else {
            state.unknownReason = snapshot.error ?? "no reading"
            return state
        }
        if observedAt > now.addingTimeInterval(120) {
            state.unknownReason = "this Mac's clock is behind the reading, so it stays hidden until the clock catches up"
            return state
        }
        let age = max(0, now.timeIntervalSince(observedAt))
        state.age = age
        if let window = snapshot.window, now >= window.end {
            state.unknownReason = "reset at \(DisplayFormatter().dayTime(window.end)); waiting for a fresh reading"
            return state
        }
        if age > config.maxAgeMinutes * 60 {
            guard isLowerBound(snapshot) else {
                state.unknownReason = "last reading is \(DisplayFormatter.age(age).replacingOccurrences(of: " ago", with: "")) old"
                return state
            }
            state.atLeast = true
        }
        state.freshness = age <= config.staleAfterMinutes * 60 ? .fresh : .stale
        state.used = used
        if snapshot.unlimited {
            state.remaining = 1
            return state
        }
        state.remaining = min(max(1 - used, 0), 1)
        if let window = snapshot.window {
            state.pace = Pace.evaluate(used: used, window: window, observedAt: observedAt, settings: config.pace)
        }
        return state
    }

    /// Whether an old reading still says something true: a weekly or monthly allowance with a known reset that has been
    /// partly used. (An unused or guessed window can restart at any time, so an old reading of one proves nothing.)
    static func isLowerBound(_ snapshot: UsageSnapshot) -> Bool {
        guard let window = snapshot.window, let used = snapshot.usedFraction else { return false }
        return window.duration > 86_400 && used > 0 && !snapshot.unlimited && !snapshot.windowPending && !snapshot.inferredReset
    }

    public static func nextTransition(after now: Date, snapshot: UsageSnapshot?, config: RingBarConfig) -> Date? {
        guard let snapshot, let observedAt = snapshot.observedAt, snapshot.usedFraction != nil else { return nil }
        let candidates = snapshot.quotas.compactMap { $0.window?.end } + [observedAt.addingTimeInterval(config.staleAfterMinutes * 60),
                          observedAt.addingTimeInterval(config.maxAgeMinutes * 60),
                          snapshot.window?.end].compactMap { $0 }
        return candidates.filter { $0 > now }.min()
    }
}

public struct Stabilizer: Sendable {
    public enum Decision: Sendable, Equatable {
        case accept
        case keepTrusted
        case hold(String)
    }

    struct Pending: Sendable {
        var windowEnd: Date?
        var used: Double
        var observations: Set<Date>
    }

    public static let dropThreshold = 0.10
    public static let agreement = 0.03
    public static let required = 3
    private var pending: Pending?

    public init() {}

    public mutating func evaluate(_ candidate: UsageSnapshot, trusted: UsageSnapshot?) -> Decision {
        guard let used = candidate.usedFraction, let observedAt = candidate.observedAt else { return .keepTrusted }
        guard let trusted, let trustedUsed = trusted.usedFraction, let trustedAt = trusted.observedAt else {
            pending = nil
            return .accept
        }
        if observedAt <= trustedAt { return .keepTrusted }
        if trusted.source == candidate.source && trusted.windowPending != candidate.windowPending {
            pending = nil
            return .accept
        }
        if let tw = trusted.window, let cw = candidate.window, cw.end.timeIntervalSince(tw.end) >= tw.duration / 2 {
            pending = nil
            return .accept
        }
        if let a = trusted.plan, let b = candidate.plan, a.lowercased() != b.lowercased() {
            pending = nil
            return .accept
        }
        if sameEnd(trusted.window?.end, candidate.window?.end), trustedUsed - used <= Self.dropThreshold + 1e-9 {
            pending = nil
            return .accept
        }
        return confirm(candidate, used: used, observedAt: observedAt)
    }

    private mutating func confirm(_ candidate: UsageSnapshot, used: Double, observedAt: Date) -> Decision {
        let end = candidate.window?.end
        if var p = pending, sameEnd(p.windowEnd, end), abs(p.used - used) <= Self.agreement {
            if p.observations.contains(observedAt) { return .hold(note(used: p.used, count: p.observations.count)) }
            p.observations.insert(observedAt)
            p.used = used
            if p.observations.count >= Self.required {
                pending = nil
                return .accept
            }
            pending = p
            return .hold(note(used: used, count: p.observations.count))
        }
        pending = Pending(windowEnd: end, used: used, observations: [observedAt])
        return .hold(note(used: used, count: 1))
    }

    private func sameEnd(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): abs(a.timeIntervalSince(b)) <= 300
        default: false
        }
    }

    private func note(used: Double, count: Int) -> String {
        "holding an unconfirmed reading of \(DisplayFormatter.percent(used)) until it repeats (\(count)/\(Self.required))"
    }
}
