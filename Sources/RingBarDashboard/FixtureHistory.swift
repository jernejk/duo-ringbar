import Foundation
import RingBarCore

/// A reproducible 60-day ledger. Window phase also drives the readings in the menu fixture.
public struct FixtureHistory: HistoryReading {
    public static let reference = Date(timeIntervalSince1970: 1_795_442_400)
    public let end: Date
    static let day = 86_400.0
    var start: Date { end.addingTimeInterval(-60 * Self.day) }
    public init(end: Date = Self.reference) { self.end = end }

    public static let config = RingBarConfig(rings: [.init(id: "personal", subscriptions: [
        .init(id: "claude", provider: .claude, label: "Claude Max 20x", color: "#D97757", monthlyPrice: 200),
        .init(id: "codex", provider: .codex, label: "Codex $100", color: "#10A37F", monthlyPrice: 100),
        .init(id: "copilot", provider: .copilot, label: "Copilot Max", color: "#8957E5"),
        .init(id: "grok", provider: .grok, label: "SuperGrok Plus", color: "#B4B4B8"),
        .init(id: "antigravity", provider: .antigravity, label: "Antigravity", color: "#4285F4"),
    ])])
    let elapsed = [0.23, 0.85, 0.75, 0.78, 0.29]
    let used = [0.12, 0.24, 0.92, 0.35, 0.16]
    let sources = ["T3 logs", "Codex rollouts", "GitHub Copilot API", "Grok billing", "Gemini Models"]
    var subs: [SubscriptionConfig] { Self.config.rings[0].subscriptions }
    func duration(_ i: Int) -> Double { (i == 2 ? 30 : 7) * Self.day }
    func window(_ i: Int, _ date: Date) -> (UsageWindow, Int) {
        let size = duration(i)
        let base = end.addingTimeInterval(-elapsed[i] * size)
        let cycle = Int(floor(date.timeIntervalSince(base) / size))
        let finish = base.addingTimeInterval(Double(cycle + 1) * size)
        return (.fixed(end: finish, length: size), cycle)
    }
    func fraction(_ i: Int, _ cycle: Int, _ phase: Double) -> Double {
        // A monotonic curve with busy and quiet sessions within each window.
        let offset = Double(i + cycle) * 1.3
        func activity(_ p: Double) -> Double {
            let wave = 0.54 * (sin(12 * p + offset) - sin(offset)) / 12
            let daily = 0.35 * (sin(43 * p + offset) - sin(offset)) / 43
            return p + wave + daily
        }
        let total = cycle == 0 ? used[i] / activity(elapsed[i]) : (0.28 + 0.72 * abs(sin(Double(cycle * 3 + i) * 1.73))) / activity(1)
        return min(1, (max(0, activity(phase)) * total * 100).rounded() / 100)
    }
    public var states: [SubscriptionState] {
        subs.enumerated().map { i, sub in
            let snap = UsageSnapshot(usedFraction: used[i], window: window(i, end).0, source: sources[i],
                                     observedAt: end, fetchedAt: end,
                                     details: i == 4 ? [.init("5-hour window · 93% left")] : [])
            return StateBuilder.build(sub, snapshot: snap, config: Self.config, now: end)
        }
    }

    public func coverage(_ filter: ScopeFilter) async throws -> HistoryCoverage {
        guard filter.includes(.personal) else { return .init() }
        return .init(usageSince: Dictionary(uniqueKeysWithValues: subs.map { ($0.id, start) }),
                     tokensSince: ["claude": start, "codex": start])
    }

