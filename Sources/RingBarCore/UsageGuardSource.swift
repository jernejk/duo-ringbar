import Foundation

struct UsageGuardState: Decodable {
    struct Window: Decodable {
        let pct: Double?
        let resets_at: Double?
    }

    struct Lane: Decodable {
        let seven_day: Window?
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
        fileURL = claudeRoot.appendingPathComponent("usage-guard/state.json")
    }

    public func read(now: Date) -> SourceOutcome {
        let path = fileURL.path
        guard let stat = FileStat.lstat(path) else { return .unavailable("not found at ~/.claude/usage-guard/state.json") }
        if stat.isSymlink && !PathGuard.isInside(fileURL, root: claudeRoot) {
            return .unavailable("refusing a symlink that leaves ~/.claude")
        }
        let state: UsageGuardState
        if let cache, cache.stat == stat {
            state = cache.state
        } else {
            guard stat.size < 4 << 20, let data = FileManager.default.contents(atPath: path),
                  let decoded = try? JSONDecoder().decode(UsageGuardState.self, from: data) else {
                return .unavailable("unreadable")
            }
            cache = (stat, decoded)
            state = decoded
        }
        return Self.outcome(lane: lane, state: state, label: label)
    }

    static func outcome(lane: Lane, state: UsageGuardState, label: String) -> SourceOutcome {
        switch lane {
        case .claude, .codex:
            let entry = lane == .claude ? state.claude : state.codex
            guard let entry, let week = entry.seven_day, let pct = week.pct, let reset = week.resets_at,
                  let observed = entry.observed_at else { return .unavailable("no weekly \(lane.rawValue) reading") }
            return .reading(SourceReading(
                usedFraction: pct / 100,
                window: .fixed(end: Date(timeIntervalSince1970: reset), length: 7 * 86_400),
                observedAt: Date(timeIntervalSince1970: observed), source: label))
        case .copilot:
            guard let c = state.copilot, let observed = state.copilot_fetched_at else {
                return .unavailable("no Copilot reading")
            }
            let unlimited = c.unlimited ?? false
            guard unlimited || c.pct != nil else { return .unavailable("no Copilot usage value") }
            let window = c.resets_at.flatMap { UsageWindow.calendarMonthUTC(endingAt: Date(timeIntervalSince1970: $0)) }
            return .reading(SourceReading(
                usedFraction: unlimited ? 0 : (c.pct ?? 0) / 100, window: window,
                observedAt: Date(timeIntervalSince1970: observed), source: label,
                plan: c.plan, unlimited: unlimited, note: unlimited ? "unlimited" : nil))
        case .antigravity:
            return .unavailable(state.antigravity == nil
                ? "no Antigravity data"
                : "has Antigravity quotas but no reading time, so they cannot be trusted")
        }
    }
}
