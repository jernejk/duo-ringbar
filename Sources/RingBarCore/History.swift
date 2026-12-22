import Foundation

// The read API between the history store (SQLite, the History lane) and the dashboard (the UI lanes).
// See docs/PLAN-attention-dashboard.md §5.5. Values only: no paths, project names or message text ever appear here.
//
// Conventions: date ranges are half-open, [from, to). Results are in a deterministic order (time, then id). Scope is
// the one stored when the data was collected, never re-derived from today's config.

/// Which limits the dashboard and the menu bar show: the ones someone follows, one scope, or everything.
public enum ScopeFilter: String, Codable, Sendable, Hashable, CaseIterable {
    case starred, personal, work, unified

    public func includes(_ scope: Scope) -> Bool {
        switch self {
        case .personal: scope == .personal
        case .work: scope == .work
        case .starred, .unified: true
        }
    }

    public var title: String {
        switch self {
        case .starred: "Starred"
        case .personal: "Personal"
        case .work: "Work"
        case .unified: "All"
        }
    }
}

/// One stored sample of a subscription's allowance. The recorder writes at most one per subscription per five-minute UTC
/// slot, from whatever reading was current then (live data replaces a backfilled sample in the same slot). Slots with no
/// reliable reading are not stored, so gaps in the data stay visible as gaps.
public struct UsagePoint: Sendable, Hashable {
    public var subscriptionID: String
    /// The start of the five-minute slot (or, with a coarser `resolution`, the time of the latest sample in the bucket).
    public var at: Date
    /// When the reading itself was taken; older than `at` when a source refreshes less often than every five minutes.
    public var observedAt: Date
    public var used: Double
    public var windowStart: Date?
    public var windowEnd: Date?
    /// `PaceStatus.rawValue` when the reading had a window.
    public var status: String?
    /// `Attention.score` when the sample was stored.
    public var attention: Double?
    /// True when the reading was stale (older than `staleAfterMinutes`) when it was stored.
    public var stale: Bool
    /// Reconstructed from logs (say, Codex rollouts) rather than recorded live.
    public var backfilled: Bool

    public init(subscriptionID: String, at: Date, observedAt: Date? = nil, used: Double, windowStart: Date? = nil,
                windowEnd: Date? = nil, status: String? = nil, attention: Double? = nil, stale: Bool = false,
                backfilled: Bool = false) {
        self.subscriptionID = subscriptionID
        self.at = at
        self.observedAt = observedAt ?? at
        self.used = used
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.status = status
        self.attention = attention
        self.stale = stale
        self.backfilled = backfilled
    }
}

/// Tokens one account spent on one model in one hour (UTC) or one local day, from local agent logs. The categories are
/// disjoint and billed separately: `input` (uncached input) + `cacheRead` + `cacheWrite` + `output` = `total`.
/// `reasoning` is a breakdown already inside `output`, for display only.
public struct TokenBucket: Sendable, Hashable {
    public var start: Date
    public var provider: String
    /// The subscription id the account maps to (say `claude-personal`), or the provider name when none matches.
    public var account: String
    public var scope: Scope
    public var model: String
    public var input: Int64
    public var output: Int64
    public var cacheRead: Int64
    public var cacheWrite: Int64
    public var reasoning: Int64
    /// Model calls: Claude requests, or Codex token-count events that added tokens.
    public var requests: Int64
    /// Azure Monitor's USD estimate when available. Kept separate from list price.
    public var estimatedUSD: Double?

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

/// How an allowance window ended, from the last stored sample in it.
public struct WindowOutcome: Sendable, Hashable {
    public enum Ending: String, Sendable, Hashable {
        /// The window is still open; `finalUsed` is the latest sample.
        case running
        /// The window has ended and the last sample is close enough to the reset to stand for the final usage
        /// (within max(12 h, 5 % of the window)).
        case final
        /// The window has ended but the last sample is too early to know how it ended.
        case unknownFinal
        /// A new window began before this one was due to end: `finalUsed` is what was used when the allowance started over.
        case early
    }

    public var subscriptionID: String
    public var windowStart: Date
    public var windowEnd: Date
    public var finalUsed: Double
    public var lastObservedAt: Date
    public var ending: Ending

    public init(subscriptionID: String, windowStart: Date, windowEnd: Date, finalUsed: Double, lastObservedAt: Date,
                ending: Ending) {
        self.subscriptionID = subscriptionID
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.finalUsed = finalUsed
        self.lastObservedAt = lastObservedAt
        self.ending = ending
    }
}

/// What the stored history covers, so the dashboard can say "no token logs for this provider" instead of showing $0.
public struct HistoryCoverage: Sendable, Hashable {
    /// Per subscription id: the earliest stored usage sample (live or backfilled).
    public var usageSince: [String: Date]
    /// Per provider (`claude`, `codex`, …): the earliest token bucket. Providers missing here have no token source.
    public var tokensSince: [String: Date]
    public var reports: [String: ReportHealth] = [:]

    public init(usageSince: [String: Date] = [:], tokensSince: [String: Date] = [:]) {
        self.usageSince = usageSince
        self.tokensSince = tokensSince
    }
}

public enum TokenGranularity: String, Sendable, Hashable {
    /// UTC hours.
    case hour
    /// Local calendar days (the store's time zone, `TimeZone.current` by default).
    case day
}

/// Reads stored history. `HistoryStore` (SQLite) and `FixtureHistory` (deterministic demo data) implement it.
public protocol HistoryReading: Sendable {
    /// Samples in [from, to), ordered by time then subscription id. With a `resolution` (seconds), at most one point per
    /// subscription per bucket of that size: the latest in it. Use one for long ranges such as "All".
    func usage(_ filter: ScopeFilter, from: Date, to: Date, resolution: TimeInterval?) async throws -> [UsagePoint]
    /// Token buckets in [from, to), ordered by start, provider, account, model.
    func tokens(_ filter: ScopeFilter, from: Date, to: Date, granularity: TokenGranularity) async throws -> [TokenBucket]
    /// Up to `limit` windows per subscription, newest first, judged at `now`.
    func windowOutcomes(_ filter: ScopeFilter, limit: Int, now: Date) async throws -> [WindowOutcome]
    /// Resets in [from, to), newest first.
    func resets(_ filter: ScopeFilter, from: Date, to: Date) async throws -> [ResetEvent]
    func coverage(_ filter: ScopeFilter) async throws -> HistoryCoverage
    func tokens(_ filter: ScopeFilter, from: Date, to: Date, granularity: TokenGranularity, machine: String?) async throws -> [TokenBucket]
    func coverage(_ filter: ScopeFilter, machine: String?) async throws -> HistoryCoverage
    func machines(_ filter: ScopeFilter, from: Date, to: Date) async throws -> [HistoryMachine]
}
