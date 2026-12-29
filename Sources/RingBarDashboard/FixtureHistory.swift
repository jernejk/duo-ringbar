import Foundation
import RingBarCore

/// A reproducible 60-day ledger. Window phase also drives the readings in the menu fixture.
public struct FixtureHistory: HistoryReading {
    public static let reference = Date(timeIntervalSince1970: 1_795_442_400)
    public let end: Date
    static let day = 86_400.0
    var start: Date { end.addingTimeInterval(-60 * Self.day) }
    /// When the laptop slept, in hours before the end: nothing was read then.
    static let asleep: [ClosedRange<Double>] = [97...113, 53...61]
    public init(end: Date = Self.reference) { self.end = end }

    public var signal: ResetSignal {
        .init(source: .both, post: URL(string: "https://codex-reset.com/")!, posted: end.addingTimeInterval(-3600),
              deadline: end.addingTimeInterval(20 * 3600), checked: end.addingTimeInterval(-90), score: 93)
    }

    public var updates: [LabUpdate] { LabUpdate.samples(now: end).filter { $0.kind == .boost || $0.models.count == 4 } }

    public static let config = RingBarConfig(rings: [.init(id: "personal", subscriptions: [
        .init(id: "claude", provider: .claude, label: "Claude Ultra", color: "#D97757", monthlyPrice: 200),
        .init(id: "codex", provider: .codex, label: "Codex · ChatGPT Pro 100", color: "#10A37F", monthlyPrice: 100),
        .init(id: "copilot", provider: .copilot, label: "Copilot Max", color: "#8957E5"),
        .init(id: "grok", provider: .grok, label: "SuperGrok Plus", color: "#B4B4B8"),
        .init(id: "antigravity", provider: .antigravity, label: "Antigravity", color: "#4285F4"),
    ])])
    let elapsed = [0.23, 0.85, 0.75, 0.78, 0.29]
    let used = [0.12, 0.24, 0.92, 0.35, 0.16]
    let sources = ["T3 logs", "Codex rollouts", "GitHub Copilot API", "Grok billing", "Gemini Models"]
    var subs: [SubscriptionConfig] { Self.config.rings[0].subscriptions }
    func duration(_ i: Int) -> Double { (i == 2 ? 30 : 7) * Self.day }

    /// How Codex's windows really ran, newest first: days before `end` when each began, the share used when it ended, and
    /// how it ended. Two were cut short by a manual reset, two by a reset for everyone.
    static let codexWindows: [(began: Double, used: Double, ending: ResetEvent.Cause)] = [
        (4.95, 0.24, .scheduled), (8.61, 0.97, .credit), (15.61, 0.64, .scheduled), (19.45, 1, .credit), (26.45, 0.71, .scheduled),
        (32.36, 0.88, .early), (39.36, 0.93, .scheduled), (44.62, 0.77, .early), (51.62, 0.55, .scheduled), (58.62, 0.82, .scheduled),
        (65.62, 0.4, .scheduled),
    ]

    /// Real announcements from tokenusage.dev. They only fit the calendar the sample data is drawn on.
    public var posts: [ResetPost] {
        guard end == Self.reference else { return [] }
        let rows: [(String, TimeInterval, ResetPost.Kind, ProviderKind)] = [
            ("2124960419429458207", 1_795_465_018, .automatic, .antigravity), ("2120999993079451919", 1_794_520_779, .banked, .codex),
            ("2117035794678546764", 1_793_575_640, .banked, .codex), ("2115273064481218829", 1_793_155_373, .automatic, .codex),
            ("2114588174249071102", 1_792_992_082, .automatic, .codex), ("2114200291319124163", 1_792_899_604, .automatic, .codex),
            ("2113492187770175603", 1_792_730_779, .automatic, .codex), ("2113162277688070445", 1_792_652_122, .automatic, .codex),
            ("2112432076767289678", 1_792_478_028, .automatic, .codex), ("2111492673890824348", 1_792_254_057, .automatic, .codex),
            ("2110595554036400151", 1_792_040_167, .automatic, .codex),
        ]
        return rows.map { id, at, kind, provider in
            ResetPost(id: id, provider: provider, url: URL(string: "https://x.com/i/status/\(id)")!, postedAt: Date(timeIntervalSince1970: at), kind: kind)
        }.filter { $0.postedAt <= end }
    }

