import Foundation

/// One time an allowance started over, read off the recorded usage.
public struct ResetEvent: Sendable, Hashable, Identifiable {
    public enum Cause: String, Sendable, Hashable {
        /// At the time the provider had announced.
        case scheduled
        /// Someone spent a manual reset credit.
        case credit
        /// Before the announced time, and no credit was spent as far as RingBar knows.
        case early
    }

    public var quotaID: String
    public var provider: ProviderKind
    /// When the allowance started over: the announced time, the start of the new window, or the first reading after it.
    public var at: Date
    /// The last reading before the reset and the first one after it. The reset happened between the two.
    public var before: Date
    public var after: Date
    public var usedBefore: Double
    public var usedAfter: Double
    public var window: UsageWindow
    /// When the old window should have ended.
    public var due: Date
    public var cause: Cause
    /// Credits left right after a manual reset.
    public var creditsLeft: Int?
    /// RingBar was counting manual credits at the time. If it wasn't, an early reset may have been a manual one.
    public var creditsKnown = false
    /// The public announcement of an early reset, when there was one.
    public var post: ResetPost?

    public var id: String { "\(quotaID)@\(Int(at.timeIntervalSince1970))" }
    public var early: Bool { cause != .scheduled }
    /// How long before the announced time it came.
    public var ahead: TimeInterval { max(0, due.timeIntervalSince(at)) }

    public init(quotaID: String, provider: ProviderKind, at: Date, before: Date, after: Date, usedBefore: Double, usedAfter: Double,
                window: UsageWindow, due: Date, cause: Cause) {
        self.quotaID = quotaID
        self.provider = provider
        self.at = at
        self.before = before
        self.after = after
        self.usedBefore = usedBefore
        self.usedAfter = usedAfter
        self.window = window
        self.due = due
        self.cause = cause
    }

    /// "Weekly reset", "Manual reset used", "Reset for everyone", "Surprise reset", or "Early reset" when the cause wasn't recorded.
    public var title: String {
        switch cause {
        case .scheduled:
            switch window.kind {
            case .week: "Weekly reset"
            case .month: "Monthly reset"
            case .fiveHours: "5-hour reset"
            case .other: "Reset"
            }
        case .credit: "Manual reset used"
        case .early: post != nil ? "Reset for everyone" : creditsKnown || provider != .codex ? "Surprise reset" : "Early reset"
        }
    }
}

public enum ResetLog {
    /// The parts of a reading that show whether a window started over.
    public struct Mark: Sendable, Equatable {
        public var at: Date
        public var used: Double
        public var window: UsageWindow
        public var plan: String?

        public init(at: Date, used: Double, window: UsageWindow, plan: String? = nil) {
            self.at = at
            self.used = used
            self.window = window
            self.plan = plan
        }
    }

    /// Falls smaller than this inside one window are noise between sources, not a reset.
    static let fall = 0.10

    /// Sources report the same reset a little differently: ends this close belong to one window.
    static func slack(_ window: UsageWindow) -> TimeInterval { max(600, window.duration * 0.01) }

    /// A window that starts this close to the end of the last one started on time: ten minutes, or twenty for a week.
    static func punctual(_ window: UsageWindow) -> TimeInterval { max(600, window.duration * 0.002) }

    /// The reset between two consecutive readings of one limit, if there was one.
    public static func event(_ quotaID: String, provider: ProviderKind, from a: Mark, to b: Mark) -> ResetEvent? {
        // An unused allowance has nothing to give back; idle windows also slide forward until their first use.
        guard a.used >= 0.005, b.at > a.at, a.window.duration > 0, b.window.duration > 0 else { return nil }
        // A different plan or a different length is another allowance, not a fresh start of the same one.
        if let old = a.plan, let new = b.plan, old.lowercased() != new.lowercased() { return nil }
        guard abs(a.window.duration - b.window.duration) <= max(3_600, b.window.duration * 0.12) else { return nil }
        let slack = slack(b.window), moved = b.window.end.timeIntervalSince(a.window.end)
        func event(_ at: Date, _ cause: ResetEvent.Cause) -> ResetEvent {
            ResetEvent(quotaID: quotaID, provider: provider, at: at, before: a.at, after: b.at, usedBefore: a.used, usedAfter: b.used,
                       window: b.window, due: a.window.end, cause: cause)
        }
        if moved > slack {
            // The new window's start is the moment itself when it lies between the two readings. That is what tells an early
            // reset from a regular one: a Mac that slept through both sees them late, and all it knows by itself is when it
            // woke up.
            let due = a.window.end, start = b.window.start
            let seen = start >= a.at.addingTimeInterval(-120) && start <= b.at.addingTimeInterval(120)
            let at = seen ? start : b.at
            if due.timeIntervalSince(at) <= punctual(b.window) { return event(min(due, b.at), .scheduled) }
            guard b.used < a.used else { return nil }
            return event(at, .early)
        }
        if abs(moved) <= slack, a.used - b.used > fall { return event(b.at, .early) }
        return nil
    }

