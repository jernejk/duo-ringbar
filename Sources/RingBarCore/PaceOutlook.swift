import Foundation

/// One limit reduced to what a quick look needs: how far ahead or behind it is, where it is heading and when it resets.
/// Distance from an even pace is given in time ("1.3 days over pace"), because that is what a week is planned in.
public struct PaceOutlook: Identifiable, Sendable {
    public enum Verdict: String, Sendable, Equatable {
        case usedUp, over, onPace, under, burn, waiting, unlimited, unknown
    }

    public let quota: QuotaInsight
    public let verdict: Verdict
    /// Time ahead of (+) or behind (−) an even pace. On an old reading this is measured now, assuming nothing was used since.
    public let lead: TimeInterval?
    /// The share of the allowance gone by the reset at this window's average rate. Above 1 means it runs out first. Nil while
    /// the window is too young to say.
    public let projected: Double?
    /// When it runs out at this rate. Nil on an old reading, which can't know how the rate went on.
    public let runout: Date?
    public let reset: Date?
    /// The reading is old, but usage only grows inside a window: the figure is this much or more.
    public let atLeast: Bool
    public let now: Date

    public var id: String { quota.id }
    public var label: String { quota.state.label }
    public var used: Double { quota.used }
    public var left: Double { max(0, 1 - quota.used) }
    public var known: Bool { verdict != .unknown && verdict != .waiting && verdict != .unlimited }
    public var needsCare: Bool { verdict == .usedUp || verdict == .over }
    /// At this rate it has run out since the reading was taken.
    public var overdue: Bool {
        guard verdict == .over, !atLeast, case .runsOut(let at, _)? = quota.state.pace?.projection else { return false }
        return at <= now
    }
    /// There is no honest forecast: the window has only just begun, or the reading is old.
    public var unsure: Bool { known && verdict != .usedUp && (projected == nil || atLeast) }

    public init(_ quota: QuotaInsight) {
        let state = quota.state, now = quota.now
        self.quota = quota
        self.now = now
        reset = quota.window?.end
        let aged = (state.age ?? 0) > 3_600 || state.atLeast
        atLeast = state.freshness == .stale && aged && state.used != nil && !state.isUnlimited
        guard let used = state.used, state.freshness != .unknown else {
            verdict = state.isUnlimited ? .unlimited : .unknown
            lead = nil; projected = nil; runout = nil
            return
        }
        if state.isUnlimited {
            verdict = .unlimited
            lead = nil; projected = nil; runout = nil
            return
        }
        guard let window = quota.window, let pace = state.pace, state.snapshot?.windowPending != true else {
            verdict = used >= 1 ? .usedUp : state.snapshot?.windowPending == true ? .waiting : .unknown
            lead = nil; projected = nil; runout = nil
            return
        }
        lead = (used - window.elapsedFraction(at: now)) * window.duration
        projected = pace.elapsedAtReading >= 0.03 && used > 0 && pace.projection != .tooEarly ? used / pace.elapsedAtReading : nil
        if case .runsOut(let at, _) = pace.projection, at > now, !atLeast { runout = at } else { runout = nil }
        verdict = switch pace.status {
        case _ where used >= 1: .usedUp
        case .over, .farOver: .over
        case .onPace: .onPace
        case .under: .under
        case .burn: .burn
        }
    }

    // MARK: Words

    /// "0.3 days over pace", "On pace", "2 h under pace", "Used up".
    public var headline: String {
        switch verdict {
        case .usedUp: return "Used up"
        case .waiting: return "Starts on first use"
        case .unlimited: return "Unlimited"
        case .unknown: return "No reading"
        case .onPace: return "On pace"
        case .over, .under, .burn:
            guard let lead, abs(lead) >= Self.smallest(quota.window) else { return "On pace" }
            return Self.span(abs(lead)) + (lead > 0 ? " over pace" : " under pace")
        }
    }