    func window(_ i: Int, _ date: Date) -> (UsageWindow, Int) {
        if i == 1 {
            let ago = end.timeIntervalSince(date) / Self.day
            let index = Self.codexWindows.firstIndex { $0.began >= ago } ?? Self.codexWindows.count - 1
            return (.fixed(end: end.addingTimeInterval((7 - Self.codexWindows[index].began) * Self.day), length: 7 * Self.day), -index)
        }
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
        let total: Double
        if i == 1 {
            let run = Self.codexWindows[-cycle], began = run.began, ended = cycle == 0 ? 0 : Self.codexWindows[-cycle - 1].began
            total = run.used / activity(min(1, (began - ended) / 7))
        } else {
            total = cycle == 0 ? used[i] / activity(elapsed[i]) : (0.28 + 0.72 * abs(sin(Double(cycle * 3 + i) * 1.73))) / activity(1)
        }
        return min(1, (max(0, activity(phase)) * total * 100).rounded() / 100)
    }
    public var states: [SubscriptionState] {
        subs.enumerated().map { i, sub in
            var snap = UsageSnapshot(usedFraction: used[i], window: window(i, end).0, source: sources[i],
                                     observedAt: end, fetchedAt: end,
                                     details: i == 4 ? [.init("5-hour window · 93% left")] : [])
            // One lab of each kind: a count with an expiry, none left, and one that doesn't say.
            switch sub.provider {
            case .codex: snap.manualResets = ManualResetBalance(count: 0, checkedAt: end)
            case .antigravity: snap.manualResets = ManualResetBalance(count: 1, expiries: [end.addingTimeInterval(9.4 * Self.day)], checkedAt: end)
            default: break
            }
            return StateBuilder.build(sub, snapshot: snap, config: Self.config, now: end)
        }
    }

