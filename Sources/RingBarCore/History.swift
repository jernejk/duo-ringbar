import Foundation

// The read API between the history store (SQLite, the History lane) and the dashboard (the UI lanes).
// See docs/PLAN-attention-dashboard.md §5.5. Values only: no paths, project names or message text ever appear here.

/// Which rings the dashboard shows: one scope, or both together.
public enum ScopeFilter: String, Sendable, Hashable, CaseIterable {
    case personal, work, unified

    public func includes(_ scope: Scope) -> Bool {
        switch self {
        case .personal: scope == .personal
        case .work: scope == .work
        case .unified: true
        }
    }

    public var title: String {
        switch self {
        case .personal: "Personal"
        case .work: "Work"
        case .unified: "Unified"
        }
    }
}

/// One stored reading of a subscription's allowance.
public struct UsagePoint: Sendable, Hashable {
    public var subscriptionID: String
    public var at: Date
    public var used: Double
    public var windowStart: Date?
    public var windowEnd: Date?
    /// `PaceStatus.rawValue` when the reading had a window.
    public var status: String?
    /// `Attention.score` when the reading was stored.
    public var attention: Double?
    /// Reconstructed from logs (say, Codex rollouts) rather than recorded live.
    public var backfilled: Bool

    public init(subscriptionID: String, at: Date, used: Double, windowStart: Date? = nil, windowEnd: Date? = nil,
                status: String? = nil, attention: Double? = nil, backfilled: Bool = false) {
        self.subscriptionID = subscriptionID
        self.at = at
        self.used = used
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.status = status
        self.attention = attention
        self.backfilled = backfilled
    }
}

/// Tokens one account spent on one model in one hour or day (UTC), from local agent logs.
public struct TokenBucket: Sendable, Hashable {
    public var start: Date
    public var provider: String
    /// The subscription id the account maps to (say `claude-personal`), or the provider name when none matches.
    public var account: String
    public var scope: Scope
    public var model: String
    /// Uncached input tokens.
    public var input: Int64
    public var output: Int64
    public var cacheRead: Int64
    public var cacheWrite: Int64
    /// Reasoning tokens, already included in `output`; kept for display.
    public var reasoning: Int64
    public var requests: Int64

    public init(start: Date, provider: String, account: String, scope: Scope, model: String, input: Int64 = 0,
                output: Int64 = 0, cacheRead: Int64 = 0, cacheWrite: Int64 = 0, reasoning: Int64 = 0, requests: Int64 = 0) {
        self.start = start
        self.provider = provider
        self.account = account
        self.scope = scope
        self.model = model
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.requests = requests
    }

    public var total: Int64 { input + output + cacheRead + cacheWrite }
}

/// How a finished (or the current) allowance window ended: the last stored reading in it.
public struct WindowOutcome: Sendable, Hashable {
    public var subscriptionID: String
    public var windowStart: Date
    public var windowEnd: Date
    public var finalUsed: Double
    /// False for the window that is still running.
    public var complete: Bool

    public init(subscriptionID: String, windowStart: Date, windowEnd: Date, finalUsed: Double, complete: Bool) {
        self.subscriptionID = subscriptionID
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.finalUsed = finalUsed
        self.complete = complete
    }
}

public enum TokenGranularity: String, Sendable, Hashable {
    case hour, day
}

/// Reads stored history. `HistoryStore` (SQLite) and `FixtureHistory` (deterministic demo data) implement it.
public protocol HistoryReading: Sendable {
    func usage(_ filter: ScopeFilter, from: Date, to: Date) async throws -> [UsagePoint]
    func tokens(_ filter: ScopeFilter, from: Date, to: Date, granularity: TokenGranularity) async throws -> [TokenBucket]
    func windowOutcomes(_ filter: ScopeFilter, limit: Int) async throws -> [WindowOutcome]
}
