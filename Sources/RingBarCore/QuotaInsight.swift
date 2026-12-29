import Foundation

public struct QuotaReading: Sendable, Equatable {
    public var key: String
    public var title: String
    public var used: Double
    public var window: UsageWindow?
    public var observedAt: Date?
    /// Who reported it, when that isn't the source of the reading it was added to.
    public var source: String?

    static func shortWindow(minutes: Double?, percent: Double?, reset: Double?, key: String = "5h") -> Self? {
        guard let minutes, minutes == 300 || minutes == 1440, let percent, let reset else { return nil }
        return .init(key: minutes == 300 ? key : "day", title: minutes == 300 ? "5h" : "Daily", used: percent / 100,
                     window: .fixed(end: Date(timeIntervalSince1970: reset), length: minutes * 60))
    }
}

/// One quota, including short and model-specific limits that share a subscription.
public struct QuotaInsight: Identifiable, Sendable {
    public let account: String
    public let state: SubscriptionState
    /// The account's name and manual resets, also on a limit that shares it. Antigravity shows only such limits.
    public let accountLabel: String
    public let manualResets: ManualResetBalance?
    public let confirmed: Bool
    /// Every forecast waits for a fresh, confirmed reading past the configured start of the window.
    public let forecastEligible: Bool
    public let now: Date
    public var id: String { state.id }
    public var window: UsageWindow? { state.snapshot?.window }
    public var used: Double { state.used ?? 0 }
    public var short: Bool { (window?.duration ?? .infinity) <= 86400 || id.hasSuffix("-5h") }
    public var elapsed: Double { window?.elapsedFraction(at: now) ?? 0 }
    public var delta: Double { used - elapsed }
    public var exhausted: Bool { confirmed && used >= 1 }
    public var runout: Date? {
        // Use the menu's observation time and grace thresholds. An idle source is not a new reading.
        guard forecastEligible, case .runsOut(let date, _) = state.pace?.projection, date > now else { return nil }
        return date
    }
    public var forecastReady: Bool {
        guard forecastEligible, !exhausted, let pace = state.pace else { return false }
        if case .runsOut(let at, _) = pace.projection { return at > now }
        return pace.projection != .tooEarly
    }
    public var risk: Bool { exhausted || runout != nil }
    public var budget: Double? {
        guard confirmed, let window else { return nil }
        return max(0, 1 - used) * (short ? 3600 : 86400) / window.end.timeIntervalSince(now)
    }
    public var reduction: Double? {
        guard let runout, let window, let stamp = state.snapshot?.observedAt else { return nil }
        return min(1, max(0, 1 - runout.timeIntervalSince(stamp) / window.end.timeIntervalSince(now)))
    }
    public var status: String {
        if state.isCopilotOrgPool { return "Org pool" }
        if state.isUnlimited { return "Unlimited" }
        if state.snapshot?.windowPending == true { return "Starts on first use" }
        if state.lastError != nil { return "Refresh failed" }
        if state.snapshot?.inferredReset == true { return "Estimated reset" }
        if state.hold != nil { return "Confirming reading" }
        if let window, window.end <= now { return "Awaiting reset" }
        if !confirmed {
            guard let age = state.age, state.freshness != .unknown else { return "No reading" }
            return window == nil ? "No reset time" : "Read " + DisplayFormatter.age(age)
        }
        if exhausted { return "Used up" }
        if runout != nil { return "Runs out early" }
        if state.pace?.projection == .tooEarly { return "Fast start · too early to project" }
        if case .runsOut = state.pace?.projection { return "Awaiting new reading" }
        return state.pace?.status.rawValue ?? "On pace"
    }

    public init(_ state: SubscriptionState, account: SubscriptionState? = nil, config: RingBarConfig, now: Date) {
        let owner = account ?? state
        self.account = owner.id
        accountLabel = owner.label
        manualResets = owner.snapshot?.manualResets
        self.now = now
        self.state = state
        if let snap = state.snapshot, let w = snap.window, let stamp = snap.observedAt, let used = state.used {
            confirmed = state.freshness == .fresh && state.lastError == nil && state.hold == nil && !state.isUnlimited &&
                !snap.windowPending && !snap.inferredReset && snap.note?.hasPrefix("last call failed:") != true &&
                w.start <= now && w.end > now && stamp >= w.start.addingTimeInterval(-300) && stamp < w.end &&
                now.timeIntervalSince(stamp) >= -120 &&
                used.isFinite && used >= 0 && used <= 2
        } else { confirmed = false }
        let elapsed = state.pace?.elapsedAtReading ?? 0
        forecastEligible = confirmed && elapsed > 1e-6 && elapsed >= config.pace.graceFraction
    }

