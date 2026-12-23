import Foundation

/// How many manual resets an account holds, as its provider reported it. Display only. Keep credit IDs and the authority
/// to spend them in the banked-reset controller, separate from the visible weekly allowance.
public struct ManualResetBalance: Sendable, Equatable {
    static let warningInterval: TimeInterval = 24 * 3600
    /// The sources that can report a balance. When one of them withdraws its reading, the balance goes with it.
    static let sources: Set<String> = ["Codex app-server", "Claude Code /usage", "Antigravity /usage"]

    public let checkedAt: Date
    private let available: Int
    private let expiries: [Date]

    /// `expiries` lists the known ones only. The server can return a count without an itemised list. Never infer an expiry
    /// from the weekly window or the automatic reset policy's minimum time.
    public init(count: Int, expiries: [Date] = [], checkedAt: Date) {
        self.checkedAt = checkedAt
        available = max(count, 0)
        self.expiries = Array(expiries.sorted().prefix(available))
    }

    /// Nil when the reply said nothing about manual resets, which is not the same as none.
    public init?(_ account: CodexAccountSnapshot, checkedAt: Date) {
        guard account.resetsCounted else { return nil }
        self.init(count: account.availableResets, expiries: account.credits.filter { $0.status == "available" }.compactMap(\.expiresAt),
                  checkedAt: checkedAt)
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

/// What RingBar can say about the manual resets of any subscription.
public enum ManualResetStatus: Sendable, Equatable {
    case held(ManualResetBalance.Active)
    /// The provider said so, at this time.
    case none(checkedAt: Date)
    /// The lab hands them out, but no source has reported a count.
    case notReported
    /// No manual reset is known for this lab.
    case notOffered
}

extension ProviderKind {
    /// Whether the lab hands out resets that people spend themselves. An early reset may then have been one of those.
    public var hasManualResets: Bool {
        switch self {
        case .codex, .claude, .antigravity, .grok: true
        case .copilot, .muse, .fixture: false
        }
    }

    /// Where to look when RingBar has no count, in Markdown.
    public var manualResetHint: String {
        switch self {
        case .codex: "Add the `app-server` source to see the count here."
        case .claude: "Look in Claude under Settings › Usage, or run `/limit-reset` in Claude Code. Your weekly reset day stays the same."
        case .antigravity: "Run `/usage` in the Antigravity CLI and look for Banked Resets. The weekly schedule stays the same."
        case .grok: "RingBar can't read it. Look on grok.com under Settings › Usage."
        case .copilot: "None known. The month starts over by itself."
        case .muse, .fixture: "None known."
        }
    }
}

extension SubscriptionState {
    public func manualResets(at now: Date) -> ManualResetBalance.Active? { snapshot?.manualResets?.active(at: now) }

    public func manualResetStatus(at now: Date) -> ManualResetStatus {
        if let held = manualResets(at: now) { return .held(held) }
        if let balance = snapshot?.manualResets { return .none(checkedAt: balance.checkedAt) }
        return provider.hasManualResets ? .notReported : .notOffered
    }
}

/// Turns a field that a provider leaves out when it is empty into a count. Leaving it out can also mean that this version
/// doesn't know it, so it only counts as none once the account has shown one.
struct ManualResetMemory: Sendable {
    private var seen = false

    mutating func balance(_ reported: ManualResetBalance?, at now: Date) -> ManualResetBalance? {
        if let reported {
            seen = true
            return reported
        }
        return seen ? ManualResetBalance(count: 0, checkedAt: now) : nil
    }

    /// A source that was made anew learns what its predecessor had seen.
    mutating func recall(_ balance: ManualResetBalance?) { if balance != nil { seen = true } }
}
