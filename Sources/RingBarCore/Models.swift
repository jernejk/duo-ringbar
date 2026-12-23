import Foundation

public struct UsageWindow: Sendable, Hashable {
    public var start: Date
    public var end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    public var duration: TimeInterval { end.timeIntervalSince(start) }

    public func elapsedFraction(at date: Date) -> Double {
        guard duration > 0 else { return 0 }
        return min(max(date.timeIntervalSince(start) / duration, 0), 1)
    }

    public static func fixed(end: Date, length: TimeInterval) -> UsageWindow {
        UsageWindow(start: end.addingTimeInterval(-length), end: end)
    }

    public static func calendarMonthUTC(endingAt end: Date) -> UsageWindow? {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        guard let start = utc.date(byAdding: .month, value: -1, to: end) else { return nil }
        return UsageWindow(start: start, end: end)
    }

    public func isSameWindow(as other: UsageWindow, tolerance: TimeInterval = 300) -> Bool {
        abs(end.timeIntervalSince(other.end)) <= tolerance
    }

    public enum Kind: Sendable, Equatable { case week, month, fiveHours, other }

    public var kind: Kind {
        switch duration {
        case 6.5 * 86_400...7.5 * 86_400: .week
        case 27 * 86_400...32 * 86_400: .month
        case 4.5 * 3_600...5.5 * 3_600: .fiveHours
        default: .other
        }
    }
}

/// A secondary line a source adds under its headline reading, such as another quota window ("5-hour: 93 % left").
public struct ReadingDetail: Sendable, Equatable, Hashable {
    public var text: String
    /// Shown in the warning tone (say, a 5-hour window that is used up).
    public var warning: Bool

    public init(_ text: String, warning: Bool = false) {
        self.text = text
        self.warning = warning
    }
}

public struct SourceReading: Sendable, Equatable {
    public var usedFraction: Double
    public var window: UsageWindow?
    public var observedAt: Date
    public var source: String
    public var plan: String?
    public var unlimited: Bool
    public var note: String?
    /// A partial file can supply an older reading, but cannot confirm a new forecast.
    public var refreshError: String?
    public var inferredReset = false
    public var windowPending = false
    /// An older reading kept after its CLI reported that nobody is signed in.
    public var signedOut = false
    public var quotas: [QuotaReading] = []
    /// Set only by a source that reports manual resets with its usage. Codex counts them in a call of its own.
    public var manualResets: ManualResetBalance?
    /// The reply could have listed manual resets and had none. False when it had something about them that couldn't be read.
    var omitsManualResets = false
    public var details: [ReadingDetail]

    public init(usedFraction: Double, window: UsageWindow?, observedAt: Date, source: String,
                plan: String? = nil, unlimited: Bool = false, note: String? = nil, details: [ReadingDetail] = [],
                windowPending: Bool = false, quotas: [QuotaReading] = []) {
        self.quotas = quotas
        self.usedFraction = usedFraction
        self.window = window
        self.observedAt = observedAt
        self.source = source
        self.plan = plan
        self.unlimited = unlimited
        self.note = note
        self.details = details
        self.windowPending = windowPending
    }
}

public enum SourceOutcome: Sendable, Equatable {
    case reading(SourceReading)
    /// A transient failure may leave the last accepted reading in place.
    case unavailable(String)
    /// The vendor's own CLI says nobody is signed in. Only the user can fix that.
    case signedOut(String)
    /// This source has withdrawn its reading or lost its trusted account binding.
    case revoked(String)
}

public struct UsageSnapshot: Sendable, Equatable {
    public var usedFraction: Double?
    public var resetsAt: Date?
    public var window: UsageWindow?
    public var source: String
    public var observedAt: Date?
    public var fetchedAt: Date
    public var plan: String?
    public var unlimited: Bool
    public var note: String?
    public var error: String?
    public var revokedSources: [String] = []
    public var manualResets: ManualResetBalance?
    public var inferredReset = false
    public var windowPending = false
    public var quotas: [QuotaReading] = []
    public var details: [ReadingDetail] = []
    /// Why each source that gave nothing gave nothing; used to explain a missing reading.
    public var sourceIssues: [SourceIssue] = []
    /// How every configured source did on its last turn, working ones included.
    public var sourceHealth: [SourceHealth] = []
    /// Claude Code's sign-in, asked only while Claude has no reading.
    public var claudeCLI: ClaudeCLIFacts?

    public init(usedFraction: Double?, window: UsageWindow?, source: String, observedAt: Date?, fetchedAt: Date,
                plan: String? = nil, unlimited: Bool = false, note: String? = nil, error: String? = nil,
                details: [ReadingDetail] = [], windowPending: Bool = false, quotas: [QuotaReading] = []) {
        self.quotas = quotas
        self.usedFraction = usedFraction
        self.window = window
        self.resetsAt = window?.end
        self.source = source
        self.observedAt = observedAt
        self.fetchedAt = fetchedAt
        self.plan = plan
        self.unlimited = unlimited
        self.note = note
        self.error = error
        self.details = details
        self.windowPending = windowPending
    }

    public init(reading r: SourceReading, fetchedAt: Date) {
        self.init(usedFraction: r.usedFraction, window: r.window, source: r.source, observedAt: r.observedAt,
                  fetchedAt: fetchedAt, plan: r.plan, unlimited: r.unlimited, note: r.note, error: r.refreshError, details: r.details,
                  windowPending: r.windowPending, quotas: r.quotas)
        inferredReset = r.inferredReset
    }

    public static func unknown(source: String, fetchedAt: Date, reason: String) -> UsageSnapshot {
        UsageSnapshot(usedFraction: nil, window: nil, source: source, observedAt: nil, fetchedAt: fetchedAt, error: reason)
    }

    public var hasReading: Bool { usedFraction != nil && observedAt != nil }

    /// Its limits, each with who reported it and when, so they can join another source's reading.
    var namedQuotas: [QuotaReading] {
        quotas.map { quota in
            var quota = quota
            quota.source = quota.source ?? source
            quota.observedAt = quota.observedAt ?? observedAt
            return quota
        }
    }
}

public protocol UsageSource: Sendable {
    var id: String { get }
    var label: String { get }
    /// Whether a read may have to launch a command, which can take half a minute. The others answer from files at once.
    var launchesCommand: Bool { get }
    func read(now: Date) async -> SourceOutcome
    /// `freshest` is when the newest reading already found in this pass was taken. A source that has to launch a CLI
    /// can answer from memory while a cheaper source is up to date.
    func read(now: Date, freshest: Date?) async -> SourceOutcome
    /// Stop waiting out a back-off: the user asked for a refresh (`manual`), or the Mac just woke.
    func retry(manual: Bool) async
}

extension UsageSource {
    public var launchesCommand: Bool { false }
    public func read(now: Date, freshest: Date?) async -> SourceOutcome { await read(now: now) }
    public func retry(manual: Bool) async {}
}

public protocol UsageProvider: Sendable {
    var subscriptionID: String { get }
    func fetch() async -> UsageSnapshot
    /// What can be read without launching a command, to show until the first `fetch` is back. Nil when that is nothing.
    func glance() async -> UsageSnapshot?
    func retry(manual: Bool) async
}

extension UsageProvider {
    public func glance() async -> UsageSnapshot? { nil }
    public func retry(manual: Bool) async {}
}
