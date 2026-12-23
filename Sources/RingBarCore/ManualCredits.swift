import Foundation

/// How many manual credits an account had, from the first to the last time in a row that the same was counted.
public struct CreditMark: Sendable, Equatable {
    public var at: Date
    /// A credit that is missing at the next mark was spent, or lapsed, after this.
    public var seen: Date
    public var count: Int
    /// When credits lapse, soonest first, as far as the provider says. Some can be missing. There can also be more than
    /// `count`: after a count without a list, any of those known before may be the one that has gone.
    public var expiries: [Date]

    public init(at: Date, count: Int, expiries: [Date] = [], seen: Date? = nil) {
        self.at = at
        self.seen = seen ?? at
        self.count = count
        self.expiries = expiries
    }

    func saysTheSame(as other: CreditMark) -> Bool {
        count == other.count && expiries.count == other.expiries.count
            && zip(expiries, other.expiries).allSatisfy { abs($0.timeIntervalSince($1)) < 1 }
    }

    /// The provider doesn't always list the credits. What it said before about those that haven't lapsed still holds.
    func following(_ last: CreditMark) -> CreditMark {
        guard count > 0, expiries.count < count else { return self }
        var result = self
        result.expiries += last.expiries.filter { old in old > at && !expiries.contains { abs($0.timeIntervalSince(old)) < 1 } }
        result.expiries.sort()
        return result
    }

    /// How many of these credits lapsed by themselves until then: at least, and at most.
    func lapsed(by time: Date) -> ClosedRange<Int> {
        let gone = expiries.count { $0 <= time }
        let least = max(0, gone - max(0, expiries.count - count))
        // The list starts with the soonest, so one that isn't in it can only have lapsed after all that are.
        let most = !expiries.isEmpty && gone == expiries.count ? count : min(count, gone)
        return min(least, most)...most
    }

    /// The marks in order. What a sparse one leaves out comes from the one before, and repeats are joined.
    static func log(_ marks: [CreditMark]) -> [CreditMark] {
        // Both ends of a joined mark were counted, so a late count may lie between them.
        let observations = marks.flatMap { mark -> [CreditMark] in
            var first = mark
            first.seen = first.at
            guard mark.seen > mark.at else { return [first] }
            return [first, CreditMark(at: mark.seen, count: mark.count, expiries: mark.expiries)]
        }
        return observations.sorted { $0.at < $1.at }.reduce(into: []) { log, mark in
            guard let last = log.last else { return log.append(mark) }
            let next = mark.following(last)
            if next.saysTheSame(as: last) { log[log.count - 1].seen = max(last.seen, next.seen) } else { log.append(next) }
        }
    }
}

extension ResetLog {
    /// A count and a reading of the same moment can be a few seconds apart. Between two readings that are close together, that
    /// must not make a count from before the reset pass for one from after it.
    static func countSlack(from: Date, to: Date) -> TimeInterval { min(5, max(0, to.timeIntervalSince(from)) / 4) }

    /// Tells the early resets that someone paid for with a manual credit from those that came by themselves. The events belong
    /// to one account. A credit pays for one reset, and a week and 5 hours that start over together are one. Where the counts
    /// leave it open, `creditsKnown` stays false and nothing is claimed.
    static func attribute(_ events: [ResetEvent], to marks: [CreditMark]) -> [ResetEvent] {
        let log = CreditMark.log(marks)
        guard let first = log.first, let last = log.last else { return events }
        struct Moment {
            var members: [Int]
            var at: Date
            /// It happened between these two.
            var from: Date, to: Date
            /// Whether the start of a new window says when, for all of them. Otherwise they only belong together if there was a
            /// time at which all of them can have happened.
            var dated: Bool
            var open = true
        }
        var result = events
        var moments: [Moment] = []
        for i in events.indices.sorted(by: { events[$0].at < events[$1].at }) where events[i].cause == .early {
            let e = events[i]
            if let j = moments.lastIndex(where: { m in
                m.members.allSatisfy { events[$0].quotaID != e.quotaID } && (m.dated && e.isDated || max(m.from, e.before) < min(m.to, e.after)) &&
                    (abs(e.at.timeIntervalSince(m.at)) <= 120 || m.members.contains { events[$0].before == e.before })
            }) {
                moments[j].members.append(i)
                moments[j].dated = moments[j].dated && e.isDated
                let from = max(moments[j].from, e.before), to = min(moments[j].to, e.after)
                if from < to { (moments[j].from, moments[j].to) = (from, to) }
            } else { moments.append(Moment(members: [i], at: e.at, from: e.before, to: e.after, dated: e.isDated)) }
        }
        // It takes a count before and another one after to say that nothing was spent.
        for m in moments {
            let slack = countSlack(from: m.from, to: m.to)
            let known = first.at < last.seen && first.at <= m.from.addingTimeInterval(slack) && last.seen >= m.to.addingTimeInterval(-slack)
            for i in m.members { result[i].creditsKnown = known }
        }
        for (held, next) in zip(log, log.dropFirst()) {
            let missing = held.count - next.count, lapsed = held.lapsed(by: next.at)
            guard missing > 0 else { continue }
            let start = min(held.seen, next.at).addingTimeInterval(-120), end = next.at.addingTimeInterval(120)
            let around = moments.indices.filter { j in
                guard moments[j].open, moments[j].from <= end, moments[j].to >= start else { return false }
                // A known start must fit the spend interval, not just the two readings around it. A fall inside a window has no
                // known start, so the two intervals must share some time: with as many credits after the fall as before, the
                // one that goes later paid for something else.
                return moments[j].members.allSatisfy { i in
                    !events[i].isDated ? max(moments[j].from, held.seen) < min(moments[j].to, next.at) :
                        (events[i].at >= start && events[i].at <= end && held.lapsed(by: events[i].at).lowerBound < held.count)
                }
            }
                .sorted { abs(moments[$0].at.timeIntervalSince(next.at)) < abs(moments[$1].at.timeIntervalSince(next.at)) }
            let paid = around.prefix(max(0, missing - lapsed.upperBound)).sorted { moments[$0].at > moments[$1].at }
            for (later, j) in paid.enumerated() {
                moments[j].open = false
                for i in moments[j].members {
                    result[i].cause = .credit
                    result[i].creditsLeft = next.count + later
                    result[i].creditsKnown = true
                }
            }
            for j in around where moments[j].open {
                for i in moments[j].members { result[i].creditsKnown = false }
            }
        }
        return result
    }
}