    /// A low reading that the next one takes back was a misread, not a reset. Windows never move backwards, so one that does
    /// gives it away. A fall inside one window has to be taken back quickly: later, the same figure can be honest use.
    static func isMisread(_ event: ResetEvent, from a: Mark, next: (at: Date, used: Double, end: Date)) -> Bool {
        guard event.early, a.used > fall, next.used > a.used - fall / 2 else { return false }
        guard abs(next.end.timeIntervalSince(a.window.end)) <= slack(a.window) else { return false }
        let moved = event.window.end.timeIntervalSince(a.window.end) > slack(event.window)
        return moved || next.at.timeIntervalSince(event.after) <= min(3_600, a.window.duration * 0.1)
    }

    static func newest(_ a: ResetEvent, _ b: ResetEvent) -> Bool { a.at != b.at ? a.at > b.at : a.quotaID < b.quotaID }

    /// Names the announcement behind each early reset. A post explains the resets around it: many people see the change
    /// minutes before or after it is announced, and a Mac that was asleep sees it only at its next reading.
    public static func explain(_ events: [ResetEvent], with posts: [ResetPost]) -> [ResetEvent] {
        events.map { event in
            guard event.cause == .early else { return event }
            var result = event
            result.post = post(for: event.provider, at: event.at, from: event.before, to: event.after, in: posts)
            return result
        }
    }

    /// The announcement closest to a reset seen between two readings.
    static func post(for provider: ProviderKind, at: Date, from: Date, to: Date, in posts: [ResetPost]) -> ResetPost? {
        posts.filter { post in
            post.provider == provider && post.kind != .banked
                && post.postedAt >= from.addingTimeInterval(-3 * 3_600) && post.postedAt <= to.addingTimeInterval(6 * 3_600)
        }.min { abs($0.postedAt.timeIntervalSince(at)) < abs($1.postedAt.timeIntervalSince(at)) }
    }
}

/// How many manual credits an account had, noted whenever the number changed.
public struct CreditMark: Sendable, Equatable {
    public var at: Date
    public var count: Int
    /// When each credit lapses, soonest first, as far as the provider says. A count that falls then was not spent.
    public var expiries: [Date]

    public init(at: Date, count: Int, expiries: [Date] = []) {
        self.at = at
        self.count = count
        self.expiries = expiries
    }

    func saysTheSame(as other: CreditMark) -> Bool {
        count == other.count && expiries.count == other.expiries.count
            && zip(expiries, other.expiries).allSatisfy { abs($0.timeIntervalSince($1)) < 1 }
    }
}

extension ResetEvent {
    /// Marks an early reset as a manual one when a credit went missing around it, beyond those that lapsed by themselves.
    func checked(against marks: [CreditMark]) -> ResetEvent {
        guard cause == .early, !marks.isEmpty else { return self }
        var result = self
        // The last count before the reset is what it is measured from: a later one may already lack the credit that was
        // spent. Without one, a fall between two later counts still tells, but no fall proves nothing.
        let base = marks.last { $0.at <= before }
        result.creditsKnown = base != nil
        guard var held = base ?? marks.first(where: { $0.at <= after }) else { return result }
        let until = after.addingTimeInterval(2 * 3_600)
        for next in marks where next.at > held.at && next.at <= until {
            let lapsed = held.expiries.filter { $0 <= next.at }.count
            if next.count < held.count - lapsed {
                result.cause = .credit
                result.creditsLeft = next.count
                return result
            }
            held = next
        }
        return result
    }
}

