import Foundation

/// Display-only information from account/rateLimits/read. Keep credit IDs and the authority
/// to spend them in the banked-reset controller, separate from the visible weekly allowance.
public struct ManualResetBalance: Sendable, Equatable {
    static let warningInterval: TimeInterval = 24 * 3600
    public let checkedAt: Date
    private let available: Int
    private let expiries: [Date]

    /// Nil when the reply said nothing about manual resets, which is not the same as none.
    public init?(_ account: CodexAccountSnapshot, checkedAt: Date) {
        guard account.resetsCounted else { return nil }
        self.checkedAt = checkedAt
        available = max(account.availableResets, 0)
        // The server can return a count without an itemised list. Never infer an expiry
        // from the weekly window or the automatic reset policy's minimum time.
        expiries = Array(account.credits.lazy.filter { $0.status == "available" }
            .compactMap(\.expiresAt).sorted().prefix(available))
    }

    public struct Active: Sendable, Equatable {
        public let count: Int
        public let expiries: [Date]
        public let checkedAt: Date
        public var next: Date? { expiries.first }
        public func urgent(at now: Date) -> Bool {
            guard let next else { return false }
            return next > now && next.timeIntervalSince(now) <= ManualResetBalance.warningInterval
        }
    }

    public func active(at now: Date) -> Active? {
        guard now.timeIntervalSince(checkedAt) >= -120 else { return nil }
        let future = expiries.drop(while: { $0 <= now })
        let count = available - (expiries.count - future.count)
        guard count > 0 else { return nil }
        return Active(count: count, expiries: Array(future), checkedAt: checkedAt)
    }

    /// The balance as it was when it was checked, for the log that tells a spent credit from a lapsed one.
    var mark: CreditMark {
        let then = active(at: checkedAt)
        return CreditMark(at: checkedAt, count: then?.count ?? 0, expiries: then?.expiries ?? [])
    }
}

extension SubscriptionState {
    public func manualResets(at now: Date) -> ManualResetBalance.Active? {
        guard provider == .codex else { return nil }
        return snapshot?.manualResets?.active(at: now)
    }
}