    public static func expand(_ states: [SubscriptionState], config: RingBarConfig, now: Date) -> [Self] {
        var seen = Set(states.map(\.id))
        return states.flatMap { base -> [Self] in
            let main = Self(base, config: config, now: now)
            guard let snap = base.snapshot, let observed = snap.observedAt else { return [main] }
            let details = snap.quotas.compactMap { item -> Self? in
                let id = base.id + ":" + item.key
                let at = item.observedAt ?? observed
                let reading = SourceReading(usedFraction: item.used, window: item.window, observedAt: at, source: item.source ?? snap.source,
                                            windowPending: item.window == nil && item.used == 0)
                guard !item.key.isEmpty, HistoryIdentifier.validate(item.key) != nil,
                      ReadingValidator.problem(reading, now: now) == nil, seen.insert(id).inserted else { return nil }
                let sub = SubscriptionConfig(id: id, provider: base.provider, label: base.label + " · " + item.title, color: "#888888")
                var child = StateBuilder.build(sub, snapshot: UsageSnapshot(reading: reading, fetchedAt: snap.fetchedAt),
                                               hold: base.hold, lastError: base.lastError, config: config, now: now)
                child.color = base.color
                child.provisional = base.provisional
                return Self(child, account: base, config: config, now: now)
            }
            // The headline for Antigravity is a moving choice among its individual model groups.
            if base.provider == .antigravity && !details.isEmpty { return details }
            return [main] + details
        }
    }

    public static func urgent(_ a: Self, _ b: Self) -> Bool {
        if a.exhausted != b.exhausted { return a.exhausted }
        if a.runout != b.runout { return (a.runout ?? .distantFuture) < (b.runout ?? .distantFuture) }
        if a.confirmed != b.confirmed { return a.confirmed }
        if a.delta != b.delta { return a.delta > b.delta }
        return a.state.label < b.state.label
    }
}

public enum QuotaAlerts {
    public static func evaluate(_ values: [QuotaInsight], settings: InsightsSettings, marks: inout [String: Double]) -> [String] {
        var alerts: [String] = []
        var accounts: Set<String> = []
        for q in values where !q.state.provisional {
            // Credit availability has its own clock, independent of weekly pace and usage thresholds.
            if accounts.insert(q.account).inserted, settings.manualResetExpiry == true,
               let balance = q.manualResets?.active(at: q.now), balance.urgent(at: q.now),
               let expiry = balance.next {
                let key = q.account + "/manual-reset"
                if marks[key] != expiry.timeIntervalSince1970 {
                    marks[key] = expiry.timeIntervalSince1970
                    let remaining = DisplayFormatter.duration(expiry.timeIntervalSince(q.now))
                    alerts.append("\(q.accountLabel) · Manual reset expires in \(remaining) · \(DisplayFormatter().dayDateTime(expiry))")
                }
            }
            guard q.confirmed else { continue }
            guard let end = q.window?.end else { continue }
            func mark(_ level: String) -> Bool {
                let key = q.id + "/" + level
                if let last = marks[key], abs(last - end.timeIntervalSince1970) <= 300 { return false }
                marks[key] = end.timeIntervalSince1970
                return true
            }
            let critical = settings.critical ?? 0, warning = settings.warning ?? 0
            var fire = false
            if critical > 0 && q.used * 100 >= Double(critical) {
                _ = mark("warning")
                fire = mark("critical")
            } else if warning > 0 && q.used * 100 >= Double(warning) {
                fire = mark("warning")
            }
            if settings.overPace == true && q.state.pace?.status == .farOver && mark("pace") { fire = true }
            if fire {
                alerts.append("\(q.state.label) · \(DisplayFormatter.percent(q.used)) used · \(q.status) · resets \(DisplayFormatter().dayTime(end))")
            }
        }
        return alerts
    }
}