    /// What happens next at this rate: "out Sat 19:52", "about 75% by the reset", "about 41% unused at the reset".
    /// `brief` fits the menu's one line: "~75% by reset", "~41% unused".
    public func forecast(_ formatter: DisplayFormatter = DisplayFormatter(), brief: Bool = false) -> String? {
        if verdict == .usedUp { return reset.map { "back " + formatter.near($0, now: now) } }
        if let runout { return "out " + formatter.near(runout, now: now) }
        if overdue { return brief ? "may be out" : "may be out by now" }
        guard let projected, !atLeast else { return nil }
        if projected >= 1 { return nil }
        if verdict == .burn || projected < 0.5 {
            let unused = DisplayFormatter.percent(1 - projected)
            return brief ? "~\(unused) unused" : "about \(unused) unused at the reset"
        }
        let share = DisplayFormatter.percent(projected)
        return brief ? "~\(share) by reset" : "about \(share) by the reset"
    }

    /// Rates are per day, or per hour in short windows and on a window's last day.
    public var hourly: Bool { quota.short || (reset.map { $0.timeIntervalSince(now) < 86_400 } ?? false) }

    /// The share that can be used per day (or hour) to end the window exactly used up.
    public var budget: Double? {
        guard known, verdict != .usedUp, let reset, reset > now else { return nil }
        return left * (hourly ? 3_600 : 86_400) / max(reset.timeIntervalSince(now), 1)
    }

    /// The share used per day (or hour) so far in this window.
    public var rate: Double? {
        guard known, let window = quota.window, let stamp = quota.state.snapshot?.observedAt else { return nil }
        let spent = stamp.timeIntervalSince(window.start)
        guard spent >= window.duration * 0.03 else { return nil }
        return used * (hourly ? 3_600 : 86_400) / spent
    }

    /// Differences below this read as "on pace": about an hour in a week, two minutes in five hours.
    static func smallest(_ window: UsageWindow?) -> TimeInterval { (window?.duration ?? 604_800) * 0.006 }

    /// "0.3 days", "9.1 days", "5 h", "40 min": one unit, because a glance takes in one number.
    public static func span(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s >= 86_400 * 0.95 {
            let days = (s / 86_400 * 10).rounded() / 10
            return days >= 10 ? "\(Int(days.rounded())) days" : days == 1 ? "1 day" : String(format: "%.1f days", days)
        }
        if s >= 3_600 * 1.5 { return "\(Int((s / 3_600).rounded())) h" }
        return "\(max(1, Int((s / 60).rounded()))) min"
    }

    /// The most urgent first: used up, then the soonest run-out, then the furthest over; calm ones after, by lead.
    public static func ranked(_ items: [PaceOutlook]) -> [PaceOutlook] {
        func tier(_ o: PaceOutlook) -> Int {
            switch o.verdict {
            case .usedUp: 0
            case .over: o.runout != nil || o.overdue ? 1 : 2
            case .onPace, .under, .burn: 3
            case .unknown: 4
            case .waiting, .unlimited: 5
            }
        }
        return items.enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            if tier(x) != tier(y) { return tier(x) < tier(y) }
            if tier(x) == 1, x.runout != y.runout { return (x.runout ?? .distantPast) < (y.runout ?? .distantPast) }
            if tier(x) == 0, x.reset != y.reset { return (x.reset ?? .distantFuture) < (y.reset ?? .distantFuture) }
            if let l = x.lead, let r = y.lead, l != r { return l > r }
            return a.offset < b.offset
        }.map(\.element)
    }
}

/// The one-sentence answer to "how am I doing?" over the limits someone follows.
public struct PaceSummary: Sendable, Equatable {
    public var title: String
    public var detail: String
    public var alarming: Bool

    public init(_ items: [PaceOutlook], formatter: DisplayFormatter = DisplayFormatter()) {
        let known = items.filter(\.known)
        let out = known.filter { $0.verdict == .usedUp }
        let over = known.filter { $0.verdict == .over }
        let care = out.count + over.count
        alarming = care > 0
        guard !known.isEmpty else {
            title = items.isEmpty ? "Nothing to follow yet" : "Waiting for a reading"
            detail = items.isEmpty ? "Star the limits you plan your week around." : "No followed limit has a reading yet."
            return
        }
        title = care == 0 ? (known.count == 1 ? "On track" : "All \(known.count) on track")
            : care == known.count && care > 1 ? "All \(care) over pace" : "\(care) of \(known.count) over pace"
        func name(_ o: PaceOutlook) -> String { PaceSummary.short(o.label) }
        var parts: [String] = []
        if let first = out.first, let reset = first.reset {
            parts.append("\(name(first)) is used up until \(formatter.near(reset, now: first.now)).")
        }
        if let gone = over.first(where: \.overdue) { parts.append("\(name(gone)) may be used up by now.") }
        if let next = over.compactMap({ o in o.runout.map { (o, $0) } }).min(by: { $0.1 < $1.1 }) {
            parts.append("\(name(next.0)) runs out \(parts.isEmpty ? "first, " : "next, ")\(formatter.near(next.1, now: next.0.now)).")
        }
        // Usage may have grown since an old reading, so it can't be recommended.
        if let spare = known.filter({ ($0.verdict == .burn || $0.verdict == .under) && !$0.atLeast }).min(by: { ($0.lead ?? 0) < ($1.lead ?? 0) }) {
            parts.append("Most room: \(name(spare)), \(spare.headline.lowercased()).")
        }
        detail = parts.isEmpty ? PaceSummary.outlook(known.filter { $0.verdict != .usedUp }, name) : parts.joined(separator: " ")
    }

