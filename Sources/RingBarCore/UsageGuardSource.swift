import Foundation

struct UsageGuardState: Decodable {
    struct Window: Decodable {
        let pct: Double?
        let resets_at: Double?
    }

    struct Lane: Decodable {
        let plan_type: String?
        let planType: String?
        let plan: String?
        let seven_day: Window?
        let five_hour: Window?
        let observed_at: Double?
    }

    struct Copilot: Decodable {
        let pct: Double?
        let resets_at: Double?
        let plan: String?
        let unlimited: Bool?
    }

    struct Antigravity: Decodable {
        let plan: String?
    }

    let claude: Lane?
    let codex: Lane?
    let copilot: Copilot?
    let copilot_fetched_at: Double?
    let antigravity: Antigravity?

    enum CodingKeys: String, CodingKey {
        case claude, codex, copilot, copilot_fetched_at, antigravity
    }

    // Each lane decodes on its own, so a format change in one (say Antigravity's plan) can't blank the others.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        claude = try? c.decodeIfPresent(Lane.self, forKey: .claude)
        codex = try? c.decodeIfPresent(Lane.self, forKey: .codex)
        copilot = try? c.decodeIfPresent(Copilot.self, forKey: .copilot)
        copilot_fetched_at = try? c.decodeIfPresent(Double.self, forKey: .copilot_fetched_at)
        antigravity = try? c.decodeIfPresent(Antigravity.self, forKey: .antigravity)
    }
}

public actor UsageGuardSource: UsageSource {
    public enum Lane: String, Sendable {
        case claude, codex, copilot, antigravity
    }

    public nonisolated let id = "usage-guard"
    public nonisolated let label = "usage-guard cache"
    let lane: Lane
    let fileURL: URL
    let claudeRoot: URL
    private var cache: (stat: FileStat, state: UsageGuardState)?

    public init(lane: Lane, home: URL) {
        self.lane = lane
        claudeRoot = PathGuard.allowedRoot(.claude, home: home)
        fileURL = claudeRoot.appendingPathComponent("usage-guard/state.json", isDirectory: false)
    }

    public func read(now: Date) -> SourceOutcome {
        let path = fileURL.path
        let home = claudeRoot.deletingLastPathComponent()
        guard let stat = FileStat.lstat(path, under: home) else { return .unavailable("not found at ~/.claude/usage-guard/state.json") }
        guard stat.isRegular, PathGuard.isCanonical(fileURL, root: claudeRoot, relative: "usage-guard/state.json") else {
            return .unavailable("refusing a path that is not ~/.claude/usage-guard/state.json itself")
        }
        if let cache, cache.stat == stat {
            return Self.outcome(lane: lane, state: cache.state, label: label, now: now)
        }
        let data = FileRead.whole(path, maxBytes: 4 << 20, under: home)
        if let data, let decoded = try? JSONDecoder().decode(UsageGuardState.self, from: data) {
            cache = (stat, decoded)
            return Self.outcome(lane: lane, state: decoded, label: label, now: now)
        }
        // A torn replace (empty, or JSON that does not yet close) keeps the previous good copy.
        // A finished value that simply has no lane is a real change and is not papered over.
        let finished = data.map { JSONIntegrity.looksComplete($0) } ?? false
        if finished {
            cache = nil
            return .revoked("cache has no usable reading")
        }
        if let cache {
            var outcome = Self.outcome(lane: lane, state: cache.state, label: label, now: now)
            if case .reading(var reading) = outcome {
                reading.note = "showing the last good copy of the incomplete cache"
                reading.refreshError = "\(label): unreadable"
                outcome = .reading(reading)
            }
            return outcome
        }
        return .unavailable("incomplete or unreadable")
    }

    static func outcome(lane: Lane, state: UsageGuardState, label: String, now: Date) -> SourceOutcome {
        let reading: SourceReading
        switch lane {
        case .claude, .codex:
            let entry = lane == .claude ? state.claude : state.codex
            if SharedPlan.named(entry?.plan_type ?? entry?.planType ?? entry?.plan) { return .revoked(SharedPlan.refusal) }
            guard let entry, let week = entry.seven_day, let pct = week.pct,
                  let observed = entry.observed_at else { return .revoked("no weekly \(lane.rawValue) reading") }
            reading = SourceReading(
                usedFraction: pct / 100,
                window: week.resets_at.map { .fixed(end: Date(timeIntervalSince1970: $0), length: 7 * 86_400) },
                observedAt: Date(timeIntervalSince1970: observed), source: label,
                quotas: [QuotaReading.shortWindow(minutes: 300, percent: entry.five_hour?.pct, reset: entry.five_hour?.resets_at,
                                                   key: lane == .claude ? "five_hour" : "5h")].compactMap { $0 })
        case .copilot:
            guard let c = state.copilot, let observed = state.copilot_fetched_at else {
                return .revoked("no Copilot reading")
            }
            if SharedPlan.named(c.plan) { return .revoked(SharedPlan.refusal) }
            let unlimited = c.unlimited ?? false
            guard unlimited || c.pct != nil else { return .revoked("no Copilot usage value") }
            let window = c.resets_at.flatMap { UsageWindow.calendarMonthUTC(endingAt: Date(timeIntervalSince1970: $0)) }
            reading = SourceReading(
                usedFraction: unlimited ? 0 : (c.pct ?? 0) / 100, window: window,
                observedAt: Date(timeIntervalSince1970: observed), source: label,
                plan: c.plan, unlimited: unlimited, note: unlimited ? "unlimited" : nil)
        case .antigravity:
            return .unavailable(state.antigravity == nil
                ? "no Antigravity data"
                : "has Antigravity quotas but no reading time, so they cannot be trusted")
        }
        if let problem = ReadingValidator.problem(reading, now: now) { return .revoked(problem) }
        return .reading(reading)
    }
}
