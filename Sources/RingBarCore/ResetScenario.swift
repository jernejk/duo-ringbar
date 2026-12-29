import Foundation

/// These are two views of a post, never two votes or an account reading.
public struct ResetSignal: Equatable, Sendable {
    public static let forecastURL = URL(string: "https://codex-reset.com/api/forecast")!
    public static let statusURL = URL(string: "https://codex-resets.com/api/v1/status")!
    public enum Source: String, Sendable { case forecast = "codex-reset.com", status = "codex-resets.com", both = "Both trackers" }
    public let source: Source
    public let post: URL
    public let posted: Date
    public let deadline: Date
    public let checked: Date
    public let score: Int?
    public let conflict: Bool

    public init(source: Source, post: URL, posted: Date, deadline: Date, checked: Date, score: Int?, conflict: Bool = false) {
        self.source = source
        self.post = post
        self.posted = posted
        self.deadline = deadline
        self.checked = checked
        self.score = score
        self.conflict = conflict
    }

    public func active(at now: Date) -> Bool {
        (-120...2700).contains(now.timeIntervalSince(checked)) && posted <= now.addingTimeInterval(120)
            && deadline > now && deadline.timeIntervalSince(posted) <= 72 * 3600
    }

    /// Only a dated commitment to an automatic reset qualifies. Cadence odds, votes,
    /// teasers and manual credits cannot move even the hypothetical deadline.
    static func resolve(forecast: Data?, status: Data?, now: Date) -> Self? {
        typealias Object = [String: Any]
        func object(_ data: Data?) -> Object? {
            guard let data, data.count <= 256 * 1024 else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? Object
        }
        func date(_ value: Any?) -> Date? { (value as? String).flatMap(ISOTime.parse) }
        let a = object(forecast), b = object(status)
        let data = b?["data"] as? Object
        let latest = [date(a?["last_reset_at"]), date((data?["latest_reset"] as? Object)?["announced_at"])].compactMap { $0 }.max()
        func candidate(_ source: Source, id: Any?, link: Any?, at: Any?, end: Any?, stamp: Any?, score: Int? = nil) -> Self? {
            guard let id = id as? String, id.wholeMatch(of: /[0-9]{5,25}/) != nil,
                  let text = link as? String, text == "https://x.com/thsottiaux/status/" + id, let url = URL(string: text),
                  let posted = date(at), let deadline = date(end), let generated = date(stamp),
                  posted <= generated.addingTimeInterval(120), (latest ?? .distantPast) < posted else { return nil }
            let result = Self(source: source, post: url, posted: posted, deadline: deadline, checked: generated,
                              score: score.flatMap { (0...100).contains($0) ? $0 : nil })
            return result.active(at: now) ? result : nil
        }
        var first: Self?, second: Self?
        if a?["mode"] as? String == "announced", let signal = a?["official_signal"] as? Object,
           signal["signal_type"] as? String == "dated_commitment",
           let window = signal["window"] as? Object, window["target_kind"] as? String == "deadline",
           let summary = signal["summary"] as? String, summary.localizedCaseInsensitiveContains("reset"),
           !["banked", "manual", "redeem", "credit"].contains(where: summary.localizedCaseInsensitiveContains) {
            first = candidate(.forecast, id: signal["tweet_id"], link: signal["url"], at: signal["at"],
                              end: window["end_at"], stamp: a?["updated_at"], score: (signal["score"] as? Object)?["value"] as? Int)
        }
        if let row = data?["scheduled_reset"] as? Object, row["status"] as? String == "scheduled",
           row["reset_type"] as? String == "regular", let info = row["source"] as? Object, info["author"] as? String == "thsottiaux" {
            second = candidate(.status, id: row["id"], link: info["url"], at: row["announced_at"],
                               end: row["scheduled_for"], stamp: (b?["meta"] as? Object)?["generated_at"])
        }
        guard let first, let second else {
            guard let only = first ?? second else { return nil }
            // Distinguish a fresh negative report from a tracker that was unreachable.
            let otherStamp = only.source == .forecast ? date((b?["meta"] as? Object)?["generated_at"]) : date(a?["updated_at"])
            let negative = only.source == .forecast ? data?["scheduled_reset"] is NSNull :
                (a?["mode"] as? String).map { $0 != "announced" } == true
            if negative, let stamp = otherStamp, stamp >= only.posted, (-120...2700).contains(now.timeIntervalSince(stamp)) {
                return Self(source: only.source, post: only.post, posted: only.posted, deadline: only.deadline,
                            checked: min(only.checked, stamp), score: only.score, conflict: true)
            }
            return only
        }
        let conflict = first.post != second.post || abs(first.deadline.timeIntervalSince(second.deadline)) > 60
        return Self(source: .both, post: first.post, posted: first.posted, deadline: max(first.deadline, second.deadline),
                    checked: min(first.checked, second.checked), score: first.score, conflict: conflict)
    }
}

/// Rates are fractions of the actual weekly allowance per hour. Both paths have
/// the same numerator. No forecast can add a reset to history or redeem a credit.
public struct ResetScenario: Sendable {
    public let signal: ResetSignal
    public let left, normalHours, earlyHours, earlyLead: Double
    public var normalRate: Double { left / normalHours }
    public var earlyRate: Double { left / earlyHours }
    public var multiplier: Double { normalHours / earlyHours }
    public var normalSpend: Double { normalRate * earlyHours }
    public var atRisk: Double { left - normalSpend }

    public init?(_ item: PaceOutlook, signal: ResetSignal?) {
        let q = item.quota
        guard let signal, !signal.conflict, signal.active(at: item.now),
              q.confirmed, !q.state.provisional, q.state.provider == .codex, q.id == q.account,
              let w = q.window, w.kind == .week, w.start < signal.posted, signal.deadline < w.end,
              item.left > 0, signal.deadline.timeIntervalSince(item.now) >= 60 else { return nil }
        self.signal = signal
        left = item.left
        normalHours = w.end.timeIntervalSince(item.now) / 3600
        earlyHours = signal.deadline.timeIntervalSince(item.now) / 3600
        earlyLead = q.used * signal.deadline.timeIntervalSince(w.start) - item.now.timeIntervalSince(w.start)
    }

    public func remainingDailyBudget(spending fraction: Double) -> Double {
        let reserve = max(0, left - max(0, fraction))
        return min(reserve, reserve * 24 / (normalHours - earlyHours))
    }
}