    /// The sentence for when nothing is known to run out. Only a forecast for every limit makes that a promise.
    private static func outlook(_ items: [PaceOutlook], _ name: (PaceOutlook) -> String) -> String {
        let unsure = items.filter(\.unsure)
        if !unsure.isEmpty {
            let stale = unsure.allSatisfy(\.atLeast)
            guard unsure.count < items.count else { return stale ? "No recent reading to tell how it ends." : "Too early in the window to tell how it ends." }
            var names: [String] = []
            for item in unsure where !names.contains(name(item)) { names.append(name(item)) }
            return (stale ? "No recent reading for " : "Too early to tell for ") + ListFormatter.localizedString(byJoining: names)
                + ". Nothing else runs out before its reset at this rate."
        }
        if let tight = items.filter({ ($0.projected ?? 0) >= 0.995 }).max(by: { ($0.projected ?? 0) < ($1.projected ?? 0) }) {
            return "\(name(tight)) will be close: it lands at its limit about when it resets."
        }
        return "Nothing runs out before its reset at this rate."
    }

    /// Short names for a sentence: "Codex · ChatGPT Pro 100" → "Codex", "Antigravity · Gemini Models · weekly" → "Antigravity".
    public static func short(_ label: String) -> String {
        label.components(separatedBy: " · ").first ?? label
    }
}

extension DisplayFormatter {
    /// "today 06:10", "tomorrow 09:00", "Sat 19:52", and from a week on "Fri 1 Jan".
    public func near(_ date: Date, now: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let time = clock(date)
        if calendar.isDate(date, inSameDayAs: now) { return "today " + time }
        if let next = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: next) { return "tomorrow " + time }
        if date > now, date.timeIntervalSince(now) > 6.5 * 86_400 { return String(dayDateTime(date).dropLast(6)) }
        return dayTime(date)
    }
}

// MARK: - The limits someone follows

extension RingBarConfig {
    /// Starred limits. Until the first star is set, that's every weekly or longer headline limit.
    public func follows(_ quota: QuotaInsight) -> Bool {
        if let starred = insights.starred { return starred.contains(quota.id) }
        guard !quota.short, quota.state.snapshot?.windowPending != true else { return false }
        return quota.id == quota.account || quota.state.provider == .antigravity
    }

    /// The config with one star changed. The first change writes the defaults out, so the others keep their stars.
    public func starring(_ id: String, _ on: Bool, among quotas: [QuotaInsight]) -> RingBarConfig {
        var next = self
        var ids = insights.starred ?? quotas.filter(follows).map(\.id)
        ids.removeAll { $0 == id }
        if on { ids.append(id) }
        next.insights.starred = ids
        return next
    }

    /// The limit that stands for a subscription in the starred profile: its headline, or the most urgent starred one when
    /// only other limits are starred.
    public func lead(_ state: SubscriptionState, now: Date) -> QuotaInsight {
        let head = QuotaInsight(state, config: self, now: now)
        guard insights.tray ?? .starred == .starred, let starred = insights.starred, !starred.contains(state.id) else { return head }
        return QuotaInsight.expand([state], config: self, now: now).filter { starred.contains($0.id) }
            .min(by: QuotaInsight.urgent) ?? head
    }

    /// Whether any limit of a subscription is starred. Before the first star every subscription counts.
    public func followsAccount(_ id: String) -> Bool {
        guard let starred = insights.starred else { return true }
        return starred.contains { $0 == id || $0.hasPrefix(id + ":") }
    }
}