    public func usage(_ filter: ScopeFilter, from: Date, to: Date, resolution: Double?) async throws -> [UsagePoint] {
        guard filter.includes(.personal) else { return [] }
        var result: [UsagePoint] = []
        let step = max(300, resolution ?? 300)
        let upper = min(to, end)
        var bucket = floor(max(from, start).timeIntervalSince1970 / step) * step
        let ordered = subs.enumerated().sorted { $0.element.id < $1.element.id }
        while bucket < upper.timeIntervalSince1970 {
            let lastSlot = ceil(min(bucket + step, upper.timeIntervalSince1970) / 300) - 1
            let at = Date(timeIntervalSince1970: lastSlot * 300)
            if at >= max(from, start) {
                for (i, sub) in ordered {
                    let (w, cycle) = window(i, at)
                    let stale = i == 1 && Int(lastSlot) % 157 == 0
                    result.append(.init(subscriptionID: sub.id, at: at, observedAt: stale ? at.addingTimeInterval(-2400) : at,
                                        used: fraction(i, cycle, w.elapsedFraction(at: at)), windowStart: w.start,
                                        windowEnd: w.end, stale: stale, backfilled: i == 1 && at < start.addingTimeInterval(40 * Self.day)))
                }
            }
            bucket += step
        }
        return result
    }

    public func windowOutcomes(_ filter: ScopeFilter, limit: Int, now: Date) async throws -> [WindowOutcome] {
        guard filter.includes(.personal), limit > 0 else { return [] }
        var result: [WindowOutcome] = []
        for (i, sub) in subs.enumerated() {
            var date = min(end, now)
            for _ in 0..<limit where date >= start {
                let (w, cycle) = window(i, date)
                let uncertain = cycle == -2 && i == 3
                let observed = uncertain ? w.end.addingTimeInterval(-Self.day) : date
                result.append(.init(subscriptionID: sub.id, windowStart: w.start, windowEnd: w.end,
                                    finalUsed: fraction(i, cycle, w.elapsedFraction(at: observed)), lastObservedAt: observed,
                                    ending: w.end > now ? .running : uncertain ? .unknownFinal : .final))
                date = w.start.addingTimeInterval(-1)
            }
        }
        return result.sorted { ($0.windowStart, $0.subscriptionID) > ($1.windowStart, $1.subscriptionID) }
    }

    static let models = ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "gpt-6.2-sol", "gpt-6.2-astra"]
    public func tokens(_ filter: ScopeFilter, from: Date, to: Date, granularity: TokenGranularity) async throws -> [TokenBucket] {
        guard filter.includes(.personal) else { return [] }
        var buckets: [Date: [String: TokenBucket]] = [:]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Brisbane")!
        var hour = ceil(max(from, start).timeIntervalSince1970 / 3600)
        while hour * 3600 < min(to, end).timeIntervalSince1970 {
            let date = Date(timeIntervalSince1970: hour * 3600)
            let key = granularity == .hour ? date : calendar.startOfDay(for: date)
            for (i, model) in Self.models.enumerated() {
                let provider = i < 3 ? "claude" : "codex"
                var b = buckets[key]?[model] ?? TokenBucket(start: key, provider: provider, account: provider, scope: .personal, model: model)
                let volume = Int64(8_000 + 21_000 * (1 + sin(floor(hour / 24) * 0.87 + Double(i) * 0.4))
                                   + 6_000 * (1 + cos(hour * 0.28)))
                b.input += volume * 4
                b.cacheRead += volume * 31
                b.cacheWrite += volume
                b.output += volume / 2
                b.requests += volume / 1500
                buckets[key, default: [:]][model] = b
            }
            hour += 1
        }
        return buckets.values.flatMap(\.values).sorted { ($0.start, $0.provider, $0.model) < ($1.start, $1.provider, $1.model) }
    }

    public static func price(_ b: TokenBucket) -> Double? {
        guard let i = models.firstIndex(of: b.model) else { return nil }
        let rates = [4.0, 2, 0.1, 2, 8]
        let input = rates[i]
        let cache = i == 2 ? 0.01 : input * 0.05
        return (Double(b.input) * input + Double(b.output) * input * 5 + Double(b.cacheRead) * cache
                + Double(b.cacheWrite) * input * 1.25) / 1e6
    }
}