extension HistoryStore {
    /// Resets in [from, to), newest first. Works on databases written by older versions.
    public func resets(_ filter: ScopeFilter, from: Date, to: Date) throws -> [ResetEvent] {
        guard from < to else { return [] }
        // Antigravity's own row is the most urgent of its model groups, so it changes without a reset. Its groups have rows.
        // Slots that only repeat an older reading say nothing new, and an old one in between would look like two resets.
        let sql = """
            WITH readings AS (
              SELECT subscription_id, provider, slot, observed_at, used, window_start, window_end, plan,
                     max(observed_at) OVER (PARTITION BY subscription_id ORDER BY slot
                                            ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS newest
              FROM usage_samples
              WHERE window_end > window_start AND slot >= ? AND slot < ?
                AND NOT (provider = 'antigravity' AND instr(subscription_id, ':') = 0)\(Self.scopeClause(filter))
            ), marks AS (
              SELECT *, lag(observed_at) OVER w AS o0, lag(used) OVER w AS u0, lag(window_start) OVER w AS s0,
                     lag(window_end) OVER w AS e0, lag(plan) OVER w AS p0,
                     lead(observed_at) OVER w AS o2, lead(used) OVER w AS u2, lead(window_end) OVER w AS e2
              FROM readings WHERE newest IS NULL OR observed_at > newest
              WINDOW w AS (PARTITION BY subscription_id ORDER BY slot)
            )
            SELECT subscription_id, provider, o0, u0, s0, e0, p0, observed_at, used, window_start, window_end, plan, o2, u2, e2
            FROM marks WHERE e0 IS NOT NULL AND u0 >= 0.005 AND (window_end - e0 > 600 OR used < u0 - \(ResetLog.fall))
            ORDER BY slot
            """
        // Start early enough to have the reading before a reset at the very edge of the range.
        let lead = from.addingTimeInterval(-40 * 86_400)
        let found: [ResetEvent] = try database.query(sql, Self.bounds(lead, to)) { row -> ResetEvent? in
            guard let provider = ProviderKind(rawValue: row.text(1)) else { return nil }
            let a = ResetLog.Mark(at: row.date(2), used: row.real(3), window: UsageWindow(start: row.date(4), end: row.date(5)), plan: row.optionalText(6))
            let b = ResetLog.Mark(at: row.date(7), used: row.real(8), window: UsageWindow(start: row.date(9), end: row.date(10)), plan: row.optionalText(11))
            guard let event = ResetLog.event(row.text(0), provider: provider, from: a, to: b) else { return nil }
            if let at = row.optionalDate(12), let used = row.optionalReal(13), let end = row.optionalDate(14),
               ResetLog.isMisread(event, from: a, next: (at, used, end)) { return nil }
            return event
        }.compactMap { $0 }
        let credits = try creditMarks()
        return found.filter { $0.at >= from && $0.at < to }
            .map { $0.checked(against: credits[$0.quotaID.components(separatedBy: ":")[0]] ?? []) }
            .sorted(by: ResetLog.newest)
    }

    /// `expiries` is a JSON list of times, soonest first.
    static let creditTable = """
        CREATE TABLE IF NOT EXISTS credit_marks (
          subscription_id TEXT NOT NULL, at REAL NOT NULL, count INTEGER NOT NULL, expiries TEXT NOT NULL,
          PRIMARY KEY (subscription_id, at)
        ) WITHOUT ROWID
        """

    func creditMarks() throws -> [String: [CreditMark]] {
        guard try database.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name='credit_marks'") > 0 else { return [:] }
        var marks: [String: [CreditMark]] = [:]
        for (id, mark) in try database.query("SELECT subscription_id, at, count, expiries FROM credit_marks ORDER BY subscription_id, at", row: {
            let times = (try? JSONDecoder().decode([Double].self, from: Data($0.text(3).utf8))) ?? []
            return ($0.text(0), CreditMark(at: $0.date(1), count: Int($0.int(2)), expiries: times.map(Date.init(timeIntervalSince1970:))))
        }) { marks[id, default: []].append(mark) }
        return marks
    }

    /// Notes a balance when it differs from the last one noted.
    func recordCredits(_ balances: [String: CreditMark]) throws {
        guard !balances.isEmpty else { return }
        try database.execute(Self.creditTable)
        let known = try creditMarks()
        try database.transaction {
            let insert = try database.prepare("INSERT OR IGNORE INTO credit_marks VALUES (?, ?, ?, ?)")
            for (id, mark) in balances {
                if let last = known[id]?.last, last.at >= mark.at || last.saysTheSame(as: mark) { continue }
                let times = String(decoding: try JSONEncoder().encode(mark.expiries.map(\.timeIntervalSince1970)), as: UTF8.self)
                try insert.run([.text(id), .real(mark.at.timeIntervalSince1970), .int(Int64(mark.count)), .text(times)])
            }
        }
    }

    /// The last reading of every limit, so a restart notices a reset that happened while RingBar wasn't running. The last by
    /// the time it was taken: right after a launch, RingBar can note an older one again.
    public func latestMarks(since: Date) throws -> [String: ResetLog.Mark] {
        let rows = try database.query("""
            SELECT subscription_id, observed_at, used, window_start, window_end, plan FROM (
              SELECT *, row_number() OVER (PARTITION BY subscription_id ORDER BY observed_at DESC, slot DESC) AS place
              FROM usage_samples WHERE window_end > window_start AND slot >= ?
            ) WHERE place = 1
            """, [.int(Int64(since.timeIntervalSince1970))]) {
            ($0.text(0), ResetLog.Mark(at: $0.date(1), used: $0.real(2), window: UsageWindow(start: $0.date(3), end: $0.date(4)), plan: $0.optionalText(5)))
        }
        return Dictionary(rows, uniquingKeysWith: { a, _ in a })
    }
}