    public func coverage(_ filter: ScopeFilter) async throws -> HistoryCoverage {
        guard filter.includes(.personal) else { return .init() }
        return .init(usageSince: Dictionary(uniqueKeysWithValues: subs.map { ($0.id, start) }),
                     tokensSince: ["claude": start, "codex": start, "grok": start, "antigravity": start])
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
            let at = Date(timeIntervalSince1970: lastSlot * 300), before = end.timeIntervalSince(at) / 3_600
            if at >= max(from, start), !Self.asleep.contains(where: { $0.contains(before) }) {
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

    public func resets(_ filter: ScopeFilter, from: Date, to: Date) async throws -> [ResetEvent] {
        guard filter.includes(.personal) else { return [] }
        var result: [ResetEvent] = []
        for (i, sub) in subs.enumerated() {
            var date = min(end, to)
            while true {
                let (new, cycle) = window(i, date)
                let last = new.start.addingTimeInterval(-60)
                guard new.start >= max(from, start) else { break }
                let (old, previous) = window(i, last)
                var event = ResetEvent(quotaID: sub.id, provider: sub.provider, at: new.start, before: last, after: new.start.addingTimeInterval(60),
                                       usedBefore: fraction(i, previous, old.elapsedFraction(at: last)), usedAfter: 0, window: new, due: old.end, cause: .scheduled)
                if i == 1 {
                    event.cause = Self.codexWindows[-previous].ending
                    event.creditsKnown = true
                    if event.cause == .credit { event.creditsLeft = cycle == 0 ? 0 : 1 }
                }
                result.append(event)
                date = last
            }
        }
        return result.sorted { ($0.at, $1.quotaID) > ($1.at, $0.quotaID) }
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
                                    ending: i == 1 && cycle < 0 && Self.codexWindows[-cycle].ending != .scheduled ? .early
                                        : w.end > now ? .running : uncertain ? .unknownFinal : .final))
                date = w.start.addingTimeInterval(-1)
            }
        }
        return result.sorted { ($0.windowStart, $0.subscriptionID) > ($1.windowStart, $1.subscriptionID) }
    }

    static let models = ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "gpt-6.2-sol", "gpt-6.2-astra", "gemini-4-neon", "grok-4.7-build"]

    /// How one model's tokens split, as a share of that provider's hourly volume, and what one request carries.
    struct Mix {
        let model: String
        let provider: String
        /// Share of the provider's tokens this model takes, before the daily wobble.
        let share: Double
        /// Token types: cache reads dominate agentic sessions, then cache writes and fresh input; output is small.
        let read: Double, write: Double, input: Double, output: Double
        let tokensPerRequest: Double
    }

    static let mixes = [
        Mix(model: "claude-opus-5-5", provider: "claude", share: 0.74, read: 0.875, write: 0.062, input: 0.046, output: 0.017,
            tokensPerRequest: 68_000),
        Mix(model: "claude-sonnet-5-5", provider: "claude", share: 0.21, read: 0.86, write: 0.07, input: 0.05, output: 0.02,
            tokensPerRequest: 52_000),
        Mix(model: "claude-haiku-5-5", provider: "claude", share: 0.05, read: 0.78, write: 0.08, input: 0.11, output: 0.03,
            tokensPerRequest: 21_000),
        Mix(model: "gpt-6.2-sol", provider: "codex", share: 0.78, read: 0.83, write: 0.025, input: 0.125, output: 0.02,
            tokensPerRequest: 74_000),
        Mix(model: "gpt-6.2-astra", provider: "codex", share: 0.22, read: 0.80, write: 0.03, input: 0.14, output: 0.03,
            tokensPerRequest: 61_000),
        Mix(model: "gemini-4-neon", provider: "antigravity", share: 1, read: 0.72, write: 0, input: 0.25, output: 0.03,
            tokensPerRequest: 64_000),
        Mix(model: "grok-4.7-build", provider: "grok", share: 1, read: 0.81, write: 0, input: 0.17, output: 0.02,
            tokensPerRequest: 58_000),
    ]

    /// A stable pseudo-random number in 0..<1 for a key, so the ledger is the same on every run.
    static func noise(_ key: Int) -> Double {
        var x = UInt64(bitPattern: Int64(key)) &+ 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return Double(x >> 11) / Double(1 << 53)
    }

    /// Tokens a provider burns in one hour: busy weekday working hours in Brisbane, quiet evenings, quieter weekends,
    /// and days that differ from each other.
    static func volume(provider: String, hour date: Date, calendar: Calendar) -> Double {
        let parts = calendar.dateComponents([.hour, .weekday, .day, .month], from: date)
        let hour = parts.hour ?? 12, weekday = parts.weekday ?? 2
        let dayKey = (parts.month ?? 1) * 40 + (parts.day ?? 1)
        let weekend = weekday == 1 || weekday == 7
        let curve: Double = switch hour {
        case 0..<6: 0.03
        case 6..<8: 0.35
        case 8..<12: 1.0
        case 12..<13: 0.55
        case 13..<18: 0.95
        case 18..<20: 0.45
        default: 0.7 // late sessions
        }
        let (base, seed) = switch provider {
        case "claude": (8_400_000.0, 1)
        case "codex": (5_200_000.0, 2)
        case "antigravity": (1_900_000.0, 3)
        default: (1_300_000.0, 4)
        }
        // The two smaller ones are for some days only.
        let swing = seed > 2 ? 1.8 : 0.9
        let day = (weekend ? 0.22 : 1) * (1 + swing * (noise(dayKey * 7 + seed) - 0.5))
        let jitter = 0.7 + 0.6 * noise(dayKey * 97 + hour * 3 + seed - 1)
        return base * curve * day * jitter
    }

    public func tokens(_ filter: ScopeFilter, from: Date, to: Date, granularity: TokenGranularity) async throws -> [TokenBucket] {
        guard filter.includes(.personal) else { return [] }
        var buckets: [Date: [String: TokenBucket]] = [:]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Brisbane")!
        var hour = ceil(max(from, start).timeIntervalSince1970 / 3600)
        while hour * 3600 < min(to, end).timeIntervalSince1970 {
            let date = Date(timeIntervalSince1970: hour * 3600)
            let key = granularity == .hour ? date : calendar.startOfDay(for: date)
            let day = Int(floor(hour / 24))
            for (i, mix) in Self.mixes.enumerated() {
                let total = Self.volume(provider: mix.provider, hour: date, calendar: calendar)
                // Model shares drift a little from day to day.
                let share = mix.share * (0.8 + 0.4 * Self.noise(day * 13 + i))
                let tokens = total * share
                var b = buckets[key]?[mix.model]
                    ?? TokenBucket(start: key, provider: mix.provider, account: mix.provider, scope: .personal, model: mix.model)
                b.cacheRead += Int64(tokens * mix.read)
                b.cacheWrite += Int64(tokens * mix.write)
                b.input += Int64(tokens * mix.input)
                b.output += Int64(tokens * mix.output)
                b.requests += Int64((tokens / mix.tokensPerRequest).rounded())
                buckets[key, default: [:]][mix.model] = b
            }
            hour += 1
        }
        return buckets.values.flatMap(\.values).sorted { ($0.start, $0.provider, $0.model) < ($1.start, $1.provider, $1.model) }
    }

    public static func price(_ b: TokenBucket) -> Double? {
        guard let i = models.firstIndex(of: b.model) else { return nil }
        let rates = [4.0, 2, 0.1, 2, 8, 1.5, 2]
        let input = rates[i]
        let cache = i == 2 ? 0.01 : input * 0.05
        return (Double(b.input) * input + Double(b.output) * input * 5 + Double(b.cacheRead) * cache
                + Double(b.cacheWrite) * input * 1.25) / 1e6
    }
}