extension ResetEvent {
    /// The start of the new window says when it happened. Otherwise all that is known are the readings around it.
    var isDated: Bool { at == window.start }

    /// The same for a reset that is looked at by itself.
    func checked(against marks: [CreditMark]) -> ResetEvent { ResetLog.attribute([self], to: marks)[0] }
}

extension HistoryStore {
    /// `expiries` is a JSON list of times, soonest first.
    static let creditTable = """
        CREATE TABLE IF NOT EXISTS credit_counts (
          subscription_id TEXT NOT NULL, at REAL NOT NULL, count INTEGER NOT NULL, expiries TEXT NOT NULL, seen REAL NOT NULL,
          PRIMARY KEY (subscription_id, at)
        ) WITHOUT ROWID
        """

    func creditMarks() throws -> [String: [CreditMark]] {
        var marks: [String: [CreditMark]] = [:]
        // The first build that counted credits knew the soonest expiry only, and not how long a count had stood.
        if try hasTable("reset_credits") {
            for (id, mark) in try database.query("SELECT subscription_id, at, count, expiry FROM reset_credits", row: {
                ($0.text(0), CreditMark(at: $0.date(1), count: Int($0.int(2)), expiries: $0.optionalDate(3).map { [$0] } ?? []))
            }) { marks[id, default: []].append(mark) }
        }
        for (id, mark) in try countedCredits() { marks[id, default: []].append(mark) }
        return marks.mapValues(CreditMark.log)
    }

    private func hasTable(_ name: String) throws -> Bool {
        try !database.query("SELECT 1 FROM sqlite_schema WHERE type='table' AND name=?", [.text(name)]) { $0.int(0) }.isEmpty
    }

    private func countedCredits() throws -> [(String, CreditMark)] {
        guard try hasTable("credit_counts") else { return [] }
        // The list seldom changes, and there is a row for every count.
        var last = "", expiries: [Date] = []
        return try database.query("SELECT subscription_id, at, count, expiries, seen FROM credit_counts ORDER BY subscription_id, at") {
            let text = $0.text(3)
            if text != last {
                last = text
                expiries = ((try? JSONDecoder().decode([Double].self, from: Data(text.utf8))) ?? []).map(Date.init(timeIntervalSince1970:))
            }
            return ($0.text(0), CreditMark(at: $0.date(1), count: Int($0.int(2)), expiries: expiries, seen: $0.date(4)))
        }
    }

    /// Keeps every count as it was, also one that says nothing new: a count that arrives late can split what looked like one
    /// stretch, and then the counts on both sides of it matter. Codex is asked about every 15 minutes, so a year is some 2 MB.
    func recordCredits(_ balances: [String: CreditMark]) throws {
        guard !balances.isEmpty else { return }
        try database.execute(Self.creditTable)
        try database.transaction {
            let insert = try database.prepare("INSERT OR IGNORE INTO credit_counts VALUES (?, ?, ?, ?, ?)")
            for (id, mark) in balances {
                let times = String(decoding: try JSONEncoder().encode(mark.expiries.map(\.timeIntervalSince1970)), as: UTF8.self)
                try insert.run([.text(id), .real(mark.at.timeIntervalSince1970), .int(Int64(mark.count)), .text(times), .real(mark.seen.timeIntervalSince1970)])
            }
        }
    }
}
